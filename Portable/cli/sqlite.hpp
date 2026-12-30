#pragma once
#ifndef RINGBAR_WINSQLITE
#include <sqlite3.h>
#else
// Minimal x64 ABI for the Windows system SQLite. LLVM-MinGW ships no SDK
// winsqlite3.h. Other builds keep using SQLite's own header and library.
#include <cstdint>
struct sqlite3;
struct sqlite3_stmt;
struct sqlite3_context;
struct sqlite3_value;
extern "C" {
int sqlite3_create_function_v2(sqlite3*, const char*, int, int, void*,
    void(*)(sqlite3_context*,int,sqlite3_value**), void(*)(sqlite3_context*,int,sqlite3_value**),
    void(*)(sqlite3_context*), void(*)(void*));
int sqlite3_value_type(sqlite3_value*);
const unsigned char* sqlite3_value_text(sqlite3_value*);
int sqlite3_value_bytes(sqlite3_value*);
void sqlite3_result_int64(sqlite3_context*, int64_t);
void sqlite3_result_text(sqlite3_context*, const char*, int, void(*)(void*));
void sqlite3_result_error_nomem(sqlite3_context*);
void sqlite3_result_null(sqlite3_context*);
int sqlite3_open_v2(const char*, sqlite3**, int, const char*);
int sqlite3_close(sqlite3*);
int sqlite3_db_readonly(sqlite3*, const char*);
int sqlite3_busy_timeout(sqlite3*, int);
int sqlite3_exec(sqlite3*, const char*, int(*)(void*,int,char**,char**), void*, char**);
int sqlite3_prepare_v2(sqlite3*, const char*, int, sqlite3_stmt**, const char**);
int sqlite3_step(sqlite3_stmt*);
int sqlite3_finalize(sqlite3_stmt*);
int sqlite3_bind_text(sqlite3_stmt*, int, const char*, int, void(*)(void*));
int sqlite3_bind_int64(sqlite3_stmt*, int, int64_t);
int sqlite3_column_type(sqlite3_stmt*, int);
const unsigned char* sqlite3_column_text(sqlite3_stmt*, int);
int sqlite3_column_bytes(sqlite3_stmt*, int);
int sqlite3_column_int(sqlite3_stmt*, int);
int64_t sqlite3_column_int64(sqlite3_stmt*, int);
double sqlite3_column_double(sqlite3_stmt*, int);
int sqlite3_libversion_number();
}
constexpr int SQLITE_OK=0, SQLITE_ROW=100, SQLITE_DONE=101;
constexpr int SQLITE_UTF8=1, SQLITE_DETERMINISTIC=0x800;
constexpr int SQLITE_INTEGER=1, SQLITE_FLOAT=2, SQLITE_TEXT=3, SQLITE_NULL=5;
constexpr int SQLITE_OPEN_READONLY=1, SQLITE_OPEN_READWRITE=2, SQLITE_OPEN_CREATE=4,
    SQLITE_OPEN_URI=0x40, SQLITE_OPEN_PRIVATECACHE=0x40000, SQLITE_OPEN_NOFOLLOW=0x1000000;
#define SQLITE_TRANSIENT reinterpret_cast<void(*)(void*)>(-1)
#endif
