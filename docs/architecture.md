# Architecture

Sift is a native macOS 14+ SwiftUI recorder. The app saves audio first and runs transcription, summary generation and speaker analysis on the Mac using installed models. The Swift package pins Argmax OSS Swift 1.1.1 for WhisperKit and SpeakerKit. The app bundle also contains a llama.cpp summary runtime. [Package manifest](../Package.swift) · [Third-party components](third-party.md)

| Component | Responsibility |
| --- | --- |
| SiftApp | Owns recording sessions, navigation, model readiness, playback, consent and work attached to each recording ID. |
| SiftCapture | Captures microphone and system audio, writes aligned PCM originals and supplies timestamped 16 kHz mono samples for local transcription. |
| SiftLocal | Installs verified WhisperKit models and tokenizers. Runs live sessions and file transcription using local speech detection. |
| SiftSummary | Installs a Qwen3 GGUF model and invokes the bundled llama.cpp helper offline to produce a title and summary. |
| SiftSpeakers and SiftSpeakerHelper | Run optional SpeakerKit diarization in a separate process and align anonymous speaker intervals to transcript segments. This path requires Apple silicon and macOS 15 or later. |
| SiftCore | Owns document and preference models, atomic library storage, transcript and summary history, search, export and the read-only MCP handler. |
| SiftTranscription | Extracts reference text locally and owns the optional OpenAI client and Keychain access. |
| SiftMCP | Serves the Core handler over newline-delimited JSON-RPC on stdio. |

## From Record to a saved transcript

Record uses the input and language saved in Settings. Microphone capture uses AVAudioEngine. System capture uses a Core Audio process tap on macOS 14.4 and later. On macOS 14.0–14.3, ScreenCaptureKit supplies audio from a display-filtered stream. Both system paths exclude Sift’s own audio.

Each input writes its own CAF original against a common session clock. A separate reader feeds bounded PCM chunks to a local caption session for each input. SoundAnalysis identifies candidate speech and whispering regions before WhisperKit decodes them. The workspace displays provisional text and checkpoints confirmed progress. Delayed caption processing can catch up from the saved originals.

Stop commits the original tracks and available text. For mixed capture, the app can then produce a separate AAC mix. When transcription still has work to do, the manifest records the time where it should resume. A successful completion clears this marker. Reopening a recording with unfinished work exposes a resume action. The app also checks interrupted captures for recoverable originals.

## Document history

The library writes each recording under `recordings/<UUID>/recording.json`. Store updates lock the current document and atomically replace its manifest. An unreadable manifest produces a warning while healthy recordings remain accessible.

Final transcription appends a revision. Text corrections point to their source and remain available if later timing changes prevent a match. A reading generated with reference terminology is kept separately for comparison. A local summary records its model, time and transcript fingerprint. The app preserves previous summaries and manually edited titles.

MCP reads these same manifests. Its transcript tool flags an ongoing recording or deferred finalization as incomplete. The server exposes paginated text and registered audio resources. [MCP setup and limits](mcp.md)

## Verification

On the test Mac, English system audio produced live text with audio-only permission, and Korean speech captured by the built-in microphone was searchable before Stop. These checks establish behavior for those recordings. Broader Korean and English accuracy, overlapping-speaker attribution and sustained energy use require representative measurements. [Local verification](local-verification.md)
