import Foundation
import MascWire
import Testing

private func project<T: WireValue>(_ wire: JSONValue) throws(WireDecodingError) -> T {
    try T(wire: wire)
}

@Test func anAppCanProjectACustomValueIntoAGeneratedRecord() throws {
    let json = #"{"type":"CUSTOM","timestamp":1,"name":"masc.MASC_EVENT","value":{"timestamp":2,"message":"failed"},"metadata":{"masc":{"threadId":"t"}}}"#
    guard case .custom(let custom) = try Frame.decode(Data(json.utf8)) else {
        Issue.record("expected a CUSTOM frame")
        return
    }
    let payload: RunError = try project(custom.value)
    #expect(payload == RunError(timestamp: 2, message: "failed"))
}

@Test func anAppCanWriteAFlatTaggedObjectWithAnOmittedField() throws {
    let frame = Frame.runError(RunError(timestamp: 1, message: "한글\n\0\""))
    let actual = try JSONValue.parse(frame.encode())
    let expected = try JSONValue.parse(Data(#"{"type":"RUN_ERROR","timestamp":1,"message":"한글\n\u0000\""}"#.utf8))
    #expect(actual == expected)
}
