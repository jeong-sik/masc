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

private struct FixtureCase: Decodable {
    let name: String
    let frame: Frame
    let raw: JSONValue

    private enum CodingKeys: String, CodingKey {
        case name = "case"
        case frame
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        frame = try container.decode(Frame.self, forKey: .frame)
        raw = try container.decode(JSONValue.self, forKey: .frame)
    }
}

private func fixture() throws -> [FixtureCase] {
    try JSONDecoder().decode([FixtureCase].self, from: Data(contentsOf: fixtureURL))
}

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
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
        guard case .object(let object) = item.raw, case .string(let type)? = object["type"] else {
            Issue.record("\(item.name): fixture frame has no type")
            continue
        }
        #expect(kind(item.frame) == type, "\(item.name)")
        if case .custom(let custom) = item.frame, case .unrecognized(let name) = custom.name {
            Issue.record("\(item.name): CUSTOM name \(name) is not in the generated enum")
        }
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
    #expect(observed.metadata.masc.textStreamScope == nil)
    // One provider response is one message: its start and content share the id.
    #expect(observed.messageId == start.messageId)
    guard case .textMessageContent(let server) = try frame(cases, "text_message_content, server text")
    else { Issue.record("not TEXT_MESSAGE_CONTENT"); return }
    #expect(server.messageId != start.messageId)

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

    guard case .custom(let connected) = try frame(cases, "custom with run_id and null value") else {
        Issue.record("not CUSTOM"); return
    }
    #expect(connected.name == .keeperConnected)
    #expect(connected.value == .null)
    #expect(connected.metadata.masc.runId != nil)
}

@Test func anUnknownKindKeepsItsNameAndFrame() throws {
    let frame = try decode(Frame.self, #"{"type":"FUTURE_KIND","threadId":"t","timestamp":1}"#)
    #expect(frame == .unrecognized(
        name: "FUTURE_KIND",
        raw: .object(["type": .string("FUTURE_KIND"), "threadId": .string("t"), "timestamp": .number(1)])))
}

@Test func anUnknownCustomNameKeepsTheName() throws {
    let frame = try decode(
        Frame.self,
        #"{"type":"CUSTOM","timestamp":1,"name":"KEEPER_FUTURE","value":{},"metadata":{"masc":{"threadId":"t"}}}"#)
    guard case .custom(let custom) = frame else { Issue.record("not CUSTOM"); return }
    #expect(custom.name == .unrecognized("KEEPER_FUTURE"))
}

@Test func closedTypesRefuseWhatTheyDoNotKnow() {
    #expect(throws: DecodingError.self) {
        try decode(Role.self, #""moderator""#)
    }
    #expect(throws: DecodingError.self) {
        try decode(Frame.self, #"{"type":"RUN_STARTED","threadId":"t","timestamp":1}"#)
    }
    // threadId at the top and no metadata.masc: the shape before AG-UI 1.0.
    #expect(throws: DecodingError.self) {
        try decode(Frame.self, #"{"type":"TEXT_MESSAGE_END","threadId":"t","timestamp":1,"messageId":"m"}"#)
    }
    // AG-UI 1.0 requires toolCallId on every TOOL_CALL frame. The same frame
    // with one decodes, so the refusal is about the missing id.
    #expect(throws: Never.self) {
        try decode(
            Frame.self,
            #"{"type":"TOOL_CALL_END","timestamp":1,"toolCallId":"c","metadata":{"masc":{"threadId":"t","toolStreamScope":0,"toolCallBlockIndex":0}}}"#)
    }
    #expect(throws: DecodingError.self) {
        try decode(
            Frame.self,
            #"{"type":"TOOL_CALL_END","timestamp":1,"metadata":{"masc":{"threadId":"t","toolStreamScope":0,"toolCallBlockIndex":0}}}"#)
    }
    // AG-UI 1.0 requires messageId on TEXT_MESSAGE_CONTENT.
    #expect(throws: Never.self) {
        try decode(
            Frame.self,
            #"{"type":"TEXT_MESSAGE_CONTENT","timestamp":1,"messageId":"m","delta":"d","metadata":{"masc":{"threadId":"t"}}}"#)
    }
    #expect(throws: DecodingError.self) {
        try decode(
            Frame.self,
            #"{"type":"TEXT_MESSAGE_CONTENT","timestamp":1,"delta":"d","metadata":{"masc":{"threadId":"t"}}}"#)
    }
    // A reasoning message has the role reasoning and nothing else.
    #expect(throws: DecodingError.self) {
        try decode(
            Frame.self,
            #"{"type":"REASONING_MESSAGE_START","timestamp":1,"messageId":"r","role":"assistant","metadata":{"masc":{"threadId":"t","reasoningResponse":{"content_generation":1,"stream_scope":0},"thinkingBlockIndex":0}}}"#)
    }
}

@Test func jsonValueKeepsEachKind() throws {
    let value = try decode(JSONValue.self, #"[1, true, 1.5, "s", null, {"a": []}]"#)
    #expect(value == .array([.number(1), .bool(true), .number(1.5), .string("s"), .null, .object(["a": .array([])])]))
}
