// rank_cli — compute launcher ranking scores and print them as JSON.
//
// Drop-in replacement for `python3 app_rank.py --rank`, which the launcher used
// to spawn on every open (a ~50 ms Python interpreter start for one SQLite query).
//
//   rank_cli --rank            print {"focus":{...},"launch":{...},"context":{...}}
//   rank_cli --log-launch NAME record one launch event
//
// Output is byte-compatible with the Python: same three keys, same value types,
// lowercase app classes, raw app names for launch scores.
//
// Deliberately Qt-free so it links in ~5 ms instead of loading Qt.

#include "rank_engine.hpp"

#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

#include <sqlite3.h>

namespace {

std::string env_or(const char* key, const std::string& fallback) {
    const char* v = std::getenv(key);
    return (v && *v) ? std::string(v) : fallback;
}

std::string home_dir() {
    return env_or("HOME", "/tmp");
}

// Path of launch_stats.json, matching app_rank.py's get_stats_dir().
std::string stats_path() {
    std::string dir = env_or("QS_STATE_APPLAUNCHER", home_dir() + "/.local/state/quickshell/applauncher");
    return dir + "/launch_stats.json";
}

// The two candidate focus databases, newest first, exactly as the Python chose.
std::vector<std::string> target_dbs() {
    std::string dir = env_or("QS_STATE_FOCUSTIME", home_dir() + "/.local/state/quickshell/focustime");
    return {dir + "/focustime.db", home_dir() + "/.local/share/focustime/focustime.db"};
}

sqlite3* open_focus_db() {
    std::error_code ec;
    for (const std::string& p : target_dbs()) {
        if (!std::filesystem::exists(p, ec)) continue;
        sqlite3* db = nullptr;
        if (sqlite3_open_v2(p.c_str(), &db, SQLITE_OPEN_READONLY, nullptr) == SQLITE_OK) return db;
        if (db) sqlite3_close(db);
    }
    return nullptr;
}

std::vector<rank_engine::FocusRow> load_focus_rows(sqlite3* db, int64_t today) {
    std::vector<rank_engine::FocusRow> rows;
    const std::string cutoff = rank_engine::iso_date_from_ordinal(today - rank_engine::RETENTION_DAYS);
    sqlite3_stmt* st = nullptr;
    const char* sql =
        "SELECT app_class, log_date, SUM(seconds) FROM focus_log "
        "WHERE log_date >= ? GROUP BY app_class, log_date";
    if (sqlite3_prepare_v2(db, sql, -1, &st, nullptr) != SQLITE_OK) return rows;
    sqlite3_bind_text(st, 1, cutoff.c_str(), -1, SQLITE_TRANSIENT);
    while (sqlite3_step(st) == SQLITE_ROW) {
        const auto* cls = reinterpret_cast<const char*>(sqlite3_column_text(st, 0));
        const auto* date = reinterpret_cast<const char*>(sqlite3_column_text(st, 1));
        rows.push_back({cls ? cls : "", date ? date : "", sqlite3_column_int64(st, 2)});
    }
    sqlite3_finalize(st);
    return rows;
}

std::vector<rank_engine::HourlyRow> load_hourly_rows(sqlite3* db) {
    std::vector<rank_engine::HourlyRow> rows;
    const int hr = rank_engine::current_hour();
    const std::string cutoff =
        rank_engine::iso_date_from_ordinal(rank_engine::today_ordinal() - rank_engine::CONTEXT_LOOKBACK_DAYS);
    sqlite3_stmt* st = nullptr;
    const char* sql =
        "SELECT app_class, SUM(seconds) FROM focus_hourly "
        "WHERE log_date >= ? AND hour IN (?, ?, ?) GROUP BY app_class";
    if (sqlite3_prepare_v2(db, sql, -1, &st, nullptr) != SQLITE_OK) return rows;
    sqlite3_bind_text(st, 1, cutoff.c_str(), -1, SQLITE_TRANSIENT);
    sqlite3_bind_int(st, 2, rank_engine::py_mod(hr - 1, 24));
    sqlite3_bind_int(st, 3, hr);
    sqlite3_bind_int(st, 4, rank_engine::py_mod(hr + 1, 24));
    while (sqlite3_step(st) == SQLITE_ROW) {
        const auto* cls = reinterpret_cast<const char*>(sqlite3_column_text(st, 0));
        rows.push_back({cls ? cls : "", sqlite3_column_int64(st, 1)});
    }
    sqlite3_finalize(st);
    return rows;
}

// Minimal JSON reader for launch_stats.json: {"name": {"YYYY-MM-DD": count, ...}, ...}
// A full JSON parser is not worth the dependency here; the file is written by
// log_launch() and has a fixed shape.
void load_launch_stats(rank_engine::LaunchStats& out) {
    std::ifstream f(stats_path());
    if (!f) return;
    std::stringstream ss;
    ss << f.rdbuf();
    const std::string text = ss.str();

    size_t i = 0;
    auto skip_ws = [&]() {
        while (i < text.size() && std::isspace(static_cast<unsigned char>(text[i]))) ++i;
    };

    // Append UTF-8 for a BMP code point.
    auto append_utf8 = [](std::string& dst, unsigned cp) {
        if (cp < 0x80) {
            dst.push_back(static_cast<char>(cp));
        } else if (cp < 0x800) {
            dst.push_back(static_cast<char>(0xC0 | (cp >> 6)));
            dst.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else if (cp < 0x10000) {
            dst.push_back(static_cast<char>(0xE0 | (cp >> 12)));
            dst.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            dst.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        } else {
            dst.push_back(static_cast<char>(0xF0 | (cp >> 18)));
            dst.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
            dst.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
            dst.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
        }
    };

    auto read_hex4 = [&](unsigned& out) -> bool {
        if (i + 4 > text.size()) return false;
        unsigned v = 0;
        for (int k = 0; k < 4; ++k) {
            const char c = text[i + k];
            v <<= 4;
            if (c >= '0' && c <= '9') v |= static_cast<unsigned>(c - '0');
            else if (c >= 'a' && c <= 'f') v |= static_cast<unsigned>(c - 'a' + 10);
            else if (c >= 'A' && c <= 'F') v |= static_cast<unsigned>(c - 'A' + 10);
            else return false;
        }
        i += 4;
        out = v;
        return true;
    };

    // Launcher app names contain characters like U+2122; Python's json.dump writes
    // them as \uXXXX escapes, so they must be decoded or "eFootball™" becomes
    // "eFootballu2122" and the launch score stops matching the app.
    auto read_string = [&](std::string& dst) -> bool {
        skip_ws();
        if (i >= text.size() || text[i] != '"') return false;
        ++i;
        dst.clear();
        while (i < text.size() && text[i] != '"') {
            if (text[i] != '\\') {
                dst.push_back(text[i++]);
                continue;
            }
            ++i;  // consume backslash
            if (i >= text.size()) return false;
            const char esc = text[i++];
            switch (esc) {
                case '"': dst.push_back('"'); break;
                case '\\': dst.push_back('\\'); break;
                case '/': dst.push_back('/'); break;
                case 'b': dst.push_back('\b'); break;
                case 'f': dst.push_back('\f'); break;
                case 'n': dst.push_back('\n'); break;
                case 'r': dst.push_back('\r'); break;
                case 't': dst.push_back('\t'); break;
                case 'u': {
                    unsigned cp = 0;
                    if (!read_hex4(cp)) return false;
                    // Surrogate pair -> single code point.
                    if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < text.size() &&
                        text[i] == '\\' && text[i + 1] == 'u') {
                        const size_t save = i;
                        i += 2;
                        unsigned lo = 0;
                        if (read_hex4(lo) && lo >= 0xDC00 && lo <= 0xDFFF) {
                            cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                        } else {
                            i = save;
                        }
                    }
                    append_utf8(dst, cp);
                    break;
                }
                default: dst.push_back(esc); break;
            }
        }
        if (i >= text.size()) return false;
        ++i;
        return true;
    };

    skip_ws();
    if (i >= text.size() || text[i] != '{') return;
    ++i;

    while (true) {
        skip_ws();
        if (i >= text.size()) return;
        if (text[i] == '}') return;
        if (text[i] == ',') { ++i; continue; }

        std::string name;
        if (!read_string(name)) return;
        skip_ws();
        if (i >= text.size() || text[i] != ':') return;
        ++i;
        skip_ws();
        if (i >= text.size() || text[i] != '{') {
            // Legacy numeric form: {"app": 5} -> treat as a count three days ago,
            // matching get_launcher_stats()'s migration in the Python.
            long long legacy = 0;
            bool neg = false;
            if (i < text.size() && text[i] == '-') { neg = true; ++i; }
            while (i < text.size() && std::isdigit(static_cast<unsigned char>(text[i]))) {
                legacy = legacy * 10 + (text[i++] - '0');
            }
            if (neg) legacy = -legacy;
            const std::string d = rank_engine::iso_date_from_ordinal(rank_engine::today_ordinal() - 3);
            out[name][d] = legacy;
            continue;
        }
        ++i;  // consume '{'

        while (true) {
            skip_ws();
            if (i >= text.size()) return;
            if (text[i] == '}') { ++i; break; }
            if (text[i] == ',') { ++i; continue; }

            std::string date;
            if (!read_string(date)) return;
            skip_ws();
            if (i >= text.size() || text[i] != ':') return;
            ++i;
            skip_ws();
            long long count = 0;
            bool neg = false;
            if (i < text.size() && text[i] == '-') { neg = true; ++i; }
            while (i < text.size() && std::isdigit(static_cast<unsigned char>(text[i]))) {
                count = count * 10 + (text[i++] - '0');
            }
            if (neg) count = -count;
            out[name][date] = count;
        }
    }
}

void write_launch_stats(const rank_engine::LaunchStats& stats) {
    const std::string path = stats_path();
    const auto slash = path.find_last_of('/');
    if (slash != std::string::npos) std::filesystem::create_directories(path.substr(0, slash));

    std::string tmp = path + ".tmp";
    {
        std::ofstream f(tmp);
        if (!f) return;
        f << "{";
        bool first_app = true;
        for (const auto& [name, days] : stats) {
            if (!first_app) f << ",";
            first_app = false;
            f << "\"" << name << "\":{";
            bool first_day = true;
            for (const auto& [date, count] : days) {
                if (!first_day) f << ",";
                first_day = false;
                f << "\"" << date << "\":" << count;
            }
            f << "}";
        }
        f << "}";
    }
    std::error_code ec;
    std::filesystem::rename(tmp, path, ec);
}

int log_launch(const std::string& app_name) {
    if (app_name.empty()) return 0;
    rank_engine::LaunchStats stats;
    load_launch_stats(stats);

    const int64_t today = rank_engine::today_ordinal();
    stats[app_name][rank_engine::iso_date_from_ordinal(today)] += 1;

    // Drop days older than RETENTION_DAYS, as the Python did.
    auto& days = stats[app_name];
    for (auto it = days.begin(); it != days.end();) {
        int age = rank_engine::age_days(it->first, today);
        if (age < 0 || age > rank_engine::RETENTION_DAYS) it = days.erase(it);
        else ++it;
    }
    write_launch_stats(stats);
    return 0;
}

void print_scores() {
    const int64_t today = rank_engine::today_ordinal();
    rank_engine::Scores scores;

    if (sqlite3* db = open_focus_db()) {
        scores.focus = rank_engine::score_focus(load_focus_rows(db, today), today);
        scores.context = rank_engine::score_context(load_hourly_rows(db));
        sqlite3_close(db);
    }

    rank_engine::LaunchStats launch_stats;
    load_launch_stats(launch_stats);
    scores.launch = rank_engine::score_launch(launch_stats, today);

    // 17 significant digits round-trips a double exactly (same as Python's repr).
    // The default 6 would shift scores by up to 5e-6 relative - enough to change
    // which of two similarly-used apps sorts first.
    std::cout << std::setprecision(17);

    auto emit = [](const char* key, const std::map<std::string, double>& m, bool& first_key) {
        if (!first_key) std::cout << ",";
        first_key = false;
        std::cout << "\"" << key << "\":{";
        bool first = true;
        for (const auto& [k, v] : m) {
            if (!first) std::cout << ",";
            first = false;
            std::cout << "\"" << k << "\":" << v;
        }
        std::cout << "}";
    };

    std::cout << "{";
    bool first_key = true;
    emit("focus", scores.focus, first_key);
    emit("launch", scores.launch, first_key);
    emit("context", scores.context, first_key);
    std::cout << "}" << std::endl;
}

}  // namespace

int main(int argc, char** argv) {
    std::string mode;
    std::string name;
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        if (a == "--rank") mode = "rank";
        else if (a == "--log-launch") { mode = "log"; }
        else if (a == "--name" && i + 1 < argc) name = argv[++i];
    }
    if (mode == "rank") { print_scores(); return 0; }
    if (mode == "log") return log_launch(name);
    std::fprintf(stderr, "usage: rank_cli --rank | --log-launch --name NAME\n");
    return 2;
}
