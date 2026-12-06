#pragma once
// App ranking for the launcher.
//
// Replaces bin/quickshell/launcher/app_rank.py, which cost a ~50 ms Python
// interpreter start on *every* launcher open. The formulas below are deliberately
// identical to the Python they replace: the launcher's sort order must not change.
//
// Kept free of Qt and of file I/O so it can be unit-tested standalone
// (src/focus/test_rank.cpp) and reused by both qs_daemon and rank_cli.

#include <cmath>
#include <cstdint>
#include <ctime>
#include <map>
#include <set>
#include <string>
#include <vector>

namespace rank_engine {

constexpr double HALF_LIFE_DAYS = 7.0;
constexpr double LAUNCH_SECONDS_PER_EVENT = 90.0;
constexpr int RETENTION_DAYS = 60;
constexpr double CONSISTENCY_BONUS_SECONDS = 300.0;
// get_contextual_scores() only looks at the two weeks before today.
constexpr int CONTEXT_LOOKBACK_DAYS = 14;

// -----------------------------------------------------------------------------
// Date helpers
//
// Python used datetime.date, i.e. local calendar dates. We must reproduce that,
// not UTC, or "today" flips in the evening and every score shifts by one day.
// -----------------------------------------------------------------------------

// Howard Hinnant's days_from_civil: days since 1970-01-01 for a proleptic
// Gregorian date. Exact for all years we care about and free of locale/timezone.
inline int64_t days_from_civil(int y, unsigned m, unsigned d) {
    y -= m <= 2;
    const int64_t era = (y >= 0 ? y : y - 399) / 400;
    const unsigned yoe = static_cast<unsigned>(y - era * 400);
    const unsigned doy = (153u * (m + (m > 2 ? -3 : 9)) + 2u) / 5u + d - 1u;
    const unsigned doe = yoe * 365u + yoe / 4u - yoe / 100u + doy;
    return era * 146097 + static_cast<int64_t>(doe) - 719468;
}

// Today's local calendar date, as a day ordinal. Same source as date.today().
inline int64_t today_ordinal() {
    std::time_t t = std::time(nullptr);
    std::tm tm{};
#if defined(_WIN32)
    localtime_s(&tm, &t);
#else
    localtime_r(&t, &tm);
#endif
    return days_from_civil(tm.tm_year + 1900, static_cast<unsigned>(tm.tm_mon + 1),
                           static_cast<unsigned>(tm.tm_mday));
}

// Local hour 0..23, matching datetime.now().hour.
inline int current_hour() {
    std::time_t t = std::time(nullptr);
    std::tm tm{};
#if defined(_WIN32)
    localtime_s(&tm, &t);
#else
    localtime_r(&t, &tm);
#endif
    return tm.tm_hour;
}

// Parse "YYYY-MM-DD" into a day ordinal. Returns false on anything else; the
// Python swallowed ValueError the same way and skipped the row.
inline bool parse_iso_date(const std::string& iso, int64_t& out) {
    if (iso.size() != 10 || iso[4] != '-' || iso[7] != '-') return false;
    int y = 0, m = 0, d = 0;
    auto digits = [&](size_t pos, int len, int& dst) {
        int v = 0;
        for (size_t i = pos; i < pos + len; ++i) {
            if (iso[i] < '0' || iso[i] > '9') return false;
            v = v * 10 + (iso[i] - '0');
        }
        dst = v;
        return true;
    };
    if (!digits(0, 4, y) || !digits(5, 2, m) || !digits(8, 2, d)) return false;
    if (m < 1 || m > 12 || d < 1 || d > 31) return false;
    out = days_from_civil(y, static_cast<unsigned>(m), static_cast<unsigned>(d));
    return true;
}

// Age in whole days, clamped at zero. Returns -1 when the date cannot be parsed,
// which the callers treat as "skip this row" exactly like the Python did.
inline int age_days(const std::string& iso, int64_t today) {
    int64_t day = 0;
    if (!parse_iso_date(iso, day)) return -1;
    int64_t diff = today - day;
    if (diff < 0) diff = 0;
    return static_cast<int>(diff);
}

// 0.5 ** (age / HALF_LIFE_DAYS)
inline double decay_weight(int age) {
    if (age < 0) age = 0;
    return std::pow(0.5, static_cast<double>(age) / HALF_LIFE_DAYS);
}

// Python's modulo, which differs from C's for negative operands. Used to build
// the (hr-1, hr, hr+1) context hour window.
inline int py_mod(int a, int b) {
    int r = a % b;
    return r < 0 ? r + b : r;
}

// -----------------------------------------------------------------------------
// Inputs / outputs
// -----------------------------------------------------------------------------

struct FocusRow {
    std::string app_class;
    std::string log_date;  // YYYY-MM-DD
    long long seconds = 0;
};

struct HourlyRow {
    std::string app_class;
    long long seconds = 0;
};

// name -> (YYYY-MM-DD -> launch count), i.e. launch_stats.json
using LaunchStats = std::map<std::string, std::map<std::string, long long>>;

struct Scores {
    std::map<std::string, double> focus;
    std::map<std::string, double> launch;
    std::map<std::string, double> context;
};

// -----------------------------------------------------------------------------
// Formulas
// -----------------------------------------------------------------------------

// Port of get_usage_stats(): summed decayed seconds plus 300 s per distinct day.
inline std::map<std::string, double> score_focus(const std::vector<FocusRow>& rows,
                                                 int64_t today) {
    struct Acc {
        std::set<std::string> days;
        double decayed = 0.0;
    };
    std::map<std::string, Acc> acc;

    for (const FocusRow& r : rows) {
        if (r.app_class.empty()) continue;
        int age = age_days(r.log_date, today);
        if (age < 0) continue;

        std::string cls = r.app_class;
        for (char& c : cls) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));

        Acc& a = acc[cls];
        a.decayed += static_cast<double>(r.seconds) * decay_weight(age);
        a.days.insert(r.log_date);
    }

    std::map<std::string, double> out;
    for (const auto& [cls, a] : acc) {
        out[cls] = a.decayed +
                   static_cast<double>(a.days.size()) * CONSISTENCY_BONUS_SECONDS;
    }
    return out;
}

// Port of get_launch_scores().
inline std::map<std::string, double> score_launch(const LaunchStats& stats, int64_t today) {
    std::map<std::string, double> out;
    for (const auto& [name, day_counts] : stats) {
        double total = 0.0;
        for (const auto& [date, count] : day_counts) {
            int age = age_days(date, today);
            if (age < 0) continue;
            total += static_cast<double>(count) * decay_weight(age);
        }
        out[name] = total * LAUNCH_SECONDS_PER_EVENT;
    }
    return out;
}

// Port of get_contextual_scores(): raw seconds in the +/-1 hour window, no decay.
inline std::map<std::string, double> score_context(const std::vector<HourlyRow>& rows) {
    std::map<std::string, double> out;
    for (const HourlyRow& r : rows) {
        if (r.app_class.empty()) continue;
        std::string cls = r.app_class;
        for (char& c : cls) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        out[cls] += static_cast<double>(r.seconds);
    }
    return out;
}

// Inclusive lower bound of the retention window, as YYYY-MM-DD.
inline std::string iso_date_from_ordinal(int64_t z) {
    // Inverse of days_from_civil.
    z += 719468;
    const int64_t era = (z >= 0 ? z : z - 146096) / 146097;
    const unsigned doe = static_cast<unsigned>(z - era * 146097);
    const unsigned yoe = (doe - doe / 1460u + doe / 36524u - doe / 146096u) / 365u;
    const int64_t y = static_cast<int64_t>(yoe) + era * 400;
    const unsigned doy = doe - (365u * yoe + yoe / 4u - yoe / 100u);
    const unsigned mp = (5u * doy + 2u) / 153u;
    const unsigned d = doy - (153u * mp + 2u) / 5u + 1u;
    const unsigned m = mp + (mp < 10 ? 3u : -9u);
    const int64_t yy = y + (m <= 2);
    // 32 bytes: year is at most 4 digits for every date the focus DB will ever
    // hold, but the compiler cannot prove it, so the buffer is sized for the
    // widest possible expansion instead of silencing the warning.
    char buf[32];
    std::snprintf(buf, sizeof(buf), "%04lld-%02u-%02u", static_cast<long long>(yy), m, d);
    return std::string(buf);
}

}  // namespace rank_engine
