import Foundation

public enum OfflineModelID: String, Sendable, Codable, CaseIterable {
  case senseVoice = "SenseVoice"
  case qwen = "Qwen3-ASR"
  case paraformer = "Paraformer"
  case whisper = "Whisper"
  public var name: String {
    switch self {
    case .senseVoice: "SenseVoice-Small · INT8 · sherpa-onnx"
    case .qwen: "Qwen3-ASR 0.6B · MLX 8-bit"
    case .paraformer: "Paraformer-zh · sherpa-onnx"
    case .whisper: "Whisper Large-v3-Turbo · whisper.cpp Q8"
    }
  }
  public var summary: (tag: String, benefit: String, limit: String) {
    switch self {
    case .senseVoice: ("极速轻量", "低内存、响应快，支持中粤英日韩和标点", "复杂中英代码混说和生僻口音稍弱")
    case .qwen: ("中英混输强", "Apple Silicon 加速，适合中文夹英文技术词", "文件较大，需要 MLX 推理适配器")
    case .paraformer: ("纯中文稳", "普通话长句准确，断句自然，开销小", "英文混排和多语种较弱")
    case .whisper: ("多语全能", "支持 99+ 种语言，外语长句稳定，生态成熟", "体积大，首字稍慢，静音可能产生重复文字")
    }
  }
  public var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
  public var source: String {
    switch self {
    case .senseVoice: OfflineModelManager.source
    case .qwen:
      "https://huggingface.co/mlx-community/Qwen3-ASR-0.6B-8bit/resolve/89e96d92ba34aca20b3e29fb10cc284097d1219f"
    case .paraformer:
      "https://huggingface.co/csukuangfj/sherpa-onnx-paraformer-zh-2023-09-14/resolve/def027084691107096b5ebba69785756d63de6c5"
    case .whisper:
      "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1"
    }
  }
  var files: [ModelFile] {
    switch self {
    case .senseVoice: OfflineModelManager.manifest
    case .qwen:
      [
        ModelFile(
          name: "chat_template.json", size: 1161,
          digest: "75a8cfca24f00de72d796fbfed6858fc9614ef3dabd8696684cc3bc03a9c58ff"),
        ModelFile(
          name: "config.json", size: 7187,
          digest: "5d104a945fed08728ab010f12bf3ce5ab4d0794bba276d81bff5bd83ae9d2be0"),
        ModelFile(
          name: "generation_config.json", size: 142,
          digest: "1da527824d81e07118facff437e03f2e24a23311e3bdeb2368973fe77e5f275c"),
        ModelFile(
          name: "merges.txt", size: 1_671_853,
          digest: "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
        ModelFile(
          name: "model.safetensors", size: 1_006_229_426,
          digest: "b5bfe4abc1b4c6e58b633096682ec2b6297298add1527119936107d211adf0e8"),
        ModelFile(
          name: "model.safetensors.index.json", size: 71815,
          digest: "caa32ece76c395ba241533eb4aceb0efbc72488ef3d8d2fd3c677ce068dad57d"),
        ModelFile(
          name: "preprocessor_config.json", size: 330,
          digest: "45e120a4eda2c20c5d7f2ea9354e63536bf35e27aa573fb7cdf78017b378770d"),
        ModelFile(
          name: "tokenizer_config.json", size: 12487,
          digest: "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c"),
        ModelFile(
          name: "vocab.json", size: 2_776_833,
          digest: "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
      ]
    case .paraformer:
      [
        ModelFile(
          name: "model.int8.onnx", size: 243_371_218,
          digest: "f36a0433bcf096bd6d6f11b80a3ac8bed110bdca632fe0d731df8d1a84475945"),
        ModelFile(
          name: "tokens.txt", size: 75756,
          digest: "59aba8873a2ed1e122c25fee421e25f283b63290efbde85c1f01a853d83cb6e6"),
      ]
    case .whisper:
      [
        ModelFile(
          name: "ggml-large-v3-turbo-q8_0.bin", size: 874_188_075,
          digest: "317eb69c11673c9de1e1f0d459b253999804ec71ac4c23c17ecf5fbe24e259a1")
      ]
    }
  }
}
