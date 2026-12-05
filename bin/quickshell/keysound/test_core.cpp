// test_core.cpp — dependency-free checks for keysound_core (exit 0 = pass).
#include "keysound_core.hpp"

#include <cstdio>
#include <cstdlib>
#include <string>

static int failures = 0;
#define CHECK(cond)                                                     \
    do {                                                                \
        if (!(cond)) {                                                  \
            std::printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); \
            ++failures;                                                 \
        }                                                               \
    } while (0)

int main(int argc, char** argv) {
    const std::string dir = argc > 1 ? argv[1] : ".";
    const std::string tmp = dir + "/test_out";

    // 1. settings parsing
    {
        ks::Settings on = ks::read_settings(R"({"general":{"keySound":true,"keySoundVolume":55}})");
        CHECK(on.key_sound && on.audible_keys() && on.volume == 55);
        CHECK(!on.audible_mouse());  // independent of the keyboard flag
        ks::Settings off = ks::read_settings(R"({"general":{"keySound":false}})");
        CHECK(!off.key_sound && !off.audible_keys());
        ks::Settings zero = ks::read_settings(R"({"general":{"keySound":true,"keySoundVolume":0}})");
        CHECK(zero.key_sound && !zero.audible_keys());  // volume 0 == silent
        ks::Settings clamped = ks::read_settings(R"({"general":{"keySoundVolume":900}})");
        CHECK(clamped.volume == 100);

        // Mouse is its own flag but shares the volume.
        ks::Settings mouse = ks::read_settings(
            R"({"general":{"mouseSound":true,"keySound":false,"keySoundVolume":40}})");
        CHECK(mouse.mouse_sound && mouse.audible_mouse());
        CHECK(!mouse.key_sound && !mouse.audible_keys());
        ks::Settings mouse_muted = ks::read_settings(
            R"({"general":{"mouseSound":true,"keySoundVolume":0}})");
        CHECK(mouse_muted.mouse_sound && !mouse_muted.audible_mouse());

        ks::Settings bad = ks::read_settings("{not json");
        CHECK(!bad.key_sound && !bad.audible_keys());   // default off, no throw
        ks::Settings empty = ks::read_settings("{}");
        CHECK(!empty.key_sound && !empty.mouse_sound);
    }

    // 2. wav round trip
    {
        std::vector<int16_t> src(200 * 2);
        for (size_t i = 0; i < src.size(); ++i) src[i] = (int16_t)(i * 37 - 3000);
        CHECK(ks::write_wav(tmp + ".wav", src.data(), 200, 2, 48000));
        ks::Sample back;
        std::string err;
        CHECK(ks::read_wav(tmp + ".wav", back, err));
        CHECK(back.channels == 2 && back.rate == 48000 && back.frames() == 200);
        CHECK(back.pcm == src);
    }

    // 3. pack load + mixer
    {
        ks::Pack pack;
        std::string err;
        CHECK(ks::load_pack(dir, pack, err));
        if (!err.empty()) std::printf("  pack error: %s\n", err.c_str());
        CHECK(pack.samples.size() == 4);
        CHECK(pack.key_to_sample.count("KeyQ") == 1);
        // Slice order follows config.json's first-seen order: the 46 letter keys
        // use clip 0, Space/arrows use clip 1, punctuation clip 2, modifiers 3.
        CHECK(pack.key_to_sample.at("KeyQ") == 0);
        CHECK(pack.key_to_sample.at("Space") == 1);
        CHECK(pack.key_to_sample.at("Escape") == 3);

        ks::Mixer mix;
        mix.set_pack(&pack);
        mix.set_gain(1.0f);
        CHECK(!mix.trigger(99));         // out of range
        CHECK(mix.trigger(pack.key_to_sample.at("KeyQ")));
        CHECK(mix.active_voices() == 1);

        std::vector<int16_t> out(2048 * 2);
        mix.render(out.data(), 2048, 2);
        long energy = 0;
        for (int16_t s : out) energy += std::abs((int)s);
        CHECK(energy > 0);               // clip 0 is not silent

        // voice finishes and is reaped
        std::vector<int16_t> big(pack.samples[0].frames() * 2);
        mix.render(big.data(), (int)pack.samples[0].frames(), 2);
        CHECK(mix.active_voices() == 0);

        // Unmapped keys still click via fallback: every physical key should make
        // a sound, including NumpadEnter and keys a pack never defined.
        CHECK(mix.trigger_key("NumpadEnter"));
        CHECK(mix.trigger_key("KeyQ"));
        CHECK(mix.trigger_key("a key the pack has never heard of"));

        // fallback = -1 disables that, for packs that want strict mapping
        {
            ks::Pack strict = pack;
            strict.fallback = -1;
            ks::Mixer strict_mix;
            strict_mix.set_pack(&strict);
            CHECK(!strict_mix.trigger_key("no such key"));
            CHECK(strict_mix.trigger_key("KeyQ"));
        }

        // voice cap
        for (int i = 0; i < 50; ++i) mix.trigger(0);
        CHECK(mix.active_voices() == ks::Mixer::kMaxVoices);

        // No hard clipping at the voice cap with full gain: a fast typist
        // overlapping kMaxVoices clips must not crackle.
        {
            ks::Mixer loud;
            loud.set_pack(&pack);
            loud.set_gain(0.95f);
            for (int i = 0; i < ks::Mixer::kMaxVoices; ++i) loud.trigger(0);
            std::vector<int16_t> buf(1200 * 2);
            int peak = 0, clipped = 0;
            for (int blk = 0; blk < 40; ++blk) {
                loud.render(buf.data(), 1200, 2);
                for (int16_t s : buf) {
                    int a = std::abs((int)s);
                    if (a > peak) peak = a;
                    if (a >= 32767) ++clipped;
                }
            }
            CHECK(clipped == 0);
            CHECK(peak < 32767);
        }

        // A voice must render even when no default pack is set: the daemon
        // only ever triggers via trigger_from(), so set_pack() is never called.
        // Regression: render() used to bail on a null default pack and emit
        // silence, which made every click inaudible.
        {
            ks::Mixer no_default;
            no_default.set_gain(0.95f);
            CHECK(no_default.trigger_from(&pack, "KeyQ"));
            std::vector<int16_t> buf(1200 * 2, 0);
            long energy = 0;
            for (int blk = 0; blk < 3; ++blk) {
                no_default.render(buf.data(), 1200, 2);
                for (int16_t s : buf) energy += std::abs((int)s);
            }
            CHECK(energy > 0);
        }

        // Two packs mix concurrently: a click must not cut off a key still
        // ringing (that was the reason voices own their pack).
        {
            ks::Pack mouse_pack;
            std::string merr;
            const std::string mdir = dir + "-mouse";
            if (ks::load_pack(mdir, mouse_pack, merr)) {
                ks::Mixer both;
                both.set_pack(&pack);
                both.set_gain(0.95f);
                CHECK(both.trigger_from(&pack, "KeyQ"));
                CHECK(both.trigger_from(&mouse_pack, "MouseLeft"));
                CHECK(both.active_voices() == 2);  // both alive at once

                // Switching the default pack must not evict live voices.
                both.set_pack(&mouse_pack);
                CHECK(both.active_voices() == 2);
            } else {
                std::printf("  (skipping two-pack mix: %s)\n", merr.c_str());
            }
        }
    }

    if (failures) {
        std::printf("%d check(s) failed\n", failures);
        return 1;
    }
    std::printf("all checks passed\n");
    return 0;
}
