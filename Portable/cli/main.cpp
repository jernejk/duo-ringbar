#include "aggregate.hpp"
#include "ringcore.h"
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <ctime>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <stdexcept>
namespace fs = std::filesystem;

int cacheState(int64_t age) {
    int state=rb_cache_state_v1(age);
    if (blood_last_trap_code() || state<0 || state>4 || state==3)
        throw std::runtime_error("The core rejected the reading age.");
    return state;
}

static Readings demo(int64_t now) {
    auto sample = [now](const char* id, double used, int elapsed, int age = 0, int window = 604800) {
        int64_t start = now - age - elapsed;
        return Reading{id, used, now - age, start, start + window};
    };
    Readings rows{sample("copilot", .92, 388800), sample("codex", .24, 428400),
            sample("claude", .46, 302400), sample("stale", .16, 176400, 1801),
            {"missing", 0, 0, 0, 0, false, false}, sample("reset", .90, 17940, 60, 18000)};
    for (auto& row : rows) {
        row.provider = providerName(row.id).empty() ? "codex" : row.id;
        row.account = 1;
    }
    return rows;
}

static const char* states[] = {"missing","fresh","stale","reset","expired"};
static const char* paces[] = {"under","onPace","over","farOver","burn"};
static const char* labels[] = {"Under pace","On pace","Over pace","Far over","Room to burn"};

static const char* windowKind(const Reading& r) {
    for (auto name : {"weekly","monthly","daily","session"}) if (r.kind==name) return name;
    if (r.kind=="5h" || r.end-r.start==18000) return "session";
    if (r.end-r.start==604800) return "weekly";
    if (r.end-r.start==86400) return "daily";
    if (r.end-r.start>=28*86400 && r.end-r.start<=31*86400) return "monthly";
    return "other";
}

static ringcore_Answer evaluate(const Reading& r, int64_t now, double rate) {
    ringcore_Answer a{};
    const int64_t age = r.observed ? std::max<int64_t>(0,now-r.observed) : 0;
    const auto elapsed = std::clamp(r.observed,r.start,r.end)-r.start;
    int code=rb_snapshot_v1(r.present,r.used,elapsed,r.end-r.start,age,r.held,rate,&a);
    if (blood_last_trap_code() || code!=1 || a.state<0 || a.state>4 || a.pace < -1 || a.pace>4)
        throw std::runtime_error("The core rejected a reading.");
    // Apply the same clock, deadline and stale rules used by native shells.
    ringcore_Answer view{};
    const auto deadline=r.deadline ? r.deadline : r.end;
    code=rb_limit_view_v1(r.unlimited ? 1 : a.state, r.unlimited ? -2 : a.remaining,
        a.projected,r.observed ? r.observed : -1,deadline ? deadline : -1,now,0,&view);
    if (blood_last_trap_code() || code!=1) throw std::runtime_error("Invalid limit view.");
    if (view.state==1 && !r.unlimited) {
        view.pace=a.pace;
        view.runout_seconds=a.runout_seconds;
    }
    return view;
}

static void writeRow(std::ostream& out, const Reading& r, const ringcore_Answer& a,
                     int64_t now, const Options& o, size_t index) {
    const int64_t age=r.observed ? std::max<int64_t>(0,now-r.observed) : 0;
    const char* state=states[a.state];
    const bool unlimited=a.remaining==-2;
    if (o.json) {
        auto number = [&](auto n, bool available) { if (available) out << n; else out << "null"; };
        out << "{\"provider\":\"" << r.provider << "\",\"account\":";
        number(r.account,r.account>0);
        out << ",\"window\":\"" << windowKind(r) << "\",\"unlimited\":" << (unlimited?"true":"false");
        if (o.command=="status") {
            // Assign a display key scoped to this report.
            auto id=o.source=="demo" ? r.id : r.provider+":"+std::to_string(index+1);
            out << ",\"id\":\"" << id << '"';
        }
        out << ",\"state\":\"" << state << "\",\"pace\":";
        if (a.pace < 0) out << "null"; else out << '"' << paces[a.pace] << '"';
        out << ",\"remaining\":"; number(a.remaining, a.remaining >= 0);
        out << ",\"projectedAtReset\":"; number(a.projected, a.projected >= 0);
        out << ",\"runoutSeconds\":"; number(a.runout_seconds, a.runout_seconds >= 0);
        out << ",\"observedAt\":"; number(r.observed, r.observed > 0);
        out << ",\"ageSeconds\":"; number(age, r.observed > 0);
        out << ",\"resetAt\":"; number(r.deadline ? r.deadline : r.end, r.end > 0 || r.deadline > 0);
        out << '}';
    } else {
        out << r.provider;
        if (r.account) out << " #" << r.account;
        out << " " << windowKind(r) << (unlimited ? " unlimited  " : "  ");
        if (a.remaining >= 0) out << std::lround(100*a.remaining) << "% left  "
                                  << (a.pace < 0 ? "No forecast" : labels[a.pace]) << "  ";
        out << state;
        auto utc=[](int64_t timestamp) {
            std::time_t t=timestamp;
            char buf[24];
            auto value=std::gmtime(&t);
            if (!value || !std::strftime(buf,sizeof(buf),"%Y-%m-%d %H:%MZ",value))
                throw std::runtime_error("Invalid time.");
            return std::string(buf);
        };
        if (r.observed) out << "  observed " << utc(r.observed) << " (" << age << "s ago)";
        if (r.deadline || r.end) out << "  window ends " << utc(r.deadline ? r.deadline : r.end);
        if (a.runout_seconds == 0) out << "  used up";
        else if (a.runout_seconds > 0) {
            const auto m = static_cast<int64_t>(a.runout_seconds / 60);
            out << "  runs out " << m/60 << "h " << m%60 << "m after reading";
        } else if (a.projected >= 0) out << "  " << std::lround(100*a.projected) << "% at reset";
        out << '\n';
    }
}

static const char* sourceLabel(const Options& o) {
    if (o.source=="t3") return o.path.empty() ? "T3 local cache" : "T3 offline file";
    if (o.source=="claude-statusline") return "Claude weekly statusline aggregate";
    if (o.source=="ringbar") return "RingBar local history";
    if (o.source=="bundle") return "RingBar usage bundle";
    if (o.source=="observations") return "personal observations";
    if (o.source=="demo") return "synthetic demo";
    return "no source selected";
}

static Snapshot read(const Options& o, int64_t now) {
    if (o.source.empty()) return {};
    if (o.source=="demo") return Snapshot{demo(now)};
    if (o.source=="t3") return t3Limits(o,now);
    if (o.source=="observations" || o.source=="claude-statusline") return observations(o,now);
    return load(o.source,o.path,now);
}

struct Counts {
    int fresh=0, stale=0, expired=0, reset=0, missing=0, skipped=0, evidence=0;
    int code() const {
        int value=rb_provider_status_v1(fresh,stale+expired+reset,missing,skipped,evidence);
        if (blood_last_trap_code() || value<1 || value>8)
            throw std::runtime_error("The core rejected provider coverage.");
        return value;
    }
};
static constexpr const char* statusNames[]={"","available","stale","partial","missing",
                                           "notConfigured","notAuthenticated","unsupported","error"};
static constexpr const char* statusLabels[]={"","available","stale","partial","no reading",
                                             "not configured","not authenticated","unsupported","source error"};

static void report(std::ostream& out, const Options& o, Snapshot snapshot, int64_t now) {
    auto& rows=snapshot.rows;
    std::map<std::string,Counts> counts;
    for (auto p : providers) {
        auto& c=counts[p];
        auto evidence=snapshot.evidence.find(p);
        c.evidence=o.source.empty() ? 1 : evidence==snapshot.evidence.end() ? 0 : evidence->second;
        if (o.source=="claude-statusline" && std::string(p)!="claude") c.evidence=3;
        for (const auto& [name,n] : snapshot.skipped) if (providerName(name)==p) c.skipped+=n;
    }
    std::vector<ringcore_Answer> answers;
    int current=0;
    for (auto& r : rows) r.provider=providerName(r.provider);
    rows.erase(std::remove_if(rows.begin(),rows.end(),[&](const Reading& r) {
        if (r.provider.empty()) { ++snapshot.rejected; return true; }
        return !o.provider.empty() && o.provider!=r.provider;
    }),rows.end());
    for (const auto& row : rows) {
        auto answer=evaluate(row,now,o.rate);
        answers.push_back(answer);
        auto& c=counts[row.provider];
        switch (answer.state) {
            case 1: ++c.fresh; ++current; break;
            case 2: ++c.stale; break;
            case 3: ++c.reset; break;
            case 4: ++c.expired; break;
            default: ++c.missing;
        }
    }
    bool sourcePartial=snapshot.rejected || (o.provider.empty() ? !snapshot.evidence.empty() :
                                              snapshot.evidence.count(o.provider)!=0);
    std::string coverage=sourcePartial ? "partial" : rows.empty() ? "missing" :
                         current==int(rows.size()) ? "available" : "partial";
    const bool discover=o.source.empty();
    const bool aggregate=o.command=="limits" && o.json;
    const bool matrixOnly=o.command=="doctor" || o.command=="providers";
    const bool launcher=discover && t3Installed();
    const std::string mode=discover ? "discovery" : o.source=="demo" ? "synthetic" :
                           o.source=="t3" && o.path.empty() ? "localCache" : "localFile";
    if (snapshot.rejected) {
        std::cerr << sourceLabel(o) << " omitted " << snapshot.rejected << " item(s)";
        if (o.source=="t3") std::cerr << " including " << snapshot.notices << " notice(s) and "
            << snapshot.mirrors << " possible duplicate quota feed(s)";
        std::cerr << ".\n";
    }
    if (aggregate) {
        Options envelope=o;
        if (o.source=="observations" || o.source=="claude-statusline") envelope.source="ringbar";
        writeEnvelope(out,envelope,now,snapshot.rejected);
        out << ",\"rate\":" << o.rate << ",\"coverage\":\"" << coverage << "\",\"rows\":[";
    } else {
        if (o.json) {
            out << "{\"format\":\"ringbar-providers\",\"version\":1,\"generatedAt\":" << now
                << ",\"mode\":\"" << mode << "\",\"source\":\"" << (discover?"none":o.source)
                << "\",\"liveVerified\":false,\"coverage\":\"" << coverage << "\",\"rate\":" << o.rate
                << ",\"rejected\":" << snapshot.rejected << ",\"notices\":" << snapshot.notices
                << ",\"excludedQuotaSources\":" << snapshot.mirrors;
            if (discover) out << ",\"t3LauncherFound\":" << (launcher?"true":"false");
            out << ",\"providers\":[";
        } else {
            out << "RingBar / " << sourceLabel(o) << " / no live subscription checks\n";
            if (discover) {
#ifdef _WIN32
                const char* command=".\\ringbar.exe";
#else
                const char* command="./ringbar";
#endif
                out << "CLI is running. T3 launcher " << (launcher?"found":"unavailable")
                    << ". No usage data opened.\n"
                    << "For a personal-only profile run " << command << " status --t3\n"
                    << "For mixed profiles use " << command << " status --observations FILE\n";
            }
            out << "Provider      Coverage           Windows (not subscriptions)\n";
        }
        bool first=true;
        for (auto p : providers) {
            if (!o.provider.empty() && o.provider!=p) continue;
            const auto& c=counts.at(p);
            int code=c.code();
            if (o.json) {
                if (!first) out << ',';
                out << "{\"provider\":\"" << p << "\",\"status\":\"" << statusNames[code]
                    << "\",\"direct\":\"unsupported\",\"fresh\":" << c.fresh << ",\"stale\":" << c.stale
                    << ",\"reset\":" << c.reset << ",\"expired\":" << c.expired << ",\"missing\":" << c.missing
                    << ",\"skipped\":" << c.skipped << '}';
            } else {
                out << std::left << std::setw(14) << p << std::setw(19) << statusLabels[code];
                if (c.fresh) out << c.fresh << " fresh  ";
                if (c.stale) out << c.stale << " stale  ";
                if (c.expired) out << c.expired << " expired  ";
                if (c.reset) out << c.reset << " reset  ";
                if (c.missing) out << c.missing << " missing  ";
                if (c.skipped) out << c.skipped << " skipped";
                out << '\n';
            }
            first=false;
        }
        if (o.json) out << (matrixOnly ? "]}\n" : "],\"plans\":[");
        else {
            if (!discover) out << "No reading means coverage is unknown. Check the provider's own usage view.\n";
            out << "Direct verification is unsupported. Run --help for sources.\n";
        }
    }
    if (matrixOnly) return;
    for (size_t i=0;i<rows.size();++i) {
        if (o.json && i) out << ',';
        writeRow(out,rows[i],answers[i],now,o,i);
    }
    if (o.json) out << "]}\n";
    else if (!rows.empty()) out << "Forecasts use " << o.rate << "x spend from each observation.\n";
}

static int run(const std::vector<std::string>& args) {
    if (!args.empty() && (args.back()=="--help" || args.back()=="-h") && args.size()<=2) {
        std::cout << helpText();
        return 0;
    }
    if (args.size()==1 && args.front()=="--version") {
        std::cout << "RingBar preview / aggregates v1 / providers v1 / Blood core ABI v1\n";
        return 0;
    }
    Options o;
    try {
        const int64_t now=std::time(nullptr);
        o=parse(args,now);
        if (o.command=="limits" && o.source.empty())
            throw std::runtime_error("Select --t3 for a personal-only T3 cache or --observations FILE. Run ringbar doctor.");
        if (blood_thread_enter()) throw std::runtime_error("Could not enter the core.");
        struct Thread { ~Thread() { blood_thread_leave(); } } thread;
        std::ostringstream out;
        out << std::setprecision(15);
        if (o.history()) writeHistory(out,o,now);
        else {
            auto snapshot=read(o,now);
            report(out,o,std::move(snapshot),std::time(nullptr));
        }
        std::cout << out.str();
        return std::cout ? 0 : 1;
    } catch (const std::invalid_argument& e) { std::cerr << e.what(); return 2; }
      catch (const fs::filesystem_error&) { std::cerr << sourceLabel(o) << " / Cannot access this local file.\n"; return 1; }
      catch (const std::runtime_error& e) { std::cerr << sourceLabel(o) << " / " << e.what() << '\n'; return 1; }
      catch (...) { std::cerr << sourceLabel(o) << " / Unable to read report.\n"; return 1; }
}

#ifdef _WIN32
int wmain(int argc, wchar_t** argv) {
    std::vector<std::string> args;
    for (int i = 1; i < argc; ++i) args.push_back(fs::path(argv[i]).u8string());
    return run(args);
}
#else
int main(int argc, char** argv) { return run({argv + 1, argv + argc}); }
#endif
