#pragma once

// Chia delta counter cho khoảng thời gian thật giữa hai lần lấy mẫu.
// Trả 0 khi dt <= 0 hoặc counter lùi, để một lần poll chen ngang không tạo
// ra số âm và không làm hỏng phép chia của lần broadcast sau.
inline double rate_per_s(long long delta, double dt_seconds) {
    if (dt_seconds <= 0.0) return 0.0;
    if (delta < 0) return 0.0;
    return static_cast<double>(delta) / dt_seconds;
}
