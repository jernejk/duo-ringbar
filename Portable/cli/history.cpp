#include "aggregate.hpp"
#include "local.hpp"
#include "ringcore.h"
#include <algorithm>
#include <cmath>
#include <ctime>
#include <iomanip>
#include <map>
#include <sstream>
#include <tuple>

namespace {
using namespace local;
using Key = std::tuple<std::string,std::string,int>; // day, provider, account or T3 source ordinal
constexpr int64_t maxInteger=9007199254740991LL; // exact for JSON consumers

int64_t count(sqlite3_stmt* s, int column) {
    auto n=sqlite3_column_int64(s,column);
    require(sqlite3_column_type(s,column)==SQLITE_INTEGER && n>=0 && n<=maxInteger);
    return n;
}

void add(int64_t& dest, int64_t n) {
    require(n>=0 && dest<=maxInteger-n,"Aggregate exceeds the supported numeric range.");
    dest+=n;
}

struct Amount {
    int64_t input=0, cached=0, created=0, output=0, records=0, unpriced=0;
    // Estimates can have sub-microdollar components. Round only for display.
    long double costMicros=0;
    int64_t tokens() const {
        auto total=rb_token_total_v1(input,cached,created,output);
        require(!blood_last_trap_code() && total>=0,"Invalid or inexact token total.");
        return total;
    }
    void append(const Amount& b) {
        add(input,b.input); add(cached,b.cached); add(created,b.created); add(output,b.output);
        add(records,b.records); add(unpriced,b.unpriced);
        costMicros+=b.costMicros;
        require(costMicros<=maxInteger,"Cost exceeds the supported numeric range.");
    }
    void write(std::ostream& out, bool cost, bool json) const {
        if (json) out << "\"records\":" << records;
        if (cost) {
            if (json) out << ",\"costUsd\":";
            if (unpriced==records) out << (json?"null":"unpriced");
            else {
                auto micros=std::llround(costMicros);
                if (!json) out << "USD ";
                out << micros/1000000 << '.' << std::setfill('0') << std::setw(6) << micros%1000000 << std::setfill(' ');
            }
            out << (json?",\"unpricedRecords\":" : "  unpriced records ") << unpriced;
        } else if (json) {
            out << ",\"uncachedInputTokens\":" << input << ",\"cachedInputTokens\":" << cached
                << ",\"cacheCreationTokens\":" << created << ",\"outputTokens\":" << output
                << ",\"totalTokens\":" << tokens();
        } else out << tokens() << " tokens";
    }
};

struct History {
    std::map<Key,Amount> rows;
    int64_t readAt=0;
    unsigned rejected=0;
    bool partial=false;
    std::string pricing;
};

// RingBar uses hourly token buckets and a separate metered-call ledger.
History databaseHistory(const Options& o, int64_t now) {
    require(o.source=="ringbar");
    auto db=local::open(o.path,true);
    std::string ledger;
    std::string select=R"(
      SELECT provider,account,hour AS instant,input,cache_read,cache_write,output,requests AS calls,
             typeof(account)='text' AND length(account)>0 AND typeof(hour)='integer' AND hour%3600=0 AS valid FROM )";
    std::string where=" WHERE scope COLLATE BINARY='personal' AND hour>=?1 AND hour<?2";
    ledger=select+"token_buckets"+where+" AND (provider!='claude' OR input+output+cache_read+cache_write!=0)";
    auto meter=prepare(db.get(),"SELECT 1 FROM sqlite_schema WHERE name='metered_calls'");
    if (next(meter.get())) ledger+=" UNION ALL "+select+"metered_calls"+where;
    auto sql="WITH ledger AS ("+ledger+R"(), checked AS (
        SELECT *,date(instant+?3,'unixepoch') AS day,
            CASE WHEN valid AND instant>=?1 AND instant<?2 AND instant<=?4
                AND typeof(input)='integer' AND input>=0 AND typeof(cache_read)='integer' AND cache_read>=0
                AND typeof(cache_write)='integer' AND cache_write>=0
                AND typeof(output)='integer' AND output>=0 AND typeof(calls)='integer' AND calls>=0
                THEN 1 ELSE 0 END AS ok
        FROM ledger
    )
    SELECT day,provider,dense_rank() OVER (ORDER BY provider,account),
           sum(input),sum(cache_read),sum(cache_write),sum(output),sum(calls),min(ok)
      FROM checked GROUP BY day,provider,account ORDER BY day,provider,account LIMIT 100001
    )";
    auto q=prepare(db.get(),sql.c_str());
    auto s=q.get();
    require(sqlite3_bind_int64(s,1,midnight(o.since)-o.offset())==SQLITE_OK &&
            sqlite3_bind_int64(s,2,midnight(o.until)+86400-o.offset())==SQLITE_OK &&
            sqlite3_bind_int64(s,3,o.offset())==SQLITE_OK &&
            sqlite3_bind_int64(s,4,now+120)==SQLITE_OK);
    History report;
    size_t n=0;
    while (next(s)) {
        require(++n<=100000,"Too many daily groups. Narrow the date range.");
        auto p=providerName(idPart(s,1));
        if (p.empty()) { ++report.rejected; continue; }
        if (!o.provider.empty() && o.provider!=p) continue;
        require(count(s,8)==1,"Invalid token data in the selected period.");
        Amount a{count(s,3),count(s,4),count(s,5),count(s,6),count(s,7)};
        report.rows[{idPart(s,0),p,int(count(s,2))}].append(a);
    }
    return report;
}

Statement jsonQuery(sqlite3* db, const char* sql, const std::string& data) {
    auto q=prepare(db,sql);
    bindText(q.get(),1,data);
    return q;
}

void validateJson(sqlite3* db, const std::string& data) {
    require(data.find('\0')==data.npos);
    auto q=jsonQuery(db,"SELECT json_valid(?1)",data);
    require(next(q.get()) && count(q.get(),0)==1,"Invalid T3 JSON.");
}

// T3 usage contract 6 is per UTC day/provider/model/source. Collapse models
// within a source. An ordinal distinguishes local sources without returning
// paths or implying account identity. Reasoning is already part of output.
History t3History(const Options& o, int64_t now) {
    auto data=runT3(o);
    auto db=local::open();
    validateJson(db.get(),data);
    bool cost=o.command=="cost";
    History report;
    auto header=jsonQuery(db.get(),R"(
        SELECT json_type(?1,'$.contractVersion')='integer' AND ?1->>'contractVersion'=6 AND ?1->>'timeZone'='UTC'
             AND json_type(?1,'$.readAt')='text'
             AND ?1->>'sinceDay'=?2 AND ?1->>'untilDay'=?3
             AND json_type(?1,'$.buckets')='array' AND json_array_length(?1,'$.buckets')<=50000
             AND json_type(?1,'$.sources')='array'
             AND CASE WHEN ?4 THEN ?1->>'costKind'='api-equivalent'
                          AND json_type(?1,'$.costUsd') IN ('integer','real')
                          AND json_type(?1,'$.unpricedRecords')='integer'
                      ELSE json_type(?1,'$.totalTokens')='integer' END,
             iso_ns(?1->>'readAt')/1000000000, ?1->>'$.pricing.status',
             coalesce(json_array_length(?1,'$.accessRequests'),0),
             ?1->>'totalTokens',?1->>'costUsd',?1->>'unpricedRecords'
    )",data);
    auto s=header.get();
    bindText(s,2,o.since); bindText(s,3,o.until);
    require(sqlite3_bind_int64(s,4,cost)==SQLITE_OK);
    require(next(s) && sqlite3_column_int(s,0)==1,"Expected matching T3 usage v6 command and UTC dates.");
    report.readAt=seconds(s,1);
    require(report.readAt>=1577836800 && report.readAt<=now+120);
    report.partial=count(s,3)>0;
    if (cost) {
        report.pricing=idPart(s,2);
        require(report.pricing=="fresh" || report.pricing=="cached" || report.pricing=="unavailable");
        report.partial |= report.pricing=="unavailable";
    }
    auto health=jsonQuery(db.get(),R"(
        SELECT value->>'$.fingerprint.provider', value->>'status'='ok'
           AND coalesce(value->>'refreshing',0)=0 AND coalesce(value->>'malformedRecords',0)=0, type='object'
        FROM json_each(?1,'$.sources')
    )",data);
    while (next(health.get())) {
        require(count(health.get(),2)==1);
        auto p=providerName(idPart(health.get(),0));
        if (o.provider.empty() || o.provider==p) report.partial |= sqlite3_column_int(health.get(),1)!=1;
    }
    auto q=jsonQuery(db.get(),R"(
        SELECT value->>'day',value->>'provider',value->>'records',
               value->>'$.totals.uncachedInputTokens',value->>'$.totals.cachedInputTokens',
               value->>'$.totals.cacheCreationTokens',value->>'$.totals.outputTokens',
               value->>'costUsd',value->>'unpricedRecords',
               count(*) OVER (PARTITION BY value->>'day',value->>'provider',value->>'model',value->>'sourcePath'),
               type='object' AND json_type(value,'$.model')='text' AND length(value->>'model')>0
                AND json_type(value,'$.records')='integer' AND value->>'hourStart' IS NULL AND
                CASE WHEN ?2 THEN json_type(value,'$.costUsd') IN ('real','integer')
                     AND json_type(value,'$.unpricedRecords')='integer'
                ELSE json_type(value,'$.totals.uncachedInputTokens')='integer'
                     AND json_type(value,'$.totals.cachedInputTokens')='integer'
                     AND json_type(value,'$.totals.cacheCreationTokens')='integer'
                     AND json_type(value,'$.totals.outputTokens')='integer' END,
               CASE WHEN value->>'sourcePath' IS NULL THEN 0
                    WHEN json_type(value,'$.sourcePath')='text' AND length(value->>'sourcePath')>0
                    THEN dense_rank() OVER (ORDER BY value->>'provider',value->>'sourcePath') END,
               CASE WHEN value->>'sourcePath' IS NULL
                    THEN count(*) OVER (PARTITION BY value->>'day',value->>'provider',value->>'model')
                    ELSE 1 END
          FROM json_each(?1,'$.buckets')
    )",data);
    s=q.get();
    require(sqlite3_bind_int64(s,2,cost)==SQLITE_OK);
    Amount all;
    while (next(s)) {
        auto p=providerName(idPart(s,1));
        auto day=idPart(s,0);
        require(midnight(day)>=0 && day>=o.since && day<=o.until && count(s,10)==1);
        require(count(s,9)==1 && count(s,12)==1,"Duplicate or ambiguous T3 bucket. Cannot safely sum this report.");
        Amount a;
        a.records=count(s,2);
        require(a.records>0);
        if (cost) {
            auto usd=sqlite3_column_double(s,7);
            require(numeric(s,7) && usd>=0 && usd*1e6<=maxInteger);
            a.costMicros=usd*1e6;
            a.unpriced=count(s,8);
            require(a.unpriced<=a.records && (a.unpriced!=a.records || usd==0));
        } else {
            a.input=count(s,3); a.cached=count(s,4); a.created=count(s,5); a.output=count(s,6);
        }
        all.append(a);
        if (p.empty()) { ++report.rejected; continue; }
        if (!o.provider.empty() && p!=o.provider) continue;
        report.partial |= a.unpriced>0;
        report.rows[{day,p,int(count(s,11))}].append(a);
    }
    s=header.get();
    bool matches=cost ? numeric(s,5) && sqlite3_column_double(s,5)>=0 &&
                        std::abs(sqlite3_column_double(s,5)*1e6-all.costMicros)<0.51 &&
                        count(s,6)==all.unpriced : count(s,4)==all.tokens();
    require(matches,"T3 bucket totals disagree with the summary.");
    return report;
}
} // namespace

Snapshot t3Limits(const Options& o, int64_t now) {
    auto data=runT3(o);
    now=std::time(nullptr);
    auto db=local::open();
    validateJson(db.get(),data);
    auto header=jsonQuery(db.get(),R"(
        SELECT json_type(?1,'$.cached')='true' AND json_type(?1,'$.accounts')='array'
             AND json_type(?1,'$.readAt')='text'
             AND json_array_length(?1,'$.accounts')<=256
             AND coalesce(json_type(?1,'$.notices'),'array')='array'
             AND coalesce(json_type(?1,'$.quotaSources'),'array')='array',
             iso_ns(?1->>'readAt')/1000000000,coalesce(json_array_length(?1,'$.quotaSources'),0),
             coalesce(json_array_length(?1,'$.notices'),0)
    )",data);
    auto s=header.get();
    require(next(s) && sqlite3_column_int(s,0)==1,"Expected cached T3 limits.");
    auto readAt=seconds(s,1);
    require(readAt>=1577836800 && readAt<=now+120);
    Snapshot result;
    // T3 consolidates native accounts. Other quota feeds may mirror them.
    // Never add those windows or treat notices as confirmed measurements.
    result.mirrors=static_cast<unsigned>(count(s,2));
    result.notices=static_cast<unsigned>(count(s,3));
    result.rejected=result.mirrors+result.notices;
    auto q=jsonQuery(db.get(),R"(
        SELECT a.key+1,a.value->>'driver',iso_ns(a.value->>'$.limits.checkedAt')/1000000000,
               w.value->>'kind',w.value->>'usedPercent',iso_ns(w.value->>'resetsAt')/1000000000,
               w.value->>'windowDurationMins',
               w.type='object' AND json_type(a.value,'$.limits.windows')='array'
                 AND json_type(w.value,'$.usedPercent') IN ('integer','real')
                 AND (w.value->>'windowDurationMins' IS NULL OR json_type(w.value,'$.windowDurationMins')='integer'),
               w.key IS NULL,a.type='object' AND json_type(a.value,'$.limits')='object'
                 AND json_type(a.value,'$.limits.checkedAt')='text' AND json_type(a.value,'$.limits.windows')='array'
        FROM json_each(?1,'$.accounts') a LEFT JOIN json_each(a.value,'$.limits.windows') w
        ORDER BY a.key,w.key LIMIT 257
    )",data);
    s=q.get();
    unsigned n=0;
    while (next(s)) {
        require(++n<=256,"Too many T3 windows.");
        Reading r{};
        try {
            r.account=int(count(s,0));
            r.provider=providerName(idPart(s,1));
            require(!r.provider.empty() && count(s,9)==1);
            r.observed=seconds(s,2);
            require(r.observed>=1577836800 && r.observed<=readAt+120 && r.observed<=now);
            if (count(s,8)) {
                r.present=false;
            } else {
                require(count(s,7)==1);
                r.kind=idPart(s,3);
                r.used=sqlite3_column_double(s,4)/100;
                require(numeric(s,4) && r.used>=0 && r.used<=1);
                auto duration=sqlite3_column_type(s,6)==SQLITE_NULL ? 0 : count(s,6);
                require(duration<=45*1440);
                if (sqlite3_column_type(s,5)!=SQLITE_NULL) {
                    auto end=seconds(s,5);
                    require(end>=1577836800 && end<=r.observed+45*86400+300);
                    if (duration && end>r.observed && end-duration*60<=r.observed+300) {
                        r.start=end-duration*60;
                        r.end=end;
                    } else r.deadline=end;
                }
            }
            result.rows.push_back(std::move(r));
        } catch (const std::runtime_error&) {
            ++result.rejected;
            if (!r.provider.empty()) ++result.skipped[r.provider];
        }
    }
    return result;
}

void writeEnvelope(std::ostream& out, const Options& o, int64_t now, unsigned rejected) {
    out << "{\"format\":\"ringbar-aggregates\",\"version\":1,\"kind\":\"" << o.command
        << "\",\"source\":\"" << o.source << "\",\"generatedAt\":" << now << ",\"provider\":";
    if (o.provider.empty()) out << "null"; else out << '"' << o.provider << '"';
    out << ",\"rejected\":" << rejected;
}

void writeHistory(std::ostream& out, const Options& o, int64_t now) {
    auto report=o.source=="t3" ? t3History(o,now) : databaseHistory(o,now);
    bool cost=o.command=="cost";
    auto coverage=report.rows.empty() ? "missing" : report.partial || report.rejected ? "partial" : "available";
    auto state=cacheState(report.readAt ? std::max<int64_t>(0,now-report.readAt) : -1);
    auto freshness=state==0 ? "unknown" : state==1 ? "fresh" : "stale";
    if (o.json) {
        writeEnvelope(out,o,now,report.rejected);
        out << ",\"since\":\"" << o.since << "\",\"until\":\"" << o.until << "\",\"timeZone\":\"" << o.zone
            << "\",\"coverage\":\"" << coverage << "\",\"freshness\":\"" << freshness << "\",\"readAt\":";
        if (report.readAt) out << report.readAt; else out << "null";
        if (cost) out << ",\"costKind\":\"api-equivalent\",\"pricing\":\"" << report.pricing << '"';
        out << ",\"rows\":[";
    } else {
        out << (o.source=="t3" ?
                (o.path.empty() ? "T3 local summary" : "T3 offline file") : "RingBar local history")
            << " / " << o.since << " through " << o.until << " / " << o.zone
            << " / " << coverage << " / freshness " << freshness << " / rejected " << report.rejected << '\n';
        if (cost) out << "API-equivalent estimate, pricing " << report.pricing << ". Excludes unpriced records.\n";
    }
    Amount total;
    bool comma=false;
    for (const auto& [key,a] : report.rows) {
        const auto& [day,p,ordinal]=key;
        total.append(a);
        if (o.json) {
            if (comma) out << ',';
            out << "{\"day\":\"" << day << "\",\"provider\":\"" << p << "\",\"account\":";
            if (o.source!="t3" && ordinal) out << ordinal; else out << "null";
            out << ",\"sourceIndex\":";
            if (o.source=="t3" && ordinal) out << ordinal; else out << "null";
            out << ',';
        } else {
            out << day << "  " << p;
            if (ordinal) out << (o.source=="t3" ? " source #" : " #") << ordinal;
            out << "  ";
        }
        a.write(out,cost,o.json);
        out << (o.json ? "}" : "\n");
        comma=true;
    }
    if (o.json) out << "],\"totals\":";
    if (!comma) out << (o.json ? "null}\n" : "No matching usage recorded.\n");
    else {
        out << (o.json ? "{" : "Total  ");
        total.write(out,cost,o.json);
        out << (o.json ? "}}\n" : "\n");
    }
}
