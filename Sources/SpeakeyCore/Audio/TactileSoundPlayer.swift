import AppKit
import Foundation

public enum TactileCue: CaseIterable, Sendable {
  case wake, injected, offlineOrError
  var milliseconds: Int {
    switch self {
    case .wake: 25
    case .injected: 45
    case .offlineOrError: 35
    }
  }
  // Short transients, with a tiny fade-in to avoid a discontinuity at the leading edge.
  func wave() -> Data {
    let rate = 48000
    let count = rate * milliseconds / 1000
    var bytes = Data()
    func put<T: FixedWidthInteger>(_ number: T) {
      var value = number.littleEndian
      withUnsafeBytes(of: &value) { bytes.append(contentsOf: $0) }
    }
    bytes.append(contentsOf: "RIFF".utf8)
    put(UInt32(36 + 2 * count))
    bytes.append(contentsOf: "WAVEfmt ".utf8)
    put(UInt32(16))
    put(UInt16(1))
    put(UInt16(1))
    put(UInt32(rate))
    put(UInt32(2 * rate))
    put(UInt16(2))
    put(UInt16(16))
    bytes.append(contentsOf: "data".utf8)
    put(UInt32(2 * count))
    for i in 0..<count {
      let t = Double(i) / Double(rate)
      func tap(_ frequency: Double, _ decay: Double, _ delay: Double = 0) -> Double {
        let u = max(0, t - delay)
        return min(1, u * 1600) * sin(2 * Double.pi * frequency * u) * exp(-u * decay)
      }
      let value: Double
      switch self {
      case .wake: value = tap(1850, 250) + 0.24 * tap(3700, 390)
      case .injected: value = 0.68 * tap(1140, 175) + 0.53 * tap(1610, 210, 0.015)
      case .offlineOrError: value = tap(410, 180)
      }
      put(Int16(value * 1900 * min(1, Double(count - 1 - i) / 80)))
    }
    return bytes
  }
}
@MainActor public final class TactileSoundPlayer {
  private var sounds = [TactileCue: NSSound]()
  public init() {
    Task { [weak self] in
      let waves = await Task.detached { TactileCue.allCases.map { ($0, $0.wave()) } }.value
      for (cue, data) in waves { self?.sounds[cue] = NSSound(data: data) }
    }
  }
  public func play(_ cue: TactileCue) {
    guard let sound = sounds[cue] else { return }
    sound.stop()
    sound.play()
  }
  public func silence() { for sound in sounds.values { sound.stop() } }
}
