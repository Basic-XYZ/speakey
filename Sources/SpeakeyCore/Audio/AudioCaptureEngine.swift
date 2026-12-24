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
    guard
      let pcm = AVAudioPCMBuffer(
        pcmFormat: output,
        frameCapacity: AVAudioFrameCount(
          ceil(Double(buffer.frameLength) * 16000 / buffer.format.sampleRate)) + 32)
    else { return }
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
@MainActor public final class AudioCaptureEngine {
  private let engine = AVAudioEngine()
  private var sink: AsyncThrowingStream<Data, Error>.Continuation?
  public let bus = AudioLevelBus()
  public init() {}
  public func start() throws -> AsyncThrowingStream<Data, Error> {
    let node = engine.inputNode
    let format = node.outputFormat(forBus: 0)
    guard sink == nil, format.sampleRate > 0, format.channelCount > 0 else {
      throw URLError(.resourceUnavailable)
    }
    let (stream, end) = AsyncThrowingStream<Data, Error>.makeStream(
      bufferingPolicy: .bufferingOldest(300))
    let pipe = try PCMStream(format, bus, end)
    sink = end
    node.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 90), format: format)
    { @Sendable buffer, _ in pipe.accept(buffer) }
    do { try engine.start() } catch {
      stop()
      throw error
    }
    return stream
  }
  public func stop() {
    guard let sink else { return }
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    sink.finish()
    self.sink = nil
  }
}
