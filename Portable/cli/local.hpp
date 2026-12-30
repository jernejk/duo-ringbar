#pragma once
#include "sqlite.hpp"
#include <filesystem>
#include <memory>
#include <string>

namespace local {
using DB = std::unique_ptr<sqlite3, decltype(&sqlite3_close)>;
using Statement = std::unique_ptr<sqlite3_stmt, decltype(&sqlite3_finalize)>;
void require(bool ok, const char* reason = "Invalid or unsupported history. Check the source and schema.");
DB open(const std::filesystem::path& path = {}, bool ringbar = false);
std::string document(const std::filesystem::path&);
Statement prepare(sqlite3*, const char*);
void bindText(sqlite3_stmt*, int, const std::string&);
void validateJson(sqlite3*, const std::string&);
bool next(sqlite3_stmt*);
bool numeric(sqlite3_stmt*, int);
std::string idPart(sqlite3_stmt*, int);
int64_t seconds(sqlite3_stmt*, int);
}
