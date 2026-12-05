#pragma once
// keysound_core.hpp — pack loading, WAV I/O, mixing, settings parsing.
// Deliberately free of evdev/ALSA so it can be unit-tested standalone.

#include <cstddef>
#include <cstdint>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace ks {

// ---------------------------------------------------------------- settings
struct Settings {
    bool key_sound = false;   // general.keySound
    int volume = 70;          // general.keySoundVolume, 0..100  (applies to both)
    bool mouse_sound = false; // general.mouseSound
    bool audible_keys() const { return key_sound && volume > 0; }
    bool audible_mouse() const { return mouse_sound && volume > 0; }
};

// Never throws. Unparsable / mid-write JSON yields defaults (sound off).
Settings read_settings(const std::string& json_text);

// ------------------------------------------------------------------ samples
struct Sample {
    std::vector<int16_t> pcm;  // interleaved
    int channels = 2;
    int rate = 48000;
    size_t frames() const { return channels > 0 ? pcm.size() / channels : 0; }
    bool empty() const { return pcm.empty(); }
};

struct Pack {
    std::string dir;
    std::vector<Sample> samples;
    std::unordered_map<std::string, int> key_to_sample;  // "KeyQ" -> sample index
    int fallback = 0;  // sample index used for unmapped keys
    int rate = 48000;
    int channels = 2;
};

// Keyboard and mouse are separate packs: same loader, different event names.
struct Packs {
    Pack keyboard;  // KeyA..F12, Space, Escape
    Pack mouse;     // MouseLeft, MouseRight, MouseMiddle, MouseSide...
    bool any = false;
};

// Reads <dir>/manifest.json plus every WAV it lists.
bool load_pack(const std::string& dir, Pack& out, std::string& err);

// 16-bit PCM RIFF/WAVE, little endian.
bool read_wav(const std::string& path, Sample& out, std::string& err);
bool write_wav(const std::string& path, const int16_t* pcm, size_t frames,
               int channels, int rate);

// ------------------------------------------------------------------- mixer
class Mixer {
public:
    static constexpr int kMaxVoices = 12;

    // Default pack, used by trigger()/trigger_key().
    void set_pack(const Pack* p);
    void set_gain(float g);          // linear, clamped 0.0 .. 2.0
    bool trigger(int sample_index);  // false when index invalid / pack unset
    bool trigger_key(const std::string& key);  // falls back to Pack::fallback
    // Trigger from an explicit pack, so keyboard and mouse clips can play at
    // the same time without swapping the default pack under the renderer.
    bool trigger_from(const Pack* p, const std::string& key);
    void clear();
    int active_voices() const;
    // Overwrites `out` (frames * out_channels int16) with the mixed voices.
    void render(int16_t* out, int frames, int out_channels);

private:
    struct Voice {
        const Pack* pack;
        int sample;
        size_t pos;
    };
    std::vector<Voice> voices_;
    const Pack* pack_ = nullptr;
    float gain_ = 0.95f;
    mutable std::mutex mutex_;
};

// Fades in over `frames` frames so a mid-click retrigger never steps the
// waveform (a hard jump is a broadband click, i.e. audible distortion).
void fade_in(int16_t* pcm, size_t frames, int channels, int fade);

}  // namespace ks
