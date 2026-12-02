# Sift for macOS

The main window pairs one compact recording sidebar with the selected document. It follows the visual direction of Codex and Aside through neutral surfaces, restrained selection, medium-weight controls and enough space to read a Korean or English transcript.

## Library and recording

The sidebar opens with Record and library search. Record starts capture directly with the preferences already saved. Category groups hold the recording rows, and Settings sits at the bottom. The library actions menu also opens a table for scanning titles, dates and durations.

The current recording has a return action in the sidebar. Selecting another document leaves capture running. The floating caption window follows the active or most recent recording, so users can keep reading live text while viewing other notes.

## Document

The editable title, date, duration, language, category and tags establish which recording is open. Playback, transcript search and seekable timestamps support reading alongside the original audio. Speaker labels appear when available. Users can inspect original wording when reviewing a correction.

Transcript, Summary, Notes and References belong to the selected recording. A terminology-assisted reading has its own review view. The **요약 생성** action creates a local summary and suggested title. Applying a generated title respects a manual title edit. A completed summary remains attached to its recording when the user changes documents or tabs.

The sidebar uses 13 pt system text, document body text uses 14 pt, and the title uses 23 pt semibold. Timestamps use monospaced digits. Neutral row fills indicate selection. Status labels distinguish recording, model preparation, unfinished transcription and failures.

## Settings and feedback

Settings has its own navigation for Recording, Transcription Models, Summary, Storage and External Connections. The recording section holds input and language. Model settings show the hardware recommendation, available speed/quality choices and manual selection. Download progress and preparation describe the actual state of the chosen model. A machine may resolve more than one preference to the same model.

Automatic summary is off by default. Users can enable after-stop generation and choose whether to apply suggested titles. Model downloads are explicit. When a model is missing, the interface offers installation and identifies the state of the recording. A saved recording with unfinished transcription offers a resume action.

For release checks, exercise keyboard navigation, VoiceOver, long Korean titles, input-method composition, light and dark appearances, and increased contrast. Device and interaction checks are tracked in the verification log. [Local verification](local-verification.md)
