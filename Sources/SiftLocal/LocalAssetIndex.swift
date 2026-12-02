import Foundation

// Pinned public Hugging Face tree metadata. 64-digit hashes are LFS SHA-256,
// 40-digit hashes are Git blob IDs (including the Git blob header).
struct LocalAssetFile: Sendable {
    let path: String
    let bytes: Int64
    let digest: String
    init(_ path: String, _ bytes: Int64, _ digest: String) {
        self.path = path
        self.bytes = bytes
        self.digest = digest
    }
}

struct LocalAssetList: Sendable {
    static let modelRevision = "0f63a7800b00dd0226abd051b906c246e1907482"
    let tokenizerRepo: String
    let tokenizerRevision: String
    let files: [LocalAssetFile]

    static let catalog: [String: LocalAssetList] = [
        "openai_whisper-tiny": LocalAssetList(tokenizerRepo: "openai/whisper-tiny", tokenizerRevision: "169d4a4341b33bc18d8881c4b69c2e104e1cc0af", files: [
            .init("AudioEncoder.mlmodelc/analytics/coremldata.bin", 243, "0b25820e5b2ab0b0686b4bea147fb217d1d1bface45170ff4ffde01fa6864ae2"),
            .init("AudioEncoder.mlmodelc/coremldata.bin", 347, "142c33ade402fe41952059f175eb855093dfe09b5d2b84624a31e3a9952ed47d"),
            .init("AudioEncoder.mlmodelc/metadata.json", 1859, "7d12ec69b6863471619779e0eebb88ef7e712fde"),
            .init("AudioEncoder.mlmodelc/model.mil", 307978, "dc9e1781fbb97a55017e33b13dc3b7d71d7e03cd"),
            .init("AudioEncoder.mlmodelc/model.mlmodel", 54965, "030d64a3ddd296d6f709691a66a870aab7ee9f19e5fe07e8086245fb85302802"),
            .init("AudioEncoder.mlmodelc/weights/weight.bin", 16422784, "bcd0879f6d1c61832765c7ec05d883d0dcbf1504057b13095fd315484196fc5e"),
            .init("MelSpectrogram.mlmodelc/analytics/coremldata.bin", 243, "7f77e6457285248f99cd7aa3fd4cc2efbb17733e63e7023ac53abe1f95785d07"),
            .init("MelSpectrogram.mlmodelc/coremldata.bin", 328, "dabdc5aa69f6ef4d97dc9499f5c30514e00e96b53b750b33a5a6471363c71662"),
            .init("MelSpectrogram.mlmodelc/metadata.json", 1848, "2d1d4a4a0390fd84f87e4780bd5c76c066220991"),
            .init("MelSpectrogram.mlmodelc/model.mil", 10176, "a63d7fa99d6d86db1b76a1f53640cb4aa25e0210"),
            .init("MelSpectrogram.mlmodelc/weights/weight.bin", 354080, "5b65b76f4e1dab57239e3946f6ab1314a7d1fdfa114485683dd04476ca62adb6"),
            .init("TextDecoder.mlmodelc/analytics/coremldata.bin", 243, "bfbe102ae5fb9368974a077f780441dd222fdfb0c7778c1df227ef6a73cbaada"),
            .init("TextDecoder.mlmodelc/coremldata.bin", 633, "292f96416a33f9a80aaa62ead3dd5206aee6c5e6b3ac6cc02c059d38cbf04c6a"),
            .init("TextDecoder.mlmodelc/metadata.json", 4752, "3ac3ea39478a97e35d648f7d835a10f461cc4a20"),
            .init("TextDecoder.mlmodelc/model.mil", 141140, "0803b55bff70f043787edb3e629f5ef27c806b44"),
            .init("TextDecoder.mlmodelc/model.mlmodel", 113134, "1afdfc3a8f3e8d6afc46e1ecc5fb216eadccbf82d9c568e7dbd3955143a1cd0e"),
            .init("TextDecoder.mlmodelc/weights/weight.bin", 59216434, "d0313e1a4ffa88538c141cc3c73e6eb0e3dc54db9d574b21c7c034de688e4951"),
            .init("config.json", 1464, "543fc73de943d608a1370ac9ae7916bdda2e76bc"),
            .init("generation_config.json", 2746, "1d347402dfedd5e005cfab2688cb1b92fc971c7f"),
            .init("tokenizer/config.json", 1983, "417aa9de49a132dd3eb6a56d3be2718b15f08917"),
            .init("tokenizer/tokenizer.json", 2480466, "1e95340ff836fad1b5932e800fb7b8c5e6d78a74"),
            .init("tokenizer/tokenizer_config.json", 282683, "d13b786c04765fb1a06492b53587752cd67665ea"),
        ]),
        "openai_whisper-base": LocalAssetList(tokenizerRepo: "openai/whisper-base", tokenizerRevision: "e37978b90ca9030d5170a5c07aadb050351a65bb", files: [
            .init("AudioEncoder.mlmodelc/analytics/coremldata.bin", 243, "c4e096b2abd561f00b9b698401df3fbe1a0d0c8d2476ff19cb4e1995680e827e"),
            .init("AudioEncoder.mlmodelc/coremldata.bin", 347, "e316980638e2099e83cb1a93b903717dc12b3c2168d0ab69113764c3767696ba"),
            .init("AudioEncoder.mlmodelc/metadata.json", 1863, "1b82ac5a57544279ce9f5c82c78f6fa5891520cc"),
            .init("AudioEncoder.mlmodelc/model.mil", 579125, "31b155b9b8384df140e6f7080248842f9aea1c90"),
            .init("AudioEncoder.mlmodelc/model.mlmodel", 79853, "1d42038f84b508da5ce9b953302387ffedc097c346d36a56b765109002b6080e"),
            .init("AudioEncoder.mlmodelc/weights/weight.bin", 41189632, "061ff4d74e5de3937b31288465d6c6f2697f92d121c80b23f51dd26bbdfe642b"),
            .init("MelSpectrogram.mlmodelc/analytics/coremldata.bin", 243, "7f77e6457285248f99cd7aa3fd4cc2efbb17733e63e7023ac53abe1f95785d07"),
            .init("MelSpectrogram.mlmodelc/coremldata.bin", 328, "dabdc5aa69f6ef4d97dc9499f5c30514e00e96b53b750b33a5a6471363c71662"),
            .init("MelSpectrogram.mlmodelc/metadata.json", 1848, "2d1d4a4a0390fd84f87e4780bd5c76c066220991"),
            .init("MelSpectrogram.mlmodelc/model.mil", 10176, "a63d7fa99d6d86db1b76a1f53640cb4aa25e0210"),
            .init("MelSpectrogram.mlmodelc/weights/weight.bin", 354080, "35d74417ef9c765e70f4ef85fe7405015a7086e9af05e3b63a5c2c7c748b2efc"),
            .init("TextDecoder.mlmodelc/analytics/coremldata.bin", 243, "6ac1227740ecc2fd7a03df50ac6e2a7f7946acfa77069cf2c486ae0255356b95"),
            .init("TextDecoder.mlmodelc/coremldata.bin", 633, "9f1f6fe409486e2797d3f0c65d9a6d5af596771760548cd86f41939c54cdbe7c"),
            .init("TextDecoder.mlmodelc/metadata.json", 4753, "e9546ab1be12f588ceb4b521e85e6f5c406aa743"),
            .init("TextDecoder.mlmodelc/model.mil", 205217, "bdf5741552d15c82459d7e398927f7972a4fe195"),
            .init("TextDecoder.mlmodelc/model.mlmodel", 164481, "ae260ff7b95d0c957c3c1f4df4dbeaa0ae6c76bacc55eb86caca8f6820d346f0"),
            .init("TextDecoder.mlmodelc/weights/weight.bin", 104122162, "72325d42a4a4ccc8a6fa974ede6cdf2e0770685a5c4f9da94f41495b94d8d174"),
            .init("config.json", 1464, "61e1ae6f9129c8c6fda294e069baf047f7366e1b"),
            .init("generation_config.json", 2762, "ce587327c4acabdbbb31865d28a3d79696608181"),
            .init("tokenizer/config.json", 1983, "708cca09e7e8a9364e444efe8b4f9c2691fc5f51"),
            .init("tokenizer/tokenizer.json", 2480466, "1e95340ff836fad1b5932e800fb7b8c5e6d78a74"),
            .init("tokenizer/tokenizer_config.json", 282683, "d13b786c04765fb1a06492b53587752cd67665ea"),
        ]),
        "openai_whisper-small": LocalAssetList(tokenizerRepo: "openai/whisper-small", tokenizerRevision: "973afd24965f72e36ca33b3055d56a652f456b4d", files: [
            .init("AudioEncoder.mlmodelc/analytics/coremldata.bin", 243, "211457b92a0ced67bb8625efe39799a0030c4fc71eb87d7284ea81043caccde7"),
            .init("AudioEncoder.mlmodelc/coremldata.bin", 347, "d68f152b6573ac55203a3dc8383730e6ecde685c7d2a88815b89820c88e35371"),
            .init("AudioEncoder.mlmodelc/metadata.json", 1868, "9f06d3ae86653eca79c3b7b8fbde3379d72185ee"),
            .init("AudioEncoder.mlmodelc/model.mil", 1636668, "0dd59f0859f9a655599067124f0583a5263a0be5"),
            .init("AudioEncoder.mlmodelc/model.mlmodel", 155271, "68ca04660b8b050c68ca54c27d97c47e4133bc591422cb7009de8922d56fb8c9"),
            .init("AudioEncoder.mlmodelc/weights/weight.bin", 176323456, "fe35cef2c9406993a635639b16f373f6debb0215ac115b7bf93fa03c8e10310b"),
            .init("MelSpectrogram.mlmodelc/analytics/coremldata.bin", 243, "7f77e6457285248f99cd7aa3fd4cc2efbb17733e63e7023ac53abe1f95785d07"),
            .init("MelSpectrogram.mlmodelc/coremldata.bin", 328, "dabdc5aa69f6ef4d97dc9499f5c30514e00e96b53b750b33a5a6471363c71662"),
            .init("MelSpectrogram.mlmodelc/metadata.json", 1848, "022c382ec7041de63c59dd98893c3134d01b23aa"),
            .init("MelSpectrogram.mlmodelc/model.mil", 10176, "a63d7fa99d6d86db1b76a1f53640cb4aa25e0210"),
            .init("MelSpectrogram.mlmodelc/weights/weight.bin", 354080, "267017e533b5f542d195fd9a775f2ba649075128283ce8e86c63a2ec20de5b07"),
            .init("TextDecoder.mlmodelc/analytics/coremldata.bin", 243, "39c0d6d55353bc61ef8071081bb958dd1ab7b0b7f2a3338a797f1a64211e084c"),
            .init("TextDecoder.mlmodelc/coremldata.bin", 633, "b2ccd0b8920701386ab9554f7db47b43e55ee07863280ee5d829d5272839adc2"),
            .init("TextDecoder.mlmodelc/metadata.json", 4757, "6cdc64a42b740095de45e0b4e49e261bea73558a"),
            .init("TextDecoder.mlmodelc/model.mil", 392094, "dca5e408299638f61530c44b7ed4442b8e3b646b"),
            .init("TextDecoder.mlmodelc/model.mlmodel", 313629, "7ea861c6dfdd866ed0f2e7fe0c3df7459daa44481cb25236e03698dd6d259391"),
            .init("TextDecoder.mlmodelc/weights/weight.bin", 307287346, "bfea8044a8f38e8d33f56585b1e75ce023d3845e2a945e20480bd7e16558016e"),
            .init("config.json", 1456, "9dee569cf0c20925208ec84fecbb95e873f8bf24"),
            .init("generation_config.json", 2779, "cdd26273f9cd1ab8ecda49f5b8c033134c61cb4a"),
            .init("tokenizer/config.json", 1967, "113bb3efe3a7396f2ea629eef12637bd8085238d"),
            .init("tokenizer/tokenizer.json", 2480466, "1e95340ff836fad1b5932e800fb7b8c5e6d78a74"),
            .init("tokenizer/tokenizer_config.json", 282683, "d13b786c04765fb1a06492b53587752cd67665ea"),
        ]),
        "openai_whisper-large-v3-v20240930_626MB": LocalAssetList(tokenizerRepo: "openai/whisper-large-v3", tokenizerRevision: "06f233fe06e710322aca913c1bc4249a0d71fce1", files: [
            .init("AudioEncoder.mlmodelc/analytics/coremldata.bin", 243, "56793886ab1adb9ca8a4e335efbe8af6640f40d958ab2d29c3ad2d7d6f712e95"),
            .init("AudioEncoder.mlmodelc/coremldata.bin", 348, "ffa9eb76e8e9d9be75a4d527e5249e61d67fd43081c5aa110fd24efa6c8c5ea3"),
            .init("AudioEncoder.mlmodelc/metadata.json", 1922, "7ecaaec9b1af60d12a5b4701f6a14ba2396ace53"),
            .init("AudioEncoder.mlmodelc/model.mil", 934263, "0201c413869fdb60610817722f392dc064986105"),
            .init("AudioEncoder.mlmodelc/weights/weight.bin", 421968768, "e4740fa28ed65907af754af893dfce98473fafb84dd8d718ad346985fe7678c1"),
            .init("MelSpectrogram.mlmodelc/analytics/coremldata.bin", 243, "c5be419f8622083ac7046306400643539f0e7577c843448c36defc090d41e7ce"),
            .init("MelSpectrogram.mlmodelc/coremldata.bin", 329, "2bfc12cffc2e45e039c7a18f384f09adffb72c182fcd93f9413d405d1a6c1130"),
            .init("MelSpectrogram.mlmodelc/metadata.json", 1850, "fa0c2e5993006c311ba50d307cf563ae10a16b5f"),
            .init("MelSpectrogram.mlmodelc/model.mil", 10143, "16b67b0978ac178a7540e8520915d2473d4bae03"),
            .init("MelSpectrogram.mlmodelc/weights/weight.bin", 373376, "009d9fb8f6b589accfa08cebf1c712ef07c3405229ce3cfb3a57ee033c9d8a49"),
            .init("TextDecoder.mlmodelc/analytics/coremldata.bin", 243, "3913b8c9716b284a917cf3744f4d415f2a05e2b910594a14c6cc10092284d3f8"),
            .init("TextDecoder.mlmodelc/coremldata.bin", 633, "3faabaf66930e66956d8291d0ff485fb382496e30a91a7185548b9b898ce90a9"),
            .init("TextDecoder.mlmodelc/metadata.json", 4924, "457b227f0ab00cd435c8dfbceb229af8559796af"),
            .init("TextDecoder.mlmodelc/model.mil", 217177, "1f1a12d6391f6d2d4e98ebaedc88da513460296c"),
            .init("TextDecoder.mlmodelc/weights/weight.bin", 203199860, "d69700903d518ada33170ab77faaaf464496fb9ff65752c6d5a6109aa2fb02db"),
            .init("config.json", 1149, "f6c3db01a3124f90b3bfbf3d58e47ba5de1f5ccd"),
            .init("generation_config.json", 2767, "a023f6f947b0fc4ab7a2986a1c23b014836ec720"),
            .init("tokenizer/config.json", 1272, "14c6c8cf48b64ebb1cb8b637e2b0fab3a9774972"),
            .init("tokenizer/tokenizer.json", 2480617, "3a5e2ba63acdcac9a19ba56cf9bd27f185bfff61"),
            .init("tokenizer/tokenizer_config.json", 282843, "06ffdc8308eae6bb7bd1fdd81e94b0a881a539ab"),
        ]),
    ]
}
