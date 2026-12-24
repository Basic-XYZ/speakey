import AVFoundation
import Accelerate

// AVAudioEngine owns the CoreAudio device. Conversion state belongs to one serial tap.
private final class PCMStream: @unchecked Sendable {
  let converter: AVAudioConverter
  let output: AVAudioFormat
  let sink: AsyncThrowingStream<Data, Error>.Continuation
  let bus: AudioLevelBus
  init(
    _ input: AVAudioFormat, _ bus: AudioLevelBus,
    _ sink: AsyncThrowingStream<Data, Error>.Continuation
  ) throws {
    guard
      let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false),
      let converter = AVAudioConverter(from: input, to: format)
    else { throw URLError(.cannotDecodeContentData) }
    output = format
    self.converter = converter
    self.bus = bus
    self.sink = sink
  }
  func accept(_ buffer: AVAudioPCMBuffer) {
    guard buffer.format == converter.inputFormat else {
      sink.finish(throwing: CaptureError.inputChanged)
      return
    }
    guard
      let pcm = AVAudioPCMBuffer(
        pcmFormat: output,
        frameCapacity: AVAudioFrameCount(
          ceil(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate)) + 32)
    else {
      sink.finish(throwing: CaptureError.inputChanged)
      return
    }
    var supplied = false
    var error: NSError?
    converter.convert(to: pcm, error: &error) { _, state in
      if supplied {
        state.pointee = .noDataNow
        return nil
      }
      supplied = true
      state.pointee = .haveData
      return buffer
    }
    if let error {
      sink.finish(throwing: error)
      return
    }
    let count = Int(pcm.frameLength)
    guard count > 0, let samples = pcm.int16ChannelData?[0] else { return }
    defer { withExtendedLifetime(pcm) {} }
    bus.publish(Self.spectrum(UnsafeBufferPointer(start: samples, count: count)))
    if case .dropped = sink.yield(Data(bytes: samples, count: count * 2)) {
      sink.finish(throwing: URLError(.dataLengthExceedsMaximum))
    }
  }
  // Goertzel bins spaced across the speech spectrum.
  static func spectrum(_ samples: UnsafeBufferPointer<Int16>) -> [Float] {
    (0..<16).map { index in
      let c = 2 * cos(2 * Float.pi * 110 * pow(1.31, Float(index)) / 16000)
      var a: Float = 0
      var b: Float = 0
      for sample in samples {
        let next = Float(sample) + c * a - b
        b = a
        a = next
      }
      return min(1, sqrt(max(0, a * a + b * b - c * a * b)) / Float(samples.count) / 850)
    }
  }
}
public enum MicrophoneStart {
  case start, retry, released
  public static func afterAuthorization(requested: Bool, inject: Bool, held: Bool) -> Self {
    guard inject else { return .start }
    if requested { return .retry }
    return held ? .start : .released
  }
}

private enum CaptureError: LocalizedError {
  case inputChanged
  var errorDescription: String? { "麦克风不可用或已切换，请检查输入设备后重试" }
}

@MainActor public final class AudioCaptureEngine {
  private var engine: AVAudioEngine?
  private var configurationObserver: NSObjectProtocol?
  nonisolated static func validInput(rate: Double, channels: UInt32) -> Bool {
    (8000...384000).contains(rate) && channels > 0
  }
  private var sink: AsyncThrowingStream<Data, Error>.Continuation?
  public let bus = AudioLevelBus()
  public init() {}
  public func start() throws -> AsyncThrowingStream<Data, Error> {
    guard sink == nil else { throw URLError(.resourceUnavailable) }
    let engine = AVAudioEngine()
    let node = engine.inputNode
    let format = node.outputFormat(forBus: 0)
    let hardware = node.inputFormat(forBus: 0)
    guard Self.validInput(rate: format.sampleRate, channels: format.channelCount),
      Self.validInput(rate: hardware.sampleRate, channels: hardware.channelCount)
    else {
      throw CaptureError.inputChanged
    }
    let (stream, end) = AsyncThrowingStream<Data, Error>.makeStream(
      bufferingPolicy: .bufferingOldest(300))
    let pipe = try PCMStream(format, bus, end)
    self.engine = engine
    sink = end
    // Only signal this stream. Core Audio may deliver the notification on its own thread.
    configurationObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
    ) { @Sendable _ in end.finish(throwing: CaptureError.inputChanged) }
    node.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 90), format: nil) {
      @Sendable buffer, _ in pipe.accept(buffer)
    }
    do { try engine.start() } catch {
      stop()
      throw error
    }
    return stream
  }
  public func stop() {
    guard let sink, let engine else { return }
    if let configurationObserver {
      NotificationCenter.default.removeObserver(configurationObserver)
    }
    configurationObserver = nil
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    sink.finish()
    self.sink = nil
    self.engine = nil
  }
}
