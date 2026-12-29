import CAlsa
import Foundation

// The Linux MIDI driver: the ALSA sequencer. Every ALSA call of the MIDI
// programs is here. A readable port is a source and a writable one is a
// destination, so one port can be both.
@discardableResult
private func checked(_ status: Int32, _ operation: String) throws -> Int32 {
    guard status >= 0 else { throw MidiFailure("\(operation): \(String(cString: snd_strerror(status)))") }
    return status
}
private func openSequencer(_ name: String, _ streams: Int32, mode: Int32 = 0) throws -> OpaquePointer {
    var opened: OpaquePointer?
    try checked(snd_seq_open(&opened, "default", streams, mode), "open the ALSA sequencer")
    guard let handle = opened else { throw MidiFailure("the ALSA sequencer did not open") }
    do { try checked(snd_seq_set_client_name(handle, name), "name the ALSA sequencer client") }
    catch { snd_seq_close(handle); throw error }
    return handle
}
// Other programs cannot see or connect a port of this process.
private func openPort(_ handle: OpaquePointer, _ name: String, _ capability: Int32) throws -> Int32 {
    try checked(snd_seq_create_simple_port(handle, name, UInt32(capability | SND_SEQ_PORT_CAP_NO_EXPORT),
                                           UInt32(SND_SEQ_PORT_TYPE_MIDI_GENERIC | SND_SEQ_PORT_TYPE_APPLICATION)), "create an ALSA sequencer port")
}

// An endpoint reference is the address of a port and the side that is used.
private struct SequencerAddress: Equatable {
    let kind: MidiEndpointKind, client: Int32, port: Int32
    var endpoint: MidiEndpoint { (kind == .source ? 1 : 2) << 16 | UInt32(client) << 8 | UInt32(port) }
    init(kind: MidiEndpointKind, client: Int32, port: Int32) { self.kind = kind; self.client = client; self.port = port }
    init(_ endpoint: MidiEndpoint) throws {
        guard let kind = [1: MidiEndpointKind.source, 2: .destination][endpoint >> 16] else { throw MidiFailure("invalid ALSA sequencer endpoint") }
        self.init(kind: kind, client: Int32(endpoint >> 8 & 255), port: Int32(endpoint & 255))
    }
}

// ALSA addresses identify current ports. The sequencer exposes no persistent
// device identity suitable for restoring a saved selection.
private struct SequencerPort {
    let client: Int32, port: Int32, capability: Int32
    let clientName: String, portName: String
    var displayName: String { portName.hasPrefix(clientName) ? portName : "\(clientName) \(portName)" }
    func serves(_ kind: MidiEndpointKind) -> Bool {
        let needed = kind == .source ? SND_SEQ_PORT_CAP_READ | SND_SEQ_PORT_CAP_SUBS_READ : SND_SEQ_PORT_CAP_WRITE | SND_SEQ_PORT_CAP_SUBS_WRITE
        return capability & needed == needed
    }
    func address(_ kind: MidiEndpointKind) -> SequencerAddress {
        SequencerAddress(kind: kind, client: client, port: port)
    }
}

enum MidiDriver {
    // One client answers every question of this process.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var opened: OpaquePointer?

    static func withClient<R>(_ body: () throws -> R) throws -> R { try body() }

    private static func ports() throws -> [SequencerPort] {
        lock.lock(); defer { lock.unlock() }
        let handle = try opened ?? openSequencer("MASC MIDI devices", SND_SEQ_OPEN_DUPLEX)
        opened = handle
        var client: OpaquePointer?, port: OpaquePointer?
        try checked(snd_seq_client_info_malloc(&client), "allocate ALSA client information")
        defer { snd_seq_client_info_free(client) }
        try checked(snd_seq_port_info_malloc(&port), "allocate ALSA port information")
        defer { snd_seq_port_info_free(port) }
        // A client can leave while its ports are read; both queries then end
        // the same way as after the last one.
        func more(_ status: Int32) throws -> Bool { try status != -ENOENT && checked(status, "list ALSA sequencer ports") >= 0 }
        var ports: [SequencerPort] = []
        snd_seq_client_info_set_client(client, -1)
        while try more(snd_seq_query_next_client(handle, client)) {
            let number = snd_seq_client_info_get_client(client)
            guard number != SND_SEQ_CLIENT_SYSTEM, snd_seq_client_info_get_pid(client) != getpid() else { continue }
            let clientName = String(cString: snd_seq_client_info_get_name(client))
            snd_seq_port_info_set_client(port, number); snd_seq_port_info_set_port(port, -1)
            while try more(snd_seq_query_next_port(handle, port)) {
                let found = SequencerPort(client: number, port: snd_seq_port_info_get_port(port),
                    capability: Int32(bitPattern: snd_seq_port_info_get_capability(port)),
                    clientName: clientName, portName: String(cString: snd_seq_port_info_get_name(port)))
                guard found.capability & SND_SEQ_PORT_CAP_NO_EXPORT == 0 else { continue }
                ports.append(found)
            }
        }
        return ports
    }
    private static func port(_ endpoint: MidiEndpoint) throws -> (port: SequencerPort, kind: MidiEndpointKind) {
        let address = try SequencerAddress(endpoint)
        guard let found = try ports().first(where: { $0.client == address.client && $0.port == address.port }), found.serves(address.kind) else {
            throw MidiFailure("the MIDI \(address.kind) is no longer connected")
        }
        return (found, address.kind)
    }

    static func endpoints(_ kind: MidiEndpointKind) throws -> [MidiEndpoint] {
        guard kind != .other else { throw MidiFailure("only MIDI sources and destinations can be listed") }
        return try ports().filter { $0.serves(kind) }.map { $0.address(kind).endpoint }
    }

    static func catalog(_ kind: MidiEndpointKind) throws -> [[String: Any]] {
        try ports().filter { $0.serves(kind) }.map {
            ["name": $0.displayName, "address": "\($0.client):\($0.port)", "selection": "live"]
        }
    }

    private static let selectionLock = NSLock()
    nonisolated(unsafe) private static var monitor: SequencerReader?
    nonisolated(unsafe) private static var revision: Int32 = 0
    nonisolated(unsafe) private static var selections: [UInt32: (address: SequencerAddress, uid: Int32)] = [:]
    nonisolated(unsafe) private static var invalidated = Set<MidiEndpoint>()

    // Open the announcement subscription before showing the catalog. It stays
    // open for the whole command, so a reused address cannot revive a pin.
    static func enableLiveSelection() throws {
        // Open the catalog's own client before observing changes.
        _ = try ports()
        selectionLock.lock(); defer { selectionLock.unlock() }
        monitor = try SequencerReader(name: "MASC MIDI selection")
    }

    // Called with selectionLock held. Losing events invalidates every pin.
    private static func refreshTopology() throws {
        guard let monitor else { throw MidiFailure("MIDI devices must be selected in this running command") }
        do {
            try monitor.drain { event in
                var client: Int32 = 0, port: Int32 = 0
                guard masc_seq_topology(event, &client, &port) != 0 else { return }
                revision &+= 1
                for pin in selections.values where pin.address.client == client && (port < 0 || pin.address.port == port) {
                    invalidated.insert(pin.address.endpoint)
                }
            }
        } catch {
            invalidated.formUnion(selections.values.map { $0.address.endpoint })
            throw error
        }
    }

    static func selected(_ text: String, kind: MidiEndpointKind) throws -> (endpoint: MidiEndpoint, uid: Int32) {
        guard text == "choose" else {
            throw MidiFailure("Linux MIDI does not restore saved device IDs; use choose in the running playback or recording command")
        }
        let key: UInt32 = kind == .source ? 1 : 2
        let snapshot: (ports: [SequencerPort], revision: Int32)
        selectionLock.lock()
        do {
            defer { selectionLock.unlock() }
            try refreshTopology()
            if let pin = selections[key] {
                guard !invalidated.contains(pin.address.endpoint) else { throw MidiFailure("the selected MIDI port changed; start a fresh selection") }
                return (pin.address.endpoint, pin.uid)
            }
            let available = try ports().filter { $0.serves(kind) && $0.capability & SND_SEQ_PORT_CAP_INACTIVE == 0 }
            let observed = revision
            try refreshTopology()
            guard revision == observed else { throw MidiFailure("the MIDI catalog changed; start a fresh selection") }
            guard !available.isEmpty else { throw MidiFailure("no connected MIDI \(kind) is available") }
            snapshot = (available, observed)
        }
        let options: [[String: Any]] = snapshot.ports.enumerated().map { index, port in
            ["choice": index + 1, "name": port.displayName, "address": "\(port.client):\(port.port)"]
        }
        try emit(["kind": "midi-select", "direction": kind == .source ? "source" : "destination", "ports": options])
        for (index, port) in snapshot.ports.enumerated() {
            report("\(index + 1)  \(port.displayName) [\(port.client):\(port.port)]")
        }
        report("Choose one MIDI port by number:")
        guard let line = readLine(), let choice = Int(line), (1...options.count).contains(choice) else {
            throw MidiFailure("choose a number from the current MIDI port list")
        }
        let address = snapshot.ports[choice - 1].address(kind)
        selectionLock.lock(); defer { selectionLock.unlock() }
        try refreshTopology()
        guard revision == snapshot.revision else { throw MidiFailure("the MIDI catalog changed; start a fresh selection") }
        let uid = Int32(key)
        selections[key] = (address, uid)
        return (address.endpoint, uid)
    }

    fileprivate static func pinnedUID(_ endpoint: MidiEndpoint) throws -> Int32 {
        selectionLock.lock(); defer { selectionLock.unlock() }
        try refreshTopology()
        guard !invalidated.contains(endpoint), let pin = selections.values.first(where: { $0.address.endpoint == endpoint }) else {
            throw MidiFailure("the selected MIDI port changed; start a fresh selection")
        }
        return pin.uid
    }

    static func state(_ endpoint: MidiEndpoint) throws -> MidiEndpointState {
        let found = try port(endpoint)
        return MidiEndpointState(uid: try pinnedUID(endpoint), offline: found.port.capability & SND_SEQ_PORT_CAP_INACTIVE != 0)
    }
    static func name(_ endpoint: MidiEndpoint) throws -> String { try port(endpoint).port.displayName }
    static func portName(_ endpoint: MidiEndpoint) throws -> String { try port(endpoint).port.portName }
    // This client speaks MIDI 1.0 and the kernel converts for the rest.
    static func nativeProtocol(_ endpoint: MidiEndpoint) throws -> UmpNativeProtocol { _ = try port(endpoint); return .midi1 }
    static func activeGroups(_ endpoint: MidiEndpoint) throws -> Int32? { nil }

    // Opened once by ProcessMidiOutput and kept until the process ends.
    nonisolated(unsafe) private static var output: SequencerOutput?
    private static func openedOutput() throws -> SequencerOutput {
        lock.lock(); defer { lock.unlock() }
        guard let output else { throw MidiFailure("the MIDI output is not open") }
        return output
    }
    static func openOutput(_ changed: @escaping () -> Void) throws -> MidiPort {
        let created = try SequencerOutput(changed)
        lock.lock(); output = created; lock.unlock()
        return 1
    }
    static func attach(_ port: MidiPort, to endpoint: MidiEndpoint) throws { try openedOutput().attach(SequencerAddress(endpoint)) }
    static func send(_ words: [UInt32], wire: UmpNativeProtocol, port: MidiPort, to endpoint: MidiEndpoint) throws {
        guard wire == .midi1 else { throw MidiFailure("this MIDI output speaks MIDI 1.0 only") }
        let output = try openedOutput(), address = try SequencerAddress(endpoint)
        for message in try midi1Messages(words) { try output.send(message, to: address) }
    }
    static func send(_ bytes: [UInt8], port: MidiPort, to endpoint: MidiEndpoint) throws {
        try openedOutput().send(bytes, to: SequencerAddress(endpoint))
    }
}

private final class SequencerOutput {
    // Applications expect SysEx in pieces of at most this size.
    private static let exclusivePiece = 256
    private let lock = NSLock(), handle: OpaquePointer, coder: OpaquePointer
    private var outputPorts: [MidiEndpoint: Int32] = [:]
    private let announcements: SequencerReader
    init(_ changed: @escaping () -> Void) throws {
        announcements = try SequencerReader(name: "MASC MIDI output changes")
        let handle = try openSequencer("MASC MIDI output", SND_SEQ_OPEN_OUTPUT)
        do {
            var created: OpaquePointer?
            try checked(snd_midi_event_new(16, &created), "create the MIDI byte encoder")
            guard let created else { throw MidiFailure("the MIDI byte encoder is unavailable") }
            coder = created
        } catch { snd_seq_close(handle); throw error }
        self.handle = handle
        // Losing announcements leaves changes unnoticed, so check at once;
        // every send checks its own destination as well.
        announcements.start(receive: { _ in changed() }, failed: { _ in changed() })
    }
    // The kernel opens a hardware port when something connects to it, and
    // drops what is sent to one that is not connected.
    func attach(_ address: SequencerAddress) throws {
        lock.lock(); defer { lock.unlock() }
        _ = try MidiDriver.pinnedUID(address.endpoint)
        if outputPorts[address.endpoint] != nil { return }
        let port = try openPort(handle, "MASC MIDI output", SND_SEQ_PORT_CAP_READ)
        do {
            try checked(snd_seq_connect_to(handle, port, address.client, address.port), "connect the MIDI destination")
            _ = try MidiDriver.pinnedUID(address.endpoint)
            outputPorts[address.endpoint] = port
        } catch {
            snd_seq_delete_simple_port(handle, port)
            throw error
        }
    }
    func send(_ bytes: [UInt8], to address: SequencerAddress) throws {
        lock.lock(); defer { lock.unlock() }
        guard let status = bytes.first else { return }
        _ = try MidiDriver.pinnedUID(address.endpoint)
        guard let port = outputPorts[address.endpoint] else { throw MidiFailure("the MIDI destination has no subscription") }
        var event = snd_seq_event_t()
        func deliver() throws {
            masc_seq_subscribers(&event, port)
            try checked(snd_seq_event_output_direct(handle, &event), "send a MIDI event")
        }
        // A message that does not start with a status continues a SysEx.
        guard status >= 0x80, status != 0xf0, status != 0xf7 else {
            for start in stride(from: 0, to: bytes.count, by: Self.exclusivePiece) {
                var piece = Array(bytes[start..<min(start + Self.exclusivePiece, bytes.count)])
                try piece.withUnsafeMutableBufferPointer { buffer in
                    masc_seq_set_sysex(&event, buffer.baseAddress, UInt32(buffer.count))
                    try deliver()
                }
            }
            return
        }
        var offset = 0
        while offset < bytes.count {
            snd_midi_event_reset_encode(coder)
            let used = bytes.withUnsafeBufferPointer { snd_midi_event_encode(coder, $0.baseAddress! + offset, bytes.count - offset, &event) }
            guard used > 0, masc_seq_is_none(&event) == 0 else { throw MidiFailure("incomplete MIDI message") }
            try deliver()
            offset += used
        }
    }
}

// One client with one writable port and one thread that reads it. The thread
// and the owner both keep the client open, so it closes after the last of them.
private final class SequencerReader {
    // The most events the kernel holds for a client that has not read them.
    private static let pendingEvents = 2000
    private static let announcements = (client: Int32(SND_SEQ_CLIENT_SYSTEM), port: Int32(SND_SEQ_PORT_SYSTEM_ANNOUNCE))
    let handle: OpaquePointer, port: Int32
    // Closing the writing end wakes the thread and ends it.
    private let wake = Pipe()
    init(name: String) throws {
        let handle = try openSequencer(name, SND_SEQ_OPEN_DUPLEX, mode: SND_SEQ_NONBLOCK)
        do {
            try checked(snd_seq_set_client_pool_input(handle, Self.pendingEvents), "size the ALSA input queue")
            port = try openPort(handle, name, SND_SEQ_PORT_CAP_WRITE)
            try checked(snd_seq_connect_from(handle, port, Self.announcements.client, Self.announcements.port), "observe ALSA sequencer changes")
        } catch { snd_seq_close(handle); throw error }
        self.handle = handle
    }
    deinit { snd_seq_close(handle) }
    static func isAnnouncement(_ event: UnsafePointer<snd_seq_event_t>) -> Bool {
        Int32(event.pointee.source.client) == announcements.client
    }
    // Both run on the reading thread. After an error of `receive` or of the
    // sequencer, `failed` is told and nothing else is read.
    func start(receive: @escaping (UnsafePointer<snd_seq_event_t>) throws -> Void, failed: @escaping (Error) -> Void) {
        let thread = Thread { do { try self.read(receive) } catch { failed(error) } }
        thread.name = "midi-input"
        thread.start()
    }
    private func read(_ receive: (UnsafePointer<snd_seq_event_t>) throws -> Void) throws {
        let count = try Int(checked(snd_seq_poll_descriptors_count(handle, Int16(POLLIN)), "count ALSA input descriptors"))
        guard count > 0 else { throw MidiFailure("the ALSA sequencer has no input descriptor") }
        var waiting = [pollfd](repeating: pollfd(), count: count + 1)
        let filled = try waiting.withUnsafeMutableBufferPointer {
            try checked(snd_seq_poll_descriptors(handle, $0.baseAddress!, UInt32(count), Int16(POLLIN)), "prepare ALSA input descriptors")
        }
        guard Int(filled) == count else { throw MidiFailure("the ALSA input descriptor count changed") }
        waiting[count] = pollfd(fd: wake.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while true {
            // Events already copied from the kernel do not wake a poll.
            let buffered = snd_seq_event_input_pending(handle, 0) > 0
            if poll(&waiting, nfds_t(waiting.count), buffered ? 0 : -1) < 0 {
                guard errno == EINTR else { throw MidiFailure("wait for MIDI input: errno \(errno)") }
                continue
            }
            if waiting[count].revents != 0 { return }
            var event: UnsafeMutablePointer<snd_seq_event_t>?
            let status = snd_seq_event_input(handle, &event)
            if status == -EAGAIN { continue }
            if status == -ENOSPC { throw MidiFailure("MIDI input overran the ALSA queue; input was lost") }
            try checked(status, "read MIDI input")
            if let event { try receive(event) }
        }
    }
    // A separate, non-threaded subscriber keeps selection in step with ALSA.
    func drain(_ receive: (UnsafePointer<snd_seq_event_t>) -> Void) throws {
        while true {
            var event: UnsafeMutablePointer<snd_seq_event_t>?
            let status = snd_seq_event_input(handle, &event)
            if status == -EAGAIN { return }
            try checked(status, "read ALSA topology")
            if let event { receive(UnsafePointer(event)) }
        }
    }
    func close() { try? wake.fileHandleForWriting.close() }
}

// The events of the connected sources as UMP packets.
private final class SequencerInput {
    private let lock = NSLock(), coder: OpaquePointer
    private var streams: [MidiEndpoint: Midi1Stream] = [:]
    init() throws {
        var created: OpaquePointer?
        try checked(snd_midi_event_new(16, &created), "create the MIDI byte decoder")
        guard let created else { throw MidiFailure("the MIDI byte decoder is unavailable") }
        coder = created
        snd_midi_event_no_status(coder, 1) // every message carries its status byte
    }
    deinit { snd_midi_event_free(coder) }
    func open(_ source: MidiEndpoint) { lock.lock(); streams[source] = Midi1Stream(); lock.unlock() }
    func forget(_ source: MidiEndpoint) { lock.lock(); streams.removeValue(forKey: source); lock.unlock() }
    // nil when the event is not MIDI or its source is not connected.
    func delivery(_ event: UnsafePointer<snd_seq_event_t>) throws -> MidiDelivery? {
        let sender = event.pointee.source
        let source = SequencerAddress(kind: .source, client: Int32(sender.client), port: Int32(sender.port)).endpoint
        lock.lock(); defer { lock.unlock() }
        guard var stream = streams[source] else { return nil }
        var length: UInt32 = 0
        let words: [UInt32]
        if let payload = masc_seq_sysex(event, &length) {
            words = try stream.exclusive(Array(UnsafeBufferPointer(start: payload, count: Int(length))))
        } else {
            var bytes = [UInt8](repeating: 0, count: 64)
            let count = snd_midi_event_decode(coder, &bytes, bytes.count, event)
            guard count != -Int(ENOENT) else { return nil }
            try checked(Int32(count), "decode a MIDI event")
            words = try stream.messages(Array(bytes.prefix(count)))
        }
        streams[source] = stream
        // The kernel does not stamp what it passes on directly.
        return words.isEmpty ? nil : MidiDelivery(source: source, wire: .midi2, packets: [MidiPacket(host: 0, words: words)])
    }
}

// One input port. The reader reports deliveries and read errors on its thread.
// Disconnect can also report an error on the calling thread. After `close`,
// a delivery already under way can still end.
final class MidiInputPort {
    private let reader: SequencerReader, input: SequencerInput
    private let failed: (Error) -> Void
    init(name: String, changed: @escaping () -> Void, failed: @escaping (Error) -> Void, receive: @escaping (MidiDelivery) -> Void) throws {
        let input = try SequencerInput()
        self.input = input
        self.failed = failed
        reader = try SequencerReader(name: name)
        reader.start(receive: { event in
            if SequencerReader.isAnnouncement(event) { changed() }
            else if let delivery = try input.delivery(event) { receive(delivery) }
        }, failed: failed)
    }
    deinit { reader.close() }
    func connect(_ source: MidiEndpoint) throws {
        let address = try SequencerAddress(source)
        _ = try MidiDriver.pinnedUID(source)
        do {
            try checked(snd_seq_connect_from(reader.handle, reader.port, address.client, address.port), "connect the MIDI source")
            _ = try MidiDriver.pinnedUID(source)
            input.open(source)
        } catch { input.forget(source); throw error }
    }
    func disconnect(_ source: MidiEndpoint) {
        input.forget(source)
        do {
            let address = try SequencerAddress(source)
            let status = snd_seq_disconnect_from(reader.handle, reader.port, address.client, address.port)
            // Missing ports and subscriptions have already been disconnected.
            if status != -ENXIO && status != -ENOENT { try checked(status, "disconnect the MIDI source") }
        } catch { failed(error) }
    }
    func close() throws { reader.close() }
}
