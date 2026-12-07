// The generated types decode what the server writes: every frame in
// apps/fixtures/keeper_chat/agui_frames.json (the server encoder's output),
// plus the open and closed cases the fixture cannot show.

import Foundation
import Testing
@testable import MascWire

private let fixtureURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // MascWire
    .deletingLastPathComponent()  // apple
    .deletingLastPathComponent()  // apps
    .appendingPathComponent("fixtures/keeper_chat/agui_frames.json")

private struct FixtureCase: WireValue {
    let name: String
    let frame: Frame
    let raw: JSONValue

    init(wire: JSONValue) throws(WireDecodingError) {
        name = try wire.required("case")
        raw = try wire.required("frame")
        frame = try Frame(wire: raw)
    }
}

private func fixture() throws -> [FixtureCase] {
    try [FixtureCase](wire: JSONValue.parse(Data(contentsOf: fixtureURL)))
}

private func decode(_ json: String) throws(WireDecodingError) -> Frame {
    try Frame.decode(Data(json.utf8))
}

/// The wire name of a decoded kind; nil for an unrecognized one.
private func kind(_ frame: Frame) -> String? {
    switch frame {
    case .runStarted: "RUN_STARTED"
    case .runFinished: "RUN_FINISHED"
    case .runError: "RUN_ERROR"
    case .textMessageStart: "TEXT_MESSAGE_START"
    case .textMessageContent: "TEXT_MESSAGE_CONTENT"
    case .textMessageEnd: "TEXT_MESSAGE_END"
    case .reasoningStart: "REASONING_START"
    case .reasoningMessageStart: "REASONING_MESSAGE_START"
    case .reasoningMessageContent: "REASONING_MESSAGE_CONTENT"
    case .reasoningMessageEnd: "REASONING_MESSAGE_END"
    case .reasoningEnd: "REASONING_END"
    case .toolCallStart: "TOOL_CALL_START"
    case .toolCallArgs: "TOOL_CALL_ARGS"
    case .toolCallEnd: "TOOL_CALL_END"
    case .messagesSnapshot: "MESSAGES_SNAPSHOT"
    case .custom: "CUSTOM"
    case .unrecognized: nil
    }
}

private func frame(_ cases: [FixtureCase], _ name: String) throws -> Frame {
    try #require(cases.first { $0.name == name }).frame
}

@Test func everyServerFrameDecodesAsItsOwnKind() throws {
    let cases = try fixture()
    #expect(!cases.isEmpty)
    for item in cases {
        let type: String = try item.raw.required("type")
        #expect(kind(item.frame) == type, "\(item.name)")
        if case .custom(let custom) = item.frame, case .unrecognized(let name) = custom.name {
            Issue.record("\(item.name): CUSTOM name \(name) is not in the generated enum")
        }
    }
}

@Test func serverFramesRoundTripThroughTheWriter() throws {
    for item in try fixture() {
        let decoded = try Frame.decode(item.frame.encode())
        #expect(decoded == item.frame, "\(item.name)")
    }
}

@Test func fieldsCarryTheirWireValues() throws {
    let cases = try fixture()

    guard case .runError(let bare) = try frame(cases, "run_error without code") else {
        Issue.record("not RUN_ERROR"); return
    }
    #expect(bare.code == nil)
    #expect(!bare.message.isEmpty)

    guard case .runFinished(let whole) = try frame(cases, "run_finished at a whole-second timestamp") else {
        Issue.record("not RUN_FINISHED"); return
    }
    #expect(whole.timestamp == 13_000)
    #expect(whole.outcome.kind == .runSucceeded)
    guard case .runFinished(let cancelled) = try frame(cases, "run_finished cancelled") else {
        Issue.record("not RUN_FINISHED"); return
    }
    #expect(cancelled.outcome.kind == .runCancelled)

    // The response head carries the acceptance; the /ag-ui/events prime has none.
    guard case .runStarted(let queued) = try frame(cases, "run_started, queued") else {
        Issue.record("not RUN_STARTED"); return
    }
    #expect(queued.protocolVersion == "1.0")
    #expect(queued.metadata?.masc.state == .queued)
    #expect(queued.metadata?.masc.queuedCount == 2)
    #expect(queued.metadata?.masc.interactive == nil)
    guard case .runStarted(let interactive) = try frame(cases, "run_started, interactive with an interrupt error")
    else { Issue.record("not RUN_STARTED"); return }
    #expect(interactive.metadata?.masc.interactive?.outcome == .applied)
    #expect(interactive.metadata?.masc.interactive?.interruptError?.code == "interrupt_failed")
    guard case .runStarted(let prime) = try frame(cases, "run_started on the default thread (/ag-ui/events prime)")
    else { Issue.record("not RUN_STARTED"); return }
    #expect(prime.metadata == nil)

    guard case .textMessageStart(let start) = try frame(cases, "text_message_start") else {
        Issue.record("not TEXT_MESSAGE_START"); return
    }
    // Milliseconds since the epoch, past what 32 bits hold.
    #expect(start.timestamp == 1_795_821_563_250)
    #expect(start.role == .assistant)

    guard case .textMessageContent(let observed) = try frame(cases, "text_message_content, response observed")
    else { Issue.record("not TEXT_MESSAGE_CONTENT"); return }
    #expect(observed.metadata.masc.textResponse != nil)
    // One provider response is one message: its start and content share the id.
    #expect(observed.messageId == start.messageId)
    guard case .textMessageContent(let server) = try frame(cases, "text_message_content, server text")
    else { Issue.record("not TEXT_MESSAGE_CONTENT"); return }
    #expect(server.messageId != start.messageId)
    // The server's own text names no provider response.
    #expect(server.metadata.masc.textResponse == nil)

    // One thinking block is one reasoning message, apart from the text of
    // the same response.
    guard case .reasoningMessageStart(let reasoningStart) = try frame(cases, "reasoning_message_start") else {
        Issue.record("not REASONING_MESSAGE_START"); return
    }
    #expect(reasoningStart.role == .reasoning)
    #expect(reasoningStart.messageId != start.messageId)
    guard case .reasoningMessageContent(let thought) = try frame(cases, "reasoning_message_content") else {
        Issue.record("not REASONING_MESSAGE_CONTENT"); return
    }
    #expect(thought.messageId == reasoningStart.messageId)
    #expect(!thought.delta.isEmpty)
    #expect(thought.metadata.masc.thinkingBlockIndex == 0)

    // The server names the call; the provider's id rides in metadata.masc.
    guard case .toolCallStart(let toolStart) = try frame(cases, "tool_call_start") else {
        Issue.record("not TOOL_CALL_START"); return
    }
    #expect(toolStart.toolCallId.hasPrefix("keeper-tool-"))
    #expect(toolStart.metadata.masc.providerToolCallId == "toolu_01")
    guard case .toolCallStart(let bareStart) = try frame(cases, "tool_call_start without provider ids") else {
        Issue.record("not TOOL_CALL_START"); return
    }
    #expect(bareStart.metadata.masc.providerToolCallId == nil)

    // AG-UI 1.0 arguments only append; a rewrite comes as a masc CUSTOM.
    guard case .toolCallArgs(let args) = try frame(cases, "tool_call_args delta") else {
        Issue.record("not TOOL_CALL_ARGS"); return
    }
    #expect(!args.delta.isEmpty)
    guard case .custom(let replaced) = try frame(cases, "custom KEEPER_TOOL_CALL_ARGS_REPLACED") else {
        Issue.record("not CUSTOM"); return
    }
    #expect(replaced.name == .keeperToolCallArgsReplaced)

    guard case .custom(let batch) = try frame(cases, "projected masc.KEEPER_CHAT_BATCH_BOUND") else {
        Issue.record("not CUSTOM"); return
    }
    #expect(batch.name == .keeperChatBatchBound)
    let binding = try ChatBatchBound(wire: batch.value)
    #expect(binding.operationId == "op-2")
    #expect(binding.executionId == "op-1")

    guard case .custom(let connected) = try frame(cases, "projected masc.KEEPER_CONNECTED") else {
        Issue.record("not CUSTOM"); return
    }
    #expect(connected.name == .keeperConnected)
    #expect(connected.value.kind == .null)
    #expect(connected.metadata.masc.runId != nil)
}

@Test func anUnknownKindKeepsItsNameAndFrame() throws {
    let payload = Data(#"{"type":"FUTURE_KIND","threadId":"t","timestamp":1}"#.utf8)
    let frame = try Frame.decode(payload)
    let expected = try JSONValue.parse(payload)
    #expect(frame == .unrecognized(name: "FUTURE_KIND", raw: expected))
}

@Test func anUnknownCustomNameKeepsTheName() throws {
    let frame = try decode(#"{"type":"CUSTOM","timestamp":1,"name":"KEEPER_FUTURE","value":{},"metadata":{"masc":{"threadId":"t"}}}"#)
    guard case .custom(let custom) = frame else { Issue.record("not CUSTOM"); return }
    #expect(custom.name == .unrecognized("KEEPER_FUTURE"))
}

@Test func wireNamesUseExactDecodedUTF8() throws {
    let frame = try decode(#"{"type":"CUSTOM","timestamp":1,"name":"masc.KEEPER_CONNECTED","value":null,"metadata":{"masc":{"threadId":"t"}}}"#)
    guard case .custom(let custom) = frame, case .unrecognized(let name) = custom.name else {
        Issue.record("the Kelvin sign must not select an ASCII wire name")
        return
    }
    #expect(name.utf8.elementsEqual("masc.KEEPER_CONNECTED".utf8))
}

@Test func closedTypesRefuseWhatTheyDoNotKnow() {
    #expect(throws: WireDecodingError.self) {
        try Role(wire: JSONValue.parse(Data(#""moderator""#.utf8)))
    }
    #expect(throws: WireDecodingError.self) {
        try decode(#"{"type":"RUN_STARTED","threadId":"t","timestamp":1}"#)
    }
    // threadId at the top and no metadata.masc: the shape before AG-UI 1.0.
    #expect(throws: WireDecodingError.self) {
        try decode(#"{"type":"TEXT_MESSAGE_END","threadId":"t","timestamp":1,"messageId":"m"}"#)
    }
    // AG-UI 1.0 requires toolCallId on every TOOL_CALL frame. The same frame
    // with one decodes, so the refusal is about the missing id.
    #expect(throws: Never.self) {
        try decode(#"{"type":"TOOL_CALL_END","timestamp":1,"toolCallId":"c","metadata":{"masc":{"threadId":"t","toolStreamScope":0,"toolCallBlockIndex":0}}}"#)
    }
    #expect(throws: WireDecodingError.self) {
        try decode(#"{"type":"TOOL_CALL_END","timestamp":1,"metadata":{"masc":{"threadId":"t","toolStreamScope":0,"toolCallBlockIndex":0}}}"#)
    }
    // AG-UI 1.0 requires messageId on TEXT_MESSAGE_CONTENT.
    #expect(throws: Never.self) {
        try decode(#"{"type":"TEXT_MESSAGE_CONTENT","timestamp":1,"messageId":"m","delta":"d","metadata":{"masc":{"threadId":"t"}}}"#)
    }
    #expect(throws: WireDecodingError.self) {
        try decode(#"{"type":"TEXT_MESSAGE_CONTENT","timestamp":1,"delta":"d","metadata":{"masc":{"threadId":"t"}}}"#)
    }
    // A reasoning message has the role reasoning and nothing else.
    #expect(throws: WireDecodingError.self) {
        try decode(#"{"type":"REASONING_MESSAGE_START","timestamp":1,"messageId":"r","role":"assistant","metadata":{"masc":{"threadId":"t","reasoningResponse":{"content_generation":1,"stream_scope":0},"thinkingBlockIndex":0}}}"#)
    }
}

@Test func jsonValueKeepsEachKind() throws {
    let value = try JSONValue.parse(Data(#"[1, true, 1.5, "s", null, {"a": []}]"#.utf8))
    guard case .array(let values) = value.kind else {
        Issue.record("expected a JSON array")
        return
    }
    #expect(values.count == 6)
    #expect(values.prefix(5).map(\.kind) == [.number("1"), .bool(true), .number("1.5"), .string("s"), .null])
    guard case .object(let fields)? = values.last?.kind else {
        Issue.record("expected a JSON object")
        return
    }
    #expect(fields.first?.name == "a")
    #expect(fields.first?.value.kind == .array([]))
}

@Test func customNumbersPreserveTheirWireTokens() throws {
    let huge = "1" + String(repeating: "0", count: 400)
    let a = "1000000000000000000000000000000000000001"
    let b = "1000000000000000000000000000000000000002"
    let frame = try decode(
        #"{"type":"CUSTOM","timestamp":1,"name":"masc.MASC_EVENT","value":[9007199254740992,9007199254740993,\#(a),\#(b),\#(huge),-0.0,1E+3,"9007199254740993"],"metadata":{"masc":{"threadId":"t"}}}"#)
    guard case .custom(let custom) = frame, case .array(let values) = custom.value.kind else {
        Issue.record("expected the CUSTOM payload array")
        return
    }
    #expect(values.map(\.kind) == [
        .number("9007199254740992"), .number("9007199254740993"),
        .number(a), .number(b), .number(huge), .number("-0.0"), .number("1E+3"),
        .string("9007199254740993")
    ])
    guard values.count == 8 else { return }
    #expect(values[0] != values[1])
    #expect(values[2] != values[3])
}

@Test func futureFramePreservesEveryMemberAndItsNumberToken() throws {
    let frame = try decode(#"{"type":"FUTURE_KIND","a":9007199254740992,"a":9007199254740993,"nul":"before\u0000after"}"#)
    guard case .unrecognized(let name, let raw) = frame, case .object(let fields) = raw.kind else {
        Issue.record("expected an unrecognized frame with its object")
        return
    }
    #expect(name == "FUTURE_KIND")
    #expect(fields.map(\.name) == ["type", "a", "a", "nul"])
    #expect(fields.map { $0.value.kind } == [
        .string("FUTURE_KIND"), .number("9007199254740992"), .number("9007199254740993"),
        .string("before\0after")
    ])
    let written = try JSONValue.parse(frame.encode())
    #expect(written == raw)
}

@Test func malformedJSONAndAmbiguousKnownFieldsAreRejected() {
    #expect(throws: WireDecodingError.self) {
        try decode(#"{"type":"FUTURE_KIND","a":01}"#)
    }
    #expect(throws: WireDecodingError.duplicateField("type")) {
        try decode(#"{"type":"FUTURE_KIND","\u0074ype":"OTHER_KIND"}"#)
    }
    #expect(throws: WireDecodingError.duplicateField("timestamp")) {
        try decode(#"{"type":"RUN_ERROR","timestamp":1,"timestamp":2,"message":"error"}"#)
    }
    #expect(throws: WireDecodingError.invalidField("timestamp", .expectedInteger)) {
        try decode(#"{"type":"RUN_ERROR","timestamp":9223372036854775808,"message":"error"}"#)
    }
}

@Test func openJSONCanCompareDeepPayloadsWithoutSwiftRecursion() throws {
    let depth = 10_000
    let prefix = #"{"type":"FUTURE_KIND","deep":"# + String(repeating: "[", count: depth)
    let suffix = String(repeating: "]", count: depth) + "}"
    let first = try decode(prefix + "9007199254740993" + suffix)
    let second = try decode(prefix + "9007199254740993" + suffix)
    let different = try decode(prefix + "9007199254740992" + suffix)
    #expect(first == second)
    #expect(first != different)
    let written = try Frame.decode(first.encode())
    #expect(written == first)
}
