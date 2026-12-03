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
