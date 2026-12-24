import AVFoundation
import Accelerate
import AudioToolbox
import CoreAudio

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
  private var startedAt: TimeInterval = 0
  nonisolated static func validInput(rate: Double, channels: UInt32) -> Bool {
    (8000...384000).contains(rate) && channels > 0
  }
  nonisolated static func isBluetoothTransport(_ transport: UInt32) -> Bool {
    transport == kAudioDeviceTransportTypeBluetooth
      || transport == kAudioDeviceTransportTypeBluetoothLE
      || transport == 0x626c_7561 // 'blua'
  }
  nonisolated static func shouldBypassBluetoothInput(
    inputTransport: UInt32, outputTransport: UInt32, hasBuiltInInput: Bool
  ) -> Bool {
    guard hasBuiltInInput else { return false }
    return isBluetoothTransport(inputTransport)
      && (isBluetoothTransport(outputTransport) || outputTransport == 0)
  }
  private nonisolated static func defaultDevice(for selector: AudioObjectPropertySelector)
    -> AudioDeviceID?
  {
    var addr = AudioObjectPropertyAddress(
      mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var id: AudioDeviceID = 0
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr, id != 0
    else { return nil }
    return id
  }
  private nonisolated static func transportType(of id: AudioDeviceID) -> UInt32 {
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var transport: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &transport) == noErr else {
      return 0
    }
    return transport
  }
  private nonisolated static func hasInputChannels(_ id: AudioDeviceID) -> Bool {
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput,
      mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else {
      return false
    }
    let raw = UnsafeMutableRawPointer.allocate(
      byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return false }
    let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    return list.contains { $0.mNumberChannels > 0 }
  }
  private nonisolated static func builtInInputDevice() -> AudioDeviceID? {
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard
      AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
        == noErr, size > 0
    else { return nil }
    let count = Int(size) / MemoryLayout<AudioDeviceID>.size
    var ids = [AudioDeviceID](repeating: 0, count: count)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr
    else { return nil }
    return ids.first {
      transportType(of: $0) == kAudioDeviceTransportTypeBuiltIn && hasInputChannels($0)
    }
  }
  /// Avoid forcing Bluetooth headphones out of A2DP stereo into HFP call mode when a built-in mic exists.
  private nonisolated static func bluetoothBypassInputDevice() -> AudioDeviceID? {
    guard let inputID = defaultDevice(for: kAudioHardwarePropertyDefaultInputDevice) else {
      return nil
    }
    let outputTransport = defaultDevice(for: kAudioHardwarePropertyDefaultOutputDevice).map(
      transportType(of:)) ?? 0
    guard let builtIn = builtInInputDevice() else { return nil }
    return shouldBypassBluetoothInput(
      inputTransport: transportType(of: inputID), outputTransport: outputTransport,
      hasBuiltInInput: true) ? builtIn : nil
  }
  private var sink: AsyncThrowingStream<Data, Error>.Continuation?
  public let bus = AudioLevelBus()
  public init() {}
  public func start() throws -> AsyncThrowingStream<Data, Error> {
    guard sink == nil else { throw URLError(.resourceUnavailable) }
    let engine = AVAudioEngine()
    let node = engine.inputNode
    if var bypassID = Self.bluetoothBypassInputDevice(), let au = node.audioUnit {
      _ = AudioUnitSetProperty(
        au, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &bypassID,
        UInt32(MemoryLayout<AudioDeviceID>.size))
    }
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
    let launchTime = ProcessInfo.processInfo.systemUptime
    startedAt = launchTime
    // Ignore benign warm-up reconfiguration while the engine remains active.
    configurationObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
    ) { @Sendable _ in
      let age = ProcessInfo.processInfo.systemUptime - launchTime
      if age < 0.35 && engine.isRunning { return }
      end.finish(throwing: CaptureError.inputChanged)
    }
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
