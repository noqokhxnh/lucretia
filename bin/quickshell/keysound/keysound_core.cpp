#include "keysound_core.hpp"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <fstream>
#include <sstream>

namespace ks {

namespace {

uint32_t rd32(const unsigned char* p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}
uint16_t rd16(const unsigned char* p) { return (uint16_t)(p[0] | (p[1] << 8)); }

void wr32(std::ofstream& f, uint32_t v) {
    unsigned char b[4] = {(unsigned char)(v & 0xff), (unsigned char)((v >> 8) & 0xff),
                          (unsigned char)((v >> 16) & 0xff),
                          (unsigned char)((v >> 24) & 0xff)};
    f.write((char*)b, 4);
}
void wr16(std::ofstream& f, uint16_t v) {
    unsigned char b[2] = {(unsigned char)(v & 0xff), (unsigned char)((v >> 8) & 0xff)};
    f.write((char*)b, 2);
}

// tanh-style soft knee below the ceiling, transparent when far from it.
// Hard-clamping the sum would fold the waveform and click audibly; this only
// compresses the last few dB, so 12 overlapping voices stay clean.
inline float soft_limit(float x, float ceiling) {
    const float a = std::fabs(x);
    if (a <= ceiling * 0.667f) return x;
    const float head = ceiling - ceiling * 0.667f;
    const float over = a - ceiling * 0.667f;
    const float shaped = ceiling * 0.667f + head * std::tanh(over / head);
    return x < 0 ? -shaped : shaped;
}

}  // namespace

Settings read_settings(const std::string& json_text) {
    Settings s;
    try {
        auto j = nlohmann::json::parse(json_text);
        if (j.contains("general") && j["general"].is_object()) {
            const auto& g = j["general"];
            if (g.contains("keySound") && g["keySound"].is_boolean())
                s.key_sound = g["keySound"].get<bool>();
            if (g.contains("mouseSound") && g["mouseSound"].is_boolean())
                s.mouse_sound = g["mouseSound"].get<bool>();
            if (g.contains("keySoundVolume") && g["keySoundVolume"].is_number())
                s.volume = std::clamp(g["keySoundVolume"].get<int>(), 0, 100);
        }
    } catch (...) {
        // Malformed / half-written file: stay silent instead of crashing.
        return Settings{};
    }
    return s;
}

bool read_wav(const std::string& path, Sample& out, std::string& err) {
    std::ifstream f(path, std::ios::binary);
    if (!f) {
        err = "cannot open " + path;
        return false;
    }
    std::vector<unsigned char> buf((std::istreambuf_iterator<char>(f)),
                                   std::istreambuf_iterator<char>());
    if (buf.size() < 44 || std::memcmp(buf.data(), "RIFF", 4) != 0 ||
        std::memcmp(buf.data() + 8, "WAVE", 4) != 0) {
        err = "not a RIFF/WAVE file: " + path;
        return false;
    }
    size_t pos = 12;
    int channels = 0, rate = 0, bits = 0, fmt = 0;
    const unsigned char* data = nullptr;
    size_t data_size = 0;
    while (pos + 8 <= buf.size()) {
        const char* id = (const char*)buf.data() + pos;
        uint32_t size = rd32(buf.data() + pos + 4);
        size_t body = pos + 8;
        if (body + size > buf.size()) size = (uint32_t)(buf.size() - body);
        if (std::memcmp(id, "fmt ", 4) == 0 && size >= 16) {
            fmt = rd16(buf.data() + body);
            channels = rd16(buf.data() + body + 2);
            rate = (int)rd32(buf.data() + body + 4);
            bits = rd16(buf.data() + body + 14);
        } else if (std::memcmp(id, "data", 4) == 0) {
            data = buf.data() + body;
            data_size = size;
        }
        pos = body + size + (size & 1);
    }
    if (fmt != 1 || bits != 16 || channels < 1 || rate <= 0 || data == nullptr) {
        err = "unsupported WAV (need PCM s16le): " + path;
        return false;
    }
    out.channels = channels;
    out.rate = rate;
    out.pcm.resize(data_size / 2);
    std::memcpy(out.pcm.data(), data, out.pcm.size() * 2);
    return true;
}

bool write_wav(const std::string& path, const int16_t* pcm, size_t frames,
               int channels, int rate) {
    std::ofstream f(path, std::ios::binary);
    if (!f) return false;
    const uint32_t data_bytes = (uint32_t)(frames * channels * 2);
    f.write("RIFF", 4);
    wr32(f, 36 + data_bytes);
    f.write("WAVE", 4);
    f.write("fmt ", 4);
    wr32(f, 16);
    wr16(f, 1);                            // PCM
    wr16(f, (uint16_t)channels);
    wr32(f, (uint32_t)rate);
    wr32(f, (uint32_t)(rate * channels * 2));  // byte rate
    wr16(f, (uint16_t)(channels * 2));         // block align
    wr16(f, 16);                               // bits
    f.write("data", 4);
    wr32(f, data_bytes);
    f.write((const char*)pcm, data_bytes);
    return true;
}

bool load_pack(const std::string& dir, Pack& out, std::string& err) {
    std::ifstream mf(dir + "/manifest.json");
    if (!mf) {
        err = "missing " + dir + "/manifest.json";
        return false;
    }
    nlohmann::json m;
    try {
        mf >> m;
    } catch (const std::exception& e) {
        err = std::string("manifest.json parse error: ") + e.what();
        return false;
    }
    out.dir = dir;
    out.rate = m.value("rate", 48000);
    out.channels = m.value("channels", 2);
    out.fallback = m.value("fallback", 0);
    if (!m.contains("samples") || !m["samples"].is_array() || m["samples"].empty()) {
        err = "manifest.json has no samples[]";
        return false;
    }
    for (const auto& s : m["samples"]) {
        Sample sample;
        std::string name = s.get<std::string>();
        if (!read_wav(dir + "/" + name, sample, err)) return false;
        out.samples.push_back(std::move(sample));
    }
    if (m.contains("map") && m["map"].is_object()) {
        for (auto it = m["map"].begin(); it != m["map"].end(); ++it) {
            int idx = it.value().get<int>();
            if (idx >= 0 && idx < (int)out.samples.size())
                out.key_to_sample[it.key()] = idx;
        }
    }
    if (out.key_to_sample.empty()) {
        err = "manifest.json map{} is empty";
        return false;
    }
    return true;
}

void Mixer::set_pack(const Pack* p) {
    std::lock_guard<std::mutex> lock(mutex_);
    pack_ = p;
}

void Mixer::set_gain(float g) {
    std::lock_guard<std::mutex> lock(mutex_);
    gain_ = std::clamp(g, 0.0f, 2.0f);
}

bool Mixer::trigger(int sample_index) {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!pack_ || sample_index < 0 || sample_index >= (int)pack_->samples.size())
        return false;
    if (pack_->samples[sample_index].empty()) return false;
    if ((int)voices_.size() >= kMaxVoices) voices_.erase(voices_.begin());
    voices_.push_back(Voice{pack_, sample_index, 0});
    return true;
}

bool Mixer::trigger_from(const Pack* p, const std::string& key) {
    if (!p) return false;
    auto it = p->key_to_sample.find(key);
    int index = (it != p->key_to_sample.end()) ? it->second : p->fallback;
    std::lock_guard<std::mutex> lock(mutex_);
    if (index < 0 || index >= (int)p->samples.size()) return false;
    if (p->samples[index].empty()) return false;
    if ((int)voices_.size() >= kMaxVoices) voices_.erase(voices_.begin());
    voices_.push_back(Voice{p, index, 0});
    return true;
}

bool Mixer::trigger_key(const std::string& key) {
    if (!pack_) return false;
    auto it = pack_->key_to_sample.find(key);
    if (it != pack_->key_to_sample.end()) return trigger(it->second);
    if (pack_->fallback >= 0 && pack_->fallback < (int)pack_->samples.size())
        return trigger(pack_->fallback);
    return false;
}

void Mixer::clear() {
    std::lock_guard<std::mutex> lock(mutex_);
    voices_.clear();
}

void fade_in(int16_t* pcm, size_t frames, int channels, int fade) {
    if (fade <= 0 || channels <= 0) return;
    size_t n = std::min<size_t>((size_t)fade, frames);
    for (size_t i = 0; i < n; ++i) {
        // Equal-power-ish ramp; a linear ramp on a transient already clicks.
        float g = std::sqrt((float)i / (float)n);
        for (int c = 0; c < channels; ++c)
            pcm[i * channels + c] = (int16_t)std::lround(pcm[i * channels + c] * g);
    }
}

int Mixer::active_voices() const {
    std::lock_guard<std::mutex> lock(mutex_);
    return (int)voices_.size();
}

void Mixer::render(int16_t* out, int frames, int out_channels) {
    std::lock_guard<std::mutex> lock(mutex_);
    std::memset(out, 0, (size_t)frames * out_channels * sizeof(int16_t));
    // Voices own their pack, so the default pack being unset must NOT silence
    // them: the daemon triggers from explicit packs and never calls set_pack().
    if (voices_.empty()) return;
    const float g = gain_;
    // Mix in float and soft-limit, never hard-clamp per voice. Summing 12
    // voices at 0.95 gain with clips normalised to -1 dBFS overflows int16,
    // and a hard clamp there produces audible crackle on fast typing.
    constexpr float kCeiling = 0.97f * 32767.0f;
    for (auto& v : voices_) {
        const Sample& s = v.pack->samples[v.sample];
        for (int i = 0; i < frames && v.pos < s.frames(); ++i) {
            for (int c = 0; c < out_channels; ++c) {
                int sc = c < s.channels ? c : s.channels - 1;
                float acc = (float)out[(size_t)i * out_channels + c] +
                            (float)s.pcm[v.pos * s.channels + sc] * g;
                out[(size_t)i * out_channels + c] = (int16_t)soft_limit(acc, kCeiling);
            }
            ++v.pos;
        }
    }
    voices_.erase(std::remove_if(voices_.begin(), voices_.end(),
                                 [](const Voice& v) {
                                     return v.pos >= v.pack->samples[v.sample].frames();
                                 }),
                  voices_.end());
}

}  // namespace ks
