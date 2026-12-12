#!/usr/bin/env python3
"""Create matched local decoding cases from the prepared public FLEURS fixtures."""
import argparse
import json
from pathlib import Path

# Fixed before decoding, based on the public reference text. This is a targeted
# diagnostic with known vocabulary, not a held-out recognition benchmark.
TERMS = {
    "ko": {
        "5681216825900757077": "아몬드, 헤이즐넛, 견과류",
        "5012287182929780013": "댐, 퇴적물, 계절 홍수",
        "12988724693829869998": "모로코, 다루 이 바드야, 카사블랑카",
        "13564194454706287497": "로맨스어, 포르투갈어",
        "4503557554367419146": "여행 계획, 현지 날씨",
        "14941719265693149665": "그린란드, Erik the Red, 아이슬란드",
    },
    "en": {
        "9177065516502908766": "Machu Picchu, restoration",
        "5381693779708341332": "Moldova, Chişinău, Romanian",
        "17897122138146023259": "political chatter, silliness",
        "5111153817746112904": "Haiti, disease",
        "11665346626937246597": "television, white smoke",
        "2749300928979585932": "civilis, civis, civitas",
    },
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    args = parser.parse_args()
    data = json.loads(args.manifest.read_text())
    rows = {row["key"]: row for row in data["items"]}
    cases = []
    for language, terms in TERMS.items():
        hints = list(terms.values())
        for i, (clip, hint) in enumerate(terms.items()):
            row = rows[f"{language}/{clip}/clean"]
            for condition, context in [("plain", ""), ("matched", hint),
                                       ("unrelated", hints[(i + 1) % len(hints)])]:
                cases.append(dict(row, key=row["key"] + "/" + condition,
                                  condition=condition, referenceTerms=context))
    output = args.manifest.with_name("reference-cases.json")
    output.write_text(json.dumps(dict(data, items=cases), ensure_ascii=False, indent=2) + "\n")
    print(output)


if __name__ == "__main__":
    main()
