#ifndef PAX_SQLITE_CGO_HELPERS_DARWIN_H
#define PAX_SQLITE_CGO_HELPERS_DARWIN_H

#include <sqlite3.h>
#include <stdint.h>
#include <stddef.h>

extern void paxSQLiteCallUDF(uintptr_t idx, sqlite3_context *ctx, int argc, sqlite3_value **argv);

int pax_sqlite3_bind_text(sqlite3_stmt *stmt, int pos, const char *s, int n);
int pax_sqlite3_bind_blob(sqlite3_stmt *stmt, int pos, const void *b, int n);
void pax_sqlite3_result_text(sqlite3_context *ctx, const char *s, int n);
void pax_sqlite3_result_blob(sqlite3_context *ctx, const void *b, int n);
void pax_sqlite3_result_error(sqlite3_context *ctx, const char *s, int n);

int pax_sqlite3_register_func(sqlite3 *db, const char *name, int nArgs, int deterministic, uintptr_t idx, int fastKind);

enum {
	PAX_UDF_GO = 0,
	PAX_UDF_TIME_NS = 1,
	PAX_UDF_COLUMN_LOWER = 2,
	PAX_UDF_COLUMN_UINT_GE = 3,
	PAX_UDF_TRAFFIC_CONTAINS = 4
};

#endif
