//go:build darwin && cgo

#include "cgo_helpers_darwin.h"
#include <stdlib.h>
#include <string.h>

int pax_sqlite3_bind_text(sqlite3_stmt *stmt, int pos, const char *s, int n) {
	return sqlite3_bind_text(stmt, pos, s ? s : "", n, SQLITE_TRANSIENT);
}

int pax_sqlite3_bind_blob(sqlite3_stmt *stmt, int pos, const void *b, int n) {
	static const char empty = 0;
	return sqlite3_bind_blob(stmt, pos, (b != NULL && n > 0) ? b : &empty, n, SQLITE_TRANSIENT);
}

void pax_sqlite3_result_text(sqlite3_context *ctx, const char *s, int n) {
	sqlite3_result_text(ctx, s ? s : "", n, SQLITE_TRANSIENT);
}

void pax_sqlite3_result_blob(sqlite3_context *ctx, const void *b, int n) {
	static const char empty = 0;
	sqlite3_result_blob(ctx, (b != NULL && n > 0) ? b : &empty, n, SQLITE_TRANSIENT);
}

void pax_sqlite3_result_error(sqlite3_context *ctx, const char *s, int n) {
	sqlite3_result_error(ctx, s ? s : "", n);
}

static void pax_udf_go(sqlite3_context *ctx, int argc, sqlite3_value **argv) {
	uintptr_t idx = (uintptr_t)sqlite3_user_data(ctx);
	paxSQLiteCallUDF(idx, ctx, argc, argv);
}

// Howard Hinnant's civil-to-days algorithm (days since 1970-01-01).
static int64_t pax_days_from_civil(int y, unsigned m, unsigned d) {
	y -= (m <= 2);
	int64_t era = (y >= 0 ? y : y - 399) / 400;
	unsigned yoe = (unsigned)(y - era * 400);
	unsigned doy = (153 * (m + (m > 2 ? (unsigned)-3 : 9)) + 2) / 5 + d - 1;
	unsigned doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
	return era * 146097 + (int64_t)doe - 719468;
}

static int pax_parse_digits(const char *p, int n, int *out) {
	int v = 0;
	for (int i = 0; i < n; i++) {
		unsigned char c = (unsigned char)p[i];
		if (c < '0' || c > '9') return 0;
		v = v * 10 + (c - '0');
	}
	*out = v;
	return 1;
}

static int pax_is_leap(int y) {
	return (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0));
}

// Fast pure-C RFC3339Nano parser matching historystore's pax_time_ns.
// Falls back to Go on any unexpected format to guarantee identical error behavior.
static void pax_udf_time_ns(sqlite3_context *ctx, int argc, sqlite3_value **argv) {
	if (argc != 1) {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	if (sqlite3_value_type(argv[0]) == SQLITE_NULL) {
		sqlite3_result_null(ctx);
		return;
	}
	if (sqlite3_value_type(argv[0]) != SQLITE_TEXT) {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	const char *s = (const char *)sqlite3_value_text(argv[0]);
	int len = sqlite3_value_bytes(argv[0]);
	if (!s || len < 20) {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	if (s[4] != '-' || s[7] != '-' || s[10] != 'T' || s[13] != ':' || s[16] != ':') {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	int year, mon, day, hour, minute, sec;
	if (!pax_parse_digits(s + 0, 4, &year) ||
		!pax_parse_digits(s + 5, 2, &mon) ||
		!pax_parse_digits(s + 8, 2, &day) ||
		!pax_parse_digits(s + 11, 2, &hour) ||
		!pax_parse_digits(s + 14, 2, &minute) ||
		!pax_parse_digits(s + 17, 2, &sec)) {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	static const int mdays[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
	if (mon < 1 || mon > 12 || hour > 23 || minute > 59 || sec > 59) {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	int maxd = mdays[mon - 1] + (mon == 2 && pax_is_leap(year) ? 1 : 0);
	if (day < 1 || day > maxd) {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	int pos = 19;
	int64_t nsec = 0;
	if (pos < len && s[pos] == '.') {
		pos++;
		int fracDigits = 0;
		int64_t mult = 100000000;
		while (pos < len && s[pos] >= '0' && s[pos] <= '9') {
			if (fracDigits >= 9) {
				pax_udf_go(ctx, argc, argv);
				return;
			}
			nsec += (int64_t)(s[pos] - '0') * mult;
			mult /= 10;
			fracDigits++;
			pos++;
		}
		if (fracDigits == 0) {
			pax_udf_go(ctx, argc, argv);
			return;
		}
	}
	int64_t tzOffsetSec = 0;
	if (pos == len - 1 && s[pos] == 'Z') {
		// UTC
	} else if (pos == len - 6 && (s[pos] == '+' || s[pos] == '-') && s[pos + 3] == ':') {
		int tzh, tzm;
		if (!pax_parse_digits(s + pos + 1, 2, &tzh) || !pax_parse_digits(s + pos + 4, 2, &tzm) || tzh > 23 || tzm > 59) {
			pax_udf_go(ctx, argc, argv);
			return;
		}
		tzOffsetSec = (int64_t)tzh * 3600 + (int64_t)tzm * 60;
		if (s[pos] == '-') tzOffsetSec = -tzOffsetSec;
	} else {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	// Go time.Time zero value: 0001-01-01T00:00:00Z -> 0.
	if (year == 1 && mon == 1 && day == 1 && hour == 0 && minute == 0 && sec == 0 && nsec == 0 && tzOffsetSec == 0) {
		sqlite3_result_int64(ctx, 0);
		return;
	}
	// Avoid int64 nanosecond overflow outside Go UnixNano range (~1678..2262).
	if (year < 1678 || year > 2261) {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	int64_t days = pax_days_from_civil(year, (unsigned)mon, (unsigned)day);
	int64_t unixSec = days * 86400 + (int64_t)hour * 3600 + (int64_t)minute * 60 + (int64_t)sec - tzOffsetSec;
	sqlite3_result_int64(ctx, unixSec * 1000000000LL + nsec);
}

// Pure-C ASCII fast path for column_lower; falls back to Go for non-ASCII UTF-8.
static void pax_udf_column_lower(sqlite3_context *ctx, int argc, sqlite3_value **argv) {
	if (argc != 1) {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	if (sqlite3_value_type(argv[0]) != SQLITE_TEXT) {
		sqlite3_result_text(ctx, "", 0, SQLITE_STATIC);
		return;
	}
	const unsigned char *s = sqlite3_value_text(argv[0]);
	int len = sqlite3_value_bytes(argv[0]);
	if (!s || len == 0) {
		sqlite3_result_text(ctx, "", 0, SQLITE_STATIC);
		return;
	}
	int hasUpper = 0;
	for (int i = 0; i < len; i++) {
		unsigned char c = s[i];
		if (c >= 0x80) {
			pax_udf_go(ctx, argc, argv);
			return;
		}
		if (c >= 'A' && c <= 'Z') hasUpper = 1;
	}
	if (!hasUpper) {
		sqlite3_result_text(ctx, (const char *)s, len, SQLITE_TRANSIENT);
		return;
	}
	char stackBuf[512];
	char *dst = stackBuf;
	int heapAlloc = 0;
	if (len > (int)sizeof(stackBuf)) {
		dst = (char *)malloc((size_t)len);
		if (!dst) {
			pax_udf_go(ctx, argc, argv);
			return;
		}
		heapAlloc = 1;
	}
	for (int i = 0; i < len; i++) {
		unsigned char c = s[i];
		dst[i] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : (char)c;
	}
	sqlite3_result_text(ctx, dst, len, SQLITE_TRANSIENT);
	if (heapAlloc) free(dst);
}

// Pure-C fast path for column_uint_ge(int64, uint64_text).
static void pax_udf_column_uint_ge(sqlite3_context *ctx, int argc, sqlite3_value **argv) {
	if (argc != 2 || sqlite3_value_type(argv[1]) != SQLITE_TEXT) {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	const unsigned char *s = sqlite3_value_text(argv[1]);
	int len = sqlite3_value_bytes(argv[1]);
	if (!s || len <= 0 || len > 20) {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	uint64_t threshold = 0;
	for (int i = 0; i < len; i++) {
		unsigned char c = s[i];
		if (c < '0' || c > '9') {
			pax_udf_go(ctx, argc, argv);
			return;
		}
		uint64_t d = (uint64_t)(c - '0');
		if (threshold > (UINT64_MAX - d) / 10) {
			pax_udf_go(ctx, argc, argv);
			return;
		}
		threshold = threshold * 10 + d;
	}
	int64_t n = 0;
	if (sqlite3_value_type(argv[0]) == SQLITE_INTEGER) {
		n = sqlite3_value_int64(argv[0]);
	}
	sqlite3_result_int64(ctx, ((uint64_t)n >= threshold) ? 1 : 0);
}

// Pure-C ASCII fast path for pax_traffic_contains(text, term).
static void pax_udf_traffic_contains(sqlite3_context *ctx, int argc, sqlite3_value **argv) {
	if (argc != 2 || sqlite3_value_type(argv[0]) != SQLITE_TEXT || sqlite3_value_type(argv[1]) != SQLITE_TEXT) {
		pax_udf_go(ctx, argc, argv);
		return;
	}
	const unsigned char *hay = sqlite3_value_text(argv[0]);
	int hlen = sqlite3_value_bytes(argv[0]);
	const unsigned char *ndl = sqlite3_value_text(argv[1]);
	int nlen = sqlite3_value_bytes(argv[1]);
	if (nlen == 0) {
		sqlite3_result_int64(ctx, 1);
		return;
	}
	for (int i = 0; i < nlen; i++) {
		if (ndl[i] >= 0x80) {
			pax_udf_go(ctx, argc, argv);
			return;
		}
	}
	for (int i = 0; i < hlen; i++) {
		if (hay[i] >= 0x80) {
			pax_udf_go(ctx, argc, argv);
			return;
		}
	}
	if (nlen > hlen) {
		sqlite3_result_int64(ctx, 0);
		return;
	}
	unsigned char first = ndl[0];
	if (first >= 'A' && first <= 'Z') first += 32;
	int limit = hlen - nlen;
	for (int i = 0; i <= limit; i++) {
		unsigned char c = hay[i];
		if (c >= 'A' && c <= 'Z') c += 32;
		if (c != first) continue;
		int match = 1;
		for (int j = 1; j < nlen; j++) {
			unsigned char a = hay[i + j];
			unsigned char b = ndl[j];
			if (a >= 'A' && a <= 'Z') a += 32;
			if (b >= 'A' && b <= 'Z') b += 32;
			if (a != b) {
				match = 0;
				break;
			}
		}
		if (match) {
			sqlite3_result_int64(ctx, 1);
			return;
		}
	}
	sqlite3_result_int64(ctx, 0);
}

int pax_sqlite3_register_func(sqlite3 *db, const char *name, int nArgs, int deterministic, uintptr_t idx, int fastKind) {
	int flags = SQLITE_UTF8;
	if (deterministic) {
		flags |= SQLITE_DETERMINISTIC;
	}
	void (*xFunc)(sqlite3_context *, int, sqlite3_value **) = pax_udf_go;
	switch (fastKind) {
	case PAX_UDF_TIME_NS:
		xFunc = pax_udf_time_ns;
		break;
	case PAX_UDF_COLUMN_LOWER:
		xFunc = pax_udf_column_lower;
		break;
	case PAX_UDF_COLUMN_UINT_GE:
		xFunc = pax_udf_column_uint_ge;
		break;
	case PAX_UDF_TRAFFIC_CONTAINS:
		xFunc = pax_udf_traffic_contains;
		break;
	default:
		break;
	}
	return sqlite3_create_function_v2(db, name, nArgs, flags, (void *)idx, xFunc, NULL, NULL, NULL);
}
