# Sift for macOS

Sift opens on the recording library. A person can see what they recorded, select it and start reading. The layouts below are the target for the native SwiftUI app. [Implementation status](../TODO.md)

## Library window

| Surface | Specification |
| --- | --- |
| Toolbar | Use the standard sidebar toggle, **New Recording** and the system search field. Scope search to the library. Put **Find in Transcript** in the document. |
| Sidebar | Use a sidebar-style `List` with All Recordings, Favorites and Categories. Start near 200 pt. Use the system selection treatment. Show each category name beside its color. |
| Recordings | Use a single-selection `Table`. Lead with the recording title, followed by date and duration. Show a status symbol with text while a recording is in progress or needs attention. On a narrow window, retain the title and move metadata into the document. |
| Document | Lead with the editable title. Put date, source and duration on the next line, then the transcript. Each segment has a quiet, seekable timestamp, the speaker when known and a selectable paragraph. Give notes, summary and references separate labeled destinations. Keep the reader’s position while new captions arrive. |

Use the macOS system typeface and Korean fallback. Set the title in `.title2` semibold, transcript and notes in `.body`, and metadata in secondary `.subheadline`. Use monospaced digits for time. Leave 24 pt around the document and 8 pt between related controls. Use native separators and the person’s accent color. Limit document width to a comfortable reading measure, roughly 36 em.

## During a recording

Choose the input, language and live-caption setting before starting. While capturing, keep one compact row visible with a steady recording dot, **Recording**, elapsed time, source, a small level meter and **Stop Recording**. The HUD can use the system material. Show **Live Preview** above provisional captions and allow searching earlier text while capture continues.

Keep cloud transcription in the recording’s detail. Show the provider, model, recording and reference material being sent, then ask for confirmation on that recording. Give a separate cloud summary action the same disclosure. Keep original audio, transcript versions and user notes accessible. Show references under their filenames.

## System states

| Situation | Presentation |
| --- | --- |
| Empty library or empty search | Use a native empty state with **New Recording** for an empty library or **Clear Search** for a query with no matches. |
| Permission needed | Name the affected input or caption capability. Offer the appropriate settings path or another available input. |
| Starting or processing | Place a small progress indicator beside the operation. Show **Recording** after capture starts. |
| Capture interrupted | Identify the affected input and what was saved. Keep recovery beside the recording. |
| Cloud failure | Preserve local audio, captions and notes. Show the reported cause and a retry action when available. |

## Accessibility verification

Check keyboard focus from the sidebar through the transcript and recording controls. Give symbols accessible names. VoiceOver should read each segment in time, speaker and text order and announce recording transitions once. Keep meter and timer ticks silent.

Exercise the integrated app with long Korean titles, mixed-language captions, larger text, light and dark appearances, Increase Contrast, Reduce Motion and Reduce Transparency. Pair state colors with labels or symbols.
