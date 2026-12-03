# Transcript reader, search and model settings

## Reading and selecting text

A saved transcript opens as one native macOS text view. Drag across sentences, speaker headings or paragraph breaks, then use ⌘C to copy the selection. An unmodified single click on spoken text seeks to the start of its source segment. The player stays paused if it was paused. Modifier-assisted selection, drags and repeated clicks leave the playhead in place. Selection stays anchored to the same passage when Timeline or speaker labels change. Copy retains speaker names and timestamps while omitting interface status badges.

During recording, captions update in separate paragraph views. A drag selection stays within one paragraph. Use **Copy transcript** for the full text available so far. Scroll back to read earlier captions, then choose **Latest captions** to resume following the end.

Short consecutive segments with compatible speaker, timing and revision appear as a paragraph. A saved correction keeps its own ID, parent and text. Where a correction has a unique match in the selected transcript, the reader uses that segment’s timing, revision and speaker. Ambiguous corrections remain under preserved edits. The paragraph editor exposes the original passages. The **Timeline** preference controls displayed timestamps and the speaker timeline and persists when switching recordings.

Automatic speaker labels use first-appearance order in the selected transcript, such as **Speaker 1** or **화자 1**. A speaker may receive a different number in another independently processed audio part. Newly entered names are stored as revision-scoped user overlays. They display as entered, even when they look like an automatic label, while original provider metadata and prior revisions remain unchanged. Displayed rows carry an explicit manual-name flag. Older manifests lack this flag. If a historical manual name exactly matches a generated label for that speaker ID, Sift cannot recover how it was entered. Renaming it again records that choice. The display label is also available to MCP clients. [MCP transcript fields](mcp.md#transcript-speakers-and-history)

The compact sidebar recorder shows recording status, level and Stop. The document’s scroll area extends behind the floating player, with enough space at the end to bring the last passage above it. Collapsing the sidebar lowers the minimum window width from 960 to 620 points.

## Searching the library

Open ⌘K and type. The library builds its SQLite index on first activation and synchronizes changes when reopened. Search can read current documents while the index is being built, and includes the active recording’s unsaved caption text. Transcript hits open at the source segment’s timestamp. **Settings → Search index** shows index status and provides rebuild and removal. Removing the index leaves document search available for that session. The next launch creates it again.

## Summary models and recording languages

Live captions use the selected local Whisper model. In **Settings → Summary**, choose on-device or API generation independently. The built-in OpenAI summary default is GPT-6 Luna. Choosing API for an after-stop summary queues a per-recording approval. The request contains transcript text and any reference text explicitly selected. Approval remains attached to the same recording and model if the reader switches documents.

The model list filters provider metadata to models Sift can call and price for the selected task. Refresh preserves a manual choice and reports when the provider omits it. Changing a credential clears the old discovery result. The supported adapters use these provider metadata endpoints. [OpenAI model list](https://developers.openai.com/api/reference/resources/models/methods/list) · [Anthropic model list](https://platform.claude.com/docs/en/api/models/list) · [Deepgram model metadata](https://developers.deepgram.com/guides/fundamentals/model-metadata)

Recording settings offer automatic detection and 16 named languages. Korean, English, Japanese, Chinese, Spanish, French, German, Italian, Portuguese, Vietnamese, Thai, Indonesian, Hindi, Arabic, Russian and Dutch use the same downloadable multilingual model. Settings shows whether the chosen model is installed. Reference-scored public speech covers Korean and English. Accuracy in the other 14 languages remains unmeasured. [Local speech accuracy](local-accuracy-validation.md)

## Verification and delivery

The earlier 0.3.2 (8) reader candidate, executable SHA-256 `b7ca1377c486f507a6514112d9bb3ca223b2691c3b1dffa59b7fd80d50efae3b`, completed 322 local tests with 304 passes, 18 skips and zero failures. The native checks below used an isolated synthetic library on the earlier packages in that series.

| Scope | Observed result |
| --- | --- |
| Reader and playback | At 620 × 680 with the sidebar collapsed, single clicks sought to 6.4 s and 5.6 s within distinct segments. Double-click selected a word and triple-click selected a paragraph. Drag, Shift-drag and ⌘C preserved the playhead. The copied text matched the native selection. |
| Layout and editing | At 960 points expanded and 620 points collapsed, controls stayed inside their columns. The final transcript, notes, expanded reference and context text could each scroll above the player. New recording, Search and Import were disabled while a paragraph draft was open. Saving displayed the edit. |
| Search and live reading | A fresh fixture library with three recordings indexed automatically. Two hits for the synthetic term showed the source timestamp 00:03. A simulated active recording showed both Stop controls and returned to the end with Latest captions. |
| Provider and language settings | An explicitly approved OpenAI metadata request from Settings returned two compatible summary models, including GPT-6 Luna. French was selectable, with shared model weights indicated in the UI. This check used no inference and sent no document. |

The final 0.3.2 (8) candidate, executable SHA-256 `4ca16ec71b4b0803f562c805216822688ec40a76a4280b37b1f492136a793af5`, completed **331 tests: 313 passed, 18 optional tests skipped, zero failures**. Packaging, strict signature verification and the bundled MCP open-pipe/protocol/path-boundary tests passed. The four accuracy-scorer tests also passed; speech inference was not repeated in this UI pass.

Two actual Claude Opus reviewers (Korean-user UX and reliability personas) and an agy Neon High supplied-source reviewer accepted the final corrections. Review findings led to preserved selection after paragraph regrouping, badge-free copy, exact clicked-segment playback, revision-scoped speaker renames, and removal of an unavailable rename action on unmatched edits. Their source acceptance does not replace runtime evidence.

The final native reader showed one text control spanning three synthetic Korean/English/emoji paragraphs at 620 × 680. Dragging and copying across all three preserved the exact selected text and kept playback paused at zero. The original clipboard was restored. Timeline toggling retained transcript focus and exposed the enabled paragraph actions. After selecting paragraph two and toggling Timeline, Edit opened only that paragraph’s two source passages. Renaming the third paragraph’s automatic Speaker 2 to the literal name Speaker 1 changed the active revision only; historical records with the same speaker ID were unchanged. Context-menu actions were enabled for the clicked paragraph. These checks used the final executable above.

The lecture that preceded this refinement was stopped and saved on the previously installed build. Its completion was checked using metadata only. Paid provider inference, broad language accuracy, uninterrupted two-hour capture and controlled power measurement remain outside this pass. [Sustained validation](sustained-validation.md)


## Installed delivery

The verified 0.3.2 (8) bundle replaced `/Applications/Sift.app` after a fresh idle check and normal quit. The previous bundle was retained in the local app-backup cache. The installed executable matches the final SHA-256 above; strict signature verification and installed-helper MCP checks passed. Normal launch opened the existing library without a test-path override, processing error, permission prompt or automatic capture. The app was left open and idle. Original audio, library files and Keychain credentials were not replaced.

Source commit [`1151d1d`](https://github.com/underconnor/Sift/commit/1151d1d0d9c2df68d97d95d8c6bb85b9a7dd4b5a) passed [GitHub Actions run 47109503722](https://github.com/underconnor/Sift/actions/runs/47109503722): Swift tests, accuracy scorer, app packaging, MCP smoke test and development artifact upload. The subsequent delivery-record change is documentation only.
