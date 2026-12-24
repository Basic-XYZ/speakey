import AudioToolbox
import CoreAudio
import Foundation

/// Thread-safe CoreAudio output silencer modeled on DictaZero's `SystemAudioDucker`:
/// - Sets hardware mute AND (for Bluetooth AVRCP / USB / HDMI output devices) ducks
///   `VirtualMainVolume` + channel volume scalars to `0.0` so A2DP music actually goes silent;
/// - Restores original volumes & unmutes on both the original device and current default output,
///   with a Bluetooth re-check at +450ms in case CoreAudio transiently drops early restore.
@MainActor public final class SystemAudioDucker {
  private struct Snapshot {
    let deviceID: AudioDeviceID
    let didSetMute: Bool
    let savedVirtualVolume: Float32?
    let savedChannels: [(UInt32, Float32)]
  }
  private var saved: Snapshot?
  private var generation: UInt64 = 0
  private var recheckTask: Task<Void, Never>?
  public init() {}

  nonisolated static func shouldAlsoDuckVolumeScalar(
    outputTransport: UInt32, didSetHardwareMute: Bool
  ) -> Bool {
    !didSetHardwareMute || outputTransport != kAudioDeviceTransportTypeBuiltIn
  }

  private nonisolated static func defaultOutputDevice() -> AudioDeviceID? {
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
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

  private nonisolated static func transportType(_ id: AudioDeviceID) -> UInt32 {
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyTransportType,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var transport: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &transport) == noErr ? transport : 0
  }

  private nonisolated static func isOutputRunning(_ id: AudioDeviceID) -> Bool {
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
    var running: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &running) == noErr && running != 0
  }

  private nonisolated static func canSet(
    _ id: AudioDeviceID, _ addr: inout AudioObjectPropertyAddress
  ) -> Bool {
    guard AudioObjectHasProperty(id, &addr) else { return false }
    var settable: DarwinBoolean = false
    return AudioObjectIsPropertySettable(id, &addr, &settable) == noErr && settable.boolValue
  }

  private nonisolated static func muteAddr(_ element: UInt32) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
      mElement: element)
  }

  private nonisolated static func volAddr(_ element: UInt32) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyVolumeScalar, mScope: kAudioDevicePropertyScopeOutput,
      mElement: element)
  }

  private nonisolated static func virtualVolAddr() -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
      mScope: kAudioDevicePropertyScopeOutput,
      mElement: kAudioObjectPropertyElementMain)
  }

  private nonisolated static func readMute(_ id: AudioDeviceID) -> UInt32? {
    var main = muteAddr(kAudioObjectPropertyElementMain)
    if AudioObjectHasProperty(id, &main) {
      var val: UInt32 = 0
      var size = UInt32(MemoryLayout<UInt32>.size)
      if AudioObjectGetPropertyData(id, &main, 0, nil, &size, &val) == noErr { return val }
    }
    var found = false
    var anyUnmuted = false
    for elem: UInt32 in [1, 2] {
      var addr = muteAddr(elem)
      guard AudioObjectHasProperty(id, &addr) else { continue }
      var val: UInt32 = 0
      var size = UInt32(MemoryLayout<UInt32>.size)
      if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &val) == noErr {
        found = true
        if val == 0 { anyUnmuted = true }
      }
    }
    return found ? (anyUnmuted ? 0 : 1) : nil
  }

  private nonisolated static func setMute(_ id: AudioDeviceID, muted: Bool) -> Bool {
    var main = muteAddr(kAudioObjectPropertyElementMain)
    let elements: [UInt32] =
      canSet(id, &main)
      ? [kAudioObjectPropertyElementMain]
      : ([1, 2] as [UInt32]).filter { elem in
        var a = muteAddr(elem)
        return canSet(id, &a)
      }
    guard !elements.isEmpty else { return false }
    var val: UInt32 = muted ? 1 : 0
    let size = UInt32(MemoryLayout<UInt32>.size)
    var ok = false
    for elem in elements {
      var a = muteAddr(elem)
      if AudioObjectSetPropertyData(id, &a, 0, nil, size, &val) == noErr { ok = true }
    }
    return ok
  }

  private nonisolated static func readVirtualVolume(_ id: AudioDeviceID) -> Float32? {
    var a = virtualVolAddr()
    guard AudioObjectHasProperty(id, &a) else { return nil }
    var v: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : nil
  }

  private nonisolated static func setVirtualVolume(_ id: AudioDeviceID, _ vol: Float32) -> Bool {
    var a = virtualVolAddr()
    guard canSet(id, &a) else { return false }
    var v = max(0, min(1, vol))
    return AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
      == noErr
  }

  private nonisolated static func readChannelVolume(_ id: AudioDeviceID, _ elem: UInt32) -> Float32?
  {
    var a = volAddr(elem)
    guard AudioObjectHasProperty(id, &a) else { return nil }
    var v: Float32 = 0
    var size = UInt32(MemoryLayout<Float32>.size)
    return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : nil
  }

  private nonisolated static func setChannelVolume(
    _ id: AudioDeviceID, _ elem: UInt32, _ vol: Float32
  ) -> Bool {
    var a = volAddr(elem)
    guard canSet(id, &a) else { return false }
    var v = max(0, min(1, vol))
    return AudioObjectSetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
      == noErr
  }

  private nonisolated static func settableChannelVolumes(_ id: AudioDeviceID) -> [(UInt32, Float32)] {
    var result = [(UInt32, Float32)]()
    for elem: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
      var a = volAddr(elem)
      guard canSet(id, &a), let v = readChannelVolume(id, elem) else { continue }
      result.append((elem, v))
      if elem == kAudioObjectPropertyElementMain { break }
    }
    return result
  }

  public func lower() {
    recheckTask?.cancel()
    recheckTask = nil
    guard saved == nil, let id = Self.defaultOutputDevice() else { return }
    generation &+= 1

    let origVirtual = Self.readVirtualVolume(id)
    let origChannels = Self.settableChannelVolumes(id)
    let maxVol = max(origVirtual ?? 0, origChannels.map(\.1).max() ?? 0)
    let curMute = Self.readMute(id)

    // Respect user's existing mute/zero-volume state unless Bluetooth AVRCP is actively outputting non-zero audio.
    if let curMute, curMute != 0, !Self.isOutputRunning(id) || maxVol <= 0.001 { return }
    if curMute == nil && maxVol <= 0.001 { return }

    let didMute = Self.setMute(id, muted: true)
    let transport = Self.transportType(id)
    var savedVirtual: Float32?
    var savedChannels = [(UInt32, Float32)]()

    if Self.shouldAlsoDuckVolumeScalar(outputTransport: transport, didSetHardwareMute: didMute) {
      if let v = origVirtual, v > 0.001, Self.setVirtualVolume(id, 0) { savedVirtual = v }
      for (elem, v) in origChannels where v > 0.001 {
        if Self.setChannelVolume(id, elem, 0) { savedChannels.append((elem, v)) }
      }
    }
    guard didMute || savedVirtual != nil || !savedChannels.isEmpty else { return }
    saved = Snapshot(
      deviceID: id, didSetMute: didMute, savedVirtualVolume: savedVirtual,
      savedChannels: savedChannels)
  }

  private nonisolated static func applyRestore(_ snap: Snapshot, onlyIfSilenced: Bool) {
    var targets = [snap.deviceID]
    if let cur = defaultOutputDevice(), cur != snap.deviceID { targets.append(cur) }
    for target in targets {
      for (elem, vol) in snap.savedChannels {
        if !onlyIfSilenced || (readChannelVolume(target, elem) ?? 1) < 0.005 {
          _ = setChannelVolume(target, elem, vol)
        }
      }
      if let vol = snap.savedVirtualVolume {
        if !onlyIfSilenced || (readVirtualVolume(target) ?? 1) < 0.005 {
          _ = setVirtualVolume(target, vol)
        }
      }
      if snap.didSetMute {
        if !onlyIfSilenced || (readMute(target) ?? 0) != 0 {
          _ = setMute(target, muted: false)
        }
      }
    }
  }

  public func restore() {
    recheckTask?.cancel()
    recheckTask = nil
    guard let snap = saved else { return }
    saved = nil
    let gen = generation
    Self.applyRestore(snap, onlyIfSilenced: false)
    // Bluetooth AVRCP can transiently drop an immediate unmute; verify once at +450ms if still idle.
    recheckTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(450))
      guard let self, !Task.isCancelled, self.saved == nil, self.generation == gen else { return }
      Self.applyRestore(snap, onlyIfSilenced: true)
    }
  }
}
