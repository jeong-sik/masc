import Foundation

// MIDI devices as the programs see them. MidiDriver, in one file per system
// (CoreMidi.swift, AlsaMidi.swift), answers questions about one endpoint and moves its bytes;
// choosing an endpoint and noticing that it changed are decided here.
struct MidiFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
typealias MidiEndpoint = UInt32
typealias MidiPort = UInt32 // 0 is no port
enum MidiEndpointKind { case source, destination, other }
struct MidiEndpointState { let uid: Int32; let offline: Bool }
enum UmpNativeProtocol: Int32 { case midi1 = 1, midi2 = 2 }

// The packets of one driver callback, in their order. A host time of 0 means
// the driver gave none.
struct MidiPacket { let host: UInt64; let words: [UInt32] }
struct MidiDelivery {
    let source: MidiEndpoint?
    let wire: UmpNativeProtocol?
    let packets: [MidiPacket]
}

enum MidiDeviceSelection {
    case uniqueID(Int32)
    case live

    init?(_ text: String) {
#if canImport(CAlsa)
        guard text == "choose" else { return nil }
        self = .live
#else
        guard let uid = Int32(text), String(uid) == text else { return nil }
        self = .uniqueID(uid)
#endif
    }
}

private func selectedEndpoint(_ text: String, _ kind: MidiEndpointKind) throws -> (endpoint: MidiEndpoint, uid: Int32) {
#if canImport(CAlsa)
    return try MidiDriver.selected(text, kind: kind)
#else
    guard let uid = Int32(text), String(uid) == text else { throw MidiFailure("choose a MIDI \(kind) by its exact unique ID") }
    let found = try MidiDriver.find(uid)
    guard found.endpoint != 0, found.kind == kind else { throw MidiFailure("selected MIDI object is not a \(kind)") }
    return (found.endpoint, uid)
#endif
}
// A lookup or listing of unrelated endpoints may race their removal. Validate
// only the selected reference, including reuse with a different identity.
private func checkPinned(_ endpoint: MidiEndpoint, _ uid: Int32, _ kind: MidiEndpointKind) throws {
    let state = try MidiDriver.state(endpoint)
    guard state.uid == uid else { throw MidiFailure("selected MIDI \(kind) was removed or changed") }
    guard !state.offline else { throw MidiFailure("selected MIDI \(kind) is offline") }
}

struct MidiSource {
    let endpoint: MidiEndpoint
    let uid: Int32
    func check() throws { try checkPinned(endpoint, uid, .source) }
    static func selected(_ uid: String) throws -> Self {
        let found = try selectedEndpoint(uid, .source)
        let source = Self(endpoint: found.endpoint, uid: found.uid)
        try source.check()
        return source
    }
}

struct Destination {
    let endpoint: MidiEndpoint
    let uid: Int32
    let name: String
    var json: [String: Any] { ["kind": "midi", "id": String(uid), "name": name, "protocol": 1] }
}
func destinations() throws -> [Destination] {
    try MidiDriver.withClient {
        try MidiDriver.endpoints(.destination).map { endpoint in
            Destination(endpoint: endpoint, uid: try MidiDriver.state(endpoint).uid, name: try MidiDriver.name(endpoint))
        }
    }
}
func selectedDestination(uid: String) throws -> Destination {
    let found = try selectedEndpoint(uid, .destination)
    let selected = Destination(endpoint: found.endpoint, uid: found.uid, name: try MidiDriver.name(found.endpoint))
    try checkPinnedDestination(selected)
    return selected
}
func checkPinnedDestination(_ selected: Destination) throws {
    try checkPinned(selected.endpoint, selected.uid, .destination)
}
func umpNativeProtocol(_ uid: String) throws -> UmpNativeProtocol {
    try MidiDriver.nativeProtocol(selectedDestination(uid: uid).endpoint)
}

// Every MIDI output owner in this process sends through one client and one
// output port. They open on first use and are never disposed; process exit
// releases them. CoreMIDI can drop a message still in flight when its port or
// client is disposed, and both dispose calls return noErr. On macos-15 (#45224,
// run 46019582665) disposing right after the last send lost a message in 61 of
// 800 trials, disposing only the port in 51 of 800, keeping the port in 0 of 800.
// A finished owner therefore leaves the port open and refuses its own sends.
enum ProcessMidiOutput {
    // Read and written on the main thread only.
    nonisolated(unsafe) private static var opened: MidiPort?
    // The driver reports a change on a thread it chooses; the lock guards the
    // table and each listener moves to its owner's queue itself.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var listeners: [ObjectIdentifier: () -> Void] = [:]
    static func port() throws -> MidiPort {
        guard Thread.isMainThread else { throw MidiFailure("the process MIDI output opens on the main thread") }
        if let opened { return opened }
        let port = try MidiDriver.openOutput { ProcessMidiOutput.destinationsChanged() }
        opened = port
        return port
    }
    // Owners register while they hold destinations; each closure captures its
    // owner weakly. A notification already handed to a listener can still run
    // after `forget`, so each owner checks its own state.
    static func listen(_ owner: AnyObject, _ changed: @escaping () -> Void) {
        lock.lock(); listeners[ObjectIdentifier(owner)] = changed; lock.unlock()
    }
    static func forget(_ owner: AnyObject) {
        lock.lock(); listeners.removeValue(forKey: ObjectIdentifier(owner)); lock.unlock()
    }
    private static func destinationsChanged() {
        lock.lock(); let current = Array(listeners.values); lock.unlock()
        for changed in current { changed() }
    }
}
