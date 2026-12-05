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
enum class DevKind { None, Keyboard, Pointer };

// Capability based: a device exposing KEY_A + KEY_ESC is a keyboard, one with
// BTN_LEFT is a pointer. The by-id symlink is not reliable (internal AT
// keyboards have none, receivers expose extra nodes without keys), and uinput
// nodes must be skipped or the daemon can feed its own output back in.
DevKind classify(int fd) {
    unsigned long keys[(KEY_MAX / 8 / sizeof(unsigned long)) + 1] = {0};
    if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(keys)), keys) < 0) return DevKind::None;
    auto has = [&](int code) {
        return (keys[code / (8 * sizeof(unsigned long))] >>
                (code % (8 * sizeof(unsigned long)))) & 1UL;
    };
    if (has(KEY_A) && has(KEY_ESC)) return DevKind::Keyboard;
    if (has(BTN_LEFT)) return DevKind::Pointer;
    return DevKind::None;
}

// Identity of the physical device behind an event node, for dedupe. Two event
// nodes must be told apart ("YICHIP Receiver" keyboard vs its Mouse sibling)
// yet two nodes of ONE device must collapse (an i2c touchpad exposes separate
// Motion and Buttons nodes). The HID device path ends in "input/inputN", which
// differs per node, so trim it to the HID instance; a receiver's keyboard and
// mouse have different interfaces (:1.0 vs :1.1) and stay distinct. Falls back
// to vendor:product only when sysfs is unavailable — never to the device name,
// because a receiver's two siblings often share one.
std::string device_identity(const std::string& event_name) {
    // Resolve first: /sys/class/input/eventN/device is a RELATIVE symlink
    // ("../../input2"), which would otherwise collapse every device to "../..".
    std::string link = "/sys/class/input/" + event_name + "/device";
    char buf[PATH_MAX];
    if (!realpath(link.c_str(), buf)) return {};
    std::string id(buf);
    // Trim the trailing "input/inputN": it differs per node of the same device.
    size_t slash = id.find_last_of('/');
    if (slash != std::string::npos && id.compare(slash + 1, 5, "input") == 0)
        id = id.substr(0, slash);
    return id;
}

// -------------------------------------------------------------- config state
struct State {
    ks::Pack pack;   // keyboard
    ks::Pack mouse;  // pointer
    ks::Mixer mixer;
    std::atomic<bool> audible_keys{false};
    std::atomic<bool> audible_mouse{false};
    std::atomic<int> volume{70};
    std::atomic<int> triggered{0};
    std::atomic<int> last_click_ms{0};  // debounce for pointer buttons
    bool has_keys = false;    // keyboard pack loaded
    bool has_mouse = false;   // mouse pack loaded
};

State g_state;

int now_ms() {
    using namespace std::chrono;
    return (int)duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
}

std::string read_file(const std::string& path) {
    std::ifstream f(path);
    if (!f) return {};
    std::stringstream ss;
    ss << f.rdbuf();
    return ss.str();
}

void apply_settings(const std::string& path) {
    ks::Settings s = ks::read_settings(read_file(path));
    g_state.audible_keys.store(s.audible_keys());
    g_state.audible_mouse.store(s.audible_mouse());
    g_state.volume.store(s.volume);
}

// Mouse button -> Mechvibes-style event name. Only the primary buttons make a
// sound; wheel ticks are left alone because scrolling already feels continuous
// and a click per notch is fatiguing.
const char* mouse_button_name(int code) {
    switch (code) {
        case BTN_LEFT: return "MouseLeft";
        case BTN_RIGHT: return "MouseRight";
        case BTN_MIDDLE: return "MouseMiddle";
        case BTN_SIDE: return "MouseSide";
        case BTN_EXTRA: return "MouseExtra";
        default: return nullptr;
    }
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

void set_gain_from_volume() {
    g_state.mixer.set_gain((float)g_state.volume.load() / 100.0f * 0.95f);
}

void trigger_key(const char* name) {
    if (!g_state.has_keys) return;
    set_gain_from_volume();
    if (g_state.mixer.trigger_from(&g_state.pack, name)) {
        g_state.triggered.fetch_add(1);
        g_renderer.wake();
        if (getenv("KEYSOUND_TRACE")) std::fprintf(stderr, "trigger %s\n", name);
    }
}

// Pointer clicks repeat far faster than keys (double-click, drag-starts), and a
// retrigger while the previous click is still ringing sounds like a stutter.
// 35 ms is below the fastest human double-click but above the ~25 ms a hardware
// switch bounces at.
constexpr int kMouseDebounceMs = 35;

void trigger_mouse(const char* name) {
    if (!g_state.has_mouse) return;
    int now = now_ms();
    int last = g_state.last_click_ms.load();
    if (now - last < kMouseDebounceMs) return;
    g_state.last_click_ms.store(now);
    set_gain_from_volume();
    if (g_state.mixer.trigger_from(&g_state.mouse, name)) {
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
            DevKind kind = synthetic ? DevKind::None : classify(fd);
            if (kind == DevKind::None) {
                close(fd);
                continue;
            }
            // One physical device can expose several event nodes (an i2c
            // touchpad has separate Motion and Buttons nodes; some boards
            // expose a full key matrix on a "Consumer Control" sibling). Two
            // open nodes for one device would click twice per press, so keep
            // only the first node per sysfs identity. Keyboards and pointers
            // are namespaced apart because a receiver's keyboard and mouse
            // siblings share a vendor:product and often a name.
            std::string ident = device_identity(name);
            if (ident.empty()) ident = dn;  // sysfs unavailable
            ident = (kind == DevKind::Keyboard ? "k:" : "p:") + ident;
            if (!idents_.insert(ident).second) {
                close(fd);
                continue;
            }
            ident_of_[path] = ident;
            kinds_[path] = kind;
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
        idents_.clear();
        ident_of_.clear();
        kinds_.clear();
    }

    size_t size() const { return fds_.size(); }
    size_t count(DevKind k) const {
        size_t n = 0;
        for (const auto& p : kinds_)
            if (p.second == k) ++n;
        return n;
    }
    const std::map<std::string, int>& fds() const { return fds_; }
    DevKind kind_of(const std::string& path) const {
        auto it = kinds_.find(path);
        return it == kinds_.end() ? DevKind::None : it->second;
    }

private:
    void forget(const std::string& path) {
        auto n = ident_of_.find(path);
        if (n == ident_of_.end()) return;
        // Only release the identity if no other open path still claims it.
        std::string id = n->second;
        ident_of_.erase(n);
        kinds_.erase(path);
        for (const auto& p : ident_of_)
            if (p.second == id) return;
        idents_.erase(id);
    }

    std::map<std::string, int> fds_;
    std::map<std::string, std::string> ident_of_;  // path -> sysfs identity
    std::map<std::string, DevKind> kinds_;         // path -> kind
    std::set<std::string> idents_;  // identities already claimed (kind-prefixed)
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
        // A pointer delivers EV_REL at up to 1 kHz. Watching it while mouse
        // sounds are off would burn ~4% of a core draining motion we discard,
        // so pointers are only subscribed while the feature is enabled.
        const bool want_mouse = g_state.audible_mouse.load();
        for (const auto& p : devices.fds()) {
            if (!want_mouse && devices.kind_of(p.first) == DevKind::Pointer)
                continue;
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
            DevKind kind = devices.kind_of(p.first);
            input_event ev;
            ssize_t n;
            // Bounded batch: a 1 kHz pointer would otherwise let this loop run
            // unbounded inside one select() slice and delay the rescan tick.
            int budget = 256;
            while (budget-- > 0 &&
                   (n = read(p.second, &ev, sizeof(ev))) == (ssize_t)sizeof(ev)) {
                if (ev.type != EV_KEY || ev.value != 1) continue;  // press only
                if (kind == DevKind::Keyboard) {
                    if (!g_state.audible_keys.load()) continue;
                    if (const char* name = key_name(ev.code)) trigger_key(name);
                } else if (kind == DevKind::Pointer) {
                    if (!g_state.audible_mouse.load()) continue;
                    if (const char* name = mouse_button_name(ev.code))
                        trigger_mouse(name);
                }
            }
            if (budget < 0) n = 0;  // budget exhausted, not EOF/error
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
    const std::string sounds =
        home_or("/home") + "/.config/niri/bin/quickshell/assets/sounds/keysound/";
    std::string pack_dir = sounds + "hayyoth";
    std::string mouse_dir = sounds + "hayyoth-mouse";
    std::string settings_path = default_settings_path();
    bool selftest = false, status = false;
    std::string simulate;

    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        if (a == "--pack" && i + 1 < argc) pack_dir = argv[++i];
        else if (a == "--mouse-pack" && i + 1 < argc) mouse_dir = argv[++i];
        else if (a == "--settings" && i + 1 < argc) settings_path = argv[++i];
        else if (a == "--selftest") selftest = true;
        else if (a == "--status") status = true;
        else if (a == "--simulate" && i + 1 < argc) simulate = argv[++i];
        else {
            std::fprintf(stderr,
                         "usage: %s [--pack DIR] [--mouse-pack DIR] "
                         "[--settings FILE] [--selftest] [--status] "
                         "[--simulate KeyQ,MouseLeft]\n",
                         argv[0]);
            return 2;
        }
    }

    std::string err;
    // Either pack missing is not fatal: the feature degrades to whatever is
    // installed instead of refusing to start.
    g_state.has_keys = ks::load_pack(pack_dir, g_state.pack, err);
    if (!g_state.has_keys) {
        std::fprintf(stderr, "keysound: keyboard pack: %s\n", err.c_str());
        err.clear();
    }
    g_state.has_mouse = ks::load_pack(mouse_dir, g_state.mouse, err);
    if (!g_state.has_mouse) {
        std::fprintf(stderr, "keysound: mouse pack: %s\n", err.c_str());
        err.clear();
    }
    if (!g_state.has_keys && !g_state.has_mouse) {
        std::fprintf(stderr, "keysound: no usable sound pack, exiting\n");
        return 1;
    }
    apply_settings(settings_path);

    if (selftest) {
        DeviceSet probe;
        probe.rescan();
        const size_t dev_count = probe.size();
        const size_t kb_count = probe.count(DevKind::Keyboard);
        const size_t pt_count = probe.count(DevKind::Pointer);
        probe.close_all();
        const std::string out = "keysound_selftest.wav";
        const ks::Pack& base = g_state.has_keys ? g_state.pack : g_state.mouse;
        const int rate = base.rate;
        const int ch = base.channels;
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
            "selftest: keyboard=%s(%zu keys) mouse=%s(%zu keys) audible k/m=%d/%d "
            "volume=%d devices=%zu (kb=%zu ptr=%zu) wav=%s\n",
            g_state.has_keys ? "yes" : "no", g_state.pack.key_to_sample.size(),
            g_state.has_mouse ? "yes" : "no", g_state.mouse.key_to_sample.size(),
            (int)g_state.audible_keys.load(), (int)g_state.audible_mouse.load(),
            g_state.volume.load(), dev_count, kb_count, pt_count,
            ok ? out.c_str() : "FAILED");
        return ok ? 0 : 1;
    }

    if (status) {
        std::printf(
            "{\"keyboard\":{\"loaded\":%s,\"keys\":%zu},\"mouse\":{\"loaded\":%s,"
            "\"keys\":%zu},\"audible\":{\"keys\":%s,\"mouse\":%s},\"volume\":%d,"
            "\"triggered\":%d,\"voices\":%d}\n",
            g_state.has_keys ? "true" : "false",
            g_state.pack.key_to_sample.size(),
            g_state.has_mouse ? "true" : "false",
            g_state.mouse.key_to_sample.size(),
            g_state.audible_keys.load() ? "true" : "false",
            g_state.audible_mouse.load() ? "true" : "false",
            g_state.volume.load(), g_state.triggered.load(),
            g_state.mixer.active_voices());
        return 0;
    }

    if (!simulate.empty()) {
        g_state.audible_keys.store(true);
        g_state.audible_mouse.store(true);
        const ks::Pack& base = g_state.has_keys ? g_state.pack : g_state.mouse;
        g_renderer.start(base.rate, base.channels);
        std::stringstream ss(simulate);
        std::string token;
        int count = 0;
        while (std::getline(ss, token, ',')) {
            g_renderer.wake();
            // Names starting with "Mouse" go to the pointer pack, so a single
            // --simulate run can exercise both.
            if (token.rfind("Mouse", 0) == 0) trigger_mouse(token.c_str());
            else trigger_key(token.c_str());
            ++count;
            std::this_thread::sleep_for(std::chrono::milliseconds(250));
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(900));
        g_renderer.stop();
        std::printf("simulated %d sound(s)\n", count);
        return 0;
    }

    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);

    size_t dev_count = 0, kb_count = 0, pt_count = 0;
    {
        DeviceSet probe;
        probe.rescan();
        dev_count = probe.size();
        kb_count = probe.count(DevKind::Keyboard);
        pt_count = probe.count(DevKind::Pointer);
        probe.close_all();
    }

    const ks::Pack& base = g_state.has_keys ? g_state.pack : g_state.mouse;
    g_renderer.start(base.rate, base.channels);
    std::thread reader(reader_loop);
    std::thread settings([&] { settings_loop(settings_path); });

    std::fprintf(stderr,
                 "keysound: keyboard=%s keys=%zu mouse=%s clicks=%zu audible k/m=%d/%d "
                 "volume=%d rate=%d ch=%d devices=%zu (kb=%zu ptr=%zu)\n",
                 g_state.has_keys ? "yes" : "no", g_state.pack.key_to_sample.size(),
                 g_state.has_mouse ? "yes" : "no", g_state.mouse.key_to_sample.size(),
                 (int)g_state.audible_keys.load(), (int)g_state.audible_mouse.load(),
                 g_state.volume.load(), base.rate, base.channels, dev_count,
                 kb_count, pt_count);

    while (g_run) std::this_thread::sleep_for(std::chrono::milliseconds(200));

    reader.join();
    settings.join();
    g_renderer.stop();
    return 0;
}
