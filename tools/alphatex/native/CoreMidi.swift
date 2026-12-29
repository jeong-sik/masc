import CoreMIDI
import Foundation

// The macOS MIDI driver. Every CoreMIDI call of the MIDI programs is here.
func checked(_ status: OSStatus, _ operation: String) throws {
    if status != noErr { throw MidiFailure("\(operation): OSStatus \(status)") }
}

enum MidiDriver {
    // CoreMIDI lists what it knew when the process first asked. A client keeps
    // that current while `body` reads it.
    static func withClient<R>(_ body: () throws -> R) throws -> R {
        var client = MIDIClientRef()
        try checked(MIDIClientCreateWithBlock("MASC MIDI devices" as CFString, &client, nil), "create MIDI client")
        defer { MIDIClientDispose(client) }
        return try body()
    }
    static func endpoints(_ kind: MidiEndpointKind) throws -> [MidiEndpoint] {
        switch kind {
        case .source: return (0..<MIDIGetNumberOfSources()).map(MIDIGetSource)
        case .destination: return (0..<MIDIGetNumberOfDestinations()).map(MIDIGetDestination)
        case .other: throw MidiFailure("only MIDI sources and destinations can be listed")
        }
    }
    static func find(_ uid: Int32) throws -> (endpoint: MidiEndpoint, kind: MidiEndpointKind) {
        var object = MIDIObjectRef(), type = MIDIObjectType.other
        try checked(MIDIObjectFindByUniqueID(uid, &object, &type), "find selected MIDI endpoint")
        switch type {
        case .source: return (object, .source)
        case .destination: return (object, .destination)
        default: return (object, .other)
        }
    }
    static func state(_ endpoint: MidiEndpoint) throws -> MidiEndpointState {
        guard let uid = try integer(endpoint, kMIDIPropertyUniqueID, "read MIDI endpoint identity") else {
            throw MidiFailure("MIDI endpoint has no identity")
        }
        // Virtual endpoints need not publish the physical-device property.
        return MidiEndpointState(uid: uid, offline: try integer(endpoint, kMIDIPropertyOffline, "read MIDI endpoint state") ?? 0 != 0)
    }
    static func name(_ endpoint: MidiEndpoint) throws -> String { try string(endpoint, kMIDIPropertyDisplayName) }
    // The name of the port alone, without its device.
    static func portName(_ endpoint: MidiEndpoint) throws -> String { try string(endpoint, kMIDIPropertyName) }
    static func nativeProtocol(_ endpoint: MidiEndpoint) throws -> UmpNativeProtocol {
        guard let value = try integer(endpoint, kMIDIPropertyProtocolID, "read MIDI destination protocol"),
              let wire = UmpNativeProtocol(rawValue: value) else { throw MidiFailure("unknown MIDI destination protocol") }
        return wire
    }
    // A bit for each UMP group the endpoint uses; nil when it does not say.
    static func activeGroups(_ endpoint: MidiEndpoint) throws -> Int32? {
        try integer(endpoint, kMIDIPropertyUMPActiveGroupBitmap, "read MIDI destination groups")
    }

    static func openOutput(_ changed: @escaping () -> Void) throws -> MidiPort {
        var client = MIDIClientRef(), port = MIDIPortRef()
        try checked(MIDIClientCreateWithBlock("MASC MIDI output" as CFString, &client, { _ in changed() }), "create MIDI output client")
        do { try checked(MIDIOutputPortCreate(client, "MASC MIDI output" as CFString, &port), "create MIDI output port") }
        catch {
            // A client without a port has sent nothing, so releasing it loses nothing.
            MIDIClientDispose(client); throw error
        }
        return port
    }
    // An output port of CoreMIDI reaches every destination without connecting.
    static func attach(_ port: MidiPort, to endpoint: MidiEndpoint) throws {}
    // Both sends submit due messages only: no future work survives a stop.
    static func send(_ words: [UInt32], wire: UmpNativeProtocol, port: MidiPort, to endpoint: MidiEndpoint) throws {
        let capacity = MemoryLayout<MIDIEventList>.size
        let storage = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: MemoryLayout<MIDIEventList>.alignment)
        defer { storage.deallocate() }
        let list = storage.assumingMemoryBound(to: MIDIEventList.self), packet = MIDIEventListInit(list, wire == .midi1 ? ._1_0 : ._2_0)
        try words.withUnsafeBufferPointer { buffer in
            guard let first = buffer.baseAddress else { throw MidiFailure("a UMP send needs at least one word") }
            // CoreMIDI returns null when the list is full, but declares the pointer nonnull.
            let added = MIDIEventListAdd(list, capacity, packet, 0, buffer.count, first)
            guard UInt(bitPattern: added) != 0 else { throw MidiFailure("UMP event list cannot hold a complete message") }
            try checked(MIDISendEventList(port, endpoint, list), "send UMP")
        }
    }
    // Apple limits each MIDIPacketList to 65536 bytes. Include actual ABI
    // header offsets, check every Add result, split only long SysEx data.
    static func send(_ bytes: [UInt8], port: MidiPort, to endpoint: MidiEndpoint) throws {
        let capacity = 65536
        let overhead = MemoryLayout<MIDIPacketList>.offset(of: \.packet)! + MemoryLayout<MIDIPacket>.offset(of: \.data)!
        let storage = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: MemoryLayout<MIDIPacketList>.alignment)
        defer { storage.deallocate() }
        let list = storage.assumingMemoryBound(to: MIDIPacketList.self)
        var offset = 0
        while offset < bytes.count {
            let count = min(capacity - overhead, bytes.count - offset)
            let packet = MIDIPacketListInit(list)
            try bytes.withUnsafeBufferPointer { data in
                let added = MIDIPacketListAdd(list, capacity, packet, 0, count, data.baseAddress!.advanced(by: offset))
                guard UInt(bitPattern: added) != 0 else { throw MidiFailure("MIDI packet list could not hold source bytes") }
                try checked(MIDISend(port, endpoint, list), "send MIDI event")
            }
            offset += count
        }
    }

    // nil when the endpoint does not publish the property.
    private static func integer(_ endpoint: MidiEndpoint, _ property: CFString, _ operation: String) throws -> Int32? {
        var value: Int32 = 0
        let status = MIDIObjectGetIntegerProperty(endpoint, property, &value)
        if status == kMIDIUnknownProperty { return nil }
        try checked(status, operation)
        return value
    }
    private static func string(_ endpoint: MidiEndpoint, _ property: CFString) throws -> String {
        var value: Unmanaged<CFString>?
        try checked(MIDIObjectGetStringProperty(endpoint, property, &value), "read MIDI endpoint name")
        guard let value else { throw MidiFailure("MIDI endpoint name is unavailable") }
        return value.takeRetainedValue() as String
    }
}

// One client and one input port. `changed` and `receive` run on threads
// CoreMIDI chooses; it has no failure of its own to report to `failed`. After
// `close`, a delivery already under way can still end.
final class MidiInputPort {
    private var client = MIDIClientRef(), port = MIDIPortRef()
    init(name: String, changed: @escaping () -> Void, failed: @escaping (Error) -> Void, receive: @escaping (MidiDelivery) -> Void) throws {
        try checked(MIDIClientCreateWithBlock(name as CFString, &client, { _ in changed() }), "create MIDI input client")
        do {
            try checked(MIDIInputPortCreateWithProtocol(client, name as CFString, ._2_0, &port, { list, context in
                receive(MidiDelivery(list, context))
            }), "create MIDI input port")
        } catch { MIDIClientDispose(client); throw error }
    }
    func connect(_ source: MidiEndpoint) throws {
        try checked(MIDIPortConnectSource(port, source, UnsafeMutableRawPointer(bitPattern: UInt(source))), "connect selected MIDI source")
    }
    func disconnect(_ source: MidiEndpoint) { MIDIPortDisconnectSource(port, source) }
    // Both parts are released even when the first refuses.
    func close() throws {
        let portStatus = MIDIPortDispose(port), clientStatus = MIDIClientDispose(client)
        try checked(portStatus, "dispose MIDI input port")
        try checked(clientStatus, "dispose MIDI input client")
    }
}

extension MidiDelivery {
    // CoreMIDI packets are variable-length despite the C declaration's
    // words[64]. Copying packet.pointee reads past short allocations.
    init(_ list: UnsafePointer<MIDIEventList>, _ context: UnsafeMutableRawPointer?) {
        let raw = UnsafeRawPointer(list)
        source = context.map { MidiEndpoint(UInt(bitPattern: $0)) }
        wire = UmpNativeProtocol(rawValue: raw.loadUnaligned(fromByteOffset: MemoryLayout<MIDIEventList>.offset(of: \.protocol)!, as: Int32.self))
        let count = raw.loadUnaligned(fromByteOffset: MemoryLayout<MIDIEventList>.offset(of: \.numPackets)!, as: UInt32.self)
        var packet = raw.advanced(by: MemoryLayout<MIDIEventList>.offset(of: \.packet)!)
        packets = (0..<count).map { _ in
            let host = packet.loadUnaligned(fromByteOffset: MemoryLayout<MIDIEventPacket>.offset(of: \.timeStamp)!, as: MIDITimeStamp.self)
            let length = Int(packet.loadUnaligned(fromByteOffset: MemoryLayout<MIDIEventPacket>.offset(of: \.wordCount)!, as: UInt32.self))
            let words = packet.advanced(by: MemoryLayout<MIDIEventPacket>.offset(of: \.words)!).assumingMemoryBound(to: UInt32.self)
            packet = UnsafeRawPointer(words.advanced(by: length))
            return MidiPacket(host: host, words: Array(UnsafeBufferPointer(start: words, count: length)))
        }
    }
}
