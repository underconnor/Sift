# Local transcription accuracy

On 3 December 2026, Sift transcribed 64 public human recordings containing 11 minutes 43 seconds of read speech. Following changes to quiet-speech handling and verification of short trailing segments, clean English word error rate (WER) was **4.92%** and Korean character error rate (CER) was **3.98%** without spaces. All three quiet recordings that had returned empty in the baseline returned text on the same inputs after the changes. Lower error rates indicate fewer edits against the supplied reference.

The test used an Apple M5 Pro with 48 GiB, macOS 27.2.1 (26B8132), Swift 6.4.2 and WhisperKit 1.1.1. File jobs used the installed `openai_whisper-large-v3-v20240930_626MB` model through `LocalTranscriptionEngine.transcribeFile` with speech detection on, the correct language selected, empty terminology context and one resident model.

## File transcription after the changes

| Language / condition | Clips | Normalized WER | CER with spaces | CER without spaces | Empty |
|---|---:|---:|---:|---:|---:|
| English clean | 32 | 4.92% | 2.15% | 2.26% | 0 |
| Korean clean | 32 | 12.83% | 4.41% | 3.98% | 0 |
| English quiet, matched retest | 4 | 10.17% | 7.45% | 8.16% | 0 |
| Korean quiet, matched retest | 4 | 17.46% | 7.91% | 7.22% | 0 |

Clean English raw WER/CER were 12.22%/3.71%. Korean raw WER/CER were 15.33%/5.36%. The retest removed the isolated Korean sign-off from clip `6238398884505917935` and preserved the three preceding rows. Korean no-space CER dropped from 61 to 56 edits in 1,407 reference characters. Normalized scores on the +5 dB noise and silence-padded groups matched the baseline below. Zero rows appeared in the four silence/noise controls or wholly within known added silence. All 92 jobs completed with valid time bounds. Model preparation took 1.29 s and summed per-file wall time was 87.45 s, including 27.37 s for English and 33.91 s for Korean clean input. Full-file measurements include the extra verification when activated.

The original four quiet WAVs per language combine −18 dB gain with float32-to-PCM16 quantization. The before/after software comparison uses identical input bytes. Differences between the original float32 files and their quiet PCM16 derivatives include both gain and quantization.

## Live caption session API on the release candidate

The first eight clean clips per language (four per gender label) were replayed through real `LocalCaptionSession.append` and `finish` calls. Each clip started a new session. The harness supplied consecutive half-second PCM chunks with their original offsets. It appended confirmed rows once and replaced the provisional snapshot on every update. “Before session flush” uses all confirmed rows plus the last provisional snapshot before `finish()`. “After session flush” uses committed rows and the final output from that API. Both snapshots are scored against the entire reference, including speech in the last partial decode interval.

The app’s Stop button follows a separate path. `WorkspaceModel.stopRecording()` calls `LocalWorkspaceController.endLive()` to freeze the current transcript and establish its confirmed frontier. Sift then saves the original audio and finalizes the remaining tail from disk. This accelerated session API experiment measures the effects of `finish()`. Separate short app checks exercised the Stop workflow, including replay from the saved audio. [Stop and capture validation](sustained-validation.md)

| Path on the same 8 clips per language | English WER | Korean WER | Korean CER with spaces | Korean CER without spaces |
|---|---:|---:|---:|---:|
| File, language selected | 5.96% | 14.88% | 6.87% | 6.81% |
| Live, language selected, before session flush | 8.61% | 13.22% | 6.67% | 6.81% |
| Live, language selected, after session flush | 5.30% | 13.22% | 6.67% | 6.81% |
| Live, automatic language, before session flush | 8.61% | 13.22% | 6.67% | 6.81% |
| Live, automatic language, after session flush | 5.30% | 13.22% | 6.67% | 6.81% |

All 16 utterances returned text before the session flush in each mode. The corpus supplied 180.64 s of speech. The summed file-replay times on the release candidate were 69.60 s with languages selected and 76.02 s with automatic detection, excluding model preparation. Other release checks shared the machine during this pass, so these are observed run times. The first visible output arrived after 2–4 seconds of **audio had been supplied**. Real-time display latency needs a wall-paced capture and UI measurement.

An earlier session revision re-decoded a previously reviewed tail when `finish()` flushed Korean recording `5681216825900757077.wav`. With Korean selected it appended one reference-unmatched “감사합니다” row, raising aggregate Korean no-space CER to 8.12%. With automatic detection it appended two Japanese rows, raising CER to 15.97%. The first correction skipped that residual audio and recovered both reference sentences. Subsequent changes retained provisional rows when the classifier no longer covered their audio. The final revision rechecks newly admitted audio beyond the samples already sent to the decoder. When a detected interval touches a provisional utterance, the decoder receives the available utterance in full. Overlapping intervals are merged before decoding. On a short recovered region, if the decoder returns exactly one valid row timed entirely in the added silence, the session retains its text and assigns the interval of the actual source audio. The `LocalCaptionSession.swift` SHA-256 for this matched replay is `9093c60b2f550f213074b11ab0968c0072c84d9735a1d50d988da776a6e6c6b0`.

All 32 pre-flush snapshots and all 32 after-flush outputs matched the previous measured revision (`a5100cde…`) in text and segment times. The audio offset of the first visible caption also matched on all 32 jobs. Final transcripts and segment times agreed between the two language modes, and every segment fell inside the clip duration. English after-flush raw WER/CER were 9.33%/4.52%. Korean raw WER/CER were 15.25%/7.42%.

A separate installed-model control appended a synthesized Korean reply, “네”, to one human recording. The session kept the two original sentences and the reply. It placed the reply’s start 1.12 s before its actual onset. The corpus error rates above measure text accuracy and exclude this control. Residual-tail suppression was demonstrated on pause-separated examples. Continuous speech without a pause can still contain repeated or omitted word fragments when model timestamps cut through a word.

The boundary recovery control also placed the same generated brief reply before the question's commit, at natural and 6% amplitude. An injected classifier transition forced the previously missed region; the independent suffix classifier and Whisper inference were real. Both original rows and one reply survived. This is a controlled pipeline check, not a naturally occurring meeting failure or an added human benchmark sample.

An already-decoded word can still be omitted by the model. A retained provisional head can delay confirmation of later visible text until a fresh pass or the bounded 16 s/finish/gap policy. Forced emission does not mean two independent recognitions agreed. A recovered row whose timestamp falls wholly in analysis padding receives the available real speech interval as an approximate time. The original audio remains intact.

## Generated closing-phrase controls

A separate default file-path check used macOS Yuna and Samantha speech, with the current file runtime unchanged. All 12 contextual Korean jobs (11 distinct waveforms) retained their complete expected closing, including “참석해 주셔서 감사합니다”, “이상입니다. 감사합니다”, “수고하셨습니다” and a closing attenuated by 15 dB. Three tightly joined variants returned a 0.28 s “감사합니다” row after a 3.06–3.38 s prefix, with a 0.10–0.12 s gap. Those returned timestamps meet the short-tail candidate thresholds; the test did not instrument the internal verification branch. The English positive and two Korean no-closing controls also matched their references.

One tightly cropped, isolated 0.768 s “감사합니다” returned no text. The same speech samples with 0.5 s or 1.2 s of silence on either side transcribed exactly. Overall, 17 of 18 jobs matched after punctuation/spacing normalization, or 16 of 17 distinct waveforms; one baseline was deliberately repeated. These generated controls support contextual closing retention and expose a short-input limitation. They do not extend the human-corpus score or prove that every whispered or overlapping closing survives. Audio originals remain available for re-transcription.

## Held-out gain check

The candidate was also run on the next four distinct recordings per language (indices 4–7, two per gender label). These quiet variants were held out from the initial investigation. Applying −18 dB gain preserved float32 samples throughout. Four of the eight complete-file peaks were below 0.01. All eight yielded text. English WER was 4.35% on both the original and quiet versions (47.68 s per version). Korean no-space CER was 6.91% on both versions (48.12 s). The candidate also returned zero rows in four further 12 s jobs using quiet white noise and a periodic click train, each peaking at 0.006 (−44.44 dBFS peak) with each language selected. The baseline was not evaluated on these new conditions.

## Original baseline

The baseline SiftLocal sources match commit `2d26ed1a2123d419289563263c96ce7d3b0d450e`.

| Language | Clips | Audio | Output rows | Raw WER | Normalized WER | Raw CER | Normalized CER with spaces | Normalized CER without spaces | Decode wall time |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| English | 32 | 321.48 s | 41 | 12.37% | 4.92% | 3.73% | 2.15% | 2.26% | 27.26 s |
| Korean | 32 | 381.96 s | 40 | 15.56% | 13.04% | 5.73% | 4.74% | 4.34% | 31.31 s |

English normalized WER comprised 23 substitutions, 3 deletions and 7 insertions over 671 reference words. Korean normalized WER comprised 34 substitutions, 21 deletions and 5 insertions over 460 space-separated tokens. Korean CER without spaces comprised 29 substitutions, 27 deletions and 5 insertions over 1,407 reference characters. The raw Korean transcription uses spacing and proper-name conventions that can differ from spoken forms. For example, some references contain a Hangul name and a parenthetical Latin spelling. Both count toward the reference.

All 64 files returned text. The Korean output for clip `6238398884505917935.wav` included a separate “감사합니다.” row at 11.11–12.25 s, absent from the reference. This is a suspected unsupported sign-off. The corpus supplies one reference per utterance, so it cannot certify every segment boundary or establish a general hallucination rate. English errors included place names and “mountain guerrilla trafficking” where the reference concerns mountain gorilla tracking. Digit versus word spelling also contributed to measured edits.

## Original paired stress conditions

Four preselected recordings per language (two per corpus gender label) were used for every condition below. The first row gives the same four original recordings. These small paired groups show what happened to these particular inputs.

| Condition per language | English WER | Korean WER | Korean CER with spaces | Korean CER without spaces | Empty English / Korean clips |
|---|---:|---:|---:|---:|---:|
| Matched originals | 8.47% | 15.87% | 7.51% | 6.70% | 0 / 0 |
| Gain reduced by 18 dB | 49.15% | 47.62% | 41.90% | 41.75% | 1 / 2 |
| Added white noise at +5 dB SNR | 27.12% | 23.81% | 11.86% | 12.37% | 0 / 0 |
| Four seconds of leading and eight seconds of trailing silence | 6.78% | 15.87% | 7.51% | 6.70% | 0 / 0 |

The three empty quiet inputs had whole-file RMS between −80.4 and −73.4 dBFS. All three matched originals returned text. The 8 padded clips returned zero rows wholly inside the added silence, with a 250 ms tolerance on the speech boundary. The model returned zero rows on all four 12 s negative-control jobs (digital silence and seeded Gaussian noise, each run with English and Korean selected). All 92 jobs completed. Every emitted row fell inside its file's time bounds. The raw outputs and per-clip scores preserve partial utterances, insertions and empty results.

Model preparation took 1.32 s. The 92 file jobs took 79.41 s of summed wall time for 1,101.96 s of input, including variants of the same speech. The clean jobs took about 0.08 s per second of audio in this pass. Timing excludes fixture hashing, output serialization, test startup and model preparation. These timings concern file inference on this machine. They do not measure recording power or live caption latency.

## Corpus and scoring

The source is the Korean and US English test splits of Google FLEURS at revision `70bb2e84b976b7e960aa89f1c648e09c59f894dd`, credited to Alexis Conneau and coauthors under CC BY 4.0. The preparation script retains the original float32 WAV for clean scoring. It produces additional PCM16 WAVs for the stress conditions. Gaussian noise is seeded by clip ID and scaled by whole-file signal-to-noise energy, including the corpus's own pauses. A common gain prevents clipping after mixing. The noise-only control uses Gaussian noise at 0.012 RMS amplitude before quantization. The reference comes from the raw text column. [Google FLEURS dataset](https://huggingface.co/datasets/google/fleurs/tree/70bb2e84b976b7e960aa89f1c648e09c59f894dd) · [FLEURS paper](https://arxiv.org/abs/2205.12446) · [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)

For each language, order filenames by the SHA-256 of `sift-fleurs-v1:` plus the filename. Take the first 16 files of each corpus gender label, skipping a prompt ID once selected in that language. Interleave the groups starting with the female label. The first four form the paired stress subset. No model output influenced selection. The TSV omits speaker IDs. Exact speaker counts therefore remain unknown. The 64 clean clips are 3.84–23.04 s long. They sample read prompts, with limited coverage of names, accents and acoustic conditions. This benchmark does not establish accuracy on multi-speaker meetings, spontaneous lectures, simultaneous speech, long sessions, automatic language detection beyond the small live subset, other model sizes or cloud services.

Each score totals Levenshtein substitutions, deletions and insertions per clip, then divides the sum by the total reference length. WER uses whitespace-separated tokens. CER uses Unicode code points. For raw scoring, punctuation and case remain, and raw CER preserves the reference's spacing. Normalized scoring applies Unicode NFKC, case folding, removal of ASCII and right-curly apostrophes, replacement of other non-alphanumeric characters with spaces, and whitespace collapse. The spacing-independent CER additionally removes spaces. The scorer preserves numbers as written and retains parenthetical words. Empty speech hypotheses incur full deletions. Silence has no reference denominator and is evaluated by text-bearing rows. A failed file job is recorded, and missing, duplicate or unexpected jobs invalidate the run.

## Reproduce

From the repository root, run the commands below on macOS with the model already installed via Sift. The preparation downloads approximately 480 MiB of public archives and checks the archive and TSV digests. Files stay in the user cache. The test also checks each fixture's SHA-256 before opening it. The scorer binds the results to the exact manifest digest.

```sh
python3 scripts/accuracy-prepare.py
python3 scripts/accuracy-test.py
corpus="$HOME/Library/Caches/Sift/Validation-20261203/fleurs"
SIFT_ACCURACY_MANIFEST="$corpus/accuracy-manifest.json" \
SIFT_ACCURACY_RESULTS="$corpus/accuracy-results.json" \
  swift test --filter LocalAccuracyBenchmarkTests
python3 scripts/accuracy-score.py "$corpus/accuracy-manifest.json" \
  "$corpus/accuracy-results.json" --output "$corpus/accuracy-score.json"
```

To reproduce the held-out and live checks with the same installed model, run the following after preparing the corpus. The last two scorer commands select the last session snapshot before its API flush and the finalized session output separately (`--view before-stop` and the default `--view final`).

```sh
SIFT_ACCURACY_MANIFEST="$corpus/accuracy-heldout-manifest.json" \
SIFT_ACCURACY_RESULTS="$corpus/accuracy-heldout-results.json" \
  swift test --filter LocalAccuracyBenchmarkTests/testPublicCorpusFileTranscription
python3 scripts/accuracy-score.py "$corpus/accuracy-heldout-manifest.json" \
  "$corpus/accuracy-heldout-results.json" --output "$corpus/accuracy-heldout-score.json"
for language in selected auto
do
  SIFT_ACCURACY_LIVE_LANGUAGE="$language" \
  SIFT_ACCURACY_LIVE_MANIFEST="$corpus/accuracy-live-manifest.json" \
  SIFT_ACCURACY_LIVE_RESULTS="$corpus/accuracy-live-$language-results.json" \
    swift test --filter LocalAccuracyBenchmarkTests/testPublicCorpusLiveCaptions
  python3 scripts/accuracy-score.py "$corpus/accuracy-live-manifest.json" \
    "$corpus/accuracy-live-$language-results.json" --view before-stop --output "$corpus/live-$language-visible.json"
  python3 scripts/accuracy-score.py "$corpus/accuracy-live-manifest.json" \
    "$corpus/accuracy-live-$language-results.json" --output "$corpus/live-$language-final.json"
done
```

The baseline manifest SHA-256 is `57bac506b08ed39d19b291e8bdb5f95472835ef638fb92e6d71ba4e1308fd75c`. The baseline was run with the same test built in advance and `swift test --skip-build --filter LocalAccuracyBenchmarkTests`. Each result contains the returned text, start time, end time and elapsed time for review. The scored JSON adds corpus totals, paired originals, references, hypotheses and edits for every individual clip.
