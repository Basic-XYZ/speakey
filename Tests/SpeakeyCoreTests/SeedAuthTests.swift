import Foundation
import Testing

@testable import SpeakeyCore

@Test func seedKeyTakesPriority() throws {
  var reads: [String] = []
  let client = try VolcSeedASRClient(read: { slot in
    reads.append(slot)
    return " single-key\n"
  }, hotwords: [])
  #expect(reads == ["seed.apikey"])
  let request = try client.request()
  #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "single-key")
  #expect(request.value(forHTTPHeaderField: "X-Api-App-Key") == nil)
  #expect(request.value(forHTTPHeaderField: "X-Api-Access-Key") == nil)
  #expect(request.value(forHTTPHeaderField: "X-Api-Resource-Id") == "volc.seedasr.sauc.duration")
  for field in ["X-Api-Connect-Id", "X-Api-Request-Id"] {
    let id = try #require(request.value(forHTTPHeaderField: field))
    #expect(UUID(uuidString: id) != nil)
    #expect(try client.request().value(forHTTPHeaderField: field) != id)
  }
  #expect(VolcSeedASRClient.socketSession.configuration.connectionProxyDictionary?.isEmpty == true)
}

@Test func seedLegacyFallback() throws {
  for key in [nil, " \n"] {
    var slots = ["seed.id": "app", "seed.token": "token"]
    slots["seed.apikey"] = key
    let request = try VolcSeedASRClient(read: { slots[$0] }, hotwords: []).request()
    #expect(request.value(forHTTPHeaderField: "X-Api-Key") == nil)
    #expect(request.value(forHTTPHeaderField: "X-Api-App-Key") == "app")
    #expect(request.value(forHTTPHeaderField: "X-Api-Access-Key") == "token")
  }
}

@Test func seedRejectsIncompleteCredentials() {
  for slots in [[:], ["seed.id": "app"], ["seed.token": "token"], ["seed.id": " ", "seed.token": "t"]] {
    #expect(throws: SpeechError.credentials) {
      try VolcSeedASRClient(read: { slots[$0] }, hotwords: [])
    }
  }
  #expect(throws: SpeechError.credentials) {
    try VolcSeedASRClient(apiKey: "  ", hotwords: []).request()
  }
  #expect(throws: CocoaError.self) {
    try VolcSeedASRClient(read: { _ in throw CocoaError(.fileReadNoPermission) }, hotwords: [])
  }
}
