#!/bin/bash

# Build qs_daemon using CMake
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$(cd "$SCRIPT_DIR/../../src" && pwd)"

echo "Building qs_daemon via CMake..."
cmake -B "$SRC_DIR/build" -S "$SRC_DIR"
if [ $? -ne 0 ]; then
    echo "Error: CMake configuration failed."
    exit 1
fi

cmake --build "$SRC_DIR/build"
if [ $? -eq 0 ]; then
    # Unit test cho phép tính rate (không cần Qt). Chạy trước khi báo thành công
    # để rebuild_all.sh và pacman hook cũng bắt được hồi quy.
    if g++ -O2 -std=c++20 -Wall -Wextra -o "$SRC_DIR/build/test_rate" \
            "$SRC_DIR/system/test_rate.cpp" && "$SRC_DIR/build/test_rate"; then
        # Công thức xếp hạng app của launcher (thay app_rank.py). Thứ tự app trong
        # launcher phải không đổi, nên test này là điều kiện để build thành công.
        if "$SRC_DIR/build/test_rank"; then
            echo "Compilation successful: qs_daemon"
        else
            echo "Error: rank unit test failed."
            exit 1
        fi
    else
        echo "Error: rate unit test failed."
        exit 1
    fi
else
    echo "Compilation failed."
    exit 1
fi
