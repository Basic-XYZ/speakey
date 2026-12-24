import CoreAudio

@MainActor public final class SystemAudioDucker {
  private var saved: (AudioDeviceID, Float32, Float32)?
  private var volume = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioDevicePropertyScopeOutput,
    mElement: kAudioObjectPropertyElementMain)
  public init() {}
  private func read(_ id: AudioDeviceID) -> Float32? {
    var value: Float32 = 0
    var size: UInt32 = 4
    return AudioObjectGetPropertyData(id, &volume, 0, nil, &size, &value) == 0 ? value : nil
  }
  public func lower() {
    var output = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var id: AudioDeviceID = 0
    var size: UInt32 = 4
    guard saved == nil,
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &output, 0, nil, &size, &id) == 0,
      let value = read(id)
    else { return }
    var low = value * 0.35
    if AudioObjectSetPropertyData(id, &volume, 0, nil, size, &low) == 0 { saved = (id, value, low) }
  }
  public func restore() {
    defer { saved = nil }
    guard let (id, original, low) = saved, let current = read(id), abs(current - low) < 0.01 else {
      return
    }
    var value = original
    AudioObjectSetPropertyData(id, &volume, 0, nil, 4, &value)
  }
}
