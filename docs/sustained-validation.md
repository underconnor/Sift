# Sustained local validation

Status: uninterrupted measurements deferred by the user on 3 December 2026. The completed short tests and pending final native check are separated below; no two-hour native result or valid energy comparison is claimed.

## Current build 7 verification

The delivered developer preview is **0.3.1 build 7**. Its source-frozen suite ran **273 cases: 258 passed, 15 optional skips, zero failures**. Optimized test compilation, release packaging, strict local signature validation, bundled MCP integration and four accuracy-scorer tests passed. The latest 32 selected/automatic-language live session replays also passed with unchanged text and timings. [Accuracy method and results](local-accuracy-validation.md)

LocalCaptionSession SHA-256 is `9093c60b2f550f213074b11ab0968c0072c84d9735a1d50d988da776a6e6c6b0`. Installed `/Applications/Sift.app/Contents/MacOS/Sift` SHA-256 is `019ba4f992df3cce0081b78a0523e903059758c039a12d45d9d0a7960bcefc73`. The previous application was backed up outside the repository; existing recordings and settings were preserved.

A final-source 34 s optimized paced-PCM test passed all `m5-fleurs-v2` gates. Both 544,000-frame scheduled originals matched exactly, with 210 zero-valued trailing frames. First controller text arrived at 2.643 s; maximum packet lateness was 0.0170 s; lag warnings, discontinuities and capture errors were zero. Saved-audio finalization took 0.158 s and retained four Korean/English rows with no pending work or stored error. Wall and host clocks differed by less than 0.001 s. This tests the app Stop orchestration, not microphone/system hardware or rendered display latency. It does not exercise the post-60 s memory-growth gate.

An earlier build 6 attempt ran alongside accelerated accuracy inference and failed the zero-lag-warning gate with two warnings, despite complete original samples and successful finalization. A repeat after other test inference stopped passed; the final build 7 run also passed without competing test inference. The failed result remains part of the record. This is a shared-machine load observation, not a controlled performance comparison.

**Final installed microphone capture passed a short native check.** After an earlier build 6 attempt was blocked by the locked screen, the user authorized a silent real-input workflow on build 7. Live captions were observed during recording, and Stop saved an original microphone asset lasting 141.6365 s, about 22 s beyond the nominal two-minute target. The document reached ready with 34 live and 35 final rows, no pending finalization and no stored error. No playback, volume adjustment, screenshot or transcript-content collection occurred. The recording remains in the user's normal library; it is not a benchmark fixture or a reference-scored accuracy sample. UI segment-start times were not treated as decoding latency. The earlier build 5 system-audio and keyboard evidence remains labeled below. This short microphone check does not qualify two-hour behavior or every input transition.

Hosted [GitHub Actions run 47046217800](https://github.com/underconnor/Sift/actions/runs/47046217800) passed Swift tests, the accuracy scorer, macOS packaging, MCP protocol checks and artifact upload for code commit `827b23d8a1f238bb59ac5b2da36188251fb3b0a9`.

## Independent review disposition

Actual Claude Opus high reviewers used separate Korean-user UX and reliability roles, alongside agy Neon High. Their earlier findings led to fixes for lost provisional replies, previously undecoded post-cut speech, partial utterance coverage, overlapping commit groups and padded-timestamp text loss. The final three code reviews reported no remaining material code finding and conditioned acceptance on full checks, packaging/MCP and 32 live replays. Those automated conditions passed on the final source. The final native microphone check then passed; deferred measurements and broader hardware qualifications remain open.

The implementation retains the most recent recognized text when the classifier misses an already-visible utterance. That can leave later text provisional until a fresh recognition, Stop/gap or the bounded 16 s window. Forced finalization is not independent two-pass corroboration. Approximate timestamps, continuously merged speech, gating/model omissions and very short isolated input remain recognition limits, documented with the accuracy results.

## Interrupted pilot

The first 300 s recording-only PCM arm passed all timing, checkpoint, memory and original-sample checks. The captions arm retained every scheduled original sample but failed the preregistered zero-lag-warning requirement with 10 warnings. Capture host time advanced 300.010 s while civil time advanced 1,333.825 s: a 1,033.816 s difference. The one-second sampler independently recorded wall-clock gaps of 210.6, 234.9 and 588.5 s while its active monotonic intervals remained about 1 s. macOS power logs identify clamshell/maintenance sleep during this arm, and the power source had changed from the initial AC setup to battery.

Consequently, the sequence stopped after its second arm. It is an interrupted pilot on the prior session-boundary candidate, not an ABBA comparison or a final-build energy result. No average-watt difference or battery-life estimate is published from it. The user explicitly deferred the continuous trial after this diagnosis. The updated m5-fleurs-v2 harness rejects wall/host-clock divergence above 1 s. The sampler records and rejects suspend/clock divergence, power-state changes and an optional unexpected AC/battery source. A future run still needs a fixed power source and a Mac kept awake before claiming uninterrupted capture.

The installed 0.3.1 build 4 pilot candidate separately passed an 80.415667 s actual system-audio smoke with public KO/EN speech visible before Stop, live Cmd+K search, three final rows, preserved system CAF and no pending/error state. A 34 s optimized integration on the previously problematic Korean clip passed the real app stop/endLive/saved-tail path. These short trials do not replace sustained hardware validation.

## Earlier build 5 short integration

The earlier 0.3.1 build 5 source passed a separate 34 s optimized, paced PCM integration using the previously problematic Korean utterance and public English speech. Both 544,000-frame originals matched their scheduled input exactly; the writers added only 67 zero-valued trailing frames. First controller text arrived at 2.673 s, maximum packet lateness was 0.0167 s, and no lag warning or reader discontinuity occurred. Saved-audio finalization took 0.178 s and retained Korean and English text with no pending work or stored error. Wall and host clocks differed by less than 0.001 s. This exercises the app Stop orchestration and `m5-fleurs-v2` clock guard, not hardware capture or sustained memory/energy behavior.

The source-matched full suite ran 266 cases: 251 passed, 15 optional cases skipped, zero failures. Optimized test compilation, app packaging, packaged MCP integration and four scorer checks passed. LocalCaptionSession SHA-256 is `6b10ef12985fe1356b6adbc0827cd105c24bb4bbcfccd524ea96c2791a70146b`; the installed app executable SHA-256 is `286a127c88dba4a7e4a795d403ea606486f824fdc36ab0aa83f8a2868dd2f25e`. Strict local signature verification passed. The build 5 native repeat below used that exact installed executable.

## Installed build 5 native repeat

The exact installed executable recorded 77.122229 s of actual system audio from a public Korean/English playback cycle. Both languages appeared before Stop; Cmd+K found “driver behavior” in the active recording at 00:42. The recording saved ready with the system CAF and three final rows. This is functional bilingual evidence, not a perfect transcript: English included “stunning traffic flow” for “studying traffic flow”.

Settings click → Tab → Down moved from the focused model page to Speakers, then Up returned to the model page. Library click/reclick used only the selected fill; Down selected the next document and restored the keyboard outline. Tab did not reach a distinct unselected recording row under either the default keyboard mode or an app-only keyboard-navigation override, so that specific library Tab-to-arrow scenario remains unverified. System-wide keyboard settings were unchanged. Both isolated sessions exited and prior audio settings were restored. Full VoiceOver, native-dark interaction, Korean IME and device transitions remain unqualified.

## Conditions and evidence boundaries

The test host is an Apple M5 Pro Mac17,12 with 48 GiB memory. Initial inspection found AC power at 100% charge; each actual phase must use its recorded power state, which later changed to battery. Existing applications remain open; no user applications are force-quit. Other work, display activity, temperature and background services can affect whole-machine power. No battery-life extrapolation is justified.

Use public Google FLEURS Korean and English speech and isolated libraries under `~/Library/Caches/Sift/Validation-20261203`, outside the repository. Original private recordings are never fixtures. Preserve source hashes, exact executable hashes, timestamps, process counters and logs. See [accuracy validation](local-accuracy-validation.md) for dataset attribution and reference selection.

## Deferred trial plan

1. Optimized PCM integration: paced 250 ms inputs exercise actual `CaptureAudioIO`, original writers, the local decoder, workspace checkpoints, stop and finalization. The original PCM is checked frame by frame after capture. This bypasses microphone/HAL hardware and the visible SwiftUI app, so it is never labeled a hardware recording.
2. Actual packaged-app system-audio capture: a public KO/EN schedule plays through macOS while the app records for at least two wall-clock hours. Confirm text before Stop, inspect checkpoints without reading production data, preserve original audio, then verify duration, language coverage, playback and errors. Observe the actual app with native GUI automation. This qualifies one device/configuration, not every microphone, device change or sleep transition.
3. Controlled PCM power comparison: use the same optimized bundle, fixtures, schedule, pacing, sampler and models for recording-only and captions-on. Run four equal 300 s arms in off/on/on/off order, omit the initial 30 s from each primary steady-state comparison, and retain the complete samples. No other local inference or builds during designated comparison windows. Record whole-machine contamination rather than silently filtering unfavorable samples.

## Power method

`powermetrics` requires administrator authentication here, so it is not available for this unattended trial. The temporary [macmon 0.12.2](https://github.com/vladkens/macmon/blob/v0.12.2/readme.md) binary is verified against the release asset SHA-256 (`e54ba1424a36f1128d7a2c7aa2ca156768bef456b920902b5b4fc7f8e82ab711`). It reads Apple's private IOReport/CLPC counters without a privileged service. This host reports changing CPU/GPU/package counters. They are device-reported estimates, not an external calibrated wattmeter.

`scripts/power-sample.py` records one-second CPU/GPU/ANE/chip/system power samples plus AC/charging state, temperature, display power and memory. System, adapter and chip values have different scopes and must not be added together. ANE/GPU counters include other processes. Never label their whole-machine difference as exact Sift energy.

`scripts/power-probe.c`, compiled against the current macOS SDK, reads `proc_pid_rusage(RUSAGE_INFO_V6)` for only the selected test PID: cumulative CPU time/energy, resident memory, physical/neural footprint, disk bytes and wakeups. Mach CPU ticks are converted using the host timebase (125/3 on this host); a three-second CPU workload cross-check agreed with Python process CPU time after accounting for the initial 0.2 s sampling delay. Counter deltas require the same process start identity; a reused PID invalidates the sample run. CPU energy excludes GPU/ANE energy; zero/unavailable counters must be reported as unavailable rather than inferred. Integrate finite system watt samples against actual elapsed time, and report process CPU time independently. A debug build is unsuitable for the primary comparison.

Align phase windows by Unix timestamps, not by assuming Python monotonic and capture host clocks share an epoch. Validate that samples cover the entire selected capture interval before computing any comparison. For the deferred native trial, sample the app with its explicitly verified PID for the whole run. The headless harness includes feeder/checkpoint-test overhead; its results do not establish full app/UI energy.

Before collecting the comparison, the M5 fixture acceptance bounds are: packet lateness ≤1 s, final feed overrun ≤2 s, zero lag warnings/discontinuous frames, nonzero delivery on both sources, maximum reader backlog ≤8 s and undelivered tail ≤2 s, first text ≤10 s, advancing-caption lag ≤12 s, no caption staleness above 20 s after initial startup, checkpoint lag ≤6 s, finalization ≤30 s, peak RSS ≤4 GiB and RSS endpoint growth after 60 s ≤256 MiB for runs of at least 180 s. These are engineering checks on this fixture, not universal hardware performance promises. The actual app additionally requires every complete public KO/EN playback cycle to appear in live checkpoint text, no capture/finalization errors, correct audio duration, and the same memory-growth review. Score its repeated references separately from the broad corpus; repetitions cannot increase corpus diversity.

## Review and release criteria

Independently review protocol and measured results with demanding Korean-user UX and reliability/measurement personas, plus agy Neon High. Fix reproducible product defects and rerun affected checks. Keep unsupported accuracy claims, unmeasured physical transitions, and paid-provider qualifications explicitly open. Build/test/package and verify the delivered artifact after source freeze.
