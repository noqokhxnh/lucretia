// keysound_daemon.cpp — key-press sound daemon for Lucretia (niri/Quickshell).
//
// Three threads:
//   1. evdev reader  : /dev/input/event* -> key code -> mixer trigger
//   2. audio renderer: ALSA "default" (PipeWire) -> 5.3 ms periods
//   3. settings watch: inotify on settings.json -> enable/disable/volume
//
// Flags:
//   --pack <dir>        pack dir with manifest.json (default: assets/sounds/keysound/hayyoth)
//   --settings <path>   settings.json (default: $HOME/.config/niri/settings.json)
//   --selftest          render a WAV through the mixer, print config, exit 0/1
//   --simulate K1,K2    play the given keys once through the speakers, exit
//   --status            print one JSON line of state, exit

#include "keysound_core.hpp"

#include <alsa/asoundlib.h>
#include <dirent.h>
#include <fcntl.h>
#include <linux/input.h>
#include <sys/inotify.h>
#include <sys/ioctl.h>
#include <sys/select.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <csignal>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <map>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

namespace {

std::atomic<bool> g_run{true};
void on_signal(int) { g_run = false; }

// ---------------------------------------------------------------- key mapping
struct KeyName {
    int code;
    const char* name;
};

const KeyName kKeyNames[] = {
    {KEY_A, "KeyA"}, {KEY_B, "KeyB"}, {KEY_C, "KeyC"}, {KEY_D, "KeyD"},
    {KEY_E, "KeyE"}, {KEY_F, "KeyF"}, {KEY_G, "KeyG"}, {KEY_H, "KeyH"},
    {KEY_I, "KeyI"}, {KEY_J, "KeyJ"}, {KEY_K, "KeyK"}, {KEY_L, "KeyL"},
    {KEY_M, "KeyM"}, {KEY_N, "KeyN"}, {KEY_O, "KeyO"}, {KEY_P, "KeyP"},
    {KEY_Q, "KeyQ"}, {KEY_R, "KeyR"}, {KEY_S, "KeyS"}, {KEY_T, "KeyT"},
    {KEY_U, "KeyU"}, {KEY_V, "KeyV"}, {KEY_W, "KeyW"}, {KEY_X, "KeyX"},
    {KEY_Y, "KeyY"}, {KEY_Z, "KeyZ"},
    {KEY_1, "Digit1"}, {KEY_2, "Digit2"}, {KEY_3, "Digit3"}, {KEY_4, "Digit4"},
    {KEY_5, "Digit5"}, {KEY_6, "Digit6"}, {KEY_7, "Digit7"}, {KEY_8, "Digit8"},
    {KEY_9, "Digit9"}, {KEY_0, "Digit0"},
    {KEY_SPACE, "Space"}, {KEY_ENTER, "Enter"}, {KEY_ESC, "Escape"},
    {KEY_TAB, "Tab"}, {KEY_BACKSPACE, "Backspace"}, {KEY_DELETE, "Delete"},
    {KEY_INSERT, "Insert"}, {KEY_HOME, "Home"}, {KEY_END, "End"},
    {KEY_PAGEUP, "PageUp"}, {KEY_PAGEDOWN, "PageDown"},
    {KEY_MINUS, "Minus"}, {KEY_EQUAL, "Equal"},
    {KEY_LEFTBRACE, "BracketLeft"}, {KEY_RIGHTBRACE, "BracketRight"},
    {KEY_SEMICOLON, "Semicolon"}, {KEY_APOSTROPHE, "Quote"},
    {KEY_COMMA, "Comma"}, {KEY_DOT, "Period"}, {KEY_SLASH, "Slash"},
    {KEY_GRAVE, "Backquote"}, {KEY_BACKSLASH, "Backslash"},
    {KEY_LEFTSHIFT, "ShiftLeft"}, {KEY_RIGHTSHIFT, "ShiftRight"},
    {KEY_LEFTCTRL, "ControlLeft"}, {KEY_RIGHTCTRL, "ControlRight"},
    {KEY_LEFTALT, "AltLeft"}, {KEY_RIGHTALT, "AltRight"},
    {KEY_LEFTMETA, "MetaLeft"}, {KEY_RIGHTMETA, "MetaRight"},
    {KEY_CAPSLOCK, "CapsLock"}, {KEY_COMPOSE, "ContextMenu"},
    {KEY_UP, "ArrowUp"}, {KEY_DOWN, "ArrowDown"},
    {KEY_LEFT, "ArrowLeft"}, {KEY_RIGHT, "ArrowRight"},
    {KEY_SYSRQ, "PrintScreen"},
    {KEY_F1, "F1"}, {KEY_F2, "F2"}, {KEY_F3, "F3"}, {KEY_F4, "F4"},
    {KEY_F5, "F5"}, {KEY_F6, "F6"}, {KEY_F7, "F7"}, {KEY_F8, "F8"},
    {KEY_F9, "F9"}, {KEY_F10, "F10"}, {KEY_F11, "F11"}, {KEY_F12, "F12"},
    {KEY_KP7, "Numpad7"}, {KEY_KP8, "Numpad8"}, {KEY_KP9, "Numpad9"},
    {KEY_KP4, "Numpad4"}, {KEY_KP5, "Numpad5"}, {KEY_KP6, "Numpad6"},
    {KEY_KP1, "Numpad1"}, {KEY_KP2, "Numpad2"}, {KEY_KP3, "Numpad3"},
    {KEY_KP0, "Numpad0"},
};

const char* key_name(int code) {
    for (const auto& k : kKeyNames)
        if (k.code == code) return k.name;
    return nullptr;
}

// -------------------------------------------------------------- device lookup
// Capability based: a device exposing KEY_A + KEY_ESC is a keyboard. The
// by-id symlink is not reliable (internal AT keyboards have none, receivers
// expose extra nodes without keys), and uinput nodes must be skipped or the
// daemon can feed its own output back in.
bool is_keyboard(int fd) {
    unsigned long keys[(KEY_MAX / 8 / sizeof(unsigned long)) + 1] = {0};
    if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(keys)), keys) < 0) return false;
    auto has = [&](int code) {
        return (keys[code / (8 * sizeof(unsigned long))] >>
                (code % (8 * sizeof(unsigned long)))) & 1UL;
    };
    return has(KEY_A) && has(KEY_ESC);
}

// -------------------------------------------------------------- config state
struct State {
    ks::Pack pack;
    ks::Mixer mixer;
    std::atomic<bool> audible{false};
    std::atomic<int> volume{70};
    std::atomic<int> triggered{0};
};

State g_state;

std::string read_file(const std::string& path) {
    std::ifstream f(path);
    if (!f) return {};
    std::stringstream ss;
    ss << f.rdbuf();
    return ss.str();
}

void apply_settings(const std::string& path) {
    ks::Settings s = ks::read_settings(read_file(path));
    g_state.audible.store(s.audible());
    g_state.volume.store(s.volume);
}

// ------------------------------------------------------------- audio renderer
// Idle cost must be zero: no ALSA stream is opened until a key is pressed, and
// it is released again after a short linger. The condvar predicate uses an
// atomic counter instead of querying the mixer, so no two mutexes are ever
// nested (trigger_key holds the mixer lock, the renderer holds its own).
class Renderer {
public:
    void start(int rate, int channels) {
        rate_ = rate;
        channels_ = channels;
        thread_ = std::thread([this] { run(); });
    }
    void stop() {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            running_ = false;
        }
        cv_.notify_all();
        if (thread_.joinable()) thread_.join();
    }
    void wake() {
        wakeups_.fetch_add(1, std::memory_order_release);
        cv_.notify_one();
    }

private:
    void run() {
        std::vector<int16_t> buf((size_t)kPeriod * channels_, 0);
        while (true) {
            {
                std::unique_lock<std::mutex> lock(mutex_);
                cv_.wait(lock, [this] {
                    return !running_ || wakeups_.load(std::memory_order_acquire) > 0;
                });
                if (!running_) break;
                // Consume the wakeup here, not after rendering: a key pressed
                // mid-render must not be swallowed by a late store().
                wakeups_.store(0, std::memory_order_release);
            }
            if (!pcm_ && !open_pcm()) {
                // No usable device: drop the work, retry on the next press.
                std::this_thread::sleep_for(std::chrono::milliseconds(500));
                continue;
            }
            // Render until the mixer runs dry, then linger briefly so a fast
            // typist does not pay the ~20 ms stream-open cost per key.
            auto silent_since = std::chrono::steady_clock::time_point{};
            while (g_run) {
                g_state.mixer.render(buf.data(), kPeriod, channels_);
                bool silent = true;
                for (int16_t s : buf)
                    if (s != 0) {
                        silent = false;
                        break;
                    }
                if (!write_period(buf.data())) {
                    close_pcm();
                    break;
                }
                if (silent) {
                    auto now = std::chrono::steady_clock::now();
                    if (silent_since == std::chrono::steady_clock::time_point{})
                        silent_since = now;
                    else if (now - silent_since > std::chrono::milliseconds(kLingerMs))
                        break;
                } else {
                    silent_since = std::chrono::steady_clock::time_point{};
                }
            }
            close_pcm();  // release the PipeWire stream between bursts
            if (!g_run) break;
        }
    }

    bool open_pcm() {
        if (snd_pcm_open(&pcm_, "default", SND_PCM_STREAM_PLAYBACK, 0) < 0) {
            pcm_ = nullptr;
            return false;
        }
        snd_pcm_hw_params_t* hw = nullptr;
        snd_pcm_hw_params_alloca(&hw);
        snd_pcm_hw_params_any(pcm_, hw);
        snd_pcm_hw_params_set_access(pcm_, hw, SND_PCM_ACCESS_RW_INTERLEAVED);
        snd_pcm_hw_params_set_format(pcm_, hw, SND_PCM_FORMAT_S16_LE);
        snd_pcm_hw_params_set_channels(pcm_, hw, (unsigned)channels_);
        unsigned rate = (unsigned)rate_;
        snd_pcm_hw_params_set_rate_near(pcm_, hw, &rate, nullptr);
        snd_pcm_uframes_t period = kPeriod;
        int dir = 0;
        snd_pcm_hw_params_set_period_size_near(pcm_, hw, &period, &dir);
        snd_pcm_uframes_t buffer = period * 4;
        snd_pcm_hw_params_set_buffer_size_near(pcm_, hw, &buffer);
        if (snd_pcm_hw_params(pcm_, hw) < 0) {
            snd_pcm_close(pcm_);
            pcm_ = nullptr;
            return false;
        }
        snd_pcm_prepare(pcm_);
        return true;
    }

    bool write_period(int16_t* data) {
        if (!pcm_) return false;
        snd_pcm_sframes_t n = snd_pcm_writei(pcm_, data, kPeriod);
        if (n < 0) {
            if (snd_pcm_recover(pcm_, (int)n, 1) < 0) return false;
            n = snd_pcm_writei(pcm_, data, kPeriod);
            if (n < 0) return false;
        }
        return true;
    }

    void close_pcm() {
        if (pcm_) {
            snd_pcm_drain(pcm_);
            snd_pcm_close(pcm_);
            pcm_ = nullptr;
        }
    }

    static constexpr int kPeriod = 256;       // 5.33 ms @ 48 kHz
    static constexpr int kLingerMs = 1200;

    snd_pcm_t* pcm_ = nullptr;
    std::thread thread_;
    std::mutex mutex_;
    std::condition_variable cv_;
    std::atomic<int> wakeups_{0};
    bool running_ = true;
    int rate_ = 48000;
    int channels_ = 2;
};

Renderer g_renderer;

void trigger_key(const char* name) {
    g_state.mixer.set_gain((float)g_state.volume.load() / 100.0f * 0.95f);
    if (g_state.mixer.trigger_key(name)) {
        g_state.triggered.fetch_add(1);
        g_renderer.wake();
        if (getenv("KEYSOUND_TRACE")) std::fprintf(stderr, "trigger %s\n", name);
    }
}

// --------------------------------------------------------------- evdev thread
// Devices are tracked incrementally. Rebuilding the whole fd set on a hotplug
// event would close fds with events already queued in the kernel buffer and
// silently drop those keypresses, so only new paths are opened and only dead
// ones (ENODEV) are closed.
class DeviceSet {
public:
    void rescan() {
        DIR* dir = opendir("/dev/input");
        if (!dir) return;
        while (dirent* ent = readdir(dir)) {
            std::string name = ent->d_name;
            if (name.rfind("event", 0) != 0) continue;
            std::string path = "/dev/input/" + name;
            if (fds_.count(path)) continue;
            int fd = open(path.c_str(), O_RDONLY | O_NONBLOCK);
            if (fd < 0) continue;
            char dev_name[256] = "?";
            ioctl(fd, EVIOCGNAME(sizeof(dev_name) - 1), dev_name);
            std::string dn(dev_name);
            bool synthetic = dn.find("uinput") != std::string::npos ||
                             dn.find("Uinput") != std::string::npos;
            if (synthetic || !is_keyboard(fd)) {
                close(fd);
                continue;
            }
            // Some keyboards expose the same keys on more than one event node
            // (e.g. a "Consumer Control" sibling with a full key matrix). Two
            // nodes for one physical board would double-click every press, so
            // keep only the first node per device name.
            if (!names_.insert(dn).second) {
                close(fd);
                continue;
            }
            dev_name_of_[path] = dn;
            fds_.emplace(path, fd);
        }
        closedir(dir);
        // Drop paths that disappeared while we were not looking.
        for (auto it = fds_.begin(); it != fds_.end();) {
            if (access(it->first.c_str(), F_OK) != 0) {
                forget(it->first);
                close(it->second);
                it = fds_.erase(it);
            } else {
                ++it;
            }
        }
    }

    void close_one(const std::string& path) {
        auto it = fds_.find(path);
        if (it == fds_.end()) return;
        forget(path);
        close(it->second);
        fds_.erase(it);
    }

    void close_all() {
        for (auto& p : fds_) close(p.second);
        fds_.clear();
        names_.clear();
        dev_name_of_.clear();
    }

    size_t size() const { return fds_.size(); }
    const std::map<std::string, int>& fds() const { return fds_; }

private:
    void forget(const std::string& path) {
        auto n = dev_name_of_.find(path);
        if (n == dev_name_of_.end()) return;
        // Only release the name if no other open path still claims it.
        std::string name = n->second;
        dev_name_of_.erase(n);
        for (const auto& p : dev_name_of_)
            if (p.second == name) return;
        names_.erase(name);
    }

    std::map<std::string, int> fds_;
    std::set<std::string> names_;              // device names already claimed
    std::map<std::string, std::string> dev_name_of_;  // path -> device name
};

void reader_loop() {
    DeviceSet devices;
    // /dev/input is watched so a hotplugged keyboard is usable immediately;
    // a USB keyboard must not drop the first keypress of the session.
    int hotplug = inotify_init1(IN_NONBLOCK);
    if (hotplug >= 0 && inotify_add_watch(hotplug, "/dev/input",
                                          IN_CREATE | IN_DELETE) < 0) {
        close(hotplug);
        hotplug = -1;
    }
    devices.rescan();
    auto now = std::chrono::steady_clock::now();
    // udev fires IN_CREATE before it chmods the new node, so an open() right
    // from the inotify event fails with EACCES. Scan once shortly after the
    // event instead, and otherwise only every 5 s (add-only: an idle daemon
    // must stay at ~0 % CPU).
    auto next_scan = now + std::chrono::seconds(5);
    int catchup = 0;  // extra fast rescans to ride out the udev permission race

    while (g_run) {
        if (std::chrono::steady_clock::now() >= next_scan) {
            devices.rescan();
            if (catchup > 0) {
                --catchup;
                next_scan = std::chrono::steady_clock::now() + std::chrono::milliseconds(300);
            } else {
                next_scan = std::chrono::steady_clock::now() + std::chrono::seconds(5);
            }
        }

        int max_fd = hotplug;
        fd_set set;
        FD_ZERO(&set);
        if (hotplug >= 0) FD_SET(hotplug, &set);
        for (const auto& p : devices.fds()) {
            FD_SET(p.second, &set);
            if (p.second > max_fd) max_fd = p.second;
        }
        timeval tv{0, 200000};  // 200 ms, so the rescan tick stays responsive
        int active = select(max_fd + 1, &set, nullptr, nullptr, &tv);
        if (active < 0) {
            if (errno == EINTR) continue;
            break;
        }

        std::vector<std::string> dead;
        for (const auto& p : devices.fds()) {
            if (!FD_ISSET(p.second, &set)) continue;
            input_event ev;
            ssize_t n;
            while ((n = read(p.second, &ev, sizeof(ev))) == (ssize_t)sizeof(ev)) {
                if (ev.type != EV_KEY || ev.value != 1) continue;  // press only
                if (!g_state.audible.load()) continue;
                if (const char* name = key_name(ev.code)) trigger_key(name);
            }
            if (n < 0 && errno == ENODEV) dead.push_back(p.first);
        }
        for (const auto& path : dead) devices.close_one(path);

        if (hotplug >= 0 && FD_ISSET(hotplug, &set)) {
            char hb[1024];
            while (read(hotplug, hb, sizeof(hb)) > 0) {
            }
            // Adds only; never drops buffered presses. Retry for ~1.5 s because
            // udev may not have applied the node's ACL yet.
            devices.rescan();
            catchup = 5;
            next_scan = std::chrono::steady_clock::now() + std::chrono::milliseconds(300);
        }
    }

    devices.close_all();
    if (hotplug >= 0) close(hotplug);
}

// ------------------------------------------------------------ settings thread
void poll_settings(const std::string& path) {
    while (g_run) {
        apply_settings(path);
        std::this_thread::sleep_for(std::chrono::seconds(2));
    }
}

void settings_loop(const std::string& path) {
    size_t slash = path.find_last_of('/');
    std::string dir = slash == std::string::npos ? "." : path.substr(0, slash);
    std::string base = slash == std::string::npos ? path : path.substr(slash + 1);
    int fd = inotify_init1(IN_NONBLOCK);
    if (fd < 0 || inotify_add_watch(fd, dir.c_str(),
                                    IN_CLOSE_WRITE | IN_MOVED_TO | IN_MODIFY) < 0) {
        if (fd >= 0) close(fd);
        poll_settings(path);
        return;
    }
    apply_settings(path);
    char buf[4096] __attribute__((aligned(__alignof__(inotify_event))));
    while (g_run) {
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n <= 0) {
            std::this_thread::sleep_for(std::chrono::milliseconds(200));
            continue;
        }
        for (char* p = buf; p < buf + n;) {
            auto* ev = reinterpret_cast<inotify_event*>(p);
            if (ev->len > 0 && base == ev->name) apply_settings(path);
            p += sizeof(inotify_event) + ev->len;
        }
    }
    close(fd);
}

std::string home_or(const char* fallback) {
    const char* home = getenv("HOME");
    return home && *home ? std::string(home) : std::string(fallback);
}

std::string default_settings_path() {
    const char* override = getenv("QS_SETTINGS");
    if (override && *override) return override;
    return home_or("/home") + "/.config/niri/settings.json";
}

}  // namespace

int main(int argc, char** argv) {
    std::string pack_dir =
        home_or("/home") +
        "/.config/niri/bin/quickshell/assets/sounds/keysound/hayyoth";
    std::string settings_path = default_settings_path();
    bool selftest = false, status = false;
    std::string simulate;

    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "--pack" && i + 1 < argc) pack_dir = argv[++i];
        else if (a == "--settings" && i + 1 < argc) settings_path = argv[++i];
        else if (a == "--selftest") selftest = true;
        else if (a == "--status") status = true;
        else if (a == "--simulate" && i + 1 < argc) simulate = argv[++i];
        else {
            std::fprintf(stderr,
                         "usage: %s [--pack DIR] [--settings FILE] "
                         "[--selftest] [--status] [--simulate KeyQ,KeyW]\n",
                         argv[0]);
            return 2;
        }
    }

    std::string err;
    if (!ks::load_pack(pack_dir, g_state.pack, err)) {
        std::fprintf(stderr, "keysound: %s\n", err.c_str());
        return 1;
    }
    g_state.mixer.set_pack(&g_state.pack);
    apply_settings(settings_path);

    if (selftest) {
        DeviceSet probe;
        probe.rescan();
        const size_t dev_count = probe.size();
        probe.close_all();
        const std::string out = "keysound_selftest.wav";
        const int rate = g_state.pack.rate;
        const int ch = g_state.pack.channels;
        const int stride = rate / 5;  // 200 ms per key
        const int total = stride * 5;
        std::vector<int16_t> buf((size_t)total * ch, 0);
        const char* keys[] = {"KeyQ", "Space", "ShiftLeft", "Minus", "KeyZ"};
        g_state.volume.store(90);
        for (int i = 0; i < 5; ++i) {
            trigger_key(keys[i]);
            g_state.mixer.render(buf.data() + (size_t)i * stride * ch, stride, ch);
        }
        bool ok = ks::write_wav(out, buf.data(), total, ch, rate);
        std::printf(
            "selftest: pack=%s samples=%zu keys=%zu audible=%d volume=%d devices=%zu "
            "wav=%s\n",
            g_state.pack.dir.c_str(), g_state.pack.samples.size(),
            g_state.pack.key_to_sample.size(), (int)g_state.audible.load(),
            g_state.volume.load(), dev_count, ok ? out.c_str() : "FAILED");
        return ok ? 0 : 1;
    }

    if (status) {
        std::printf(
            "{\"pack\":\"%s\",\"samples\":%zu,\"keys\":%zu,\"audible\":%s,"
            "\"volume\":%d,\"triggered\":%d,\"voices\":%d}\n",
            g_state.pack.dir.c_str(), g_state.pack.samples.size(),
            g_state.pack.key_to_sample.size(),
            g_state.audible.load() ? "true" : "false", g_state.volume.load(),
            g_state.triggered.load(), g_state.mixer.active_voices());
        return 0;
    }

    if (!simulate.empty()) {
        g_state.audible.store(true);
        g_renderer.start(g_state.pack.rate, g_state.pack.channels);
        std::stringstream ss(simulate);
        std::string token;
        int count = 0;
        while (std::getline(ss, token, ',')) {
            trigger_key(token.c_str());
            ++count;
            std::this_thread::sleep_for(std::chrono::milliseconds(250));
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(900));
        g_renderer.stop();
        std::printf("simulated %d key(s)\n", count);
        return 0;
    }

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);

    size_t dev_count = 0;
    {
        DeviceSet probe;
        probe.rescan();
        dev_count = probe.size();
        probe.close_all();
    }

    g_renderer.start(g_state.pack.rate, g_state.pack.channels);
    std::thread reader(reader_loop);
    std::thread settings([&] { settings_loop(settings_path); });

    std::fprintf(stderr,
                 "keysound: pack=%s keys=%zu audible=%d volume=%d rate=%d ch=%d "
                 "devices=%zu\n",
                 g_state.pack.dir.c_str(), g_state.pack.key_to_sample.size(),
                 (int)g_state.audible.load(), g_state.volume.load(),
                 g_state.pack.rate, g_state.pack.channels, dev_count);

    while (g_run) std::this_thread::sleep_for(std::chrono::milliseconds(200));

    reader.join();
    settings.join();
    g_renderer.stop();
    return 0;
}
