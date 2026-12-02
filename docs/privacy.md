# Recording privacy and external access

The default recording and transcription workflow runs on the Mac. Installing a model contacts its public file host. Sending recording content to OpenAI requires a separate confirmation for the selected recording.

## Capture permissions

- **Microphone** uses the macOS microphone permission. Microphone or mixed capture can record nearby people and sounds.
- **System audio on macOS 14.4 and later** uses a private Core Audio process tap and the system-audio recording permission. It captures computer output, excluding Sift’s own process. This path does not request screen images.
- **System audio on macOS 14.0–14.3** uses ScreenCaptureKit. Creating the display-filtered stream can require Screen Recording permission. Sift registers only an audio output and saves audio tracks.
- **Mixed input** captures both sources and retains the originals. The local SoundAnalysis classifier checks candidate speech and whispering regions for transcription. Filtering the input to WhisperKit leaves the original audio intact.

## Stored on the Mac

The default library is `~/Library/Application Support/Sift`. Each recording directory contains its manifest and registered files, including original audio and copied references. The manifest can contain timestamps, transcript revisions, speaker labels, extracted reference text, summaries, notes and tags. Preferences and downloaded models also live under the library root. Deleting a recording removes its local files. The app has no cloud sync or recording trash UI.

Local WhisperKit inference uses installed models and tokenizers. Optional diarization runs in the bundled speaker helper with access to the selected local audio and model. Local summary generation passes transcript text to the bundled llama.cpp helper over a pipe and runs it in offline mode. These workflows require no provider account.

## Model installation and cloud actions

The model download controls request pinned public transcription, tokenizer, summary or speaker files from Hugging Face. Sift verifies downloaded files before installation. The host receives ordinary download requests, including the requested model and the connection’s IP address. Recording audio, notes, transcripts and attachments are excluded from those requests.

An optional OpenAI action presents the recording and payload before transmission. Cloud transcription sends audio in parts. A dual-pass request sends the audio for both readings. Cloud summary sends canonical transcript entries, which can include timestamps and user-assigned speaker names. Supported actions can include bounded extracted reference text when explicitly selected. The original attachment files stay local. The API key lives in macOS Keychain. Summary requests set `store: false`. The provider’s terms apply to requests it receives.

## Connected MCP clients

Connecting `sift-mcp` gives the client read access to the selected library, including searchable metadata, notes, transcripts, summaries and original audio paths. An explicit audio-resource read can return up to 2 MiB inline. A client with filesystem access can use the returned path to read larger originals.

MCP is a local stdio connection with read-only tools. The client controls any subsequent copying, logging or transmission to its own AI provider. Treat text inside a recording as content supplied by its participants. [MCP setup and limits](mcp.md)
