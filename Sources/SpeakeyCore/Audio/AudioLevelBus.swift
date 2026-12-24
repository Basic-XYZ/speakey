import Foundation
import Synchronization

// Single producer, independent readers. A display frame may straddle two adjacent buffers.
public final class AudioLevelBus: @unchecked Sendable {
  private final class Band { let bits = Atomic<UInt32>(0) }
  private let bands = (0..<16).map { _ in Band() }
  public init() {}
  public func publish(_ values: [Float]) {
    for (band, value) in zip(bands, values) {
      let old = Float(bitPattern: band.bits.load(ordering: .relaxed))
      let target = value.isFinite ? min(1, max(0, value)) : 0
      band.bits.store(
        (old + (target - old) * (target > old ? 0.86 : 0.085)).bitPattern, ordering: .relaxed)
    }
  }
  public func read() -> [Float] {
    bands.map { Float(bitPattern: $0.bits.load(ordering: .relaxed)) }
  }
}
