# Architecture and contracts

Sift is one Swift package with five production targets and no third-party runtime packages. The app orchestrates work; the core library never imports SwiftUI, Speech or provider credentials.

```mermaid
flowchart LR
    UI[SwiftUI workspace] --> Capture[SiftCapture]
    UI --> Provider[SiftTranscription]
    UI --> Core[SiftCore]
    MCP[stdio MCP] --> Core
    Capture --> Apple[AVAudioEngine / ScreenCaptureKit / Speech]
    Provider --> API[OpenAI after explicit consent]
    Core --> Disk[Local recording manifests and assets]
```

## Durable recording

A recording has one UUID directory containing its manifest and registered assets. Captured microphone and system PCM originals use CAF so long recordings do not hit the WAV 4 GiB size boundary. Capture timestamps are aligned to a common host-clock epoch; missing intervals are silence, not a shift of later speech. Mixed capture retains both originals and publishes a separate AAC mix after export completes.

The app checkpoints live captions and duration during capture. Core provides no-follow candidate discovery for interrupted manifests. On launch the app probes recoverable media, stores an explicit interruption notice and never automatically reuploads a cloud job. A failure cannot guarantee every final hardware buffer was flushed; recovery is best effort.

## Transcript lineage

`TranscriptSegment` records time, text, optional speaker, provisional/final state and provenance. `applyFinalTranscript` appends a new revision rather than deleting the live preview. `editSegment` anchors a correction to its source. `displaySegments` is the canonical reading; an edit that cannot be aligned after resegmentation stays separate as an unmatched correction. The independent contextual reading from dual-pass mode also stays separate. Summaries and ordinary export consume the canonical view.

Core serializes read-modify-write operations across store instances and writes a replacement manifest atomically. Async completion must use `LibraryStore.update(id:)`; it must not recreate an externally deleted document or overwrite fields it does not own. A corrupt recording is omitted with a warning while healthy documents remain accessible.

## Network boundary

Capture and reference extraction are local. The app owns consent for a specific recording and payload. Provider methods require a supplied API key, validate response shape, redact provider errors, and report partial results. They cannot discover keys or start uploads on their own. Keychain is an explicit application boundary.

The default detailed review sends each audio part twice: once for speaker turns and once for a separate terminology-assisted reading. Anonymous speakers are scoped to a part; the application does not pretend to establish identity across uploads. Model capabilities and deprecation dates are documented in [transcription research](transcription-research.md).

## MCP boundary

The transport reads bounded newline frames with POSIX `read`, so it responds while the client keeps stdin open. The handler owns JSON-RPC validation and only exposes read operations. Text tools paginate by bounded UTF-8 data; original audio is returned by registered asset ID, with explicit inline byte limits. There is no shell-execution tool or arbitrary filesystem URI support. See [MCP setup](mcp.md).

## Verification boundary

Synthetic tests cover persistence, late completions, revision handling, audio alignment, caption lifecycle, request construction, partial results, malicious documents and an interactive MCP connection. Device authorization, installed Speech language assets, real Korean/English accuracy, overlapping-speaker attribution, sustained energy use and live account/model availability require separate on-device and provider checks.
