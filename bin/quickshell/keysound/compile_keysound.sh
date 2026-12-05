#!/usr/bin/env bash
# Builds keysound_daemon and runs its unit tests. Exits non-zero on failure so
# rebuild_all.sh and the pacman hook both notice.
set -eu
cd "$(dirname "${BASH_SOURCE[0]}")"

CFLAGS="-O2 -std=c++20 -Wall -Wextra"
ALSA_FLAGS="$(pkg-config --cflags --libs alsa)"

g++ $CFLAGS -o keysound_daemon keysound_daemon.cpp keysound_core.cpp $ALSA_FLAGS
g++ $CFLAGS -o test_core test_core.cpp keysound_core.cpp
# test_core resolves "<dir>-mouse" next to the keyboard pack, so it covers both.
./test_core ../assets/sounds/keysound/hayyoth >/dev/null
echo "Compilation successful: keysound_daemon"
