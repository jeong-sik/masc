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

// The address of a port, the side that is used, and how many ports had left
// that address when it was read. ALSA gives the address of a port that is gone
// to the next one, and the count keeps the two apart.
private struct SequencerAddress: Hashable {
    let kind: MidiEndpointKind, client: Int32, port: Int32, departures: UInt32
    static func place(_ kind: MidiEndpointKind, client: Int32, port: Int32) -> UInt32 {
        (kind == .source ? 1 : 2) << 16 | UInt32(client) << 8 | UInt32(port)
    }
    var place: UInt32 { Self.place(kind, client: client, port: port) }
    var endpoint: MidiEndpoint { departures << 18 | place }
    init(kind: MidiEndpointKind, client: Int32, port: Int32) throws {
        self.kind = kind; self.client = client; self.port = port
        departures = try SequencerChanges.departures(client: client, port: port)
    }
    init(_ endpoint: MidiEndpoint) throws {
        guard let kind = [1: MidiEndpointKind.source, 2: .destination][endpoint >> 16 & 3] else { throw MidiFailure("invalid ALSA sequencer endpoint") }
        self.kind = kind; client = Int32(endpoint >> 8 & 255); port = Int32(endpoint & 255); departures = endpoint >> 18
    }
    func check() throws {
        guard try SequencerChanges.departures(client: client, port: port) == departures else {
            throw MidiFailure("the MIDI \(kind) is no longer connected")
        }
    }
}

// The one reader of this process that ALSA tells about ports that come, go or
// change. It opens with the first input or output and stays open.
private enum SequencerChanges {
    private static let announcements = (client: Int32(SND_SEQ_CLIENT_SYSTEM), port: Int32(SND_SEQ_PORT_SYSTEM_ANNOUNCE))
    private static let lock = NSLock()
    nonisolated(unsafe) private static var reader: SequencerReader?
    nonisolated(unsafe) private static var failure: Error?
    nonisolated(unsafe) private static var clients: [Int32: UInt32] = [:]
    nonisolated(unsafe) private static var ports: [Int32: UInt32] = [:]
    nonisolated(unsafe) private static var listeners: [ObjectIdentifier: () -> Void] = [:]

    static func departures(client: Int32, port: Int32) throws -> UInt32 {
        lock.lock(); defer { lock.unlock() }
        if let failure { throw failure }
        return ((clients[client] ?? 0) &+ (ports[client << 8 | port] ?? 0)) & 0x3fff
    }
    static func listen(_ owner: AnyObject, _ changed: @escaping () -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        if reader == nil {
            let created = try SequencerReader(name: "MASC MIDI changes")
            try created.connect(announcements.client, announcements.port)
            created.start(receive: { event in
                var client: Int32 = 0, port: Int32 = 0
                let left = masc_seq_departed(event, &client, &port) != 0
                tell { if left { if port < 0 { clients[client, default: 0] &+= 1 } else { ports[client << 8 | port, default: 0] &+= 1 } } }
            }, failed: { error in tell { failure = error } })
            reader = created
        }
        listeners[ObjectIdentifier(owner)] = changed
    }
    static func forget(_ owner: AnyObject) { lock.lock(); listeners.removeValue(forKey: ObjectIdentifier(owner)); lock.unlock() }
    private static func tell(_ update: () -> Void) {
        lock.lock(); update(); let current = Array(listeners.values); lock.unlock()
        for changed in current { changed() }
    }
}

// The serial number of a USB device, which tells two of one model apart. A
// sound card hangs under one interface of its USB device.
private func usbSerial(card: Int32) -> String {
    guard card >= 0 else { return "" }
    let device = URL(fileURLWithPath: "/sys/class/sound/card\(card)/device").resolvingSymlinksInPath().deletingLastPathComponent()
    let serial = try? String(contentsOf: device.appendingPathComponent("serial"), encoding: .utf8)
    return serial?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}

// ALSA numbers clients as they appear, so another program or a later run cannot
// use an address. The identity is what stays: the names, the port
// number and the serial number. Ports that share all of these at one time
// cannot be selected. A device without a serial number that takes the place of
// another of its model cannot be told from that one returning.
private struct SequencerPort {
    let client: Int32, port: Int32, capability: Int32
    let clientName: String, portName: String, serial: String
    var displayName: String { portName.hasPrefix(clientName) ? portName : "\(clientName) \(portName)" }
    func serves(_ kind: MidiEndpointKind) -> Bool {
        let needed = kind == .source ? SND_SEQ_PORT_CAP_READ | SND_SEQ_PORT_CAP_SUBS_READ : SND_SEQ_PORT_CAP_WRITE | SND_SEQ_PORT_CAP_SUBS_WRITE
        return capability & needed == needed
    }
    func isTwin(of other: Self) -> Bool { port == other.port && clientName == other.clientName && portName == other.portName && serial == other.serial }
    func uid(_ kind: MidiEndpointKind) -> Int32 {
        var digest = Digest()
        digest.update(Data([kind == .source ? "source" : "destination", clientName, String(port), portName, serial].joined(separator: "\0").utf8))
        return Int32(bitPattern: digest.finish().prefix(4).reduce(0) { $0 << 8 | UInt32($1) })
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
            let clientName = String(cString: snd_seq_client_info_get_name(client)), serial = usbSerial(card: snd_seq_client_info_get_card(client))
            snd_seq_port_info_set_client(port, number); snd_seq_port_info_set_port(port, -1)
            while try more(snd_seq_query_next_port(handle, port)) {
                let found = SequencerPort(client: number, port: snd_seq_port_info_get_port(port),
                    capability: Int32(bitPattern: snd_seq_port_info_get_capability(port)),
                    clientName: clientName, portName: String(cString: snd_seq_port_info_get_name(port)), serial: serial)
                guard found.capability & SND_SEQ_PORT_CAP_NO_EXPORT == 0 else { continue }
                ports.append(found)
            }
        }
        return ports
    }
    private static func port(_ endpoint: MidiEndpoint) throws -> (port: SequencerPort, kind: MidiEndpointKind) {
        let address = try SequencerAddress(endpoint)
        let available = try ports()
        try address.check()
        guard let found = available.first(where: { $0.client == address.client && $0.port == address.port }), found.serves(address.kind) else {
            throw MidiFailure("the MIDI \(address.kind) is no longer connected")
        }
        guard !hasTwin(found, in: available) else {
            throw MidiFailure("the MIDI ports share a name and port number; leave just the intended device connected and select it again")
        }
        return (found, address.kind)
    }
    private static func hasTwin(_ candidate: SequencerPort, in available: [SequencerPort]) -> Bool {
        available.contains { $0.client != candidate.client && candidate.isTwin(of: $0) }
    }
    static func endpoints(_ kind: MidiEndpointKind) throws -> [MidiEndpoint] {
        guard kind != .other else { throw MidiFailure("only MIDI sources and destinations can be listed") }
        let available = try ports(), serving = available.filter { $0.serves(kind) }
        for name in Set(serving.filter { hasTwin($0, in: available) }.map(\.displayName)).sorted() {
            report("several MIDI ports are named \(name) and have no serial number; connect one of them at a time to use it")
        }
        return try serving.filter { !hasTwin($0, in: available) }.map { try SequencerAddress(kind: kind, client: $0.client, port: $0.port).endpoint }
    }
    static func find(_ uid: Int32) throws -> (endpoint: MidiEndpoint, kind: MidiEndpointKind) {
        let ports = try ports()
        let found = [MidiEndpointKind.source, .destination].flatMap { kind in
            ports.filter { $0.serves(kind) && $0.uid(kind) == uid }.map { (port: $0, kind: kind) }
        }
        guard let match = found.first else { throw MidiFailure("the selected MIDI endpoint is not connected") }
        guard found.count == 1, !hasTwin(match.port, in: ports) else {
            throw MidiFailure("the selected MIDI identity names several endpoints; leave just the intended device connected and select it again")
        }
        let address = try SequencerAddress(kind: match.kind, client: match.port.client, port: match.port.port)
        return (address.endpoint, address.kind)
    }
    static func state(_ endpoint: MidiEndpoint) throws -> MidiEndpointState {
        let found = try port(endpoint)
        return MidiEndpointState(uid: found.port.uid(found.kind), offline: found.port.capability & SND_SEQ_PORT_CAP_INACTIVE != 0)
    }
    static func name(_ endpoint: MidiEndpoint) throws -> String {
        let found = try port(endpoint).port
        let shared = try ports().contains { $0.client != found.client && $0.displayName == found.displayName }
        return shared && !found.serial.isEmpty ? "\(found.displayName) (\(found.serial))" : found.displayName
    }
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
    private var ports: [SequencerAddress: Int32] = [:]
    init(_ changed: @escaping () -> Void) throws {
        let handle = try openSequencer("MASC MIDI output", SND_SEQ_OPEN_OUTPUT)
        do {
            var created: OpaquePointer?
            try checked(snd_midi_event_new(16, &created), "create the MIDI byte encoder")
            guard let created else { throw MidiFailure("the MIDI byte encoder is unavailable") }
            coder = created
        } catch { snd_seq_close(handle); throw error }
        self.handle = handle
        try SequencerChanges.listen(self, changed)
    }
    // Each destination has a port that sends to its subscribers only. The
    // subscription ends with the destination, so nothing reaches a port that
    // takes over the address. It also makes the kernel open a hardware port.
    func attach(_ address: SequencerAddress) throws {
        lock.lock(); defer { lock.unlock() }
        let port = try ports[address] ?? openPort(handle, "MASC MIDI output", SND_SEQ_PORT_CAP_READ)
        ports[address] = port
        let status = snd_seq_connect_to(handle, port, address.client, address.port)
        guard status != -EBUSY else { return } // already connected
        try checked(status, "connect the MIDI destination")
    }
    func send(_ bytes: [UInt8], to address: SequencerAddress) throws {
        lock.lock(); defer { lock.unlock() }
        guard let status = bytes.first else { return }
        try address.check()
        guard let port = ports[address] else { throw MidiFailure("the MIDI destination is not attached") }
        var event = snd_seq_event_t()
        func deliver() throws {
            masc_seq_to_subscribers(&event, port)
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
    let handle: OpaquePointer, port: Int32
    // Closing the writing end wakes the thread and ends it.
    private let wake = Pipe()
    init(name: String) throws {
        let handle = try openSequencer(name, SND_SEQ_OPEN_DUPLEX, mode: SND_SEQ_NONBLOCK)
        do {
            try checked(snd_seq_set_client_pool_input(handle, Self.pendingEvents), "size the ALSA input queue")
            port = try openPort(handle, name, SND_SEQ_PORT_CAP_WRITE)
        } catch { snd_seq_close(handle); throw error }
        self.handle = handle
    }
    deinit { snd_seq_close(handle) }
    func connect(_ client: Int32, _ source: Int32) throws {
        try checked(snd_seq_connect_from(handle, port, client, source), "connect the MIDI source")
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
    func close() { try? wake.fileHandleForWriting.close() }
}

// The events of the connected sources as UMP packets.
private final class SequencerInput {
    private let lock = NSLock(), coder: OpaquePointer
    private var streams: [UInt32: (source: MidiEndpoint, stream: Midi1Stream)] = [:] // by the place of the source
    init() throws {
        var created: OpaquePointer?
        try checked(snd_midi_event_new(16, &created), "create the MIDI byte decoder")
        guard let created else { throw MidiFailure("the MIDI byte decoder is unavailable") }
        coder = created
        snd_midi_event_no_status(coder, 1) // every message carries its status byte
    }
    deinit { snd_midi_event_free(coder) }
    func open(_ source: SequencerAddress) { lock.lock(); streams[source.place] = (source.endpoint, Midi1Stream()); lock.unlock() }
    func forget(_ source: SequencerAddress) { lock.lock(); streams.removeValue(forKey: source.place); lock.unlock() }
    // nil when the event is not MIDI or its source is not connected.
    func delivery(_ event: UnsafePointer<snd_seq_event_t>) throws -> MidiDelivery? {
        let sender = event.pointee.source
        let place = SequencerAddress.place(.source, client: Int32(sender.client), port: Int32(sender.port))
        lock.lock(); defer { lock.unlock() }
        guard let opened = streams[place] else { return nil }
        let source = opened.source
        var stream = opened.stream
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
        streams[place] = (source, stream)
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
        try SequencerChanges.listen(input, changed)
        reader.start(receive: { event in if let delivery = try input.delivery(event) { receive(delivery) } }, failed: failed)
    }
    deinit { SequencerChanges.forget(input); reader.close() }
    func connect(_ source: MidiEndpoint) throws {
        let address = try SequencerAddress(source)
        input.open(address)
        do { try reader.connect(address.client, address.port) } catch { input.forget(address); throw error }
    }
    func disconnect(_ source: MidiEndpoint) {
        do {
            let address = try SequencerAddress(source)
            input.forget(address)
            let status = snd_seq_disconnect_from(reader.handle, reader.port, address.client, address.port)
            // Missing ports and subscriptions have already been disconnected.
            if status != -ENXIO && status != -ENOENT { try checked(status, "disconnect the MIDI source") }
        } catch { failed(error) }
    }
    func close() throws { SequencerChanges.forget(input); reader.close() }
}
