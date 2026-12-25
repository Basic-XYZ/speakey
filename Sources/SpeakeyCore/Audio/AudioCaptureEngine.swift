import AVFoundation
import Accelerate
import AudioToolbox
import CoreAudio
import IOKit

/// Resamples Float32 mono audio at the hardware microphone rate to 16 kHz Int16 mono PCM,
/// filters Apple Silicon cold-start DC transients, tracks trailing silence for fast ASR finalization,
/// dual-writes straight to an optional crash-safe `StreamingAudioVault`, and publishes 16-band Goertzel levels.
private final class PCMConverter: @unchecked Sendable {
  let inputFormat: AVAudioFormat
  let outputFormat: AVAudioFormat
  let converter: AVAudioConverter
  let sink: AsyncThrowingStream<Data, Error>.Continuation
  let bus: AudioLevelBus
  let vault: StreamingAudioVault?

  private let vadLock = NSLock()
  private var whisperConditioner = WhisperSpeechConditioner()
  private var filterColdStartDC: Bool
  private var sawZeroFloor = false
  private var startedAt = Date()
  private var hasDetectedSpeech = false
  private var consecutiveSilentSamples = 0

  init(
    sampleRate: Double, bus: AudioLevelBus,
    sink: AsyncThrowingStream<Data, Error>.Continuation,
    vault: StreamingAudioVault? = nil,
    filterColdStartDC: Bool = false
  ) throws {
    guard
      let input = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
      let output = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false),
      let converter = AVAudioConverter(from: input, to: output)
    else { throw URLError(.cannotDecodeContentData) }
    self.inputFormat = input
    self.outputFormat = output
    self.converter = converter
    self.bus = bus
    self.sink = sink
    self.vault = vault
    self.filterColdStartDC = filterColdStartDC
  }

  var trailingSilenceSeconds: Double {
    vadLock.lock()
    defer { vadLock.unlock() }
    guard hasDetectedSpeech else { return 0 }
    return Double(consecutiveSilentSamples) / 16_000.0
  }

  func emitColdStartPreRoll() {
    let preRoll = AudioCaptureEngine.coldStartLeadingSilencePCM16()
    guard !preRoll.isEmpty else { return }
    vault?.append(preRoll)
    _ = sink.yield(preRoll)
  }

  func accept(_ samples: UnsafePointer<Float>, count: Int) {
    guard count > 0 else { return }
    var sumSq: Float = 0
    for i in 0..<count {
      let s = samples[i]
      sumSq += s * s
    }
    let rms = sqrt(sumSq / Float(count))

    // Apple Silicon built-in mic emits ~100ms power-on DC decay + ~80ms zero-floor mute before real audio.
    if filterColdStartDC {
      let elapsedMs = Date().timeIntervalSince(startedAt) * 1000.0
      if rms < 0.000_02 { sawZeroFloor = true }
      let unmutedAfterZero = sawZeroFloor && rms >= 0.000_15
      let strongImmediateSpeech = rms >= 0.008
      if unmutedAfterZero || strongImmediateSpeech || elapsedMs >= 245.0 {
        filterColdStartDC = false
      } else {
        return
      }
    }

    guard
      let inBuf = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(count)),
      let dst = inBuf.floatChannelData?[0]
    else { return }
    inBuf.frameLength = AVAudioFrameCount(count)
    dst.update(from: samples, count: count)

    let outCapacity = AVAudioFrameCount(ceil(Double(count) * 16000.0 / inputFormat.sampleRate)) + 32
    guard let pcm = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outCapacity) else {
      return
    }
    var supplied = false
    var error: NSError?
    converter.convert(to: pcm, error: &error) { _, status in
      if supplied {
        status.pointee = .noDataNow
        return nil
      }
      supplied = true
      status.pointee = .haveData
      return inBuf
    }
    if let error {
      sink.finish(throwing: error)
      return
    }
    let outCount = Int(pcm.frameLength)
    guard outCount > 0, let int16 = pcm.int16ChannelData?[0] else { return }
    defer { withExtendedLifetime(pcm) {} }

    let report = whisperConditioner.processInPlace(int16, count: outCount)
    vadLock.lock()
    if report.isSpeechOrWhisper {
      hasDetectedSpeech = true
      consecutiveSilentSamples = 0
    } else if hasDetectedSpeech {
      consecutiveSilentSamples += outCount
    }
    vadLock.unlock()

    bus.publish(Self.spectrum(UnsafeBufferPointer(start: int16, count: outCount)))
    let data = Data(bytes: int16, count: outCount * 2)
    // Always persist to the local crash-safe vault FIRST; never let network backpressure kill capture.
    vault?.append(data)
    _ = sink.yield(data)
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

/// Input-only CoreAudio AUHAL (`kAudioUnitSubType_HALOutput`) bound directly to an explicit `AudioDeviceID`.
/// Modeled on DictaZero's `DirectAUHALMicCapture`: avoids `AVAudioEngine` duplex format errors (`-10868`)
/// and prevents Bluetooth headphones (AirPods / ROSE / Sony) from switching out of A2DP stereo into HFP call mode.
private final class DirectAUHALCapture: @unchecked Sendable {
  let deviceID: AudioDeviceID
  let sampleRate: Double
  private var audioUnit: AudioComponentInstance?
  private var inputChannelCount: Int = 1
  private var scratch: [Float]
  private var interleavedScratch: [Float] = []
  private var onSamples: ((UnsafePointer<Float>, Int) -> Void)?
  private var isRunning = false

  init(deviceID: AudioDeviceID, onSamples: @escaping (UnsafePointer<Float>, Int) -> Void) throws {
    self.deviceID = deviceID
    self.onSamples = onSamples
    self.scratch = [Float](repeating: 0, count: 4096)

    var desc = AudioComponentDescription(
      componentType: kAudioUnitType_Output,
      componentSubType: kAudioUnitSubType_HALOutput,
      componentManufacturer: kAudioUnitManufacturer_Apple,
      componentFlags: 0,
      componentFlagsMask: 0)
    guard let comp = AudioComponentFindNext(nil, &desc) else {
      throw CaptureError.auhal("未找到 CoreAudio HALOutput 组件", -101)
    }
    var unitOpt: AudioComponentInstance?
    var st = AudioComponentInstanceNew(comp, &unitOpt)
    guard st == noErr, let unit = unitOpt else {
      throw CaptureError.auhal("创建麦克风采集单元失败", st)
    }
    func fail(_ msg: String, _ code: OSStatus) -> Error {
      AudioUnitUninitialize(unit)
      AudioComponentInstanceDispose(unit)
      return CaptureError.auhal(msg, code)
    }

    var enableIO: UInt32 = 1
    var disableIO: UInt32 = 0
    st = AudioUnitSetProperty(
      unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &enableIO,
      UInt32(MemoryLayout<UInt32>.size))
    guard st == noErr else { throw fail("开启麦克风输入总线失败", st) }
    st = AudioUnitSetProperty(
      unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &disableIO,
      UInt32(MemoryLayout<UInt32>.size))
    guard st == noErr else { throw fail("关闭输出总线失败", st) }

    var dev = deviceID
    st = AudioUnitSetProperty(
      unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev,
      UInt32(MemoryLayout<AudioDeviceID>.size))
    guard st == noErr else { throw fail("绑定麦克风设备失败", st) }

    var hwFmt = AudioStreamBasicDescription()
    var fmtSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    st = AudioUnitGetProperty(
      unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hwFmt, &fmtSize)
    guard st == noErr, AudioCaptureEngine.validInput(rate: hwFmt.mSampleRate, channels: max(1, hwFmt.mChannelsPerFrame)) else {
      throw fail("读取麦克风硬件格式失败", st)
    }
    self.sampleRate = hwFmt.mSampleRate

    var monoFmt = AudioStreamBasicDescription(
      mSampleRate: hwFmt.mSampleRate,
      mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
      mBytesPerPacket: 4,
      mFramesPerPacket: 1,
      mBytesPerFrame: 4,
      mChannelsPerFrame: 1,
      mBitsPerChannel: 32,
      mReserved: 0)
    st = AudioUnitSetProperty(
      unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &monoFmt,
      UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
    if st != noErr && hwFmt.mChannelsPerFrame > 1 {
      let ch = hwFmt.mChannelsPerFrame
      let bytesPerFrame = 4 * ch
      var multiFmt = AudioStreamBasicDescription(
        mSampleRate: hwFmt.mSampleRate,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        mBytesPerPacket: bytesPerFrame,
        mFramesPerPacket: 1,
        mBytesPerFrame: bytesPerFrame,
        mChannelsPerFrame: ch,
        mBitsPerChannel: 32,
        mReserved: 0)
      st = AudioUnitSetProperty(
        unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &multiFmt,
        UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
      if st == noErr {
        self.inputChannelCount = Int(ch)
        self.interleavedScratch = [Float](repeating: 0, count: 4096 * Int(ch))
      }
    }
    guard st == noErr else { throw fail("设置麦克风采集流格式失败", st) }

    // Request a low-latency 512-frame (~10.6ms @ 48kHz) HAL slice instead of macOS's default 42–85ms quantum.
    var desiredFrames: UInt32 = 512
    for scope in [kAudioDevicePropertyScopeInput, kAudioObjectPropertyScopeGlobal] {
      var frameAddr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyBufferFrameSize,
        mScope: scope,
        mElement: kAudioObjectPropertyElementMain)
      if AudioObjectSetPropertyData(
        deviceID, &frameAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &desiredFrames) == noErr
      {
        break
      }
    }

    var maxFrames: UInt32 = 0
    var maxFramesSize = UInt32(MemoryLayout<UInt32>.size)
    if AudioUnitGetProperty(
      unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames,
      &maxFramesSize) == noErr, Int(maxFrames) > scratch.count
    {
      scratch = [Float](repeating: 0, count: Int(maxFrames))
      if inputChannelCount > 1 {
        interleavedScratch = [Float](repeating: 0, count: Int(maxFrames) * inputChannelCount)
      }
    }

    self.audioUnit = unit

    var cb = AURenderCallbackStruct(
      inputProc: { refCon, flags, timeStamp, busNumber, frameCount, _ in
        let capture = Unmanaged<DirectAUHALCapture>.fromOpaque(refCon).takeUnretainedValue()
        return capture.render(flags: flags, timeStamp: timeStamp, bus: busNumber, frames: frameCount)
      },
      inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
    st = AudioUnitSetProperty(
      unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &cb,
      UInt32(MemoryLayout<AURenderCallbackStruct>.size))
    guard st == noErr else {
      self.audioUnit = nil
      throw fail("注册麦克风输入回调失败", st)
    }

    st = AudioUnitInitialize(unit)
    guard st == noErr else {
      self.audioUnit = nil
      throw fail("初始化麦克风采集单元失败", st)
    }
  }

  deinit {
    stopAndDispose()
  }

  func start() throws {
    guard let unit = audioUnit else { throw CaptureError.inputChanged }
    if isRunning { return }
    isRunning = true
    let st = AudioOutputUnitStart(unit)
    guard st == noErr else {
      isRunning = false
      throw CaptureError.auhal("启动麦克风采集失败", st)
    }
  }

  func stopAndDispose() {
    guard let unit = audioUnit else { return }
    // Stop AUHAL synchronously BEFORE clearing callbacks/handles so no in-flight render thread races.
    isRunning = false
    AudioOutputUnitStop(unit)
    AudioUnitUninitialize(unit)
    AudioComponentInstanceDispose(unit)
    audioUnit = nil
    onSamples = nil
  }

  private func render(
    flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
    timeStamp: UnsafePointer<AudioTimeStamp>,
    bus: UInt32,
    frames: UInt32
  ) -> OSStatus {
    guard let unit = audioUnit, isRunning else { return noErr }
    let n = Int(frames)
    guard n > 0 else { return noErr }
    if scratch.count < n { scratch = [Float](repeating: 0, count: n) }

    var err: OSStatus = noErr
    if inputChannelCount <= 1 {
      scratch.withUnsafeMutableBytes { raw in
        var abl = AudioBufferList(
          mNumberBuffers: 1,
          mBuffers: AudioBuffer(
            mNumberChannels: 1,
            mDataByteSize: UInt32(n * MemoryLayout<Float>.size),
            mData: raw.baseAddress))
        err = AudioUnitRender(unit, flags, timeStamp, bus, frames, &abl)
      }
    } else {
      let ch = inputChannelCount
      let needed = n * ch
      if interleavedScratch.count < needed {
        interleavedScratch = [Float](repeating: 0, count: needed)
      }
      interleavedScratch.withUnsafeMutableBytes { raw in
        var abl = AudioBufferList(
          mNumberBuffers: 1,
          mBuffers: AudioBuffer(
            mNumberChannels: UInt32(ch),
            mDataByteSize: UInt32(needed * MemoryLayout<Float>.size),
            mData: raw.baseAddress))
        err = AudioUnitRender(unit, flags, timeStamp, bus, frames, &abl)
      }
      if err == noErr {
        let scale = 1.0 / sqrt(Float(ch))
        for i in 0..<n {
          let base = i * ch
          var sum: Float = 0
          for c in 0..<ch { sum += interleavedScratch[base + c] }
          scratch[i] = max(-1.0, min(1.0, sum * scale))
        }
      }
    }
    if err == noErr {
      scratch.withUnsafeBufferPointer { ptr in
        if let base = ptr.baseAddress { onSamples?(base, n) }
      }
    }
    return noErr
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
  case auhal(String, OSStatus)
  var errorDescription: String? {
    switch self {
    case .inputChanged: "麦克风不可用或已切换，请检查输入设备后重试"
    case .auhal(let msg, let code): "\(msg)（\(code)）"
    }
  }
}

@MainActor public final class AudioCaptureEngine {
  private var directCapture: DirectAUHALCapture?
  private var activeConverter: PCMConverter?
  private var sink: AsyncThrowingStream<Data, Error>.Continuation?
  public let bus = AudioLevelBus()
  public private(set) var activeDeviceID: AudioDeviceID = kAudioObjectUnknown
  public private(set) var usedBluetoothBypass = false
  public var trailingSilenceSeconds: Double { activeConverter?.trailingSilenceSeconds ?? 0 }
  public init() {}

  /// 160ms of `-90 dBFS` (`±1 LSB`) thermal silence prepended at cold start in <0.02ms RAM
  /// so streaming cloud VAD always sees a clean silence→speech edge and never clips opening consonants.
  public nonisolated static func coldStartLeadingSilencePCM16(durationMs: Int = 160) -> Data {
    let sampleCount = max(0, (16_000 * durationMs) / 1000)
    var samples = [Int16](repeating: 0, count: sampleCount)
    for i in 0..<sampleCount {
      samples[i] = (i & 1) == 0 ? 1 : -1
    }
    return samples.withUnsafeBytes { Data($0) }
  }

  nonisolated static func validInput(rate: Double, channels: UInt32) -> Bool {
    (8000...384000).contains(rate) && channels > 0
  }

  nonisolated static func isBluetoothTransport(_ transport: UInt32) -> Bool {
    transport == kAudioDeviceTransportTypeBluetooth
      || transport == kAudioDeviceTransportTypeBluetoothLE
      || transport == 0x626c_7561
  }

  nonisolated static func shouldBypassBluetoothInput(
    inputTransport: UInt32, outputTransport: UInt32, hasBuiltInInput: Bool,
    isClamshellClosed: Bool = false
  ) -> Bool {
    guard hasBuiltInInput, !isClamshellClosed else { return false }
    return isBluetoothTransport(inputTransport)
  }

  private nonisolated static func isMacBookClamshellClosed() -> Bool {
    let service = IOServiceGetMatchingService(
      kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard service != IO_OBJECT_NULL else { return false }
    defer { IOObjectRelease(service) }
    guard
      let prop = IORegistryEntryCreateCFProperty(
        service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        as? Bool
    else { return false }
    return prop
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
        AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
      id != kAudioObjectUnknown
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
    guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr,
      size >= UInt32(MemoryLayout<AudioBufferList>.size)
    else { return false }
    let raw = UnsafeMutableRawPointer.allocate(
      byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return false }
    let list = UnsafeMutableAudioBufferListPointer(
      raw.assumingMemoryBound(to: AudioBufferList.self))
    return list.contains { $0.mNumberChannels > 0 }
  }

  private nonisolated static func isAlive(_ id: AudioDeviceID) -> Bool {
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var alive: UInt32 = 1
    var size = UInt32(MemoryLayout<UInt32>.size)
    if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &alive) == noErr {
      return alive != 0
    }
    return true
  }

  private nonisolated static func builtInInputDevice() -> AudioDeviceID? {
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard
      AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
        == noErr, size >= UInt32(MemoryLayout<AudioDeviceID>.size)
    else { return nil }
    let count = Int(size) / MemoryLayout<AudioDeviceID>.size
    var ids = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr
    else { return nil }
    return ids.first {
      $0 != kAudioObjectUnknown && isAlive($0)
        && transportType(of: $0) == kAudioDeviceTransportTypeBuiltIn && hasInputChannels($0)
    }
  }

  private nonisolated static func resolveInputDevice() -> (id: AudioDeviceID, bypassed: Bool)? {
    let defaultInput = defaultDevice(for: kAudioHardwarePropertyDefaultInputDevice)
    let outputTransport =
      defaultDevice(for: kAudioHardwarePropertyDefaultOutputDevice).map(transportType(of:)) ?? 0
    let builtIn = builtInInputDevice()
    let clamshell = isMacBookClamshellClosed()
    if let defaultInput, let builtIn,
      shouldBypassBluetoothInput(
        inputTransport: transportType(of: defaultInput), outputTransport: outputTransport,
        hasBuiltInInput: true, isClamshellClosed: clamshell)
    {
      return (builtIn, true)
    }
    if let defaultInput, isAlive(defaultInput), hasInputChannels(defaultInput) {
      return (defaultInput, false)
    }
    if let builtIn { return (builtIn, false) }
    return nil
  }

  public func start(vault: StreamingAudioVault? = nil) throws -> AsyncThrowingStream<Data, Error> {
    guard sink == nil else { throw URLError(.resourceUnavailable) }
    guard let target = Self.resolveInputDevice() else { throw CaptureError.inputChanged }
    // Generous buffer prevents transient network stalls from ever throwing an overflow error.
    let (stream, end) = AsyncThrowingStream<Data, Error>.makeStream(
      bufferingPolicy: .bufferingOldest(2400))

    let isBuiltIn = Self.transportType(of: target.id) == kAudioDeviceTransportTypeBuiltIn
    var converter: PCMConverter?
    let capture: DirectAUHALCapture
    do {
      capture = try DirectAUHALCapture(deviceID: target.id) { samples, count in
        converter?.accept(samples, count: count)
      }
      let created = try PCMConverter(
        sampleRate: capture.sampleRate, bus: bus, sink: end,
        vault: vault, filterColdStartDC: isBuiltIn)
      converter = created
      created.emitColdStartPreRoll()
      try capture.start()
      activeConverter = created
    } catch {
      end.finish()
      throw error
    }
    directCapture = capture
    sink = end
    activeDeviceID = target.id
    usedBluetoothBypass = target.bypassed
    return stream
  }

  public func stop() {
    guard let sink else { return }
    directCapture?.stopAndDispose()
    directCapture = nil
    activeConverter = nil
    activeDeviceID = kAudioObjectUnknown
    usedBluetoothBypass = false
    sink.finish()
    self.sink = nil
  }
}
