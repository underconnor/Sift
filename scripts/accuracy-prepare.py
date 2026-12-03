#!/usr/bin/env python3
"""Prepare public, pinned FLEURS human speech and deterministic stress conditions."""
import argparse
import array
import hashlib
import json
import math
from pathlib import Path
import random
import shutil
import struct
import subprocess
import sys
import tarfile
import wave

REVISION = "70bb2e84b976b7e960aa89f1c648e09c59f894dd"
BASE = f"https://huggingface.co/datasets/google/fleurs/resolve/{REVISION}/data"
HASHES = {
    "ko": ("ko_kr", "cf2f7c8765f6203e3c46ef620d5e936d3f331b6e8865455557777dd1347517f5",
           "3489e529f2aad18d3357b746c5f955941d258b79dc60d8a102d5bced2a223184"),
    "en": ("en_us", "74c046239374deeb60fa63f258f907388093a32bcaa3140965f70ef05c79f7ca",
           "d9c2e37b41aacd41bc283554a0a82b5476b36887049774ecb2819dcaaa55a356"),
}
RATE = 16_000
CACHE = Path.home() / "Library/Caches/Sift/Validation-20261203/fleurs"


def sha(path):
    digest = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def fetch(url, path, expected):
    if not path.exists() or sha(path) != expected:
        part = path.with_suffix(path.suffix + ".part")
        subprocess.run(["curl", "--fail", "--location", "--silent", "--show-error", "--retry", "3",
                        "--max-time", "900", url, "-o", str(part)], check=True)
        if sha(part) != expected:
            raise ValueError(f"SHA256 mismatch: {part}")
        part.replace(path)


def select(tsv, language, count):
    choices = []
    for line in tsv.read_text().splitlines():
        prompt, filename, raw, _, _, frames, gender = line.split("\t")
        if not filename.endswith(".wav") or not filename[:-4].isdigit():
            raise ValueError(f"Invalid WAV filename: {filename}")
        if raw.startswith('"') and raw.endswith('"'):
            raw = raw[1:-1].replace('""', '"')
        rank = hashlib.sha256(("sift-fleurs-v1:" + filename).encode()).hexdigest()
        choices.append((rank, dict(prompt=prompt, filename=filename, language=language,
                                   raw=raw, gender=gender, seconds=int(frames) / RATE)))
    seen = set()
    groups = {"FEMALE": [], "MALE": []}
    for _, row in sorted(choices):
        group = groups[row["gender"]]
        if row["prompt"] not in seen and len(group) < count // 2:
            group.append(row)
            seen.add(row["prompt"])
    if len(seen) != count:
        raise ValueError(f"Insufficient distinct, balanced prompts for {language}")
    return [row for pair in zip(groups["FEMALE"], groups["MALE"]) for row in pair]


def float_wav(path):
    data = path.read_bytes()
    if data[:4] != b"RIFF" or data[8:12] != b"WAVE":
        raise ValueError(f"Invalid RIFF: {path}")
    pos = 12
    while pos + 8 <= len(data):
        name, size = struct.unpack_from("<4sI", data, pos)
        pos += 8
        if name == b"fmt " and struct.unpack_from("<HHIIHH", data, pos) != (3, 1, RATE, RATE * 4, 4, 32):
            raise ValueError(f"Expected a mono 16 kHz IEEE Float32 FLEURS WAV: {path}")
        if name == b"data":
            samples = array.array("f", data[pos:pos + size])
            if sys.byteorder != "little":
                samples.byteswap()
            return samples
        pos += size + size % 2
    raise ValueError(f"No audio data: {path}")


def pcm_wav(path, samples):
    pcm = array.array("h", (min(32767, max(-32768, round(s * 32768))) for s in samples))
    if sys.byteorder != "little":
        pcm.byteswap()
    with wave.open(str(path), "wb") as f:
        f.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
        f.writeframes(pcm.tobytes())
    return len(pcm) / RATE


def write_float_wav(path, samples):
    pcm = array.array("f", samples)
    if sys.byteorder != "little":
        pcm.byteswap()
    data = pcm.tobytes()
    fmt = struct.pack("<HHIIHHH", 3, 1, RATE, RATE * 4, 4, 32, 0)
    chunks = (b"fmt " + struct.pack("<I", len(fmt)) + fmt + b"fact" + struct.pack("<II", 4, len(pcm))
              + b"data" + struct.pack("<I", len(data)) + data)
    path.write_bytes(b"RIFF" + struct.pack("<I", len(chunks) + 4) + b"WAVE" + chunks)
    return len(pcm) / RATE


def heldout_manifest(cache, manifest):
    items = []
    for language in HASHES:
        folder = cache / language
        originals = [r for r in manifest["items"] if r["language"] == language and r["condition"] == "clean"]
        for row in originals[4:8]:
            src = cache / row["path"]
            target = folder / (src.stem + "-heldout-quiet.wav")
            duration = write_float_wav(target, (s * 10 ** (-18 / 20) for s in float_wav(src)))
            items.append(dict(row, condition="heldoutQuiet", key=language + "/" + target.stem,
                              path=str(target.relative_to(cache)), duration=duration, sha256=sha(target)))
        rng = random.Random(20261203)
        white = [rng.gauss(0, 1) for _ in range(12 * RATE)]
        peak = max(abs(v) for v in white)
        for condition, samples in (("lowWhite", (v * 0.006 / peak for v in white)),
                                   ("lowClicks", (0.006 if i % 7501 < 16 else 0 for i in range(12 * RATE)))):
            target = folder / (condition + ".wav")
            duration = write_float_wav(target, samples)
            items.append(dict(language=language, raw="", condition=condition, key=language + "/" + condition,
                              path=str(target.relative_to(cache)), duration=duration, sha256=sha(target)))
    path = cache / "accuracy-heldout-manifest.json"
    path.write_text(json.dumps(dict(manifest, items=items), ensure_ascii=False, indent=2) + "\n")
    print(path)


def prepare(cache, count):
    cache.mkdir(parents=True, exist_ok=True)
    result = []
    for language, (subset, tsv_hash, audio_hash) in HASHES.items():
        tsv, archive = cache / f"{language}.tsv", cache / f"{subset}.tar.gz"
        fetch(f"{BASE}/{subset}/test.tsv", tsv, tsv_hash)
        fetch(f"{BASE}/{subset}/audio/test.tar.gz", archive, audio_hash)
        rows = select(tsv, language, count)
        folder = cache / language
        folder.mkdir(exist_ok=True)
        remaining = {row["filename"] for row in rows}
        with tarfile.open(archive, "r|gz") as bundle:
            for entry in bundle:
                name = Path(entry.name).name
                if entry.isfile() and name in remaining:
                    with bundle.extractfile(entry) as src, (folder / name).open("wb") as dst:
                        shutil.copyfileobj(src, dst)
                    remaining.remove(name)
                    if not remaining:
                        break
        if remaining:
            raise ValueError(f"Missing files: {remaining}")

        def add(row, condition, path, seconds, **extra):
            result.append(dict(**row, key=f'{language}/{path.stem}/{condition}', condition=condition,
                               path=str(path.relative_to(cache)), duration=seconds, sha256=sha(path), **extra))

        for i, row in enumerate(rows):
            path = folder / row["filename"]
            samples = float_wav(path)
            if len(samples) != round(row["seconds"] * RATE):
                raise ValueError(f"Reference frame count mismatch: {path}")
            add(row, "clean", path, row["seconds"])
            if i >= 4:
                continue
            rng = random.Random(int(path.stem))
            white = [rng.gauss(0, 1) for _ in samples]
            scale = math.sqrt(sum(s*s for s in samples) / sum(w*w for w in white) / (10 ** 0.5))
            noisy = [s + w * scale for s, w in zip(samples, white)]
            peak = max(1, max(abs(s) for s in noisy))
            for condition, audio in (
                ("quiet", (s * 10 ** (-18 / 20) for s in samples)),
                ("noise5", (s / peak for s in noisy)),
                ("padded", [0.] * (4 * RATE) + list(samples) + [0.] * (8 * RATE)),
            ):
                derived = path.with_name(f"{path.stem}-{condition}.wav")
                seconds = pcm_wav(derived, audio)
                extra = dict(speechWindow=[4, 4 + row["seconds"]]) if condition == "padded" else {}
                add(row, condition, derived, seconds, **extra)

        rng = random.Random(20261203)
        for condition, samples in (("silence", [0.] * (12 * RATE)),
                                   ("noiseOnly", (rng.gauss(0, 0.012) for _ in range(12 * RATE)))):
            path = folder / f"{condition}.wav"
            add(dict(language=language, raw=""), condition, path, pcm_wav(path, samples))
    manifest = dict(dataset="google/fleurs", revision=REVISION, split="test", items=result)
    target = cache / "accuracy-manifest.json"
    target.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
    print(target)
    live_items = []
    for language in HASHES:
        clean = [r for r in result if r["language"] == language and r["condition"] == "clean"]
        live_items.extend(clean[:8])
    live_manifest = dict(manifest, items=live_items)
    live_target = cache / "accuracy-live-manifest.json"
    live_target.write_text(json.dumps(live_manifest, ensure_ascii=False, indent=2) + "\n")
    print(live_target)
    heldout_manifest(cache, manifest)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, default=CACHE)
    parser.add_argument("--count", type=int, default=32, help="clean clips per language, even and at least 8")
    args = parser.parse_args()
    if args.count < 8 or args.count % 2:
        parser.error("count must be even and at least 8")
    prepare(args.cache, args.count)
