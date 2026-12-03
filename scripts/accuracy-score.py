#!/usr/bin/env python3
"""Score per-clip edit counts against a complete, matching accuracy manifest."""
import argparse
import hashlib
import json
from pathlib import Path
import unicodedata


def normalize(text):
    text = unicodedata.normalize("NFKC", text).casefold()
    text = text.replace("'", "").replace("’", "")
    return " ".join("".join(ch if ch.isalnum() else " " for ch in text).split())


def edits(ref, hyp):
    """Unit-cost Levenshtein S/D/I, with tie order substitution, deletion, insertion."""
    previous = [(i, 0, 0, i) for i in range(len(hyp) + 1)]
    for r, token in enumerate(ref, 1):
        current = [(r, 0, r, 0)]
        for h, other in enumerate(hyp, 1):
            diag, above, left = previous[h - 1], previous[h], current[-1]
            sub = int(token != other)
            choices = [(diag[0] + sub, diag[1] + sub, diag[2], diag[3]),
                       (above[0] + 1, above[1], above[2] + 1, above[3]),
                       (left[0] + 1, left[1], left[2], left[3] + 1)]
            current.append(min(choices, key=lambda x: x[0]))
        previous = current
    return previous[-1][1:]


def metrics(ref, hyp):
    nref, nhyp = normalize(ref), normalize(hyp)
    pairs = {"rawWer": (ref.split(), hyp.split()), "rawCer": (ref, hyp),
             "wer": (nref.split(), nhyp.split()), "cer": (nref, nhyp),
             "cerNoSpaces": (nref.replace(" ", ""), nhyp.replace(" ", ""))}
    result = {}
    for name, (a, b) in pairs.items():
        sub, delete, insert = edits(a, b)
        result[name] = dict(s=sub, d=delete, i=insert, n=len(a))
    return result


def score_rows(rows, outputs):
    keyed = {item["key"]: item for item in outputs}
    expected = {row["key"] for row in rows}
    if len(keyed) != len(outputs) or len(expected) != len(rows) or set(keyed) != expected:
        raise ValueError("Duplicate, missing, or unexpected output or manifest key")
    groups, details = {}, []
    for item in rows:
        key = item["key"]
        output = keyed[key]
        segments = output["segments"]
        hyp = " ".join(s["text"] for s in segments).strip()
        counts = metrics(item["raw"], hyp)
        group = groups.setdefault(item["language"] + "/" + item["condition"], dict(
            clips=0, audioSeconds=0., wallSeconds=0., errors=0, emptySpeech=0, segments=0,
            unsupportedControlRows=0, rowsInAddedSilence=0, invalidTimestamps=0, metrics={}))
        group["clips"] += 1
        group["audioSeconds"] += item["duration"]
        group["wallSeconds"] += output["elapsed"]
        group["errors"] += int(bool(output.get("error")))
        group["emptySpeech"] += int(bool(normalize(item["raw"])) and not normalize(hyp))
        group["segments"] += len(segments)
        for s in segments:
            group["invalidTimestamps"] += int(not (0 <= s["start"] <= s["end"] <= item["duration"] + 0.01))
            if not s["text"].strip():
                continue
            group["unsupportedControlRows"] += int(not item["raw"])
            if "speechWindow" in item:
                start, end = item["speechWindow"]
                group["rowsInAddedSilence"] += int(s["end"] <= start - 0.25 or s["start"] >= end + 0.25)
        for name, count in counts.items():
            total = group["metrics"].setdefault(name, dict(s=0, d=0, i=0, n=0))
            for op in total:
                total[op] += count[op]
        details.append(dict(key=key, reference=item["raw"], hypothesis=hyp, metrics=counts,
                            elapsed=output["elapsed"], error=output.get("error")))
    for group in groups.values():
        for m in group["metrics"].values():
            m["rate"] = sum(m[k] for k in "sdi") / m["n"] if m["n"] else None
        group["rtf"] = group["wallSeconds"] / group["audioSeconds"]
    return groups, details


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("results", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--view", choices=["final", "before-stop"], default="final",
                        help="score finalized text or the last visible live snapshot before finish")
    args = parser.parse_args()
    manifest = args.manifest.read_bytes()
    run = json.loads(args.results.read_bytes())
    if hashlib.sha256(manifest).hexdigest() != run["manifestSHA256"]:
        parser.error("Results came from a different manifest")
    rows = json.loads(manifest)["items"]
    outputs = run["results"]
    if args.view == "before-stop":
        if run.get("mode") not in ("live", "live-auto") or any("beforeStop" not in item and not item.get("error") for item in outputs):
            parser.error("before-stop requires a live run with pre-stop snapshots")
        outputs = [dict(item, segments=item.get("beforeStop", [])) for item in outputs]
    groups, details = score_rows(rows, outputs)
    paired_ids = {(r["language"], r["filename"]) for r in rows if r["condition"] == "quiet"}
    paired = [r for r in rows if r["condition"] == "clean" and (r["language"], r["filename"]) in paired_ids]
    paired_keys = {r["key"] for r in paired}
    paired_baseline, _ = score_rows(paired, [r for r in outputs if r["key"] in paired_keys])
    score = dict(mode=run.get("mode", "file"), view=args.view, model=run["model"], manifestSHA256=run["manifestSHA256"],
                 prepareSeconds=run["prepareSeconds"], groups=groups, pairedClean=paired_baseline, clips=details)
    args.output.write_text(json.dumps(score, ensure_ascii=False, indent=2) + "\n")
    for name, g in sorted(groups.items()):
        m = g["metrics"]
        print(name, g["clips"], "WER", m["wer"]["rate"], "CER w/o spaces", m["cerNoSpaces"]["rate"],
              "empty", g["emptySpeech"], "unsupported control/pad", g["unsupportedControlRows"], g["rowsInAddedSilence"])
