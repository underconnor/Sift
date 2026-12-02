# Local verification, 3 December 2026

Sift’s local capture, transcription and summary workflow was exercised on an Apple M5 Pro with 48 GiB of memory running macOS 27.2.1. Physical tests used an isolated library, newly recorded room noise, and public or generated speech. Existing personal recordings were excluded. Model files and recordings stayed outside the repository.

## Integrated build and tests

`swift test` reported **191 cases across seven test bundles, with 189 passed, two skipped and zero failures**. Both skips were opt-in summary model transfer tests, one for a full compact-model download and one for cancelling an active download. The installed 8B summary model, speaker model and Whisper model ran during this suite.

| Test bundle | Passed | Skipped |
| --- | ---: | ---: |
| Transcription | 31 | 0 |
| Summary | 13 | 2 |
| Speakers | 6 | 0 |
| Local transcription | 23 | 0 |
| Core | 26 | 0 |
| Capture | 37 | 0 |
| App | 53 | 0 |

`scripts/build-app.sh` produced `build/Sift-release.app` and passed strict recursive signature verification. The packaged `sift-mcp` passed the stdio integration check for initialization, tool discovery, notifications, library and resource reads, path boundaries, and recovery after malformed or oversized messages. This development build uses an ad-hoc signature. Apple notarization remains outstanding. [Build script](../scripts/build-app.sh) · [MCP integration check](../scripts/test-mcp.py)

## Physical app checks

| Input or action | Observed result |
| --- | --- |
| Built-in microphone | The saved original was **316.888 s**. About three minutes of room noise produced no visible captions. Generated Korean speech then appeared before Stop, and searching for `금요일` found the final sentence while recording. The original and final transcript were saved with no pending marker or warning. |
| System audio | Sift recorded a **36.910 s** CAF through Core Audio with audio-only permission granted, combined screen/audio access disabled, and speaker output muted. The public English JFK passage appeared before Stop, including its ending in the floating caption window. The saved transcript had no pending marker or warning. |
| Simultaneous inputs | A corrected **66.981 s** run retained both originals and mixed AAC with matching duration. The public English passage appeared before Stop without the previously reproduced trailing sign-off; final text had no pending marker or error. Sentence seeking and original track selection were checked in the preceding mixed run. |
| Summary and navigation | Sift generated a Korean title and a two-sentence summary from the new microphone recording. While it ran, the tester switched to Notes and typed a note. Both the note and selected tab survived completion. Opening Summary showed the next-semester topic and the Friday-morning meeting. |

An earlier 34.888 s room-noise recording had produced repeated invented Korean captions. This prompted a SoundAnalysis speech gate. Replaying the same recording after the change invoked Whisper zero times and produced zero captions. A separate speaker-to-microphone replay retained two Korean sentences through trailing room noise. Output mute and volume were restored after physical testing.

## Offline inference and saved data

- **Live transcription.** With outbound IP connections denied, the production controller received generated Korean speech and public English speech on two paced 16 kHz inputs. With the model installed, preparation took 3.238 s, first text arrived 2.986 s after feeding began, and the feed lasted 11.040 s. Both languages appeared before Stop. File-based finalization retained the Korean Friday sentence. Detaching the live consumer took 0.000504 s. These measurements cover controller callbacks. Device shutdown time and screen rendering latency were outside the test. An earlier first Core ML specialization took 79.408 s. [Controller fixture](../Tests/SiftAppTests/LocalPipelineIntegrationTests.swift)
- **Noise and quiet speech.** Digital silence and a four-second seeded white-noise fixture returned no speech. A generated Korean fixture attenuated to −50.59 dBFS remained recognizable. Distant or masked voices can still be missed. Manual quiet-speech re-transcription bypasses the gate and can produce text from noise.
- **Summaries.** Qwen3 8B produced a Korean title and retained the stated Friday deadline and 37,000-won budget from a short bilingual fixture. The app stores the model identifier and transcript fingerprint with each revision and preserves manually edited titles. New summaries built from multiple sections are labeled in the UI. Later passes check supporting quotations against intermediate summaries, so a final point can lack a verified quotation from the original transcript. [Summary tests](../Tests/SiftSummaryTests/LocalSummaryTests.swift)
- **Speaker labels.** The native diarization helper found two anonymous voices in a public 30 s pyannote sample. In a separate generated Korean A/B/A/B recording, it assigned four clusters. A returning speaker can receive a new label. These fixtures do not establish accuracy on human Korean or English meetings.
- **Saving and recovery.** Stop saves original audio before processing unread speech from disk. A failed manifest write retains a retryable recording snapshot. Starting another recording can interrupt finalization of the previous one. The sidebar marks pending work and the document offers **계속** to resume. When a retry finds no speech in the remaining audio but saved captions contain text, **현재 자막 사용** preserves the visible text and corrections. [Finalization tests](../Tests/SiftAppTests/LocalFinalizationTests.swift)

## Follow-up corrections

A mixed playback had produced an unsupported short “Thank you” after the public JFK passage. Separate-track replay located it in the system track; the microphone returned no rows. The live decoder now corroborates narrowly defined short trailing segments with a word-aligned pass before removing unsupported text. A genuine spoken sign-off remains in the regression fixture. The corrected live mixed run above contained no extra sign-off. This does not establish general hallucination-free recognition.

Blocked Core Audio calls now have a bounded caller wait, serialized late rollback and protection against duplicate starts. Microphone-only capture may proceed while an earlier system request is quarantined. The 15-second bound applies to system-tap preparation, not every macOS permission or microphone initialization step. A subsequent physical start was slow before its 66.981-second capture. The OS permission-service log had a 36.86-second request/connection interval before the sampled tap/microphone setup, but it did not identify the permission or response time. This supports a permission-service delay as a hypothesis, not a proven cause. Total cold-input startup remains under qualification.

Cancelled or failed finalization now reports its saved pending state in the floating window. Local work can be cancelled from Quit; shutdown waits for cleanup and saves edits and the resume point. New managed model-download stages are reclaimed after process exit under an ownership lock, while active transfers remain protected. Legacy unmarked stages from earlier builds are retained because another older process may own them.

## Qualification limits

An audio-engine configuration change, including a headset becoming the default input or a sample-rate change, currently ends capture and preserves the audio already saved. Physical device transitions remain unqualified. Simultaneous inputs can capture the same speaker through both the system track and the microphone. Sift has no acoustic echo cancellation. Two-hour sessions with large attachments, clock drift, sustained power use, lower-memory Macs, Bluetooth or input changes mid-recording, macOS 14 fallback capture, VoiceOver, and physical Korean IME use still need qualification. Broader transcription and speaker accuracy need human-labeled recordings. Model recommendations reflect memory and selected quality settings. Battery life and long-summary processing time remain unmeasured.

## Installed build and delivery

The final integrated checks completed on 3 December 2026 at 02:31 KST: all three commands exited 0 after the final source edits. Version **0.2.0 (2)** was installed at `/Applications/Sift.app` after retaining the previous app outside the repository. Strict signature verification and the installed MCP protocol check passed. The installed binary matched the tested package; no isolated-test-library environment override remained. Existing recordings, models and settings stayed in their original data directory.

In the installed app, Settings showed Korean microphone capture, **Whisper Large v3 Turbo installed and ready**, SpeakerKit installed, and Qwen3 8B installed. Automatic summary remained off; manual summary/title generation was available.

App executable SHA-256: `68a2394c98d3214d027f741d826bc3975de5a9a02274afd5689bf8f6f438b2c1`.

Public build results are available in [Build and test](https://github.com/underconnor/Sift/actions/workflows/ci.yml). Final independent reviewer dispositions follow separately.
