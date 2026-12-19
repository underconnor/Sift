# User instruction ledger

This record preserves product instructions and their precedence. It is a task record, not evidence that a feature works.

## 2026-12-02 — Initial product

- Build Sift, an independent macOS recorder; do not derive it from Vibe code.
- Prioritize transcription quality, Korean and English, speakers and a seekable timeline.
- Show searchable transcription while recording; retain original audio, transcript and summary.
- Capture microphone and desktop audio, attach PPT and other reference material, and use terminology context without inventing speech.
- Provide organized recordings, categories, selectable models and low power use.
- Expose read-only MCP access to Codex and Claude.
- Develop publicly on GitHub; create original branding and Apple-native UI.
- Use the user's architecture skills, a complete TODO, parallel GPT-6.2 Astra Ultra chats and agy Neon High evaluation.
- Refine the right document pane; the first design looked like older Apple software.

## 2026-12-03 — Usable local product, not an unavailable preview

- Treat failed real-time transcription as a blocking product defect. A later retranscribe button is optional; live text is required.
- A recording button starts recording directly. Move language and model choices into settings.
- Make quality/performance settings visually understandable, including hardware-based recommendations and manual selection.
- Default to local models; support model downloads. Do not depend on unavailable Korean Apple Speech assets.
- Replace the double sidebar and favorites-centric navigation with one Codex-like sidebar.
- Review typography, font sizes, spacing and the whole UI.
- Provide settings sections/sidebar, an explicit summary button, automatic summary on/off and an after-recording summary preference.
- Generating a summary also generates a title. Notes and summaries stay visible when navigating away and back.
- Initially requested additional cloud providers, API cost warnings/usage and cloud sync of audio/references across devices.
- **Latest scope correction: defer cloud work; complete local functionality first.** This overrides the earlier cloud expansion and sync request for this milestone. Existing explicit cloud actions must not become automatic.
- Use two independent critical Claude evaluators with personas grounded in the user's expressed preferences: demanding everyday Korean user and reliability-focused reviewer. Resolve verified objections, document disagreements, and prioritize the user's directions over evaluator opinions.
- Set an explicit goal and continually record the user's instructions.

## Local-core acceptance boundary (before the later refinement)

Demonstrate real local model inference, visible incremental text before stop, immediate capture, durable navigation, local summary/title, model download/recommendation settings and a single sidebar. Keep hardware, accuracy, latency, energy and reviewer evidence distinct from implementation claims. Cloud inference expansion, billing features and cross-device sync are deferred, not silently marked complete.

## 2026-12-03 — Visual direction clarification

- Match the calm, compact product language of Codex and Aside.
- Avoid tacky selection boxes, ambiguous accent colors and unusually thin icons.
- Use coherent neutral surfaces, clear selected states and consistent medium-weight icon strokes. This clarification takes priority over earlier teal/old-Apple styling and reviewer aesthetic preferences.

## 2026-12-03 — Physical input verification approval

- The user explicitly approved playing public test speech and verifying microphone/system capture now, after being told that surrounding speech or other app audio may be captured. Use an isolated temporary test library; do not use existing private recordings as fixtures.

- The user confirmed completion of the macOS authentication requested for the isolated system-audio test. The implementation uses that audio-only grant.

## 2026-12-03 — Detail pass after the recording core

- Finish the original core requirements first; then apply this refinement pass. Keep the goal active for requirement cross-checks, independent critique, fixes and repeated QA.
- Use GPT-6.2 Astra with fast settings for repetitive macro-style QA; keep deeper implementation and independent review separate.
- The current UI direction is acceptable, but some controls/text feel small. Continue independent review of size, spacing, legibility and usability.
- Replace awkward dropdown-heavy settings with clearer Codex-like choices, appropriate motion and readable live transcript transitions.
- Add application language settings as well as transcription language controls.
- Restore API provider/model setup and budget estimates to the current scope: preconfigured provider connections should need only the user's key, with model choices, cost warnings and usage visibility. Cross-device cloud sync remains deferred.
- Give MCP its own settings section, and expose dedicated speaker-separation controls.
- Add Cmd+K search and search-index creation/rebuild/management settings.
- Continue improving recording/document management in the direction of Notion.
- The user authorizes handling recurring microphone and other necessary app-use permission prompts through computer use. System authentication that requires the user cannot be invented or bypassed.

## 2026-12-03 — Accuracy, sustained recording and pointer focus

- Continue local Korean and English transcription accuracy validation against public reference speech.
- Measure actual wall-clock long-session recording and power use; distinguish accelerated fixtures, real capture, process resource proxies and measured energy.
- Obtain independent evaluator feedback, fix supported problems, and repeat QA before delivery.
- Remove the unwanted outline shown by mouse clicks, while keeping keyboard focus and navigation accessible.
- Retain the prior local-first scope and preserve existing recordings; this request does not authorize cloud sync or private recordings as test fixtures.

## 2026-12-03 — Defer uninterrupted measurements

- After the agent reported macOS clamshell sleep during the power trial, the user said keeping the Mac awake for the required window was not possible now: defer continuous measurement until later.
- Do not restart the two-hour native run or uninterrupted power comparison in this pass. Complete supported code fixes, short QA, independent review and delivery.
- Preserve the interrupted trial as failed evidence. Do not report it as a completed uninterrupted session or a valid captions-on/off power comparison.

## 2026-12-03 — Silent lecture validation

- The user requires silent validation during a lecture. Stop generated/public audio playback and keep audio output unchanged.
- The user offers the actual lecture for recording validation. The agent asked about input and duration; with those optional answers still pending, it announced use of the existing microphone/Korean settings for a bounded two-minute check. This is an agent assumption, not a user-selected option; later user steering takes precedence.
- Treat the lecture as the user's recording, stored in the normal app library. It is not a public QA fixture: retain the original and keep lecture content out of repository files and evaluator reports.
- The two-hour controlled trial and power comparison remain deferred; this lecture does not replace those controlled measurements.

- The user subsequently explicitly selected in-person microphone capture and continued recording until they manually stop it. The earlier bounded test had finished before this answer arrived. On reinspection a recording was already active; the agent preserved it, verified advancing elapsed time and live captions, and left it running. Do not stop, quit or replace the app while that user-controlled recording continues.

## 2026-12-03 afternoon — readability, controls and task models

- Preserve raw segments and originals; combine continuous same-speaker fragments into readable sentence/paragraph presentation.
- Show Speaker 1 / Speaker 2 (화자 1 / 화자 2), not estimated-speaker labels; preserve manual names.
- Add a persistent timeline visibility toggle.
- Refine Summary / Latest captions placement, margins and containment; use a Codex-like recorder widget and clear Stop control.
- Refine related lecture-material presentation.
- Cmd+K uses an automatically maintained default index; remove manual index creation from the search surface and retain maintenance in Settings.
- Configure summary execution independently from local transcription, including API Luna. Fetch available provider models, allow selection and recommend a default without overwriting manual choices.
- Support additional transcription languages with truthful model/resource download status.
- Record and implement changes sequentially; independently evaluate, fix and repeat QA.
- User explicitly permits stopping the current lecture recording. Silent QA remains required; two-hour uninterrupted/power measurements remain deferred.

## 2026-12-03 afternoon — text seeking and compact reading window

- Clicking transcript text moves to that passage's audio position; dragging/selecting text must remain reliable and must not seek.
- Collapsing the sidebar must permit a narrower window.
- Extend scrolling behind the floating glass playback surface; refine the scrollbar rather than stopping it above the player.

## 2026-12-13 — recording, API and release preparation

- Double-click a sidebar recording to rename it. Seek from timestamps and the timeline, except during recording.
- Explain the existing reference-assisted transcription pipeline and practical accuracy improvements.
- Add pause and resume to the recording document. Keep the sidebar free of pause buttons.
- Add About with developer, license and installed version.
- Diagnose the summary HTTP 400 response, retain model selection and replace money-based limits with a call-count limit. The user authorized real API checks with short synthetic text.
- Prepare distribution and report what is ready. Keep private recordings out of QA and releases.
- No existing notarization profile. Prepare a Developer ID signed distribution only. Do not submit to Apple or publish a binary release.

## 0.5.0 — distribution and summaries

- Address the missing microphone permission report on authorized Macs. Permission was granted for a single brief isolated mic check with no playback or upload, followed by deletion.
- Revise the DMG window and layout. The new request supersedes the previous signing-only limit. Notarize, publish a GitHub introduction and register Sift on apps.flyjung.kr.
- Keep the API provider and model in Settings. Start summary generation immediately, without a Keychain dialog on each request. Retain secure storage if the repeated prompts can be removed.
- Make summaries more useful. Add concise and detailed regeneration with polished controls. When enabled, summarize automatically after recording. Preserve manually edited titles.

## 0.6.0 — compact library

- Reduce startup window size. Align the disclosure arrows, indentation and selection area.
- Allow recordings to be dragged into folders or added to favorites. Reorder and nest folders, including 26수업 → 인공지능입문 → recording.
- Keep icons sparse. Retain a folder glyph to distinguish folders from recording titles.
- Continue through independent critique, corrections, UI and functional validation. Leave the two-hour continuous recording and energy comparison deferred.

## 0.6.1 — title space and background work

- Remove the persistent unfiled category label. Keep unfiled recordings accessible.
- Reduce indentation so nested recording titles remain readable. Check padding, backgrounds, and background activity. Continue the correction and verification cycle.
