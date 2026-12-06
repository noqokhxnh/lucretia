// Unit tests for rank_engine.hpp.
//
// The whole point of this file: the launcher's ordering must not change when the
// Python scorer is replaced. So the assertions are against *hand-computed* values
// derived from app_rank.py's formulas, plus the date helpers that make them work.
//
// Build & run without Qt:
//   g++ -O2 -std=c++20 -Wall -Wextra -o /tmp/t src/focus/test_rank.cpp && /tmp/t
// Exit code 0 = pass. Any assertion prints the mismatch and exits 1.

#include "rank_engine.hpp"

#include <cstdio>
#include <cstdlib>
#include <string>

static int g_failures = 0;

static void check(bool ok, const std::string& what, const std::string& detail = "") {
    if (ok) return;
    std::printf("FAIL: %s%s%s\n", what.c_str(), detail.empty() ? "" : " -> ", detail.c_str());
    ++g_failures;
}

static void check_near(double got, double want, const std::string& what) {
    // Formulas are pure arithmetic; 1e-9 is far tighter than any input needs and
    // still tolerant of the last pow() ulp.
    if (std::fabs(got - want) <= 1e-9) return;
    char buf[128];
    std::snprintf(buf, sizeof(buf), "got %.12g want %.12g", got, want);
    check(false, what, buf);
}

int main() {
    using namespace rank_engine;

    // ---- date helpers ------------------------------------------------------
    // 2026-12-06 is the date this was written; pick a fixed anchor so the test
    // never depends on when it runs.
    int64_t d0 = 0;
    check(parse_iso_date("2026-12-06", d0), "parse 2026-12-06");
    check(d0 == 20793, "2026-12-06 ordinal", std::to_string(d0));

    check(iso_date_from_ordinal(d0) == "2026-12-06", "ordinal round-trips",
          iso_date_from_ordinal(d0));

    check(!parse_iso_date("2026-13-01", d0), "reject month 13");
    check(!parse_iso_date("2026-12", d0), "reject short date");
    check(!parse_iso_date("not-a-date", d0), "reject garbage");
    check(!parse_iso_date("2026-1a-06", d0), "reject non-digit");

    // Python's date.fromisoformat accepts leap days; so must we (2024 was a leap
    // year, 2026 is not).
    int64_t leap = 0;
    check(parse_iso_date("2024-02-29", leap), "accept 2024-02-29");

    // ---- age / decay ------------------------------------------------------
    int64_t today = 20793;  // 2026-12-06
    check(age_days("2026-12-06", today) == 0, "age today == 0");
    check(age_days("2026-12-05", today) == 1, "age yesterday == 1");
    check(age_days("2026-11-06", today) == 30, "age 30 days");
    check(age_days("2027-01-01", today) == 0, "future date clamps to 0");
    check(age_days("bogus", today) == -1, "unparseable age == -1");

    check_near(decay_weight(0), 1.0, "weight(0)");
    check_near(decay_weight(7), 0.5, "weight(7)");
    check_near(decay_weight(14), 0.25, "weight(14)");
    // Non-half-life points follow the same formula, written out independently.
    check_near(decay_weight(1), std::pow(0.5, 1.0 / 7.0), "weight(1) == 0.5**(1/7)");
    check_near(decay_weight(30), std::pow(0.5, 30.0 / 7.0), "weight(30) == 0.5**(30/7)");

    // Python modulo for the context window.
    check(py_mod(-1, 24) == 23, "py_mod(-1,24) == 23");
    check(py_mod(0, 24) == 0, "py_mod(0,24) == 0");
    check(py_mod(23, 24) == 23, "py_mod(23,24) == 23");

    // ---- score_focus ------------------------------------------------------
    // One app, one day, today: 100 s * weight(1.0) + 300 consistency = 400.
    {
        std::vector<FocusRow> rows{
            {"Firefox", "2026-12-06", 100},
        };
        auto s = score_focus(rows, today);
        check(s.size() == 1, "focus: one app");
        check_near(s["firefox"], 400.0, "focus: 100s today + 300");
    }
    // Two distinct days on the same app. Ages 0 and 1:
    //   300*1 + 300*w(1) + 2 distinct days * 300
    {
        std::vector<FocusRow> rows{
            {"Firefox", "2026-12-06", 300},
            {"Firefox", "2026-12-05", 300},
        };
        auto s = score_focus(rows, today);
        check_near(s["firefox"], 300.0 + 300.0 * std::pow(0.5, 1.0 / 7.0) + 600.0,
                   "focus: two days");
    }
    // Same day twice is one distinct day, but seconds still accumulate.
    {
        std::vector<FocusRow> rows{
            {"Firefox", "2026-12-06", 100},
            {"Firefox", "2026-12-06", 50},
        };
        auto s = score_focus(rows, today);
        check_near(s["firefox"], 150.0 + 300.0, "focus: duplicate day counts once");
    }
    // Empty app_class and unparseable dates are skipped, not zeroed.
    {
        std::vector<FocusRow> rows{
            {"", "2026-12-06", 999},
            {"Firefox", "0000-00-00", 999},
        };
        auto s = score_focus(rows, today);
        check(s.empty(), "focus: empty class and bad date skipped");
    }
    // Case folding: Python lowercased app_class.
    {
        std::vector<FocusRow> rows{{"FireFox", "2026-12-06", 100}};
        auto s = score_focus(rows, today);
        check(s.count("firefox") == 1, "focus: class lowercased");
        check(s.count("FireFox") == 0, "focus: original case absent");
    }

    // ---- score_launch -----------------------------------------------------
    {
        LaunchStats st{{"Firefox", {{"2026-12-06", 2}}}};
        auto s = score_launch(st, today);
        check_near(s["firefox"] == 0 ? 0 : s["firefox"], 0.0, "launch: key is raw name");
        check_near(s["Firefox"], 2.0 * 90.0, "launch: 2 launches today");
    }
    {
        LaunchStats st{{"Firefox", {{"2026-12-06", 1}, {"2026-12-05", 1}}}};
        auto s = score_launch(st, today);
        check_near(s["Firefox"], (1.0 + std::pow(0.5, 1.0 / 7.0)) * 90.0,
                   "launch: two days decayed");
    }
    {
        LaunchStats st{{"Firefox", {{"bad-date", 5}}}};
        auto s = score_launch(st, today);
        check_near(s["Firefox"], 0.0, "launch: bad date contributes nothing");
    }

    // ---- score_context ----------------------------------------------------
    {
        std::vector<HourlyRow> rows{{"Firefox", 100}, {"Firefox", 50}, {"", 999}};
        auto s = score_context(rows);
        check_near(s["firefox"], 150.0, "context: sums, lowercased, skips empty");
    }

    if (g_failures == 0) {
        std::printf("test_rank: all assertions passed\n");
        return 0;
    }
    std::printf("test_rank: %d failure(s)\n", g_failures);
    return 1;
}
