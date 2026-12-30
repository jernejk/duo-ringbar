#include "aggregate.hpp"
#include "local.hpp"
#include <algorithm>
#include <cmath>
#include <fstream>
#include <memory>
#include <stdexcept>
#ifdef _WIN32
#include <windows.h>
#endif

namespace fs = std::filesystem;
namespace local {

void require(bool ok, const char* reason) {
    if (!ok) throw std::runtime_error(reason);
}

bool regular(const fs::path& p) {
    auto status = fs::symlink_status(p);
    if (!fs::exists(status)) return false;
    require(fs::is_regular_file(status) && fs::hard_link_count(p) == 1, "Expected an unlinked regular file.");
    return true;
}

fs::path checked(const fs::path& raw) {
    auto path = fs::absolute(raw);
    // Check the spelling before normalization so even a parent traversal cannot
    // take us through another account. Only local, directly addressed files.
    fs::path prefix = path.root_path();
#ifdef _WIN32
    require(path.root_name().wstring().size() == 2 && GetDriveTypeW(prefix.c_str()) == DRIVE_FIXED,
            "Use a local drive.");
#endif
    for (const auto& part : path.relative_path()) {
        auto name = part.u8string();
        for (char& c : name) if (c >= 'A' && c <= 'Z') c += 'a'-'A';
        require(name != ".." && name.find(':') == name.npos &&
                name != ".codex" && name != ".gemini" && name != "userdata" &&
                (name!=".claude" || path.filename()=="ringbar-statusline.json") &&
                !(name.rfind(".claude-", 0) == 0 && name != ".claude-plugin") &&
                name.rfind(".codex-client", 0) != 0, "Protected or unsupported file location.");
        prefix /= part;
#ifdef _WIN32
        const auto attr = GetFileAttributesW(prefix.c_str());
        require(attr != INVALID_FILE_ATTRIBUTES && !(attr & FILE_ATTRIBUTE_REPARSE_POINT), "Missing file or reparse point.");
#else
#ifdef __APPLE__
        if (prefix == "/tmp" || prefix == "/var") continue;
#endif
        require(!fs::is_symlink(fs::symlink_status(prefix)), "Symlinks are not supported.");
#endif
    }
    require(regular(path), "Local input file was not found.");
    return fs::canonical(path);
}

std::string snapshotURI(const fs::path& path) {
    // Match HistoryStore. Do not create a journal on a quiescent database,
    // and never bypass a pending WAL when a writer is active.
    auto wal = fs::path(path).concat("-wal");
    bool hasWAL = regular(wal);
    bool hasSHM = regular(fs::path(path).concat("-shm"));
    auto journal = fs::path(path).concat("-journal");
    require(!regular(journal) || fs::file_size(journal) == 0, "Pending journal. Retry after the writer finishes.");
    if (hasWAL && hasSHM) return path.u8string();
    require(!hasWAL || fs::file_size(wal) == 0, "Pending WAL without shared memory.");
    std::string uri = "file:";
    for (auto c : path.generic_u8string()) {
        if (c == '%') uri += "%25";
        else if (c == '?') uri += "%3F";
        else if (c == '#') uri += "%23";
        else uri += c;
    }
    return uri + "?mode=ro&immutable=1";
}

Statement prepare(sqlite3* db, const char* sql) {
    sqlite3_stmt* s = nullptr;
    require(sqlite3_prepare_v2(db, sql, -1, &s, nullptr) == SQLITE_OK);
    return Statement(s, sqlite3_finalize);
}

bool next(sqlite3_stmt* stmt) {
    int rc = sqlite3_step(stmt);
    require(rc == SQLITE_ROW || rc == SQLITE_DONE, "Could not read snapshot. Check the input and retry.");
    return rc == SQLITE_ROW;
}

std::string idPart(sqlite3_stmt* s, int column) {
    require(sqlite3_column_type(s,column) == SQLITE_TEXT);
    auto str = reinterpret_cast<const char*>(sqlite3_column_text(s, column));
    auto length = sqlite3_column_bytes(s, column);
    require(str && length > 0 && length <= 160);
    std::string id(str, length);
    require(id.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.:-") == id.npos,
            "Unsupported plan identifier.");
    return id;
}

// The Mac recorder uses five-minute slots, including repeated observations.
// Never take the insertion time for the age or use peer/backfill rows as local.
constexpr auto mac = R"(
  WITH ranked AS (
    SELECT subscription_id, provider, CASE WHEN status IS NOT NULL OR (window_start IS NULL AND window_end IS NULL) THEN used END AS used,
           observed_at, window_start, window_end, stale,
           row_number() OVER (PARTITION BY subscription_id ORDER BY slot DESC) AS position
      FROM usage_samples WHERE scope COLLATE BINARY='personal' AND slot >= ?1 - 172800 AND backfilled = 0
  )
  SELECT CASE WHEN typeof(subscription_id)='text' AND length(subscription_id)>0 THEN 'private' END, '', '', used, observed_at, window_start, window_end, stale, provider, 0
    FROM ranked WHERE position=1 ORDER BY subscription_id LIMIT 257
)";

// Accept absolute ISO times only. SQLite's date functions also accept relative
// times and normalize invalid dates. Preserve nanoseconds until after ranking.
static int64_t timestamp(const std::string& text) {
    if (text.size()<20 || text[10]!='T' || text[13]!=':' || text[16]!=':') return -1;
    int64_t date=midnight(text.substr(0,10));
    auto pair=[&](size_t i) {
        if (text[i]<'0' || text[i]>'9' || text[i+1]<'0' || text[i+1]>'9') return 100;
        return 10*(text[i]-'0')+(text[i+1]-'0');
    };
    int hour=pair(11), minute=pair(14), second=pair(17);
    if (date<0 || hour>23 || minute>59 || second>59) return -1;
    size_t i=19;
    int nanos=0;
    if (text[i]=='.') {
        size_t begin=++i;
        int scale=100000000;
        while (i<text.size() && text[i]>='0' && text[i]<='9') {
            if (!scale) return -1;
            nanos+=(text[i++]-'0')*scale;
            scale/=10;
        }
        if (i==begin || i==text.size()) return -1;
    }
    int offset=0;
    if (text[i]=='Z') {
        if (i+1!=text.size()) return -1;
    } else {
        if (i+6!=text.size() || (text[i]!='+' && text[i]!='-') || text[i+3]!=':') return -1;
        int hours=pair(i+1), minutes=pair(i+4);
        if (minutes>59 || hours*60+minutes>14*60) return -1;
        offset=(text[i]=='+' ? 1 : -1)*(hours*60+minutes)*60;
    }
    return (date+hour*3600+minute*60+second-offset)*1000000000+nanos;
}

// Preserve an absent optional window as NULL. Invalid input stays negative
// so it cannot turn into a missing deadline or a fresh reading.
static void isoTime(sqlite3_context* ctx, int, sqlite3_value** args) noexcept {
    auto value=args[0];
    if (sqlite3_value_type(value)==SQLITE_NULL) { sqlite3_result_null(ctx); return; }
    int64_t result=-1;
    if (sqlite3_value_type(value)==SQLITE_TEXT) {
        auto text=reinterpret_cast<const char*>(sqlite3_value_text(value));
        int size=sqlite3_value_bytes(value);
        if (text && size>=20 && size<=35) {
            try { result=timestamp(std::string(text,size)); }
            catch (...) { result=-1; }
        }
    }
    sqlite3_result_int64(ctx,result);
}

// Use the same identity for SQL ranking and for display. Keep unknown names
// distinct so that they are still counted as rejected by the report.
static void providerKey(sqlite3_context* ctx, int, sqlite3_value** args) noexcept {
    auto value=args[0];
    if (sqlite3_value_type(value)!=SQLITE_TEXT) { sqlite3_result_null(ctx); return; }
    auto text=reinterpret_cast<const char*>(sqlite3_value_text(value));
    if (!text) { sqlite3_result_error_nomem(ctx); return; }
    int size=sqlite3_value_bytes(value);
    if (size<=0 || size>160) { sqlite3_result_null(ctx); return; }
    try {
        auto canonical=providerName(std::string(text,size));
        if (canonical.empty()) sqlite3_result_text(ctx,text,size,SQLITE_TRANSIENT);
        else sqlite3_result_text(ctx,canonical.c_str(),-1,SQLITE_TRANSIENT);
    } catch (...) { sqlite3_result_error_nomem(ctx); }
}

// Read only the limit stream of a v1 export. This is not a sync writer.
constexpr auto bundle = R"(
  WITH entries AS (
    SELECT key, CASE WHEN type='object' THEN value ELSE '{}' END AS value FROM json_each(?1,'$.limits')
  ), personal AS (
    SELECT key, value FROM entries WHERE value->>'scope'='personal'
  ), readings AS (
    SELECT key AS sequence, provider_key(value->>'provider') AS provider, value->>'account' AS account, value->>'quota' AS quota,
           value->>'used' AS used, iso_ns(value->>'at') AS at_time,
           iso_ns(value->>'start') AS start_time, iso_ns(value->>'end') AS end_time,
           json_type(value,'$.used') IN ('integer','real') AND json_type(value,'$.account')='text' AS valid
    FROM personal
  ), ranked AS (
    SELECT *, row_number() OVER (PARTITION BY provider, account, quota
        ORDER BY coalesce(at_time,-1)<0 DESC, at_time DESC, sequence DESC) AS position
    FROM readings
  )
  SELECT provider, CASE WHEN typeof(account)='text' AND length(account)>0 THEN 'private' END,
         quota, CASE WHEN valid THEN used END,
         at_time/1000000000, start_time/1000000000, end_time/1000000000, 0,
         provider, dense_rank() OVER (PARTITION BY provider ORDER BY account)
    FROM ranked WHERE position=1 ORDER BY provider, account, quota LIMIT 257
)";

bool numeric(sqlite3_stmt* s, int col) {
    int kind = sqlite3_column_type(s,col);
    return kind == SQLITE_FLOAT || kind == SQLITE_INTEGER;
}

int64_t seconds(sqlite3_stmt* s, int col) {
    double n = sqlite3_column_double(s,col);
    require(numeric(s,col) && n > 0 && n < 32503680000.0, "Invalid timestamp.");
    return static_cast<int64_t>(n);
}
DB open(const fs::path& raw, bool ringbar) {
    require(sqlite3_libversion_number() >= 3038000, "SQLite 3.38 or newer is required.");
    bool json = raw.empty();
    auto file = json ? std::string(":memory:") : snapshotURI(checked(raw));
    sqlite3* connection = nullptr;
    int flags = json ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE :
        SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW;
    int rc = sqlite3_open_v2(file.c_str(), &connection, flags | SQLITE_OPEN_PRIVATECACHE, nullptr);
    DB db(connection, sqlite3_close);
    require(rc == SQLITE_OK, "Could not open the history file read-only.");
    if (json) {
        constexpr int flags=SQLITE_UTF8|SQLITE_DETERMINISTIC;
        require(sqlite3_create_function_v2(connection,"iso_ns",1,flags,nullptr,isoTime,nullptr,nullptr,nullptr)==SQLITE_OK);
        require(sqlite3_create_function_v2(connection,"provider_key",1,flags,nullptr,providerKey,nullptr,nullptr,nullptr)==SQLITE_OK);
    }
    if (!json) require(sqlite3_db_readonly(connection,"main")==1);
    sqlite3_busy_timeout(connection, 500);
    require(sqlite3_exec(connection, "PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY; PRAGMA query_only=ON; BEGIN", nullptr, nullptr, nullptr) == SQLITE_OK);
    if (ringbar) {
        auto id = prepare(connection, "PRAGMA application_id");
        auto v = prepare(connection, "PRAGMA user_version");
        require(next(id.get()) && sqlite3_column_int(id.get(),0) == 0x52474248 &&
                next(v.get()) && sqlite3_column_int(v.get(),0) == 1, "Expected RingBar history v1.");
    }
    return db;
}

std::string document(const fs::path& raw) {
    auto path = checked(raw);
    auto size = fs::file_size(path);
    require(size && size <= 8*1024*1024, "Expected a document of at most 8 MiB.");
    std::string input(size, '\0');
    std::ifstream stream(path, std::ios::binary);
    require(bool(stream.read(input.data(), size)) && stream.peek() == EOF);
    return input;
}

void bindText(sqlite3_stmt* s, int index, const std::string& text) {
    require(sqlite3_bind_text(s,index,text.data(),int(text.size()),SQLITE_TRANSIENT) == SQLITE_OK);
}

// Check every object before extracting values or filtering on scope. Array
// indexes are integers and repeated field names in distinct objects are valid.
void validateJson(sqlite3* db, const std::string& data) {
    auto check=prepare(db,R"(
        SELECT CASE WHEN json_valid(?1) THEN NOT EXISTS (
            SELECT 1 FROM json_tree(?1) WHERE typeof(key)='text'
            GROUP BY parent,key HAVING count(*)>1
        ) ELSE 0 END
    )");
    bindText(check.get(),1,data);
    require(data.find('\0')==data.npos && next(check.get()) && sqlite3_column_int(check.get(),0)==1,
            "Invalid JSON or duplicate property.");
}
} // namespace local

Snapshot load(const std::string& source, const fs::path& raw, int64_t now) {
    using namespace local;
    require(source=="ringbar" || source=="bundle", "Unknown RingBar input.");
    bool json = source == "bundle";
    auto db = local::open(json ? fs::path{} : raw, source == "ringbar");
    auto connection = db.get();
    auto statement = prepare(connection, json ? bundle : mac);
    auto* s = statement.get();
    Snapshot result;

    if (json) {
        auto input = document(raw);
        validateJson(connection,input);
        auto check = prepare(connection, R"(
          SELECT ?1->>'format'='ringbar-usage'
            AND json_type(?1,'$.version')='integer' AND ?1->>'version'=1
            AND json_type(?1,'$.limits')='array' AND json_array_length(?1,'$.limits') <= 50000,
            (SELECT count(*) FROM json_each(?1,'$.limits') WHERE type!='object')
        )");
        bindText(check.get(),1,input);
        require(next(check.get()) && sqlite3_column_int(check.get(),0) == 1,
                "Expected a RingBar usage v1 bundle.");
        result.rejected=sqlite3_column_int(check.get(),1);
        bindText(s,1,input);
    } else require(sqlite3_bind_int64(s,1,now) == SQLITE_OK);

    auto reading = [&]() -> Reading {
        // Only the generated ordinal leaves this reader.
        idPart(s,0);
        if (json) idPart(s,1);
        int64_t observed = seconds(s,4);
        require(observed >= 1577836800 && observed <= now + 120, "Check the machine clock.");
        bool held = sqlite3_column_int(s,7) != 0;
        if (source != "bundle" && sqlite3_column_type(s,3) == SQLITE_NULL)
            return {{},0,observed,0,0,held,false};
        const auto used = sqlite3_column_double(s,3);
        require(numeric(s,3) && used >= 0 && used <= 2);
        if (sqlite3_column_type(s,5) == SQLITE_NULL && sqlite3_column_type(s,6) == SQLITE_NULL)
            return {{},used,observed,0,0,held,true};
        int64_t start = seconds(s,5), end = seconds(s,6);
        // RingBar's ReadingValidator tolerates small clock and reset rounding errors.
        require(start <= observed+300 && observed < end+60 && end > start && end-start <= 45*86400);
        return {{},used,observed,start,end,held,true};
    };
    while (next(s)) {
        require(result.rows.size() + result.rejected < 256, "Too many plans in one source.");
        // Validate only the newest row of each plan. Never resurrect an older
        // balance on error. File and statement failures still fail the command.
        try {
            auto row = reading();
            row.provider = idPart(s,8);
            row.account = sqlite3_column_int(s,9);
            if (source != "ringbar") row.kind = idPart(s,2);
            result.rows.push_back(std::move(row));
        }
        catch (const std::runtime_error&) {
            ++result.rejected;
            try { ++result.skipped[idPart(s,8)]; } catch (const std::runtime_error&) {}
        }
    }
    return result;
}
