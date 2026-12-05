// Test thuần cho phép tính rate. Không cần Qt, không cần socket.
#include <cassert>
#include <cstdio>
#include "rate.hpp"

int main() {
    // 1. dt đúng bằng interval -> chia đúng
    assert(rate_per_s(1000, 10.0) == 100.0);
    // 2. dt = 0 (hai lần gọi sát nhau) -> không được chia cho 0, trả 0
    assert(rate_per_s(1000, 0.0) == 0.0);
    // 3. dt âm (clock lùi) -> 0
    assert(rate_per_s(1000, -1.0) == 0.0);
    // 4. delta âm (counter reset) -> 0
    assert(rate_per_s(-5, 10.0) == 0.0);
    // 5. broadcast 10 s nhưng bị poll chen vào lúc 2 s: dt=2 -> 500 B/s, không phải 100
    assert(rate_per_s(1000, 2.0) == 500.0);
    std::puts("test_rate: 5 assertions OK");
    return 0;
}
