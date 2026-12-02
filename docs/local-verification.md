# Local verification, 3 December 2026

Sift’s local capture, transcription and summary workflow was exercised on an Apple M5 Pro with 48 GiB of memory running macOS 27.2.1. Physical tests used an isolated library, newly recorded room noise, and public or generated speech. Existing personal recordings were excluded. Model files and recordings stayed outside the repository.

## Integrated build and tests

The final corrective `swift test` reported **201 cases across seven test bundles, with 195 passed, six skipped and zero failures**. Two skips were opt-in summary model transfer tests. Four replay cases depended on three earlier physical CAF fixtures whose temporary library was no longer available; those cases had passed in the preceding 191-case run. The installed 8B summary model, speaker model, generated Korean/English speech and genuine spoken sign-off still ran in the final suite. Deterministic coverage also exercises the short-tail alignment branch, blocked microphone startup, cancellation and retained audio.

| Test bundle | Passed | Skipped |
| --- | ---: | ---: |
| Transcription | 31 | 0 |
| Summary | 13 | 2 |
| Speakers | 6 | 0 |
| Local transcription | 21 | 4 |
| Core | 26 | 0 |
| Capture | 40 | 0 |
| App | 58 | 0 |

`scripts/build-app.sh` produced `build/Sift-release.app` and passed strict recursive signature verification. The packaged `sift-mcp` passed the stdio integration check for initialization, tool discovery, notifications, library and resource reads, path boundaries, and recovery after malformed or oversized messages. This development build uses an ad-hoc signature. Apple notarization remains outstanding. [Build script](../scripts/build-app.sh) · [MCP integration check](../scripts/test-mcp.py)

## Physical app checks

| Input or action | Observed result |
| --- | --- |
| Built-in microphone | The saved original was **316.888 s**. About three minutes of room noise produced no visible captions. Generated Korean speech then appeared before Stop, and searching for `금요일` found the final sentence while recording. The original and final transcript were saved with no pending marker or warning. |
| System audio | Sift recorded a **36.910 s** CAF through Core Audio with audio-only permission granted, combined screen/audio access disabled, and speaker output muted. The public English JFK passage appeared before Stop, including its ending in the floating caption window. The saved transcript had no pending marker or warning. |
| Simultaneous inputs | A corrected **66.981 s** run retained both originals and mixed AAC with matching duration. The public English passage appeared before Stop without the previously reproduced trailing sign-off; final text had no pending marker or error. Sentence seeking and original track selection were checked in the preceding mixed run. |
| Summary and navigation | Sift generated a Korean title and a two-sentence summary from the new microphone recording. While it ran, the tester switched to Notes and typed a note. Both the note and selected tab survived completion. Opening Summary showed the next-semester topic and the Friday-morning meeting. |

After moving microphone setup to the background, a fresh **88.969 s mixed-input** run again displayed the complete public English passage before Stop and saved both original tracks plus mixed audio, without a pending marker or error. The first original file was created 3.646 s after the new document. A separate fast Astra GUI check captured **36.040 s through the microphone**: both generated Korean sentences appeared before Stop, and the original decoded to the manifest duration. Its first audio file appeared 0.383 s after document creation; GUI dispatch-to-observation was at most seven seconds. Permissions and models were already available. These file-creation timings are narrow observations, not cold-start or first-caption guarantees. The final subsequent edit changed preparation status text and the floating Cancel control only.

An earlier 34.888 s room-noise recording had produced repeated invented Korean captions. This prompted a SoundAnalysis speech gate. Replaying the same recording after the change invoked Whisper zero times and produced zero captions. A separate speaker-to-microphone replay retained two Korean sentences through trailing room noise. Output mute and volume were restored after physical testing.

## Offline inference and saved data

- **Live transcription.** With outbound IP connections denied, the production controller received generated Korean speech and public English speech on two paced 16 kHz inputs. With the model installed, preparation took 3.238 s, first text arrived 2.986 s after feeding began, and the feed lasted 11.040 s. Both languages appeared before Stop. File-based finalization retained the Korean Friday sentence. Detaching the live consumer took 0.000504 s. These measurements cover controller callbacks. Device shutdown time and screen rendering latency were outside the test. An earlier first Core ML specialization took 79.408 s. [Controller fixture](../Tests/SiftAppTests/LocalPipelineIntegrationTests.swift)
- **Noise and quiet speech.** Digital silence and a four-second seeded white-noise fixture returned no speech. A generated Korean fixture attenuated to −50.59 dBFS remained recognizable. Distant or masked voices can still be missed. Manual quiet-speech re-transcription bypasses the gate and can produce text from noise.
- **Summaries.** Qwen3 8B produced a Korean title and retained the stated Friday deadline and 37,000-won budget from a short bilingual fixture. The app stores the model identifier and transcript fingerprint with each revision and preserves manually edited titles. New summaries built from multiple sections are labeled in the UI. Later passes check supporting quotations against intermediate summaries, so a final point can lack a verified quotation from the original transcript. [Summary tests](../Tests/SiftSummaryTests/LocalSummaryTests.swift)
- **Speaker labels.** The native diarization helper found two anonymous voices in a public 30 s pyannote sample. In a separate generated Korean A/B/A/B recording, it assigned four clusters. A returning speaker can receive a new label. These fixtures do not establish accuracy on human Korean or English meetings.
- **Saving and recovery.** Stop saves original audio before processing unread speech from disk. A failed manifest write retains a retryable recording snapshot. Starting another recording can interrupt finalization of the previous one. The sidebar marks pending work and the document offers **계속** to resume. When a retry finds no speech in the remaining audio but saved captions contain text, **현재 자막 사용** preserves the visible text and corrections. [Finalization tests](../Tests/SiftAppTests/LocalFinalizationTests.swift)

## Follow-up corrections

A mixed playback had produced an unsupported short “Thank you” after the public JFK passage. Separate-track replay located it in the system track; the microphone returned no rows. The live decoder now corroborates narrowly defined short trailing segments with a word-aligned pass before removing unsupported text. A genuine spoken sign-off remains in the regression fixture. The corrected live mixed run above contained no extra sign-off. This does not establish general hallucination-free recognition.

Blocked Core Audio calls now have a bounded caller wait, serialized late rollback and protection against duplicate starts. Microphone-only capture may proceed while an earlier system request is quarantined. At that revision, the 15-second bound covered system-tap preparation only. A subsequent mixed-input start took approximately **40 seconds** before its 66.981-second capture. The OS permission-service log had a 36.86-second request/connection interval before the sampled tap/microphone setup, but it did not identify the permission or response time. This supports a permission-service delay as a hypothesis, not a proven cause. The later microphone correction below adds separate bounds. Total cold-input startup remains under qualification; the one-button workflow is not a guarantee of instantaneous capture.

Cancelled or failed finalization now reports its saved pending state in the floating window. Local work can be cancelled from Quit; shutdown waits for cleanup and saves edits and the resume point. New managed model-download stages are reclaimed after process exit under an ownership lock, while active transfers remain protected. Legacy unmarked stages from earlier builds are retained because another older process may own them.

The final correction moves microphone engine setup and teardown to a serial background owner. Separate caller waits are bounded to 60 seconds for a microphone permission decision, 15 seconds for microphone hardware preparation and three seconds for hardware stop. Cancelling preparation does not wait for a blocked native call: late completion is cleaned up before another request can acquire that device. The sidebar, document and Recording menu offer **준비 취소**, and Quit offers **준비 취소 후 종료**. Synthetic blocked-device, late-success, permission-wait, save-retry and capture-start race tests passed; these are not physical latency measurements.

## Qualification limits

An audio-engine configuration change, including a headset becoming the default input or a sample-rate change, currently ends capture and preserves the audio already saved. Physical device transitions remain unqualified. Simultaneous inputs can capture the same speaker through both the system track and the microphone. Sift has no acoustic echo cancellation or pre-recording free-space check. Two-hour sessions with large attachments, clock drift, sustained power use, lower-memory Macs, Bluetooth or input changes mid-recording, macOS 14 fallback capture, VoiceOver, and physical Korean IME use still need qualification. Broader transcription and speaker accuracy need human-labeled recordings. Model recommendations reflect memory and selected quality settings. Battery life and long-summary processing time remain unmeasured.

## Installed build and delivery

The final integrated checks completed on 3 December 2026 at 02:55 KST: all three commands exited 0 after the final source edits. Version **0.2.0 (2)** was installed at `/Applications/Sift.app` at 02:56 KST after retaining the previous app outside the repository. Strict signature verification and the installed MCP protocol check passed. The installed binary matched the tested package; no isolated-test-library environment override remained. Existing recordings, models and settings stayed in their original data directory.

In the installed app, Settings showed Korean microphone capture, **Whisper Large v3 Turbo installed and ready**, SpeakerKit installed, and Qwen3 8B installed. Automatic summary remained off; manual summary/title generation was available.

App executable SHA-256: `0bfa1431d3346d9692bfa44f9ddd310c340d41386c981ddc8094dd2167a5c553`.

Public build results are available in [Build and test](https://github.com/underconnor/Sift/actions/workflows/ci.yml).

## Independent review

Two separate Claude Opus reviewers inspected the implementation as a demanding everyday Korean-speaking user and a reliability/data-ownership reviewer. Their seventh-round decisions were **7.5/10** and **8/10**, both **accepted as a usable local developer preview**. Neither reported an unresolved severe source or data-loss defect. These are reviewer judgments, not accuracy or battery measurements.

Both closed the startup cancellation and synchronous microphone concerns after inspecting the corrective code and race tests. The UX reviewer identified misleading “listening” text during preparation and after cancellation: the final correction now distinguishes preparation, uses a neutral preparation indicator and provides Cancel in the floating window. Their final delivery conditions require a fresh installed build and green public CI. Cold-start, device-transition, accuracy and energy limits remain explicit. A cancelled preparation keeps its document and any notes; the reviewers considered the resulting empty failed row a minor design preference, not data loss.

The agy Neon High source reviews resulted in clearer local-upload wording, actual scroll-follow behavior, stronger control contrast, visible download progress, whole-number download percentages and a larger Settings hit target. A suggested dark-switch recoloring was not applied because inspection of the running app showed a readable native selected state. Source reviews do not substitute for the physical checks above.
