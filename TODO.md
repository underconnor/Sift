# Sift implementation checklist

Checked items state what was built and how it was checked. Open items require additional evidence on a Mac, in a client, or against the provider. The [verification record](docs/verification.md) describes the fixtures, hands-on checks and remaining limits.

## Current validation pass

- [x] Measure referenced public human Korean/English local accuracy and document sample selection, normalization and stress cases. See [accuracy report](docs/local-accuracy-validation.md).
- [ ] Complete actual two-hour wall-clock native recording/transcription. Deferred by the user; the short native and PCM tests do not replace it.
- [ ] Measure sustained resource use and controlled captions-on/off power with explicit attribution limits. Pilot interrupted by clamshell sleep; user deferred the repeat.
- [x] Remove mouse-click focus outlines and repeat native keyboard navigation QA, including Settings arrows, Tab and a long library.
- [x] Obtain independent Claude and agy critiques, resolve supported code findings, repeat source-matched checks and install 0.3.1 build 7. See [review and delivery evidence](docs/sustained-validation.md).
- [x] Repeat short native recording on final build 7: authorized silent microphone workflow saved 141.6365 s and finalized without error. Earlier build 5 system capture remains separately recorded. Actual user content was not a benchmark fixture.
- [x] Confirm hosted CI for correction commit `827b23d8`: tests, scorer, app packaging, MCP and development artifact all passed. [Run 47046217800](https://github.com/underconnor/Sift/actions/runs/47046217800).

## Completed refinement pass

- [x] Cross-check every original instruction against implemented behavior and current QA evidence.
- [x] Improve small text/controls and replace dropdown-heavy model/input settings with clearer choices.
- [x] Add app language selection and retain separate transcription-language settings.
- [x] Add preconfigured API provider/model connections, key-only setup, estimated cost, usage and budget warnings. Cross-device sync stays deferred.
- [x] Add dedicated MCP and speaker-separation settings.
- [x] Add Cmd+K library search and index build/rebuild/status controls.
- [x] Refine document/category/table management and live-transcript motion.
- [x] Run faster Astra macro QA plus independent UX/reliability critique, fix supported findings, and repeat focused checks. Both final Claude personas accepted the local preview at 8/10; full checks and exact-install mixed capture passed.

See [refinement verification](docs/refinement-verification.md) for implemented versus tested boundaries. Final native repeat QA and independent acceptance passed. Unmeasured device/accuracy/energy and paid-provider qualifications remain listed below.

## Local-first milestone

- [x] Replace the unavailable Korean Apple Speech dependency with downloadable WhisperKit models and actual Korean/English offline inference.
- [x] Start capture directly, stream both input tracks with disk-backed backpressure, and finish pending text at stop.
- [x] Add persisted language, quality, hardware recommendation and manual-model settings.
- [x] Implement one recording sidebar and one document pane with a separate settings sidebar.
- [x] Add on-demand local summary/title, opt-in automatic summary, summary provenance and user-title protection.
- [x] Add optional local anonymous speaker analysis after recording with an isolated helper process.
- [x] Keep reference-assisted retranscription separate for review; retain originals and user edits.
- [x] Complete native UI checks and two independent Claude review dispositions: 7.5/10 and 8/10 accepted the local developer preview; see current verification limits.
- [x] Package, install and publish this local-first revision after builders hand off. The installed 0.2 app and bundled MCP passed their checks.
- [ ] Measure broad human-speech quality, sustained recording energy and device transitions.
- [ ] Cross-device cloud sync remains deferred. API provider expansion and budget/usage controls were restored in the later refinement request above.

The older checklist below records the original preview's evidence. [Current local verification](docs/local-verification.md) replaces its Apple Speech-only limitation.

## macOS app and recording library

- [x] Package and launch a standalone SwiftUI development app named Sift. The app, capture, transcription, storage and read-only MCP transport have separate targets.
- [x] Build an original app icon. Regenerate the PNG and ICNS from vector sources and decode all ten ICNS representations, including the dedicated 16 px drawing.
- [x] Present recordings as a native list or table with managed categories, favorites, tags, editable titles, notes and library search. Switch views in the running app and reopen saved edits in an isolated library.
- [x] Refine the right-hand document pane with a native toolbar, neutral text tabs, bounded reading width, visible segment actions and a compact playback bar. Inspect the running pane and render all five tabs in light and dark test windows.
- [x] Keep audio assets, live captions, final revisions and user edits locally. Exercise concurrent updates, failed writes, interrupted manifests, and preservation of unmatched corrections with fixtures.
- [ ] Complete a physical Korean input-method and VoiceOver workflow. Run the macOS 14 fallback on that OS.

## Capture, live captions and playback

- [x] Implement microphone, desktop audio and simultaneous capture. Verify sample values, clock alignment, original tracks and mixed output using generated PCM.
- [x] Implement a floating caption window and in-recording transcript search. Test partial/final caption handling, recognition-window rollover and timeout with simulated callbacks.
- [x] Implement permission and interruption reporting. Test cancellation during authorization, retained partial audio and startup recovery without prompting for access to a real device.
- [x] Implement speaker timestamps, playback, track selection, a seekable timeline and ten-second skips. Select a four-second timestamp in the running app and observe playback from that position.
- [x] Record actual microphone, system and mixed inputs; confirm live text, saved originals, playback and seeking in an isolated library. See the current local verification record.
- [ ] Qualify permission revocation, device changes, drift and recovery after a sustained session.
- [x] Replace unavailable Korean Speech assets with verified local model inference. Real GUI/live-input validation is tracked in the current milestone.
- [ ] Measure energy during representative recording sessions with captions enabled and disabled. Idle process samples alone do not measure recording power.

## Transcription, references and privacy

- [x] Expose six transcription choices including a two-pass speaker-plus-terminology mode. Inspect the picker and test model-specific request fields, response parsing and partial results with HTTP fixtures.
- [x] Keep speaker-labeled turns, independent terminology readings and user corrections separately. Test renamed-speaker fallback and access to corrections that no longer match a current turn.
- [x] Accept PDF, PPTX, TXT and Markdown references. Exercise local text extraction, optional bounded reference context and separate comparison text with generated inputs.
- [x] Generate summaries from the active transcript and keep them separate from editable notes. Check the summary request and output parsing offline.
- [x] Implement Keychain-backed API credentials and per-recording confirmation for cloud actions. Inspect the double-upload disclosure and test selection changes, missing keys and consented request identity.
- [x] Split long audio into bounded parts with source offsets. Test later-part failures, preservation of partial results and limited retry behavior.
- [ ] Exercise Keychain save, load and delete in the installed app. Run explicitly authorized paid requests for transcription and summary.
- [ ] Compare Korean, English and mixed-language recordings against human references. Measure word/character error, named-term accuracy, speaker and timestamp errors, latency and cost before recommending a quality winner.
- [ ] Test a long, real two-pass recording with references and a network interruption. Verify the cost and recovery experience for the affected account.

## MCP, review and delivery

- [x] Provide a read-only stdio helper for Codex and Claude to list/search recordings and retrieve summary, transcript and original audio. Test pagination, path boundaries and the bundled helper on an open pipe. [Client setup](docs/mcp.md)
- [x] Register the installed helper in Codex, Claude Code and Claude Desktop. Verify enabled Codex configuration, a successful Claude Code connection and the installed helper’s open-pipe protocol checks.
- [ ] After clients reload their configuration, retrieve a consented recording’s summary, full transcript and original from each client.
- [x] Run parallel GPT-6.2 Astra Ultra implementation, resource, documentation and verification work with independent integration QA. Use agy Neon High supplied-source reviews and disposition findings against code and fixtures.
- [x] Run local behavior tests, package a development app with its icon and helper, and verify its local signature. See the verification record for the scope of each run.
- [x] Create the public GitHub repository and add a workflow for macOS tests, packaging and a helper smoke test.
- [x] Publish the integrated source. The initial revision passed GitHub Actions tests, packaging and MCP checks; final follow-up results are linked in the verification record.
- [x] Verify the installed app at `/Applications/Sift.app` and its bundled helper. Test tag persistence while quitting with the editor open, strict signature validation and the installed MCP protocol.

## Afternoon refinement — 2026-12-03

- [x] Stop the open lecture and verify its saved state from metadata on the previously installed build.
- [x] Group compatible transcript segments for reading. Keep original timing, text and edit history. Project matched corrections onto the selected revision’s speaker and timing.
- [x] Number anonymous speakers in display order, carry explicit manual-name provenance, and persist the Timeline toggle.
- [x] Keep document actions in the reading column, make the sidebar recorder and Stop distinct, and expose reference text in the document.
- [x] Build and maintain the search index automatically. Keep ⌘K available while indexing and after removal. Put maintenance controls in Settings.
- [x] Route local/API summaries independently of local live captions. Add task-specific model discovery, recommended defaults, manual choice and per-recording consent.
- [x] Offer automatic detection and 16 named recording languages. Show installation status for their shared multilingual model.
- [x] Implement source-segment click-to-seek, native cross-paragraph selection in saved transcripts and full-text copy while recording. Live drag selection stays within one paragraph.
- [x] Lower the collapsed minimum width to 620 points and let document tabs scroll behind and clear the glass player.
- [x] Complete independent UX, reliability and agy source reviews and repeat native interaction tests on the earlier packaged candidate. Its full suite counted 304 passes and 18 skips. [Reader evidence and scope](docs/reader-refinement.md#verification-and-delivery)
- [x] Verify the final revision with 313 passing Swift tests, 18 optional skips, package/signature/MCP checks and silent native cross-paragraph selection/copy.
- [x] Complete final native edit-target/manual-name checks, including cross-revision preservation and exact default-looking names.
- [x] Install 0.3.2 (8), verify its exact hash and normal library launch, publish `1151d1d`, and confirm [hosted CI](https://github.com/underconnor/Sift/actions/runs/47109503722).

## 0.4.0 release preparation

- [x] Rename from the sidebar and seek via saved timestamps and the timeline.
- [x] Pause and resume inside the recording document, including stop while paused.
- [x] Explain reference-assisted decoding and accuracy limits.
- [x] Add About and bundled licensing information.
- [x] Reproduce and correct summary HTTP 400 and replace spending controls with a request limit.
- [x] Run tests, independent review, native checks, build distribution artifacts and document verification.

[Release evidence and limits](docs/release-0.4.0.md) · [Reference-assisted transcription](docs/reference-transcription.md)

## 0.5.0

- [x] Sign the main app for audio input, check entitlements at build time and exercise capture with a temporary library.
- [x] Use noninteractive inference key reads. Offer explicit legacy credential repair from Settings.
- [x] Route one-click and after-stop summaries to the configured provider. Preserve manual titles, partial recording warnings, notes and previous summaries.
- [x] Add concise and detailed regeneration, revise the prompts and test local and provider paths.
- [x] Rework the installer window, add a Korean GitHub Pages demo and prepare a signed Sift manifest for apps.flyjung.kr.
- [x] Add app and DMG notarization, ticket validation, Gatekeeper checks and a checksum of the stapled image.

[Release evidence and remaining checks](docs/release-0.5.0.md)

## 0.5.1

- [x] Reproduce missing illustration in Finder, restore icon-view defaults and accommodate the visible tab strip.
- [x] Keep the existing title when automatic naming is disabled before summary delivery.
- [x] Clarify provider transfer timing and distinguish saved keys from keys requiring a connection.

## 0.6.0

- [x] Compact first launch and migrate a large restored frame once. Respect later user sizing.
- [x] Organize recordings with nested folders, ordering, drag targets, a favorites filter and accessible menu alternatives.
- [x] Align folder glyphs and text, preserve keyboard focus and keep routine recording rows free of decorative icons.
- [x] Repeat native synthetic drag, save, search, rename and keyboard checks after independent review. Verify old categories, cycles and conflicting folder writes in tests.
- [ ] Two-hour capture and sustained power comparison remain deferred. See [scope and verification](docs/release-0.6.0.md).

## 0.6.1

- [x] List loose recordings at the top level, without a synthetic folder or an empty category badge. Keep a menu action and a header drop target for removing a recording from its folder.
- [x] Reduce and bound indentation, wrap long titles to two lines, and keep folder glyphs and a stable favorite target. Check 215, 258 and 330 pt sidebars with Korean and English text.
- [x] Constrain both columns to the visible height and recheck the last row, player, sidebar footer, keyboard outline and optional tags.
- [x] Move capture checkpoint I/O and imports off the main actor. Preserve current text after write failures, protect manual saves, release the sleep assertion on pause/stop and stop the paused elapsed timer.
- [x] Verify the latest caption survives a blocked storage write followed by a pause, even without another timer tick. Confirm a failing writer does not start an immediate retry.
- [x] Exercise navigation, partial-file cleanup, final-save retry, search while captions change and cancellation using synthetic fixtures. See [release checks](docs/release-0.6.1.md).
- [ ] Long recording and sustained power checks remain deferred.
