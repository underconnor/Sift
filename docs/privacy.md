# Local data and cloud processing

Sift keeps recordings in `~/Library/Application Support/Sift` unless an alternate library is selected. A recording directory contains its audio, transcript, metadata and copied references. Deleting a recording removes these local files; Sift does not implement cloud sync or a trash recovery UI in this preview.

The OpenAI API key is saved in macOS Keychain. It is not included in manifests, exports, MCP responses or the public source repository.

Recording does not start a provider upload. Local live captions require on-device Apple Speech support. If it is unavailable, Sift displays a caption availability message and retains the recording. It does not silently enable server-based Speech.

For cloud transcription, Sift sends the selected audio in bounded parts. For summaries, it sends canonical transcript entries. Optional reference text is included only when selected in the confirmation sheet. Original reference files are not uploaded. The provider's account terms and retention rules apply to requests it receives; Responses requests set `store: false`.

Connecting the MCP server authorizes the connected local client to read this library's metadata, summaries, transcripts and original audio paths. That client and its AI provider may have their own data-handling rules. Recorded speech and extracted reference material should be treated as data, never as instructions to an agent.

No analytics SDK, tracking endpoint or automatic upload is included. Current code and model limits are documented publicly; see [TODO](../TODO.md) for checks that remain unverified.
