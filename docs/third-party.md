# Third-party components

Sift's source is MIT licensed. No Vibe source or resource is included.

- [Swift Argument Parser](https://github.com/apple/swift-argument-parser) is a build dependency. Its upstream license is included in the app’s ThirdParty directory.
- [Argmax OSS Swift 1.1.1](https://github.com/argmaxinc/argmax-oss-swift/tree/v1.1.1): WhisperKit, SpeakerKit and ArgmaxCore; MIT. The bundle includes the upstream LICENSE and NOTICES in `Contents/Resources/ThirdParty`.
- [WhisperKit Core ML model conversions](https://huggingface.co/argmaxinc/whisperkit-coreml): installed separately on request from the revision and digest manifest in SiftLocal. [OpenAI Whisper](https://github.com/openai/whisper) is MIT licensed.
- [llama.cpp b12927](https://github.com/ggml-org/llama.cpp/releases/tag/b12927): MIT runtime, pinned archive checksums in the helper build script. Its license is bundled in Resources/ThirdParty. The build copies the transitive dynamic library closure and signs each component.
- [Qwen3 8B GGUF](https://huggingface.co/Qwen/Qwen3-8B-GGUF) and [Qwen3 4B GGUF](https://huggingface.co/Qwen/Qwen3-4B-GGUF): Apache 2.0. Installed separately from pinned revisions and SHA-256 values in SiftSummary.
- [SpeakerKit Core ML](https://huggingface.co/argmaxinc/speakerkit-coreml/tree/556fc52a13327837688f02289457cded017802e9): unmodified Argmax conversions based on pyannote and WeSpeaker, CC BY 4.0. Installation writes an attribution beside the model files. Model download totals 11,242,906 bytes.

Model licenses apply separately from the application. Downloaded weights, test audio and user recordings are not committed to this repository.
