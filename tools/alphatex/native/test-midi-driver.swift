import Foundation

// The MIDI driver of the harnesses that decide without devices. It stands in
// for CoreMidi.swift: endpoints are what a harness declares, sends are kept.
struct FakeEndpoint {
    let uid: Int32
    var kind = MidiEndpointKind.destination
    var offline = false
    var wire = UmpNativeProtocol.midi2
}
enum FakeMidi {
    nonisolated(unsafe) static var endpoints: [MidiEndpoint: FakeEndpoint] = [:]
    // Answers every lookup, as a driver would that returned the wrong object.
    nonisolated(unsafe) static var found: MidiEndpoint?
    nonisolated(unsafe) static var checked: [MidiEndpoint] = []
    nonisolated(unsafe) static var words: [(endpoint: MidiEndpoint, words: [UInt32])] = []
    nonisolated(unsafe) static var bytes: [(endpoint: MidiEndpoint, bytes: [UInt8])] = []
    // The next words go out and then report a failure: nobody knows whether they arrived.
    nonisolated(unsafe) static var failsNextSend = false
    static func declared(_ endpoint: MidiEndpoint) throws -> FakeEndpoint {
        guard let value = endpoints[endpoint] else { throw MidiFailure("no such MIDI endpoint") }
        return value
    }
}
enum MidiDriver {
    static func withClient<R>(_ body: () throws -> R) throws -> R { try body() }
    // A selected endpoint never depends on a listing.
    static func endpoints(_ kind: MidiEndpointKind) throws -> [MidiEndpoint] { throw MidiFailure("the scripted driver lists nothing") }
    static func find(_ uid: Int32) throws -> (endpoint: MidiEndpoint, kind: MidiEndpointKind) {
        guard let endpoint = FakeMidi.found ?? FakeMidi.endpoints.first(where: { $0.value.uid == uid })?.key else { throw MidiFailure("no such MIDI endpoint") }
        return (endpoint, try FakeMidi.declared(endpoint).kind)
    }
    static func state(_ endpoint: MidiEndpoint) throws -> MidiEndpointState {
        FakeMidi.checked.append(endpoint)
        let value = try FakeMidi.declared(endpoint)
        return MidiEndpointState(uid: value.uid, offline: value.offline)
    }
    static func name(_ endpoint: MidiEndpoint) throws -> String { "scripted \(try FakeMidi.declared(endpoint).uid)" }
    static func portName(_ endpoint: MidiEndpoint) throws -> String { try name(endpoint) }
    static func nativeProtocol(_ endpoint: MidiEndpoint) throws -> UmpNativeProtocol { try FakeMidi.declared(endpoint).wire }
    static func activeGroups(_ endpoint: MidiEndpoint) throws -> Int32? { nil }
    static func openOutput(_ changed: @escaping () -> Void) throws -> MidiPort { 1 }
    static func attach(_ port: MidiPort, to endpoint: MidiEndpoint) throws { _ = try FakeMidi.declared(endpoint) }
    static func send(_ words: [UInt32], wire: UmpNativeProtocol, port: MidiPort, to endpoint: MidiEndpoint) throws {
        FakeMidi.words.append((endpoint, words))
        if FakeMidi.failsNextSend { FakeMidi.failsNextSend = false; throw MidiFailure("scripted uncertain send") }
    }
    static func send(_ bytes: [UInt8], port: MidiPort, to endpoint: MidiEndpoint) throws { FakeMidi.bytes.append((endpoint, bytes)) }
}
final class MidiInputPort {
    private(set) var connected = Set<MidiEndpoint>()
    init(name: String, changed: @escaping () -> Void, failed: @escaping (Error) -> Void, receive: @escaping (MidiDelivery) -> Void) throws {}
    func connect(_ source: MidiEndpoint) throws { connected.insert(source) }
    func disconnect(_ source: MidiEndpoint) { connected.remove(source) }
    func close() throws {}
}
