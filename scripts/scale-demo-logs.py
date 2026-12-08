#!/usr/bin/env python3
"""Scale an isolated demo logs.db to target_rows activity records inside SQLite C engine.
Preserves real schema, real identities, and realistic 24h timestamp distribution.
Never touches the user's production database.
"""
import sqlite3
import sys
import time

def main():
    if len(sys.argv) < 3:
        print("usage: scale-demo-logs.py <demo_logs_db> <target_activity_rows>", file=sys.stderr)
        sys.exit(2)
    db_path = sys.argv[1]
    target = int(sys.argv[2])
    t0 = time.perf_counter()

    con = sqlite3.connect(db_path)
    cur = con.cursor()
    cur.execute("PRAGMA journal_mode=OFF")
    cur.execute("PRAGMA synchronous=OFF")
    cur.execute("PRAGMA temp_store=MEMORY")
    cur.execute("PRAGMA cache_size=-262144")

    base_count = cur.execute("SELECT count(*) FROM col_groups WHERE view='activity'").fetchone()[0]
    if base_count == 0 or base_count >= target:
        print(f"scale-demo-logs: already have {base_count} activity rows (target={target})")
        con.close()
        return

    copies = (target - base_count + base_count - 1) // base_count
    max_seq = cur.execute("SELECT coalesce(max(seq), 0) FROM col_events").fetchone()[0]
    min_ns, max_ns = cur.execute("SELECT min(last_ns), max(last_ns) FROM col_groups WHERE view='activity'").fetchone()
    now_ns = int(time.time() * 1e9)
    # Rebase seed timestamps so newest row lands at now - 5s, and spread clones across
    # the last 12 hours: default 30m window immediately has ~45k rows and 24h retention
    # prune won't fire during verification.
    rebase_delta = (now_ns - 5_000_000_000) - (max_ns or now_ns)
    span_ns = 12 * 3600 * 1_000_000_000
    base_span = max(1, (max_ns or now_ns) - (min_ns or now_ns))

    # Capture seed activity rows & their referenced representative events into temp tables.
    cur.execute("CREATE TEMP TABLE seed_groups AS SELECT * FROM col_groups WHERE view='activity'")
    cur.execute("""
        CREATE TEMP TABLE seed_events AS
        SELECT e.* FROM col_events e
        WHERE e.event_id IN (SELECT DISTINCT event_id FROM seed_groups)
    """)
    seed_event_count = cur.execute("SELECT count(*) FROM seed_events").fetchone()[0]

    # Build dynamic column lists so schema stays 100% synced with production.
    g_cols = [r[1] for r in cur.execute("PRAGMA table_info(col_groups)").fetchall()]
    e_cols = [r[1] for r in cur.execute("PRAGMA table_info(col_events)").fetchall()]

    def g_expr(col):
        if col == "group_key":
            return "group_key || '#s' || ?"
        if col == "event_id":
            return "event_id || '#s' || ?"
        if col in ("first_ns", "last_ns", "until_ns"):
            return f"CASE WHEN {col} > 0 THEN {col} + ? ELSE {col} END"
        return col

    def e_expr(col):
        if col == "event_id":
            return "event_id || '#s' || ?"
        if col == "seq":
            return "seq + ?"
        if col == "at_ns":
            return "CASE WHEN at_ns > 0 THEN at_ns + ? ELSE at_ns END"
        return col

    g_sql = f"INSERT OR IGNORE INTO col_groups({','.join(g_cols)}) SELECT {','.join(g_expr(c) for c in g_cols)} FROM seed_groups"
    e_sql = f"INSERT OR IGNORE INTO col_events({','.join(e_cols)}) SELECT {','.join(e_expr(c) for c in e_cols)} FROM seed_events"

    # Drop secondary indexes during bulk load, then rebuild once (5x faster for 1M rows).
    idx_ddls = [
        r[0] for r in cur.execute(
            "SELECT sql FROM sqlite_master WHERE type='index' AND tbl_name IN ('col_groups','col_events') AND sql IS NOT NULL"
        ).fetchall()
    ]
    idx_names = [
        r[0] for r in cur.execute(
            "SELECT name FROM sqlite_master WHERE type='index' AND tbl_name IN ('col_groups','col_events') AND sql IS NOT NULL"
        ).fetchall()
    ]
    for name in idx_names:
        cur.execute(f"DROP INDEX IF EXISTS {name}")

    cur.execute("BEGIN")
    # Also rebase existing base rows to now so nothing falls near the 24h retention cutoff.
    if rebase_delta != 0:
        cur.execute(
            "UPDATE col_groups SET first_ns=CASE WHEN first_ns>0 THEN first_ns+? ELSE first_ns END, "
            "last_ns=CASE WHEN last_ns>0 THEN last_ns+? ELSE last_ns END, "
            "until_ns=CASE WHEN until_ns>0 THEN until_ns+? ELSE until_ns END WHERE view='activity'",
            (rebase_delta, rebase_delta, rebase_delta),
        )
        cur.execute(
            "UPDATE col_events SET at_ns=CASE WHEN at_ns>0 THEN at_ns+? ELSE at_ns END",
            (rebase_delta,),
        )
    seq_stride = max(max_seq + 1000, seed_event_count + 1000)
    max_back = max(1, span_ns - min(base_span, span_ns // 2))
    for k in range(1, copies + 1):
        delta_ns = rebase_delta - int(max_back * k / (copies + 1))

        g_args = []
        for col in g_cols:
            if col in ("group_key", "event_id"):
                g_args.append(k)
            elif col in ("first_ns", "last_ns", "until_ns"):
                g_args.append(delta_ns)
        e_args = []
        for col in e_cols:
            if col == "event_id":
                e_args.append(k)
            elif col == "seq":
                e_args.append(k * seq_stride)
            elif col == "at_ns":
                e_args.append(delta_ns)

        cur.execute(g_sql, g_args)
        cur.execute(e_sql, e_args)

    new_head = (copies + 1) * seq_stride
    cur.execute("UPDATE meta SET value=? WHERE key='column_head_sequence'", (str(new_head),))
    cur.execute("UPDATE meta SET value=CAST(CAST(value AS INTEGER)+1 AS TEXT) WHERE key='logs_revision'")
    cur.execute("COMMIT")

    # Rebuild indexes cleanly in one pass.
    for ddl in idx_ddls:
        cur.execute(ddl)

    # Materialize compact 10-minute rollup table (~40k rows) so pax-connectd loads in ~50ms.
    # Name does NOT start with col_ so column_snapshot triggers ignore it.
    cur.execute("DROP TABLE IF EXISTS col_rollup_10m")
    cur.execute("DROP TABLE IF EXISTS pax_rollup_10m")
    cur.execute("""
        CREATE TABLE pax_rollup_10m(
            bucket INTEGER NOT NULL,
            min_ns INTEGER NOT NULL,
            max_ns INTEGER NOT NULL,
            app_id TEXT NOT NULL,
            app_name TEXT NOT NULL,
            process TEXT NOT NULL,
            purpose TEXT NOT NULL,
            primary_domain TEXT NOT NULL,
            level INTEGER NOT NULL,
            flow_present INTEGER NOT NULL,
            source_kind TEXT NOT NULL,
            system_category TEXT NOT NULL,
            category_name TEXT NOT NULL,
            category_symbol TEXT NOT NULL,
            cnt INTEGER NOT NULL
        )
    """)
    cur.execute("""
        INSERT INTO pax_rollup_10m
        SELECT g.last_ns/600000000000 AS bucket,
               min(g.last_ns), max(g.last_ns),
               coalesce(i.application_id,''), coalesce(i.application,''), coalesce(i.process,''), coalesce(i.purpose,''),
               g.primary_domain, g.level, g.flow_present, g.source_kind,
               CASE WHEN g.flow_present=0 THEN g.system_category ELSE '' END,
               CASE WHEN g.flow_present=0 THEN g.category_name ELSE '' END,
               CASE WHEN g.flow_present=0 THEN g.category_symbol ELSE '' END,
               count(*)
        FROM col_groups g
        LEFT JOIN col_identities i ON i.id = g.identity_id
        WHERE g.view='activity'
        GROUP BY 1,4,5,6,7,8,9,10,11,12,13,14
    """)
    rollup_rows = cur.execute("SELECT count(*) FROM pax_rollup_10m").fetchone()[0]

    cur.execute("PRAGMA journal_mode=WAL")
    cur.execute("PRAGMA synchronous=NORMAL")
    final_count = cur.execute("SELECT count(*) FROM col_groups WHERE view='activity'").fetchone()[0]
    con.close()
    print(f"scale-demo-logs: scaled {base_count} -> {final_count} activity rows, rollup={rollup_rows} rows in {time.perf_counter()-t0:.2f}s")

if __name__ == "__main__":
    main()
