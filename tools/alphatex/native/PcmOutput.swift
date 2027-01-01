import Foundation
#if canImport(AVFoundation)
import AVFoundation
import CoreAudio
#endif

private enum PcmCommand: Decodable {
    case block(UInt64, Data), stop
    enum Keys: String, CodingKey { case kind, id, pcm }
    enum Kind: String, Decodable { case block, stop }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .stop: self = .stop
        case .block:
            let encoded = try c.decode(String.self, forKey: .pcm)
            guard let data = Data(base64Encoded: encoded), data.base64EncodedString() == encoded else { throw AudioFailure("invalid canonical PCM base64") }
            let text = try c.decode(String.self, forKey: .id)
            guard let id = UInt64(text), String(id) == text else { throw AudioFailure("invalid PCM block identity") }
            self = .block(id, data)
        }
    }
}

@available(macOS 15.0, *)
private final class PcmOutput {
    enum State { case prepared, playing, stopped }
    let engine = AVAudioEngine()
    let device: OutputDevice
    let frames: UInt32
    let rate: Double
    let channels: AVAudioChannelCount
    let ring: PcmRing
    let notifications: DispatchSourceUserDataAdd
    var node: AVAudioSourceNode!
    var state = State.prepared
    var requested: UInt64 = 0
    var pending: (id: UInt64, requestedAt: UInt64)?
    var completedBlocks: UInt64 = 0
    var maxResponseNanoseconds: UInt64 = 0
    var lastResponseNanoseconds: UInt64 = 0
    var playingBlocks: UInt64 = 0
    var maxPlayingResponseNanoseconds: UInt64 = 0
    let clock: HostClock
    var clockReported = false
    var playingReported = false
    let listeners = DeviceListeners()
    var signals: [DispatchSourceSignal] = []
    var configuration: NSObjectProtocol?

    init(output: String?) throws {
        guard let clock = HostClock() else { throw AudioFailure("PCM host clock is unavailable") }
        self.clock = clock
        device = try OutputDevice(output)
        try device.select(for: engine)
        let destination = engine.outputNode.outputFormat(forBus: 0)
        rate = destination.sampleRate
        channels = destination.channelCount
        frames = try device.bufferFrames()
        guard rate.isFinite, rate > 0, rate.rounded() == rate, frames > 0,
              frames <= 1 << 24, destination.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { throw AudioFailure("selected output has no supported PCM format") }
        // Double buffering limits queued live latency; reserve the AU's maximum
        // render quantum too, so callback memory always covers its API bound.
        ring = try PcmRing(capacity: 2 * Int(max(frames, maximumFramesToRender(engine.outputNode))))
        // A suspended DispatchSource traps when released during init unwind.
        // Create it after throwing validation, activate before any later path
        // can release it, and never resume it a second time in start().
        notifications = DispatchSource.makeUserDataAddSource(queue: .main)
        notifications.activate()
        let queue = ring, wake = notifications
        node = stereoSource(format, refused: { queue.rejectFormat(frames: $0); wake.add(data: 1) }) { count, host, left, right in
            let start = queue.read.load(ordering: .relaxed)
            queue.render(frames: count, left: left, right: right)
            if let host, count > 0, queue.fault.load(ordering: .acquiring) == 0, queue.read.load(ordering: .acquiring) > start {
                queue.anchor.observe(frame: start, hostTime: host)
            }
            wake.add(data: 1)
            return queue.stopped.load(ordering: .acquiring)
        }
        engine.attach(node)
        try connect(engine, node, to: engine.mainMixerNode, format: format)
    }
    func check() throws {
        try device.check(engine)
        guard try device.bufferFrames() == frames,
              engine.outputNode.outputFormat(forBus: 0).sampleRate == rate,
              engine.outputNode.outputFormat(forBus: 0).channelCount == channels else { throw AudioFailure("selected PCM output changed or disappeared") }
        try checkRender()
    }
    // Property observers own hardware revalidation. Audio demand must not issue
    // synchronous device-property queries while its next block is due.
    func checkRender() throws {
        if state == .playing && !engine.isRunning { throw AudioFailure("PCM output engine stopped") }
        if let failure = renderFailure() { throw failure }
    }
    var faultKind: String {
        switch ring.fault.load(ordering: .acquiring) {
        case 0: return "none"
        case 1: return "underrun"
        case 2: return "render-format"
        default: return "unknown"
        }
    }
    func renderFailure() -> AudioFailure? {
        switch ring.fault.load(ordering: .acquiring) {
        case 0: return nil
        case 1: return AudioFailure("PCM output underrun: \(ring.missing.load(ordering: .acquiring)) missing frames")
        case 2: return AudioFailure("PCM output render format failure")
        default: return AudioFailure("PCM output has an invalid render fault")
        }
    }
    func start() throws {
        try check()
        notifications.setEventHandler { [weak self] in
            guard let self, self.state != .stopped else { return }
            do { try self.checkRender(); try self.publishClock(); try self.request() } catch { self.finish(error) }
        }
        try listeners.observe(device) { [weak self] in
            guard let self, self.state != .stopped else { return }
            do { try self.check() } catch { self.finish(error) }
        }
        configuration = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, self.state != .stopped else { return }
            do { try self.check() } catch { self.finish(error) }
        }
        signals = onStopSignals { [weak self] in self?.finish(AudioFailure("PCM output interrupted")) }
        try emit(["kind": "ready", "schemaVersion": 3, "device": ["id": device.uid, "name": device.name],
                  "sampleRate": rate, "blockFrames": frames, "prefillFrames": frames * 2])
        try request()
    }
    func publishClock() throws {
        guard playingReported, !clockReported, let anchor = ring.anchor.snapshot else { return }
        try emit(["kind": "clock", "schemaVersion": 1, "device": ["id": device.uid, "name": device.name],
                  "sampleRate": rate, "clock": clock.json,
                  "anchor": ["frame": String(anchor.frame), "hostTime": String(anchor.hostTime)]])
        clockReported = true
    }
    func request() throws {
        guard state != .stopped, pending == nil, ring.available <= UInt64(frames) else { return }
        guard requested < UInt64.max else { throw AudioFailure("PCM request identity exhausted") }
        requested += 1; pending = (requested, DispatchTime.now().uptimeNanoseconds)
        try emit(["kind": "need", "id": String(requested), "frames": frames,
                  "startFrame": String(ring.written.load(ordering: .acquiring))])
    }
    func receive(_ line: String) {
        guard state != .stopped else { return }
        do {
            try checkRender()
            switch try JSONDecoder().decode(PcmCommand.self, from: Data(line.utf8)) {
            case .stop: finish(); return
            case .block(let id, let data):
                guard let demand = pending, demand.id == id, data.count == Int(frames) * 2 * 4 else { throw AudioFailure("unexpected PCM block identity/size") }
                let samples = data.withUnsafeBytes { bytes in
                    stride(from: 0, to: data.count, by: 4).map { offset in
                        Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                    }
                }
                try ring.append(samples); pending = nil
                lastResponseNanoseconds = DispatchTime.now().uptimeNanoseconds - demand.requestedAt
                maxResponseNanoseconds = max(maxResponseNanoseconds, lastResponseNanoseconds)
                completedBlocks += 1
                if state == .playing {
                    playingBlocks += 1
                    maxPlayingResponseNanoseconds = max(maxPlayingResponseNanoseconds, lastResponseNanoseconds)
                }
                if state == .prepared && ring.available == UInt64(frames) * 2 {
                    state = .playing
                    engine.prepare(); try engine.start(); try check()
                    try emit(["kind": "playing"])
                    playingReported = true
                    try publishClock()
                }
                try request()
            }
        } catch { finish(error) }
    }
    func finish(_ failure: Error? = nil) {
        guard state != .stopped else { return }
        state = .stopped; ring.stopped.store(true, ordering: .releasing)
        engine.stop()
        var error = failure ?? renderFailure()
        // Stop may be queued ahead of the callback wake. Retire the engine,
        // then retain any actual anchor it published before cancelling wakes.
        do { try publishClock() } catch let clockError { if error == nil { error = clockError } }
        // Retire audio before the final device queries. A slow control-plane
        // read at explicit stop must not starve a still-running callback.
        if error == nil {
            do { try check() } catch let validationError { error = validationError }
        }
        if let configuration { NotificationCenter.default.removeObserver(configuration) }
        listeners.cancel()
        for s in signals { s.cancel() }
        notifications.cancel()
        do {
            if let error { try emit(["kind": "error", "message": String(describing: error)]) }
            try emit(["kind": "stopped", "success": error == nil,
                      "fault": faultKind, "faultFrames": String(ring.faultFrames.load(ordering: .acquiring)),
                      "admittedFrames": String(ring.written.load(ordering: .acquiring)),
                      "renderedFrames": String(ring.read.load(ordering: .acquiring)),
                      "discardedFrames": String(ring.available),
                      "underrunFrames": String(ring.missing.load(ordering: .acquiring)),
                      "demand": ["completedBlocks": String(completedBlocks),
                                 "playingBlocks": String(playingBlocks),
                                 "maxPlayingResponseNanoseconds": String(maxPlayingResponseNanoseconds),
                                 "lastResponseNanoseconds": String(lastResponseNanoseconds),
                                 "maxResponseNanoseconds": String(maxResponseNanoseconds),
                                 "pendingNanoseconds": pending.map { String(DispatchTime.now().uptimeNanoseconds - $0.requestedAt) as Any } ?? NSNull()]])
            exit(error == nil ? 0 : 1)
        } catch { exit(1) }
    }
}

@main private struct PcmMain {
    static func main() {
        _ = signal(SIGPIPE, SIG_IGN)
        if reportRuntimeIfRequested("music-pcm-output") { return }
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            guard args.isEmpty || (args.count == 2 && args[0] == "--output" && !args[1].isEmpty) else { throw AudioFailure("usage: music-pcm-output [--output UID]") }
            if #available(macOS 15.0, *) {
                let output = try PcmOutput(output: args.isEmpty ? nil : args[1])
                do { try output.start() } catch { output.finish(error) }
                readCommands { output.receive($0) } end: { output.finish(AudioFailure("PCM input closed without stop")) }
                withExtendedLifetime(output) { RunLoop.main.run() }
            } else { throw AudioFailure("PCM output requires macOS 15 or newer") }
        } catch {
            try? emit(["kind": "error", "message": String(describing: error)])
            exit(1)
        }
    }
}
