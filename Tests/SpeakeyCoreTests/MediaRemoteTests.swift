import Foundation
import Testing

@testable import SpeakeyCore

// Cross the very same C/block boundary as the dynamically resolved API.
private let delayedPID: MediaRemote.PIDQuery = { queue, reply in
  queue.asyncAfter(
    deadline: .now() + .milliseconds(5),
    execute: DispatchWorkItem {
      reply(41)
      reply(42)
    })
}

@Test func mediaRemoteEscapingBlockFirstReplyWins() {
  let queue = DispatchQueue(label: "test.playback.reply")
  let result: Int32? = MediaRemote.query(timeout: .seconds(2)) { delayedPID(queue, $0) }
  queue.sync {}
  #expect(result == 41)
}

@Test func mediaRemoteLateReplyAfterTimeout() {
  let queue = DispatchQueue(label: "test.playback.late")
  let delivered = DispatchSemaphore(value: 0)
  queue.suspend()
  let result: Int32? = MediaRemote.query(timeout: .milliseconds(1)) { receive in
    delayedPID(queue) { value in
      receive(value)
      if value == 42 { delivered.signal() }
    }
  }
  queue.resume()
  #expect(result == nil)
  #expect(delivered.wait(timeout: .now() + 2) == .success)
}

@Test func mediaRemoteAsyncPlayingState() {
  let get: MediaRemote.StateQuery = { queue, reply in
    queue.async(execute: DispatchWorkItem { reply(false) })
  }
  let state: Bool? = MediaRemote.query(timeout: .seconds(2)) { get(.global(), $0) }
  #expect(state == false)
}

@Test func mediaRemoteRealReadOnlySmoke() throws {
  // Directly exercise MediaRemote even when Music/Spotify wins SystemPlayer's fast path.
  try #require(MediaRemote.pidQuery != nil)
  let remote = DispatchQueue(label: "test.playback.remote").sync { MediaRemote().current() }
  // Force the Bool bridge even if no player currently owns a PID.
  let get = try #require(MediaRemote.stateQuery)
  let _: Bool? = MediaRemote.query { get(.global(), $0) }
  #expect(PlaybackQueue().probe() != .paused)
  switch remote {
  case .playing(let pid), .paused(let pid): #expect(pid > 0)
  case .unknown: break  // Idle and restricted sessions are valid.
  }
}
