# Sift engineering

- Build a standalone native macOS app. Never use Vibe source or private recordings as fixtures.
- Architecture: SiftCore (portable domain/storage), SiftCapture (Apple capture/live captions), SiftTranscription (cloud providers/keychain), SiftApp (SwiftUI orchestration), SiftMCP (read-only stdio).
- Keep raw audio, original transcript and user notes; never silently replace user edits or invent speech from attachments.
- Data lives in Application Support/Sift, outside the repository. Secrets live in Keychain. Never commit recordings, keys or private files.
- Cloud uploads require a visible, per-recording opt-in. Local preview is separate from cloud finalization. Display failures honestly.
- Tests must exercise behavior. Run swift test and scripts/build-app.sh before declaring a release build ready.
- Public documentation must distinguish implemented, tested and remaining work. No unsupported quality or battery claims.
- Parallel file ownership is documented in .team/BRIEF.md. Do not edit another task's files or commit while other builders are running.
