#include "aggregate.hpp"
#include "local.hpp"
#include <set>

// Existing RingBar statusline tee output only. Never ingest the full status line.
static Snapshot claudeWeek(const std::string& text, int64_t now) {
    using namespace local;
    auto db=local::open();
    auto check=prepare(db.get(),R"(
        SELECT json_valid(?1) AND (SELECT count(*) FROM json_each(?1))=3
            AND json_type(?1,'$.used_percent') IN ('integer','real')
            AND json_type(?1,'$.observed_at') IN ('integer','real')
            AND json_type(?1,'$.resets_at') IN ('integer','real','null'),
            ?1->>'used_percent', ?1->>'observed_at', ?1->>'resets_at'
    )");
    auto s=check.get();
    bindText(s,1,text);
    require(text.find('\0')==text.npos && next(s) && sqlite3_column_int(s,0)==1,
            "Expected the three-field RingBar weekly aggregate.");
    Reading r{};
    r.provider="claude";
    r.kind="weekly";
    r.observed=seconds(s,2);
    r.used=sqlite3_column_double(s,1)/100;
    require(r.observed>=1577836800 && r.observed<=now && r.used>=0 && r.used<=1,
            "Invalid Claude observation time or percentage.");
    if (sqlite3_column_type(s,3)!=SQLITE_NULL) r.deadline=seconds(s,3);
    return Snapshot{{r}};
}

// A deliberately small input for approved personal aggregates. No labels,
// paths, account identifiers, free-text errors or bearer material in the format.
// The only identity is a provider/window pair within this single snapshot.
Snapshot observations(const Options& o, int64_t now) {
    using namespace local;
    if (o.source=="claude-statusline") {
        require(o.path.filename()=="ringbar-statusline.json","Choose the RingBar aggregate file ringbar-statusline.json.");
        return claudeWeek(document(o.path),now);
    }
    auto text=document(o.path);
    auto db=local::open();
    auto check=prepare(db.get(),R"(
        SELECT json_valid(?1) AND ?1->>'format'='ringbar-observations'
            AND json_type(?1,'$.version')='integer' AND ?1->>'version'=1
            AND json_type(?1,'$.rows')='array' AND json_array_length(?1,'$.rows')<=256
            AND NOT EXISTS (SELECT 1 FROM json_each(?1,'$.rows') WHERE type!='object')
            AND (SELECT count(*) FROM json_each(?1))=3
    )");
    bindText(check.get(),1,text);
    require(text.find('\0')==text.npos && next(check.get()) && sqlite3_column_int(check.get(),0)==1,
            "Expected personal RingBar observations v1.");
    auto rows=prepare(db.get(),R"(
        SELECT r.value->>'provider', r.value->>'status', r.value->>'window',
               r.value->>'remainingPercent', r.value->>'observedAt', r.value->>'resetAt',
               (SELECT count(*) FROM json_each(r.value)),
               (SELECT count(DISTINCT key) FROM json_each(r.value)),
               json_type(r.value,'$.remainingPercent') IN ('real','integer') AND
               json_type(r.value,'$.observedAt')='integer' AND
               (json_type(r.value,'$.resetAt') IS NULL OR json_type(r.value,'$.resetAt')='integer')
          FROM json_each(?1,'$.rows') r
    )");
    auto s=rows.get();
    bindText(s,1,text);
    Snapshot result;
    std::set<std::pair<std::string,std::string>> seen;
    std::set<std::string> recorded;
    while (next(s)) {
        Reading r{};
        r.provider=providerName(idPart(s,0));
        auto state=idPart(s,1);
        int fields=sqlite3_column_int(s,6);
        require(!r.provider.empty() && fields==sqlite3_column_int(s,7) && !result.evidence.count(r.provider));
        if (state!="observed") {
            int reason=state=="notConfigured" ? 1 : state=="notAuthenticated" ? 2 :
                       state=="unsupported" ? 3 : state=="error" ? 4 : 0;
            require(fields==2 && reason && !recorded.count(r.provider));
            result.evidence[r.provider]=reason;
            continue;
        }
        r.kind=idPart(s,2);
        require(r.kind=="weekly" || r.kind=="monthly" || r.kind=="daily" || r.kind=="session" || r.kind=="other");
        require(seen.emplace(r.provider,r.kind).second,"Duplicate provider/window. Select one personal source.");
        recorded.insert(r.provider);
        bool reset=sqlite3_column_type(s,5)!=SQLITE_NULL;
        require(fields==(reset ? 6 : 5) && sqlite3_column_int(s,8)==1);
        auto percent=sqlite3_column_double(s,3);
        require(percent>=0 && percent<=100,"Invalid remaining percentage.");
        r.used=1-percent/100;
        r.observed=seconds(s,4);
        require(r.observed>=1577836800 && r.observed<=now,"Invalid observation time.");
        if (reset) {
            r.deadline=seconds(s,5);
            require(r.deadline>r.observed);
        }
        result.rows.push_back(std::move(r));
    }
    return result;
}
