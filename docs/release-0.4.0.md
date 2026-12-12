# Sift 0.4.0 (9)

December 13, 2026 · Apple Silicon · macOS 14+ · local distribution candidate

The app and disk image have timestamped Developer ID Application signatures. The app and nested binaries use the hardened runtime. No submission for [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) was made. Gatekeeper assessment of both artifacts returned `rejected / Unnotarized Developer ID`. Distribution to other Macs without warnings has not been validated. The signed image is a local deliverable. No binary release or update was published.

## Changes

- Double-click a sidebar recording to rename it. Return saves, Escape cancels. A concurrent newer title prevents a stale rename. A manually entered title survives automatic summaries.
- Click a saved timestamp, text span or speaker strip to seek without changing play/pause state. Dragging text selects it. Starting a capture stops playback. Preparing, recording, pausing and saving block playback and seeking across documents.
- Pause and resume from the recording document. The microphone and system tracks, elapsed time, local PCM feed and caption timings omit paused intervals. Inputs stay attached, so macOS can continue showing an input indicator. Previously captured audio can still finish processing. If a legacy system capture stream has no usable timestamps after resuming, Sift stops and preserves the originals.
- Open About Sift from the app menu or Settings for the version, developer profile, MIT text and bundled third-party notices.
- Select a model and optionally configure a monthly call cap under API & usage. Setting zero blocks inference. Leaving the field blank disables the cap. A previously enforced monetary budget starts at zero calls. Each request still needs per-recording consent. [Counting rules](providers.md)
- Learn how [reference terms affect local transcription](reference-transcription.md). The opt-in result stays separate from the original.

## Verification

- Swift suite across seven targets ran 346 tests, with 328 passes, 18 optional skips and zero failures. Four Python scoring tests passed. A separate public-corpus check ran 36 file decodes using 12 distinct recordings. That focused test covers known vocabulary and does not measure live captions.
- Synthetic tests covered delayed and overlapping buffers, exact frame boundaries, microphone and system track recovery, live PCM, recognition window draining, elapsed time, duplicate transitions, and stopping during pause. No new real microphone, system capture or two-hour power test was performed for this release.
- Two independent Claude Opus source reviews accepted the revised interaction and reliability paths. The first agy review identified a late-buffer caption and meter issue. A failing regression test reproduced it and passed with the fix. The agy follow-up hit a quota limit. The remaining UI considerations are that a zero cap displays a limit message, the slider provides the accessible position control, and the job count is approximate.
- A signed candidate ran against an isolated synthetic library. Native checks covered sidebar rename persistence and cancellation, Settings About and MIT text, zero-call consent blocking, and both timestamp and timeline clicks while paused. The final signed executable below passed a repeat check using the app menu for About. The paused position changed to 4.8 seconds via the timestamp and 2.405 seconds via the strip.
- Two authorized direct requests to GPT-6 Luna used a short synthetic transcript. The original JSON mode returned HTTP 400 with an input requirement. The revised [strict response schema](https://help.openai.com/en/articles/8555517-function-calling-in-the-openai-api) returned HTTP 200 and the expected summary and title fields. No private audio or user documents were sent. The other providers were tested offline.
- Packaging verified the signed helpers, ten local summary runtime components, mounted application signature and executable bytes, Applications link, and the bundled MCP server over stdio. This is separate from checking a live Codex or Claude client.

## Packaging

Run from the project root on an Apple Silicon Mac with a Developer ID Application identity in the signing keychain. Use your own identity in place of the example.

```sh
swift test
python3 scripts/accuracy-test.py
export SIFT_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
scripts/build-app.sh
scripts/package-distribution.sh
(cd dist && shasum -a 256 -c Sift-0.4.0-9-arm64.dmg.sha256)
```

This script signs a read-only compressed image, remounts it and verifies its contents. The default CI build remains ad hoc. Secure timestamps mean newly signed images will have different hashes.

| Local artifact | SHA-256 |
| --- | --- |
| Sift-0.4.0-9-arm64.dmg | `03e23138b194bac7e2b7e11fda699723563a9b042966296161e0a13fc10570c4` |
| Sift.app/Contents/MacOS/Sift | `e9d2b6e05604a8e06bf2792bc44e7721b7a1d14ef5e21e54e0f8dd1abe7e10aa` |
