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
    bool key_sound = false;  // general.keySound
    int volume = 70;         // general.keySoundVolume, 0..100
    bool audible() const { return key_sound && volume > 0; }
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

    void set_pack(const Pack* p);
    void set_gain(float g);          // linear, clamped 0.0 .. 2.0
    bool trigger(int sample_index);  // false when index invalid / pack unset
    bool trigger_key(const std::string& key);  // falls back to Pack::fallback
    void clear();
    int active_voices() const;
    // Overwrites `out` (frames * out_channels int16) with the mixed voices.
    void render(int16_t* out, int frames, int out_channels);

private:
    struct Voice {
        int sample;
        size_t pos;
    };
    std::vector<Voice> voices_;
    const Pack* pack_ = nullptr;
    float gain_ = 0.95f;
    mutable std::mutex mutex_;
};

}  // namespace ks
