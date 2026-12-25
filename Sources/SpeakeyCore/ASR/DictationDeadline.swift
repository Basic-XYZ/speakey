import Foundation

/// Wait for one result without joining a provider that ignores cancellation.
/// Only the caller may commit the result or update the UI.
public enum DictationDeadline {
  public static func value<T: Sendable>(
    of work: Task<T, Error>, within limit: Duration
  ) async throws -> T {
    let (events, sink) = AsyncStream<Result<T, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
    let waiter = Task { sink.yield(await work.result); sink.finish() }
    let timer = Task {
      do { try await Task.sleep(for: limit) } catch { return }
      sink.yield(.failure(URLError(.timedOut)))
      sink.finish()
    }
    defer {
      sink.finish()
      timer.cancel()
      work.cancel()
      waiter.cancel()
    }
    var iterator = events.makeAsyncIterator()
    guard let result = await iterator.next() else { throw CancellationError() }
    try Task.checkCancellation()
    return try result.get()
  }
}
