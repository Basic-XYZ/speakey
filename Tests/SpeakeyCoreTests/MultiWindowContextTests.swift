import Foundation
import Testing

@testable import SpeakeyCore

@Test func multiWindowScreenContextAggregatesDestinationAndVisitedWindowsWithinBudget() {
  let wechatDest = ContextSnapshot(
    bundleID: "com.tencent.xinWeChat",
    appName: "微信",
    windowTitle: "技术群",
    nearby: "关于刚才报错那块",
    messages: ["同事：StreamingAudioVault 那个缓冲区大小改了吗？", "同事：顺便确认下 WebSocket 旋转时间"],
    clipboard: "resilientSessionRotatesSegments"
  )
  let visitedXcode = ContextSnapshot(
    bundleID: "com.apple.dt.Xcode",
    appName: "Xcode",
    windowTitle: "ResilientASRSession.swift — Speakey",
    identifiers: ["ResilientASRSession", "defaultSegmentMaxBytes", "WhisperSpeechConditioner"],
    filename: "ResilientASRSession.swift",
    workspace: "Speakey"
  )
  let visitedChrome = ContextSnapshot(
    bundleID: "com.google.Chrome",
    appName: "Google Chrome",
    windowTitle: "Seed-ASR 2.0 WebSocket Protocol Docs",
    messages: ["enable_nonstream: true enables two-pass refinement"]
  )
  // Duplicate of destination bundle must be deduplicated automatically from visitedSnapshots.
  let duplicateDest = ContextSnapshot(
    bundleID: "com.tencent.xinWeChat",
    appName: "微信",
    windowTitle: "旧快照"
  )

  let chatStyle = StyleProfile.defaults.first { $0.scope == .CHAT }
  let pass = Pass1([], scope: .CHAT).apply("我已经把缓冲和重连都调好了")
  let req = CorrectionRequest(
    pass: pass,
    snapshot: wechatDest,
    style: chatStyle,
    words: ["StreamingAudioVault"],
    recentContext: ["上一条回复"],
    visitedSnapshots: [visitedXcode, visitedChrome, duplicateDest]
  )

  let xml = req.xmlUserContent()
  #expect(xml.contains("<scene>CHAT（微信）</scene>"))
  #expect(xml.contains("<screen_context>"))
  #expect(xml.contains("当前[微信]"))
  #expect(xml.contains("途经[Xcode]"))
  #expect(xml.contains("ResilientASRSession.swift"))
  #expect(!xml.contains("旧快照"))

  // Verify `<screen_context>` payload is strictly bounded to <= 240 chars so token cost stays featherweight.
  let startRange = xml.range(of: "<screen_context>")!
  let endRange = xml.range(of: "</screen_context>")!
  let screenPayload = String(xml[startRange.upperBound..<endRange.lowerBound])
  #expect(screenPayload.count <= 240)

  // Identifiers from visited windows during dictation must be recognized as valid code tokens by FaithfulnessGuard.
  #expect(req.allowedIdentifiers.contains("WhisperSpeechConditioner"))
  #expect(req.allowedIdentifiers.contains("defaultSegmentMaxBytes"))
  let codePass = Pass1([], scope: .CODE).apply("检查一下 whisper speech conditioner 的参数")
  let codeReq = CorrectionRequest(
    pass: codePass,
    snapshot: nil,
    style: StyleProfile.defaults.first { $0.scope == .CODE },
    words: [],
    visitedSnapshots: [visitedXcode]
  )
  let checked = FaithfulnessGuard.checked(
    "检查一下 WhisperSpeechConditioner 的参数",
    against: codePass.text,
    preserveCode: true,
    allowedIdentifiers: codeReq.allowedIdentifiers
  )
  #expect(checked == "检查一下 WhisperSpeechConditioner 的参数")
}

@Test func contextSnapshotWithoutClipboardPreservesWindowAndMessages() {
  let snap = ContextSnapshot(
    bundleID: "com.apple.dt.Xcode",
    appName: "Xcode",
    windowTitle: "Session.swift",
    nearby: "lockStopDestinationIfNeeded",
    messages: ["Build Succeeded"],
    identifiers: ["StopDestination"],
    clipboard: "stale clipboard",
    filename: "Session.swift",
    workspace: "Speakey"
  )
  let stripped = snap.withoutClipboard()
  #expect(stripped.clipboard == nil)
  #expect(stripped.windowTitle == "Session.swift")
  #expect(stripped.filename == "Session.swift")
  #expect(stripped.workspace == "Speakey")
  #expect(stripped.identifiers == ["StopDestination"])
  #expect(stripped.messages == ["Build Succeeded"])
}

@Test func doubaoSystemPromptsIncludeScreenContextGuidance() {
  let fullPrompt = CorrectionRequest.doubaoSystemPrompt(nil, compact: false)
  let compactPrompt = CorrectionRequest.doubaoSystemPrompt(nil, compact: true)
  #expect(fullPrompt.contains("<screen_context>"))
  #expect(compactPrompt.contains("<screen_context>"))
}
