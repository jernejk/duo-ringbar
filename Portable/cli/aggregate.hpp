#pragma once
#include "readings.hpp"
#include <iosfwd>
#include <cstdint>

struct Options {
    std::string command, source, provider, since, until, zone;
    std::filesystem::path path;
    double rate = 1;
    bool json = false;
    bool history() const { return command == "tokens" || command == "cost"; }
    int offset() const { return zone == "UTC" ? 0 : 36000; }
};

inline constexpr const char* providers[] = {
    "codex","claude","copilot","grok","gemini","foundry","antigravity","cursor","opencode","pi","muse"
};
bool t3Installed();
Snapshot observations(const Options&, int64_t now);
const char* helpText();
Options parse(const std::vector<std::string>&, int64_t);
int cacheState(int64_t age);
std::string providerName(const std::string&);
std::string ringbarTokenProvider(const std::string&);
std::string dayAt(int64_t);
int64_t midnight(const std::string&);
std::string runT3(const Options&);
Snapshot t3Limits(const Options&, int64_t now);
void writeHistory(std::ostream&, const Options&, int64_t now);
void writeEnvelope(std::ostream&, const Options&, int64_t now, unsigned rejected);
