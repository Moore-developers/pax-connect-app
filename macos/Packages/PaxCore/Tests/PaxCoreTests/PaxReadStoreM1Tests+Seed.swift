import Foundation
import SQLite3

extension PaxReadStoreM1Tests {
  func seedLogsDB(at url: URL) throws {
    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
      let db
    else { throw NSError(domain: "M1Tests", code: 1) }
    defer { sqlite3_close_v2(db) }
    let ddl = """
      PRAGMA journal_mode = WAL;
      CREATE TABLE col_identities(
        id INTEGER PRIMARY KEY, digest BLOB, flow_key TEXT, application_id TEXT, application TEXT,
        process TEXT, domain TEXT, ip TEXT, port INTEGER, transport TEXT, route_id TEXT,
        route_name TEXT, direction TEXT, rule TEXT, rule_source TEXT, purpose TEXT,
        ip_source TEXT, process_status TEXT
      );
      CREATE TABLE col_events(
        seq INTEGER, event_id TEXT PRIMARY KEY, at TEXT, at_ns INTEGER, kind TEXT, title TEXT,
        level TEXT, source TEXT, result TEXT, operation_id TEXT, operation_from TEXT,
        operation_to TEXT, truncated INTEGER, raw_omitted TEXT, raw_present INTEGER,
        flow_present INTEGER, metrics_present INTEGER, system_present INTEGER, identity_id INTEGER,
        upload INTEGER, download INTEGER, system_type TEXT, system_name TEXT, system_result TEXT,
        system_error TEXT, category_key TEXT, category_name TEXT, category_symbol TEXT,
        system_started_at TEXT, sections_present INTEGER
      );
      CREATE TABLE col_groups(
        view TEXT, group_key TEXT, event_id TEXT, first_at TEXT, last_at TEXT, until_at TEXT,
        last_ns INTEGER, event_count INTEGER, related INTEGER, level INTEGER, title TEXT,
        problem_id TEXT, category TEXT, record_kind TEXT, category_name TEXT, category_symbol TEXT,
        system_category TEXT, app_id TEXT, app_name TEXT, domain TEXT, ip TEXT, route_id TEXT,
        route_name TEXT, direction TEXT, connection_key TEXT, connection_id TEXT, session TEXT,
        connection_route TEXT, target TEXT, stage TEXT, code TEXT, connection_duration INTEGER,
        has_connection INTEGER, flow_present INTEGER, metrics_present INTEGER, identity_id INTEGER,
        primary_domain TEXT, source_kind TEXT, source_label TEXT, source_evidence TEXT,
        flow_upload INTEGER, flow_download INTEGER, rule_package TEXT, latency_known INTEGER,
        latency INTEGER, first_ns INTEGER, until_ns INTEGER, routing_matched_at TEXT, phase TEXT,
        started_at TEXT, closed_at TEXT, observed_until TEXT, response_known INTEGER,
        response_ms INTEGER, state_unknown INTEGER, establishment_state TEXT,
        establishment_ms INTEGER, failure TEXT, evidence TEXT, dns_present INTEGER, dns_type TEXT,
        dns_result TEXT, dns_answers_present INTEGER, duration_ms INTEGER, duration_state TEXT,
        upload INTEGER, download INTEGER, bytes_state TEXT, bytes_from TEXT, as_of TEXT,
        metrics_reason TEXT, PRIMARY KEY(view, group_key)
      );
      CREATE TABLE col_sections(
        event_id TEXT NOT NULL, ordinal INTEGER NOT NULL, kind TEXT NOT NULL,
        title TEXT NOT NULL, fields_present INTEGER NOT NULL,
        PRIMARY KEY(event_id, ordinal)
      );
      CREATE TABLE col_fields(
        event_id TEXT NOT NULL, section_ordinal INTEGER NOT NULL, ordinal INTEGER NOT NULL,
        label TEXT NOT NULL, value TEXT NOT NULL, before_value TEXT NOT NULL, after_value TEXT NOT NULL,
        PRIMARY KEY(event_id, section_ordinal, ordinal)
      );
      CREATE TABLE col_raw(
        event_id TEXT NOT NULL, ordinal INTEGER NOT NULL, value TEXT NOT NULL,
        PRIMARY KEY(event_id, ordinal)
      );
      CREATE TABLE col_event_index(
        event_id TEXT PRIMARY KEY, seq INTEGER NOT NULL, at_ns INTEGER NOT NULL,
        activity TEXT NOT NULL
      );
      INSERT INTO col_identities VALUES
        (1, X'01', 'fk1', 'com.apple.Safari', 'Safari', '/Applications/Safari.app/Contents/MacOS/Safari',
         'apple.com', '17.0.0.1', 443, 'tcp', 'r1', 'US', 'proxy', 'domain:apple.com', 'rules', '', '', ''),
        (2, X'02', 'fk2', 'com.apple.Safari', 'Safari', '/Applications/Safari.app/Contents/MacOS/Safari',
         'github.com', '140.82.112.4', 443, 'tcp', 'r1', 'US', 'proxy', 'domain:github.com', 'rules', '', '', '');
      INSERT INTO col_events VALUES
        (1, 'ev1', '2025-12-16T00:00:10Z', 1765843210000000000, 'connection', '连接结束', 'info', 'sing-box', 'ok', '', '', '', 0, '', 0, 1, 1, 0, 1, 100, 500, '', '', '', '', '', '', '', '', 0),
        (2, 'ev2', '2025-12-16T00:01:10Z', 1765843270000000000, 'connection', '连接结束', 'info', 'sing-box', 'ok', '', '', '', 0, '', 0, 1, 1, 0, 2, 200, 900, '', '', '', '', '', '', '', '', 0),
        (3, 'ev3', '2025-12-16T00:02:10Z', 1765843330000000000, 'system', '代理已启动', 'info', 'daemon', 'ok', '', '', '', 0, '', 1, 0, 0, 1, 0, 0, 0, 'proxy.start', '代理已启动', 'ok', '', 'Pax/power', '代理启停', 'gearshape', '2025-12-16T00:02:10Z', 1);
      INSERT INTO col_groups VALUES
        ('activity','access:g1','ev1','2025-12-16T00:00:10Z','2025-12-16T00:00:10Z','2025-12-16T00:00:10Z',1765843210000000000,1,0,1,'连接结束','','','connection','','','','com.apple.Safari','Safari','apple.com','17.0.0.1','r1','US','proxy','fk1','','','','','','',0,1,1,1,1,'apple.com','app','Safari','',100,500,'',1,45,1765843210000000000,1765843210000000000,'','closed','2025-12-16T00:00:10Z','2025-12-16T00:00:11Z','',1,45,0,'measured',45,'','',0,'','',0,1000,'measured',100,500,'measured','','',''),
        ('activity','access:g2','ev2','2025-12-16T00:01:10Z','2025-12-16T00:01:10Z','2025-12-16T00:01:10Z',1765843270000000000,1,0,1,'连接结束','','','connection','sing-box事件 · closed','','sing-box/type.closed','com.apple.Safari','Safari','github.com','140.82.112.4','r1','US','proxy','fk2','','','','','','',0,1,1,1,2,'github.com','app','Safari','',200,900,'',1,60,1765843270000000000,1765843270000000000,'','closed','2025-12-16T00:01:10Z','2025-12-16T00:01:11Z','',1,60,0,'measured',60,'','',0,'','',0,1000,'measured',200,900,'measured','','',''),
        ('activity','sys:g3','ev3','2025-12-16T00:02:10Z','2025-12-16T00:02:10Z','2025-12-16T00:02:10Z',1765843330000000000,1,0,1,'代理已启动','','','system','代理启停','gearshape','Pax/power','','','','','','','','','','','','','','',0,0,0,0,0,'','system','','',0,0,'',0,0,1765843330000000000,1765843330000000000,'','','','','',0,0,0,'',0,'','',0,'','',0,0,'',0,0,'','','','');
      INSERT INTO col_sections VALUES('ev3', 0, 'summary', '配置摘要', 1);
      INSERT INTO col_fields VALUES('ev3', 0, 0, '模式', '规则分流', '', '');
      INSERT INTO col_raw VALUES('ev3', 0, 'raw-line-sys-1');
      INSERT INTO col_event_index VALUES('ev3', 3, 1765843330000000000, 'sys:g3');
      """
    guard sqlite3_exec(db, ddl, nil, nil, nil) == SQLITE_OK else {
      throw NSError(
        domain: "M1Tests", code: 2,
        userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
    }
  }

  func seedTrafficAndLogsDB(trafficURL: URL, logsURL: URL, histBlob: Data) throws {
    var tdb: OpaquePointer?
    guard sqlite3_open_v2(trafficURL.path, &tdb, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
      let tdb
    else { throw NSError(domain: "M1Tests", code: 3) }
    defer { sqlite3_close_v2(tdb) }
    let tddl = """
      PRAGMA journal_mode = WAL;
      CREATE TABLE traffic_5m(
        bucket_ms INTEGER, dimension TEXT, object TEXT, route TEXT, direction TEXT,
        name TEXT DEFAULT '', source_kind TEXT DEFAULT '', route_name TEXT DEFAULT '',
        up_bytes INTEGER DEFAULT 0, down_bytes INTEGER DEFAULT 0, new_conns INTEGER DEFAULT 0,
        failures INTEGER DEFAULT 0, latency_ms INTEGER DEFAULT 0, latency_at_ms INTEGER DEFAULT 0,
        max_latency_ms INTEGER DEFAULT 0, latency_hist BLOB, rule_basis BLOB,
        search TEXT DEFAULT '', PRIMARY KEY(bucket_ms, dimension, object, route, direction)
      );
      CREATE TABLE app_domain_5m(
        bucket_ms INTEGER, route TEXT, source_key TEXT, target_id TEXT,
        target_name TEXT DEFAULT '', up_bytes INTEGER DEFAULT 0, down_bytes INTEGER DEFAULT 0,
        PRIMARY KEY(bucket_ms, route, source_key, target_id)
      );
      INSERT INTO app_domain_5m VALUES(1765846800000,'r1','com.apple.Safari','apple.com','apple.com',1000,5000);
      INSERT INTO traffic_5m VALUES(
        1765846800000,'route','r1','r1','proxy','US','route','US',
        1000,5000,10,0,50,1765846850000,600,NULL,NULL,'us'
      );
      """
    guard sqlite3_exec(tdb, tddl, nil, nil, nil) == SQLITE_OK else {
      throw NSError(domain: "M1Tests", code: 4)
    }
    let ins = """
      INSERT INTO traffic_5m VALUES(
        1765846800000,'application','com.apple.Safari','r1','proxy','Safari','app','US',
        1000,5000,10,0,50,1765846850000,600,?,NULL,'safari apple.com'
      );
      """
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(tdb, ins, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      throw NSError(domain: "M1Tests", code: 5)
    }
    defer { sqlite3_finalize(stmt) }
    histBlob.withUnsafeBytes { raw in
      _ = sqlite3_bind_blob(
        stmt, 1, raw.baseAddress, Int32(histBlob.count),
        unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }
    guard sqlite3_step(stmt) == SQLITE_DONE else { throw NSError(domain: "M1Tests", code: 6) }

    var ldb: OpaquePointer?
    guard sqlite3_open_v2(logsURL.path, &ldb, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
      let ldb
    else { throw NSError(domain: "M1Tests", code: 7) }
    defer { sqlite3_close_v2(ldb) }
    let lddl = """
      PRAGMA journal_mode = WAL;
      CREATE TABLE col_identities(
        id INTEGER PRIMARY KEY, digest BLOB, flow_key TEXT, application_id TEXT, application TEXT,
        process TEXT, domain TEXT, ip TEXT, port INTEGER, transport TEXT, route_id TEXT,
        route_name TEXT, direction TEXT, rule TEXT, rule_source TEXT, purpose TEXT,
        ip_source TEXT, process_status TEXT
      );
      CREATE TABLE col_connections(
        flow_key TEXT PRIMARY KEY, started_ns INTEGER NOT NULL, last_activity_ms INTEGER NOT NULL,
        last_event_id TEXT, last_log_at TEXT, last_sequence INTEGER, identity_id INTEGER,
        routing_matched_at TEXT, phase TEXT, started_at TEXT, closed_at TEXT, observed_until TEXT,
        response_known INTEGER, response_ms INTEGER, state_unknown INTEGER,
        establishment_state TEXT, establishment_ms INTEGER, failure TEXT, evidence TEXT,
        dns_present INTEGER, dns_type TEXT, dns_result TEXT, dns_answers_present INTEGER,
        duration_ms INTEGER, duration_state TEXT, upload INTEGER, download INTEGER,
        bytes_state TEXT, bytes_from TEXT, as_of TEXT, metrics_reason TEXT
      );
      INSERT INTO col_identities VALUES
        (1, X'01', 'fk1', 'com.apple.Safari', 'Safari', '/Applications/Safari.app/Contents/MacOS/Safari',
         'apple.com', '17.0.0.1', 443, 'tcp', 'r1', 'US', 'proxy', 'domain:apple.com', 'rules', '', '', '');
      INSERT INTO col_connections VALUES
        ('fk1', 1765846810000000000, 1765846810000, 'ev1', '', 1, 1, '', 'closed',
         '2025-12-16T01:00:10Z', '2025-12-16T01:00:11Z', '', 1, 42, 0, 'measured', 42, '', '',
         0, '', '', 0, 1000, 'measured', 1000, 5000, 'measured', '', '', '');
      """
    guard sqlite3_exec(ldb, lddl, nil, nil, nil) == SQLITE_OK else {
      throw NSError(domain: "M1Tests", code: 8)
    }
  }
}
