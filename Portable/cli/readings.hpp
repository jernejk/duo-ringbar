#pragma once
#include <cstdint>
#include <map>
#include <filesystem>
#include <string>
#include <vector>

struct Reading {
    std::string id;
    double used;
    int64_t observed, start, end;
    bool held = false, present = true;
    std::string provider = {}, kind = {};
    int account = 0;
    bool unlimited = false;
    // A deadline without a known duration cannot drive a pace calculation.
    int64_t deadline = 0;
};

// Dates are Unix seconds. Keep the platform clock and all file I/O outside Blood.
using Readings = std::vector<Reading>;
struct Snapshot {
    Readings rows;
    unsigned rejected = 0;
    unsigned notices = 0, mirrors = 0;
    std::map<std::string,int> skipped = {}, evidence = {};
};
Snapshot load(const std::string& source, const std::filesystem::path& path, int64_t now);
