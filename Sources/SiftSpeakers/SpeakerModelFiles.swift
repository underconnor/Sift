import CryptoKit
import Foundation

struct SpeakerModelFile {
    let path: String
    let bytes: Int
    let sha256: String

    func matches(_ data: Data) -> Bool {
        data.count == bytes && SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256
    }

    // Four original Core ML bundles from the pinned model card (see LocalSpeakerService.attribution).
    static let all: [Self] = [
        .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "3e13c8f4df77ea27cbbcdd6d083c63f5e7b3f32566cc5bf223fab92d40b81b8b"),
        .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/coremldata.bin", bytes: 327, sha256: "6f6820ccf221d4cc7c107101d0ae4d716eb224e4fdffaf8f7ca36af70ae64c40"),
        .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/metadata.json", bytes: 1766, sha256: "acc86b4a4f542d8e7eaf84fc290fe72bd8629b0ffcc16e5b1a9e13d777abd9d8"),
        .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/model.mil", bytes: 8128, sha256: "209e641bf4d9c3868c9dc43ab8705094997917eb2df5f5d8c8fda09fed54b1d4"),
        .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/weights/weight.bin", bytes: 199040, sha256: "a1dbbb651a0a67fcfe5334672f459df090fa960917a6ee3a5423245a7ab92ced"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "ba8405dfc9b9348ade705e052888b4bdc7fb8d079ef3ff71108a5f692d0209f2"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/coremldata.bin", bytes: 370, sha256: "1597d6c037ac52436b5c2e1abc47e6c68483c19eeac75267dfb8795a78ec07c5"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/metadata.json", bytes: 2367, sha256: "29ea3421161c8344f6ea95db9b472217638a869f686f2494d10e5d11f11f4cda"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/model.mil", bytes: 451487, sha256: "5eee9f6aa380aef88fee604d75c5deaa23adc83c9480cb8f6dedc72803973e77"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/weights/weight.bin", bytes: 6661888, sha256: "a02861969f47cf3a67e3b0d276e54b3c8bc3a6e43d40d77d1cccbd57da0e5795"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "ce9bef9fb3125a5401300b5c5998c5d8f211094692cae780645d3e2757410f2c"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/coremldata.bin", bytes: 330, sha256: "b4ebd0b9ce5a84768672663aff426eb19f9648d4b9f74286f0e19fc753ad76ba"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/metadata.json", bytes: 1979, sha256: "789f81c17dc04d469611d253684e534565fb4a008e54c722b925f1608bf87fce"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/model.mil", bytes: 14224, sha256: "42e552ebd7efb12ea813eceb474018dd0f46168e84ad3a1c54945bfc47be7a82"),
        .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/weights/weight.bin", bytes: 2181696, sha256: "5f2c284bd22f1f7ab76901c1c6e57f82d4ebbf057fa0b924aad057f124f77a89"),
        .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "40637aa0cb2a073bc303c7ca9ee79da35fa81d2cad1ead180e93b134005b95de"),
        .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/coremldata.bin", bytes: 497, sha256: "6c356ed983b2a3332ce51299ca0f9747a35cb6c2a67b0ac24c69dbef3f989634"),
        .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/metadata.json", bytes: 3757, sha256: "2fd6aaf6beb17b3758f5d0c5b2cf5feeacb0cc0c9267dbcd7536b247b1a5860e"),
        .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/model.mil", bytes: 193092, sha256: "423c358915acab0d440c99f5162c17456936c2c02f7394b05ab226b9a34c122a"),
        .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/weights/weight.bin", bytes: 1520986, sha256: "75ff1725ef4e58dacf9176466ec274a8a13a6132c296d6b571fb78ddad5455c4"),
    ]
}
