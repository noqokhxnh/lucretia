#!/usr/bin/env python3
"""Build a keysound pack from a Mechvibes sound pack directory.

Usage: build_pack.py <mechvibes_pack_dir> <output_dir>

Reads config.json (Mechvibes config_version 2), decodes audio.ogg with ffmpeg,
cuts one WAV per unique timing slice, and writes manifest.json consumed by
keysound_daemon.
"""
import json
import os
import subprocess
import sys

# Normalise every clip to the same true peak (-1 dBFS). Equal-loudness across
# clips matters more than absolute level here: the daemon's gain control sets
# how loud the pack plays, normalisation just stops one clip being quieter.
TARGET_TP = "-1"


def unique_slices(definitions):
    """Return ordered list of unique (start_ms, end_ms) slices."""
    seen, out = set(), []
    for entry in definitions.values():
        for start_ms, end_ms in entry.get("timing", []):
            key = (round(start_ms, 3), round(end_ms, 3))
            if key not in seen:
                seen.add(key)
                out.append(key)
    return out


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: build_pack.py <pack_dir> <out_dir>")
    src, out_dir = sys.argv[1], sys.argv[2]
    with open(os.path.join(src, "config.json")) as f:
        cfg = json.load(f)

    slices = unique_slices(cfg["definitions"])
    if not slices:
        sys.exit("no timing definitions in config.json")

    os.makedirs(out_dir, exist_ok=True)
    audio = os.path.join(src, cfg.get("audio_file", "audio.ogg"))

    probe = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "a:0",
         "-show_entries", "stream=sample_rate,channels", "-of", "json", audio],
        capture_output=True, text=True, check=True)
    stream = json.loads(probe.stdout)["streams"][0]
    rate, channels = int(stream["sample_rate"]), int(stream["channels"])

    names = []
    for i, (start_ms, end_ms) in enumerate(slices):
        start = int(round(start_ms * rate / 1000.0))
        end = int(round(end_ms * rate / 1000.0))
        name = f"key{i + 1}.wav"
        # Trim the leading/trailing silence baked into every slice (otherwise
        # the click lands ~20 ms late and feels laggy), then normalise to a
        # common true peak. Without normalisation the Escape/modifier clip
        # sits ~4.7 dB below the letter clips and the pack sounds uneven.
        subprocess.run(
            ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", audio,
             "-af", (f"atrim=start_sample={start}:end_sample={end},asetpts=N/SR/TB,"
                     "silenceremove=start_periods=1:start_threshold=-60dB:start_silence=0.002,"
                     "areverse,"
                     "silenceremove=start_periods=1:start_threshold=-60dB:start_silence=0.002,"
                     "areverse,"
                     f"loudnorm=I=-15:TP={TARGET_TP}:LRA=11"),
             "-c:a", "pcm_s16le", "-ar", str(rate), "-ac", str(channels),
             os.path.join(out_dir, name)],
            check=True)
        names.append(name)

    # Keys the pack does not define (NumpadEnter, media keys, ...) still click.
    index = {key: i for i, key in enumerate(slices)}
    mapping = {}
    for js_key, entry in cfg["definitions"].items():
        for start_ms, end_ms in entry.get("timing", []):
            mapping[js_key] = index[(round(start_ms, 3), round(end_ms, 3))]
            break

    manifest = {
        "name": cfg.get("name", "keyboard"),
        "rate": rate,
        "channels": channels,
        "samples": names,
        "fallback": 0,
        "map": mapping,
    }
    with open(os.path.join(out_dir, "manifest.json"), "w") as f:
        json.dump(manifest, f, indent=1)
    print(f"{out_dir}: {len(names)} samples, {len(mapping)} keys, {rate}Hz/{channels}ch")


if __name__ == "__main__":
    main()
