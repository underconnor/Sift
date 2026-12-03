#!/usr/bin/env python3
"""Behavior checks for public-corpus scoring; run with python3 scripts/accuracy-test.py."""
import importlib.util
from pathlib import Path
import sys
import unittest

sys.dont_write_bytecode = True

path = Path(__file__).with_name("accuracy-score.py")
spec = importlib.util.spec_from_file_location("accuracy_score", path)
score = importlib.util.module_from_spec(spec)
spec.loader.exec_module(score)


class ScoringTests(unittest.TestCase):
    def test_missing_words_and_insertions(self):
        self.assertEqual(score.edits("we say yes".split(), "we".split()), (0, 2, 0))
        self.assertEqual(score.edits("near here".split(), "afar here now".split()), (1, 0, 1))
        self.assertEqual(score.edits([], ["unsupported"]), (0, 0, 1))

    def test_spacing_punctuation_and_hangul(self):
        metrics = score.metrics("우리  학교.", "우리학교")
        self.assertEqual(metrics["cerNoSpaces"], {"s": 0, "d": 0, "i": 0, "n": 4})
        self.assertEqual(metrics["wer"]["n"], 2)
        self.assertGreater(sum(metrics["rawCer"][k] for k in "sdi"), 0)
        self.assertEqual(score.normalize("DON’T go—yet! ⑥₃"), "dont go yet 63")
        self.assertEqual(score.normalize("비슈케크(Bishkek)"), "비슈케크 bishkek")

    def test_corpus_micro_average_and_missing_run(self):
        rows = [
            {"key": "a", "language": "en", "condition": "clean", "duration": 4, "raw": "one"},
            {"key": "b", "language": "en", "condition": "clean", "duration": 4, "raw": "one two three"},
        ]
        result = [{"key": "a", "elapsed": 1, "segments": []},
                  {"key": "b", "elapsed": 2, "segments": [{"start": 0, "end": 3, "text": "one two three"}]}]
        summary, _ = score.score_rows(rows, result)
        self.assertEqual(summary["en/clean"]["metrics"]["wer"]["rate"], 0.25)
        self.assertEqual(summary["en/clean"]["emptySpeech"], 1)
        with self.assertRaises(ValueError):
            score.score_rows(rows, result[:1])
        with self.assertRaises(ValueError):
            score.score_rows(rows, [result[0], result[0]])

    def test_negative_controls_and_known_padding(self):
        row = {"key": "c", "language": "ko", "condition": "noiseOnly", "duration": 12, "raw": ""}
        output = {"key": "c", "elapsed": 1, "segments": [{"start": 0, "end": 3, "text": "감사합니다"}]}
        summary, _ = score.score_rows([row], [output])
        self.assertEqual(summary["ko/noiseOnly"]["unsupportedControlRows"], 1)
        self.assertIsNone(summary["ko/noiseOnly"]["metrics"]["wer"]["rate"])
        row.update(condition="padded", raw="말", speechWindow=[4, 6])
        output["segments"] = [{"start": 4, "end": 5, "text": "말"}, {"start": 7.1, "end": 9, "text": "끝"}]
        summary, _ = score.score_rows([row], [output])
        self.assertEqual(summary["ko/padded"]["rowsInAddedSilence"], 1)


if __name__ == "__main__":
    unittest.main()
