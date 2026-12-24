import CoreAudio

@MainActor public final class SystemAudioDucker {
  private enum Saved {
    case muted(AudioDeviceID, [UInt32])
    case volume(AudioDeviceID, [(UInt32, Float32)])
  }
  private var saved: Saved?
  public init() {}

  private func defaultOutputDevice() -> AudioDeviceID? {
    var output = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var id: AudioDeviceID = 0
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &output, 0, nil, &size, &id) == noErr, id != 0
    else { return nil }
    return id
  }

  private func muteAddress(_ element: UInt32) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
      mElement: element)
  }

  private func volumeAddress(_ element: UInt32) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioDevicePropertyScopeOutput,
      mElement: element)
  }

  private func canSet(_ id: AudioDeviceID, _ addr: inout AudioObjectPropertyAddress) -> Bool {
    guard AudioObjectHasProperty(id, &addr) else { return false }
    var settable: DarwinBoolean = false
    return AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
  }

  private func readMute(_ id: AudioDeviceID, _ element: UInt32) -> UInt32? {
    var addr = muteAddress(element)
    guard canSet(id, &addr) else { return nil }
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr ? value : nil
  }

  private func writeMute(_ id: AudioDeviceID, _ element: UInt32, _ muted: Bool) -> Bool {
    var addr = muteAddress(element)
    guard canSet(id, &addr) else { return false }
    var value: UInt32 = muted ? 1 : 0
    let size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectSetPropertyData(id, &addr, 0, nil, size, &value) == noErr
  }

  private func readVolume(_ id: AudioDeviceID, _ element: UInt32) -> Float32? {
    var addr = volumeAddress(element)
    guard canSet(id, &addr) else { return nil }
    var value: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr ? value : nil
  }

  private func writeVolume(_ id: AudioDeviceID, _ element: UInt32, _ level: Float32) -> Bool {
    var addr = volumeAddress(element)
    guard canSet(id, &addr) else { return false }
    var value = level
    let size = UInt32(MemoryLayout<Float32>.size)
    return AudioObjectSetPropertyData(id, &addr, 0, nil, size, &value) == noErr
  }

  /// Prefer clean hardware mute (matching TypeZero's AutoMute) across main or stereo channels;
  /// fall back to saving and muting volume scalar if hardware mute is unsupported.
  public func lower() {
    guard saved == nil, let id = defaultOutputDevice() else { return }
    let candidates: [[UInt32]] = [[kAudioObjectPropertyElementMain], [1, 2]]
    for group in candidates {
      var didMute = [UInt32]()
      var anySupported = false
      for element in group {
        guard let current = readMute(id, element) else { continue }
        anySupported = true
        if current == 0 && writeMute(id, element, true) {
          didMute.append(element)
        }
      }
      if !didMute.isEmpty {
        saved = .muted(id, didMute)
        return
      }
      if anySupported {
        // Already muted by the user; never unmute on restore.
        return
      }
    }
    for group in candidates {
      var original = [(UInt32, Float32)]()
      for element in group {
        guard let current = readVolume(id, element) else { continue }
        if current > 0.001 && writeVolume(id, element, 0) {
          original.append((element, current))
        }
      }
      if !original.isEmpty {
        saved = .volume(id, original)
        return
      }
    }
  }

  public func restore() {
    guard let snapshot = saved else { return }
    saved = nil
    switch snapshot {
    case .muted(let id, let elements):
      for element in elements {
        if readMute(id, element) == 1 {
          _ = writeMute(id, element, false)
        }
      }
    case .volume(let id, let pairs):
      for (element, original) in pairs {
        if let current = readVolume(id, element), current < 0.02 {
          _ = writeVolume(id, element, original)
        }
      }
    }
  }
}
