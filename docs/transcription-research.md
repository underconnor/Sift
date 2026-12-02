# Transcription for English and Korean recordings

Verified against OpenAI documentation on December 2, 2026. Sift offers two independent audio readings when both speaker turns and terminology matter. No comparative accuracy measurement has been performed on Sift recordings. An English, Korean or mixed-language recording can produce errors in names, numbers, speaker changes and overlapping speech.

## File models

| Sift selection | Audio request | What the timeline represents |
| --- | --- | --- |
| `sift-dual-pass` | First `gpt-4o-transcribe-diarize`, then `gpt-transcribe` on the same audio. The second request can include selected reference context. | The primary transcript has speaker turns. The separate terminology reading has one block per uploaded part. Users can compare either against the recording. |
| `gpt-transcribe` | JSON with optional `prompt` and `languages[]`. OpenAI recommends this model for ordinary file transcription. | The documented response gives text and detected languages. Sift supplies part boundaries. |
| `gpt-4o-transcribe-diarize` | `diarized_json` with `chunking_strategy=auto`. The API requires a chunking strategy for inputs longer than 30 seconds. | Provider segment times and anonymous speaker labels. This model accepts no terminology prompt. |
| `gpt-4o-transcribe` and `gpt-4o-mini-transcribe` | JSON with optional prompt and one language hint. | Part boundaries. |
| `whisper-1` | `verbose_json` and `timestamp_granularities[]=segment`. | Provider segment times. Speaker identity is unavailable. |

The provider schedules all four Whisper/GPT-4o compatibility options above for shutdown on **February 26, 2027**. This also affects Sift's two-pass workflow. The migration guide directs applications needing speaker labels to the diarization model and applications needing word timestamps to Whisper. A model-ID swap cannot preserve those features. Sift makes provider availability failures visible. [Workflow matrix](https://developers.openai.com/api/docs/guides/transcription) · [Deprecation schedule](https://developers.openai.com/api/docs/deprecations) · [Audio request and response reference](https://developers.openai.com/api/reference/resources/audio/subresources/transcriptions/methods/create)

The upload limit is 25 MB per file. The three GPT-4o transcription model cards list 16,000 context tokens and 2,000 maximum output tokens. Whisper's terminology prompt has a 224-token limit. File size alone does not establish that a model can return every word of very dense speech. [File transcription guide](https://developers.openai.com/api/docs/guides/speech-to-text) · [GPT-4o Transcribe](https://developers.openai.com/api/docs/models/gpt-4o-transcribe) · [GPT-4o mini Transcribe](https://developers.openai.com/api/docs/models/gpt-4o-mini-transcribe) · [Diarization model](https://developers.openai.com/api/docs/models/gpt-4o-transcribe-diarize)

Sift accepts English (`en`), Korean (`ko`), both (`en,ko`) and automatic detection. Regional hints such as `ko-KR` normalize to their base code. With both languages selected, `gpt-transcribe` receives both hints. The older APIs accept one hint, so Sift requests automatic detection and reports that choice. Whisper explicitly lists English and Korean. The newer file guide describes ISO language codes and multilingual hints. Recognition quality for accented speech, code-switching and Korean terminology still needs measurement on consented samples. [Language and prompting guide](https://developers.openai.com/api/docs/guides/speech-to-text) · [GPT-Transcribe model card](https://developers.openai.com/api/docs/models/gpt-transcribe) · [Whisper language table](https://github.com/openai/whisper/blob/main/whisper/tokenizer.py)

## Audio, timestamps and reference text

The provider opens a regular local file and pins its descriptor during AVFoundation decoding. It rejects file symlinks and requests media contained in the selected file. It creates independent 16 kHz mono, 16-bit PCM WAV uploads of up to 240 seconds and 7,680,044 bytes each. It uses the decoded sample presentation times to offset returned segments and splits on timeline discontinuities. It skips empty decoder buffers and clips preroll before timeline zero. The original file stays on disk in its captured format. Hard part boundaries can split a word. Downmixing can reduce separation between voices on different channels.

Ordinary text-only models receive a time range spanning each part. A seek to that range starts the part. A diarized turn or Whisper segment instead starts at its reported audio time. Sift clamps minor boundary rounding to the decoded audio. Anonymous speaker labels are scoped to each upload. One person can receive different labels across parts, and matching labels in different parts can represent different people.

Two-pass mode submits both audio requests even when the terminology field is empty. Each successful request can incur API charges. The context reading stays separate from the speaker timeline because it has no turn-level alignment. Users can review disagreements against the original audio. Attachments alone cannot initiate transcription or summary. When enabled, the terminology prompt contains a bounded, JSON-quoted excerpt. A reference can still influence recognition, including toward an unspoken term or an instruction embedded in the excerpt.

Sift extracts text locally from UTF-8 or BOM-marked UTF-16 TXT/MD, PDF text layers and PPTX slide text runs. PDF scans require an existing text layer. PPTX extraction uses numeric slide-part order. It skips notes, images, charts, embedded objects and custom slide show order. Slide ZIP entries are decoded in memory, with size and checksum checks. External XML entities are disabled. The importer bounds its source files, slide XML, page counts and returned text. PDFKit manages its own intermediate memory while interpreting page content.

| Reference limit | Sift limit |
| --- | --- |
| TXT/MD input | 512,000 bytes |
| PDF input | 24,000,000 bytes and 256 pages |
| PPTX input | 32,000,000 bytes, 4,096 ZIP entries, 256 slide parts |
| Expanded PPTX text XML | 1,000,000 bytes per part, 8,000,000 bytes total |
| Extracted text per attachment | 256,000 UTF-8 bytes |
| Terminology sent per transcription request | Up to 1,024 UTF-8 bytes, or 200 bytes for Whisper. The diarization request receives no reference text. |

## Summaries and incomplete results

Sift sends transcript entries with their supplied speaker labels and up to 4,096 bytes of reference terminology to `POST /v1/responses` after the app requests consent. The default summary model is `gpt-6-luna`. The service constructor accepts another Responses-compatible model ID. Instructions ask for points, decisions and actions supported by the transcript, in its main language. The request sets `store: false`, with a 4,096-output-token ceiling and a local input budget of 300,000 bytes including per-entry allowance. Only a completed assistant text response can become the summary. The service rejects an empty or oversized transcript and reports refusals or incomplete responses. [Responses API](https://developers.openai.com/api/reference/resources/responses/methods/create) · [GPT-6 Luna model card](https://developers.openai.com/api/docs/models/gpt-6-luna)

The service retries HTTP 503 and explicitly identified rate-limit HTTP 429 responses at most twice. It honors valid `Retry-After` values of up to ten seconds. Longer or malformed delays, other HTTP failures and transport errors end the request. After a later primary failure, the detailed result retains completed parts, identifies the first unfinished part and marks the run partial. If only one reading contains speech in a part, both available result sets are retained and the run is marked partial. A failed contextual reading preserves the corresponding speaker transcript. API keys are stored in the local macOS Keychain. Provider error messages shown to users omit the raw response body.

## Verification

Offline tests exercise request fields for each model, time offsets, minor endpoint rounding, speaker scope, repeatable retries, preserved partial results, summary parsing and extraction limits. They create synthetic audio, including a 241-second CAF exceeding the API's upload limit and a self-contained 44.1 kHz AAC/M4A export, plus disposable PDF, PPTX and text fixtures. They use no private recordings or account credentials.

Live account/model access, secure Keychain prompts in a signed distribution build, recognition quality, diarization error rate, energy use, latency and actual billing remain unmeasured. A future evaluation should score English word error rate, Korean character error rate, speaker attribution, term recall and false insertion of reference terms on the same independently annotated recordings.
