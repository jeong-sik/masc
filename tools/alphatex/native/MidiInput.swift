import Foundation

// Discovery enumerates sources only. It creates no client, port, callback,
// capture stream or destination; arming revalidates the selected exact UID.
func inputSources() throws -> [[String: Any]] {
#if canImport(CAlsa)
    return try MidiDriver.catalog(.source)
#else
    var identities = Set<Int32>()
    return try MidiDriver.endpoints(.source).map { endpoint in
        guard endpoint != 0 else { throw MidiFailure("MIDI source catalog changed; refresh it") }
        let uid = try MidiDriver.state(endpoint).uid
        let input = try MidiInput(source: String(uid))
        guard input.source.endpoint == endpoint, identities.insert(uid).inserted else { throw MidiFailure("MIDI source catalog identity changed; refresh it") }
        return ["id": String(uid), "name": input.name]
    }
#endif
}

// The callback only reserves/copies input. One packet is exposed at a time;
// its words remain reserved until the consumer acknowledges its decision.
// 256 KiB bounds the actual callback/handoff/consumer backlog, not session life.
final class MidiInput {
    enum Phase { case idle, running, draining, closed }
    struct Packet { let ordinal: UInt64; let host: UInt64; let origin: String; let words: [UInt32] }
    static let maximumPendingWords = 65_536
    let source: MidiSource, name: String
    let lock = NSLock(), callbacks = DispatchGroup()
    var input: MidiInputPort?
    var phase = Phase.idle, accepting = false, handoffsSettled = false
    var pendingWords = 0, nextOrdinal: UInt64 = 0, acknowledged: UInt64 = 0
    private var failureStorage: Error?
    var failure: Error? { lock.lock(); defer { lock.unlock() }; return failureStorage }
    var pending: [Packet] = [], inFlight: Packet?
    var onEvent: ([String: Any]) throws -> Void = emit
    var onClosed: ((Error?) -> Void)?
    init(source: String) throws {
        self.source = try MidiSource.selected(source)
        name = try MidiDriver.portName(self.source.endpoint)
    }
    func start() throws {
        guard Thread.isMainThread, phase == .idle else { throw MidiFailure("invalid MIDI input startup") }
        let input = try MidiInputPort(name: "MASC note input", changed: { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.phase == .running else { return }
                do { try self.source.check() } catch { self.abort(error) }
            }
        }, failed: { [weak self] error in
            DispatchQueue.main.async { self?.abort(error) }
        }, receive: { [weak self] in self?.receive($0) })
        self.input = input
        lock.lock(); accepting = true; lock.unlock()
        try input.connect(source.endpoint)
        try source.check()
        phase = .running
        guard let clock = HostClock() else { throw MidiFailure("MIDI host clock is unavailable") }
        try onEvent(["kind": "midi-input", "schemaVersion": 1, "protocol": 2,
                     "source": ["id": String(source.uid), "name": name], "clock": clock.json])
    }
    func receive(_ delivery: MidiDelivery) {
        lock.lock()
        guard accepting else { lock.unlock(); return }
        callbacks.enter()
        // A complete callback is one admission sequence. Another driver
        // thread cannot interleave a second list between this list's packets.
        defer { lock.unlock(); callbacks.leave() }
        guard delivery.wire == .midi2, delivery.source == source.endpoint else {
            failLocked(MidiFailure("unbound MIDI input callback or protocol")); return
        }
        for packet in delivery.packets where !packet.words.isEmpty {
            let count = packet.words.count
            guard count <= Self.maximumPendingWords - pendingWords, nextOrdinal < UInt64.max else {
                failLocked(MidiFailure("MIDI input backlog exhausted; input stopped without hiding lost data")); return
            }
            let copied = Packet(ordinal: nextOrdinal, host: packet.host == 0 ? HostClock.now() : packet.host,
                                origin: packet.host == 0 ? "received" : "packet", words: packet.words)
            nextOrdinal += 1; pendingWords += count
            DispatchQueue.main.async { self.accept(copied) }
        }
    }
    func release(_ packet: Packet) { lock.lock(); pendingWords -= packet.words.count; lock.unlock() }
    func accept(_ packet: Packet) {
        if failure != nil { release(packet); finishIfDrained(); return }
        pending.append(packet); pump()
    }
    func pump() {
        guard phase != .closed, inFlight == nil, !pending.isEmpty, failure == nil else { finishIfDrained(); return }
        let packet = pending.removeFirst(); inFlight = packet
        do {
            if phase == .running { try source.check() }
            try onEvent(["kind": "midi", "source": String(source.uid), "protocol": 2,
                         "ordinal": String(packet.ordinal), "hostTime": String(packet.host),
                         "timestampOrigin": packet.origin, "words": packet.words])
        } catch { abort(error) }
    }
    func acknowledge(_ ordinal: String) throws {
        guard let packet = inFlight, ordinal == String(packet.ordinal), failure == nil else { throw MidiFailure("unexpected MIDI input acknowledgement") }
        inFlight = nil; acknowledged += 1; release(packet); pump()
    }
    private func failLocked(_ error: Error) {
        if failureStorage == nil { failureStorage = error }; accepting = false
        DispatchQueue.main.async { self.abort(error) }
    }
    func abort(_ error: Error) {
        guard phase != .closed else { return }
        lock.lock(); if failureStorage == nil { failureStorage = error }; lock.unlock()
        stop()
        if let packet = inFlight { inFlight = nil; release(packet) }
        for packet in pending { release(packet) }; pending.removeAll()
        finishIfDrained()
    }
    func stop() {
        guard phase != .closed, phase != .draining else { return }
        phase = .draining
        lock.lock(); accepting = false; lock.unlock()
        var cleanupFailure: Error?
        do { try input?.close() } catch { cleanupFailure = error }
        input = nil
        if let error = cleanupFailure { lock.lock(); if failureStorage == nil { failureStorage = error }; lock.unlock() }
        callbacks.wait()
        // Every admitted callback queued its handoff before this barrier.
        DispatchQueue.main.async {
            self.handoffsSettled = true
            if let error = self.failure { self.abort(error) } else { self.pump() }
        }
    }
    func finishIfDrained() {
        guard phase == .draining, handoffsSettled, pending.isEmpty, inFlight == nil else { return }
        lock.lock(); let words = pendingWords; lock.unlock()
        guard words == 0 else { return }
        phase = .closed
        do { try onEvent(["kind": "stopped", "source": String(source.uid), "success": failure == nil,
                          "admittedPackets": String(nextOrdinal), "acknowledgedPackets": String(acknowledged),
                          "discardedPackets": String(nextOrdinal - acknowledged), "pendingWords": words,
                          "error": failure.map { String(describing: $0) } as Any? ?? NSNull()]) }
        catch { onClosed?(error); return }
        onClosed?(failure)
    }
}

#if !MIDI_INPUT_LIBRARY
@main enum MidiInputMain {
    struct Command: Decodable {
        enum Kind: String, Decodable { case ack, stop }
        let kind: Kind
        let ordinal: String?
    }
    static func main() {
        _ = signal(SIGPIPE, SIG_IGN)
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args == ["--sources"] {
                try emit(["kind": "midi-sources", "schemaVersion": 1, "sources": inputSources()]); return
            }
            guard args.count == 2, args[0] == "--source" else { throw MidiFailure("usage: music-midi-input --sources | --source MIDI_UID") }
#if canImport(CAlsa)
            if args[1] == "choose" { try MidiDriver.enableLiveSelection() }
#endif
            let owner = try MidiInput(source: args[1])
            owner.onClosed = { error in exit(error == nil ? 0 : 1) }
            let signals = onStopSignals { owner.abort(MidiFailure("MIDI input interrupted by signal")) }
            do { try owner.start() } catch { owner.abort(error) }
            readCommands { line in
                guard owner.phase != .closed else { return }
                do {
                    let command = try JSONDecoder().decode(Command.self, from: Data(line.utf8))
                    switch command.kind {
                    case .ack:
                        guard let ordinal = command.ordinal else { throw MidiFailure("missing MIDI input acknowledgement") }
                        try owner.acknowledge(ordinal)
                    case .stop: owner.stop()
                    }
                } catch { owner.abort(error) }
            } end: { owner.abort(MidiFailure("MIDI input command stream closed")) }
            withExtendedLifetime((owner, signals)) { RunLoop.main.run() }
        } catch { try? emit(["kind": "error", "message": String(describing: error)]); exit(1) }
    }
}
#endif
