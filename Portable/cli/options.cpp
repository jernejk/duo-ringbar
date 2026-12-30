#include "aggregate.hpp"
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <set>
#include <stdexcept>

namespace fs = std::filesystem;
const char* helpText() {
    return R"(RingBar / local aggregate reader
  ringbar doctor [--json]             Discover the local T3 launcher without opening data
  ringbar status [source] [--json]    Provider matrix and observed windows
  ringbar providers [source] [--json] Provider matrix only
  ringbar limits [source] [--json]    Windows, or aggregate v1 JSON for native shells
  ringbar tokens source [dates] [--json]
  ringbar cost --t3 [dates] [--json]  API-equivalent estimate, never a subscription bill
  ringbar export limits|tokens|cost source   Aggregate v1 JSON on stdout

Select one approved personal source. Never combine overlapping reports.
  --t3                  Cached T3 usage. Only for a personal-only profile.
  --t3-file FILE        Offline response from the matching T3 usage command
  --observations FILE   Personal limit observations or explicit availability states
  --claude-statusline FILE  Existing RingBar weekly aggregate only
  --bundle FILE         RingBar usage v1 limits
  --db FILE             RingBar history.sqlite (limits or tokens)
  --demo                Synthetic limits only
  --rate 0.5..4         Forecast multiplier for limits
  --provider NAME       codex, claude, copilot, grok, gemini, foundry, antigravity,
                        cursor, opencode, pi, muse
                        tokens --db also accepts openai and anthropic API reports
  --since YYYY-MM-DD    First day (default today)
  --until YYYY-MM-DD    Last day inclusive (default today, up to 366 days)
  --tz ZONE             UTC or Australia/Brisbane (local database only)
No live provider calls or sign-in checks. No implicit database.
Exit 0 report (check coverage), 1 source unavailable, 2 invalid request.
)";
}

std::string providerName(const std::string& name) {
    if (name=="claude-code" || name=="claudeAgent") return "claude";
    if (name=="github-copilot" || name=="githubCopilot") return "copilot";
    if (name=="grok-bot" || name=="grokAgent") return "grok";
    if (name=="openCode") return "opencode";
    for (auto p : providers)
        if (name==p) return p;
    return {};
}

// CloudMeters writes UsageReport.Kind to metered_calls. Its API reports
// have separate identities from Codex and Claude subscription windows.
std::string ringbarTokenProvider(const std::string& name) {
    if (name=="openai" || name=="anthropic") return name;
    return providerName(name);
}

// Civil dates here are UTC or fixed AEST, independent of the host time zone.
std::string dayAt(int64_t instant) {
    std::time_t t = instant;
    char buf[11];
    auto utc = std::gmtime(&t);
    if (!utc || !std::strftime(buf, sizeof(buf), "%Y-%m-%d", utc))
        throw std::runtime_error("Date out of range.");
    return buf;
}

int64_t midnight(const std::string& date) {
    if (date.size()!=10 || date[4]!='-' || date[7]!='-' || date.find_first_not_of("0123456789-")!=date.npos)
        return -1;
    int y=0,m=0,d=0;
    if (std::sscanf(date.c_str(), "%4d-%2d-%2d", &y,&m,&d)!=3 ||
        y<2020 || y>2099 || m<1 || m>12 || d<1 || d>31) return -1;
    constexpr int before[] = {0,31,59,90,120,151,181,212,243,273,304,334};
    int64_t days = (y-1970)*365 + (y-1969)/4 + before[m-1] + (m>2 && y%4==0) + d-1;
    return dayAt(days*86400)==date ? days*86400 : -1;
}

Options parse(const std::vector<std::string>& args, int64_t now) {
    auto invalid = [] { throw std::invalid_argument("Invalid arguments. Run ringbar --help.\n"); };
    Options o;
    if (args.empty()) { o.command="doctor"; return o; }
    size_t i = 0;
    bool exporting = args[i]=="export";
    if (exporting && ++i==args.size()) invalid();
    o.command=args[i++];
    if (o.command!="limits" && !o.history() && (exporting ||
        (o.command!="status" && o.command!="providers" && o.command!="doctor"))) invalid();
    std::set<std::string> seen;
    auto value = [&]() {
        if (i==args.size() || args[i].empty() || args[i].rfind("--",0)==0) invalid();
        return args[i++];
    };
    while (i<args.size()) {
        auto arg=args[i++];
        if (!seen.insert(arg).second || (o.command=="doctor" && arg!="--json")) invalid();
        if (arg=="--json") o.json=true;
        else if (arg=="--provider") o.provider=value();
        else if (arg=="--since" && o.history()) o.since=value();
        else if (arg=="--until" && o.history()) o.until=value();
        else if (arg=="--tz" && o.history()) o.zone=value();
        else if (arg=="--rate" && !o.history()) {
            auto text=value();
            char* end=nullptr;
            o.rate=std::strtod(text.c_str(),&end);
            if (text.find_first_not_of("0123456789.")!=text.npos || *end || !(o.rate>=.5 && o.rate<=4)) invalid();
        } else if (o.source.empty() && (arg=="--db" || arg=="--bundle" ||
                   arg=="--demo" || arg=="--t3" || arg=="--t3-file" || arg=="--observations" || arg=="--claude-statusline")) {
            o.source=arg=="--db" ? "ringbar" : arg=="--t3-file" ? "t3" : arg.substr(2);
            if (arg!="--demo" && arg!="--t3") o.path=fs::u8path(value());
        } else invalid();
    }
    o.json |= exporting;
    if (!o.provider.empty()) {
        o.provider=o.command=="tokens" && o.source=="ringbar" ?
            ringbarTokenProvider(o.provider) : providerName(o.provider);
        if (o.provider.empty()) throw std::invalid_argument("Unsupported provider for this source. Run ringbar --help.\n");
    }
    // A deliberate per-process preference for limits, never implicit history access.
    if (o.source.empty() && !o.history() && o.command!="doctor") {
        const char* opt=std::getenv("RINGBAR_SOURCE");
        if (opt && *opt) {
            if (std::string(opt)!="personal-t3")
                throw std::invalid_argument("Unknown RINGBAR_SOURCE. Choose an explicit personal source.\n");
            o.source="t3";
        }
    }
    if (o.history() && o.source.empty())
        throw std::invalid_argument("Choose an explicit personal history source. See ringbar --help.\n");
    if (o.command=="cost" && o.source!="t3")
        throw std::invalid_argument("Cost requires T3 API-equivalent pricing. No local rates are inferred.\n");
    if (o.history() && (o.source=="bundle" || o.source=="demo" || o.source=="observations" || o.source=="claude-statusline")) invalid();
    if (o.history()) {
        if (o.zone.empty()) o.zone="UTC";
        if (o.zone!="UTC" && o.zone!="Australia/Brisbane") invalid();
        if (o.source=="t3" && o.zone!="UTC")
            throw std::invalid_argument("T3 supplies UTC days only. Use a database for Brisbane token days.\n");
        auto today=dayAt(now+o.offset());
        if (o.since.empty()) o.since=today;
        if (o.until.empty()) o.until=today;
        auto first=midnight(o.since), last=midnight(o.until);
        if (first<0 || last<first || last-first>=366*86400)
            throw std::invalid_argument("Use 1 to 366 ordered calendar days (2020-2099).\n");
    }
    return o;
}
