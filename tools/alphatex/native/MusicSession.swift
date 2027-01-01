// CoreAudio and CoreMIDI share the mach host clock. Keep the original clock
// observations beside every audio block and UMP packet; do not infer musical
// timing from the UI timer or callback delivery time.
import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif

// CoreAudio reports presentation latency. ALSA exposes the negotiated PCM
// geometry here, which cannot establish a latency for either device.
enum MonitorTiming {
    case presentation(input: Double, output: Double)
    case buffers(inputPeriodFrames: Int, outputBufferFrames: Int, outputSampleRate: Double)

    var fields: [String: Any] {
        switch self {
        case let .presentation(input, output):
            return ["latency": ["kind": "device-reported", "source": "coreaudio",
                                "inputSeconds": input, "outputSeconds": output]]
        case let .buffers(period, buffer, rate):
            return ["buffers": ["kind": "alsa", "inputPeriodFrames": period,
                                "outputBufferFrames": buffer, "outputSampleRate": rate]]
        }
    }
}

struct RecordedSource {
    let source: MidiSource
    let name: String
    var json: [String: Any] { ["id": String(source.uid), "name": name] }
}

func midiSources() throws -> [RecordedSource] {
    try MidiDriver.endpoints(.source).map { endpoint in
        RecordedSource(source: MidiSource(endpoint: endpoint, uid: try MidiDriver.state(endpoint).uid), name: try MidiDriver.name(endpoint))
    }
}

// File handles and JSON encoding belong exclusively to the writer queue.
// A bounded pool prevents a slow disk from growing the capture queue forever.
// Saturation is an explicit failed recording, never a silently dropped block.
final class Capture {
    let directory: URL?
    let route: CaptureRoute
    let sources: [RecordedSource]
    let hostClock: HostClock
    let writer = DispatchQueue(label: "masc.music.writer")
    let state = NSLock()
    let callbacks = DispatchGroup()
    var accepting = false
    var stopping = false
    var finished = false
    var createdDirectory = false
    var monitoringSnapshot: [String: Any] = ["state": "off"]
    var firstFailure: String?
    var audio: AVAudioFile?
    var midi: FileHandle?
    var blocks: FileHandle?
    var frames: UInt64 = 0
    var midiPackets: UInt64 = 0
    var requestedHost: UInt64 = 0
    var firstAudioHost: UInt64?
    var midiInput: MidiInputPort?
    var signalSources: [DispatchSourceSignal] = []
    var pool: [AVAudioPCMBuffer] = []
    var poolIndex = 0 // one audio-tap producer
    var nextAudioSample: AVAudioFramePosition? // same producer; reset only with a new Capture
    var slots: DispatchSemaphore?
    let midiSlots = DispatchSemaphore(value: 1024)

    init(directory: URL?, input: AudioDevice, sources: [RecordedSource], monitorOutput: AudioDevice? = nil) throws {
        self.directory = directory; self.sources = sources; route = CaptureRoute(input: input, output: monitorOutput)
        guard let clock = HostClock() else { throw AudioFailure("recording host clock is unavailable") }
        hostClock = clock
    }

    // Enter under the same lock that closes admission. Teardown must wait for
    // admitted producers to enqueue their final write before draining writer.
    func beginCallback() -> Bool {
        state.lock(); defer { state.unlock() }
        guard accepting else { return false }
        callbacks.enter()
        return true
    }

    func fail(_ message: String) {
        state.lock()
        guard !finished else { state.unlock(); return }
        if firstFailure == nil { firstFailure = message }
        accepting = false
        state.unlock()
        DispatchQueue.main.async { self.stop() }
    }

    func publish(_ value: [String: Any]) {
        do { try emit(value) }
        catch { fail("capture event output failed: \(error)") }
    }

    func interrupted(_ message: String) {
        state.lock()
        // Notifications already queued when observers are removed must not
        // turn an operator's ordinary stop into a hardware failure.
        guard !stopping && !finished else { state.unlock(); return }
        if firstFailure == nil { firstFailure = message }
        accepting = false
        state.unlock()
        DispatchQueue.main.async { self.stop() }
    }

    func validateConfigurationChange() {
        // Graph setup can notify synchronously from engine.start(). Validate
        // its resulting state on the lifecycle queue after start returns;
        // a notification alone does not establish that capture was interrupted.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.state.lock()
            let active = !self.stopping && !self.finished
            self.state.unlock()
            guard active else { return }
            do { try self.route.check() }
            catch { self.interrupted("audio engine configuration interrupted recording: \(error)") }
        }
    }

    func checkMidiSources() throws {
        for recorded in sources { try recorded.source.check() }
    }

    func handle(_ name: String) throws -> FileHandle {
        guard let directory else { throw AudioFailure("monitor-only session cannot create recording files") }
        let url = directory.appendingPathComponent(name)
        guard FileManager.default.createFile(atPath: url.path, contents: nil,
                                            attributes: [.posixPermissions: 0o600]) else {
            throw AudioFailure("cannot create \(name)")
        }
        return try FileHandle(forWritingTo: url)
    }

    func start() throws {
        guard Thread.isMainThread else { throw AudioFailure("recording lifecycle must start on the main thread") }
        do { try startResources() }
        catch {
            state.lock()
            if firstFailure == nil { firstFailure = "cannot start recording: \(error)" }
            state.unlock()
            // The caller reports the start error. Finalize only resources we
            // own, including a failed manifest for a directory we created.
            stop(exitProcess: false)
            throw error
        }
    }

    private func startResources() throws {
        if let directory {
            guard !FileManager.default.fileExists(atPath: directory.path) else {
                throw AudioFailure("session directory already exists; recordings are never overwritten")
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                   attributes: [.posixPermissions: 0o700])
            createdDirectory = true
            midi = try handle("midi.ump.jsonl")
            blocks = try handle("audio-blocks.jsonl")
        }
        let captureFormat = try route.open()
        guard captureFormat.sampleRate.isFinite, captureFormat.sampleRate > 0, captureFormat.channelCount > 0 else {
            throw AudioFailure("selected input has no usable format")
        }
        if let directory {
            audio = try recordingFile(directory.appendingPathComponent("audio.wav"), format: captureFormat)
            // AVAudioNode.h documents tap buffers in the 100..400 ms range.
            // A tap groups multiple audio-unit render slices; MaximumFramesPerSlice
            // is therefore not the capacity of a tap buffer.
            let maxFrames = AVAudioFrameCount(ceil(captureFormat.sampleRate * 0.4))
            let requestedFrames = AVAudioFrameCount(ceil(captureFormat.sampleRate * 0.1))
            // One second of the device's maximum-size blocks is an explicit disk
            // writer buffer, not a recording-duration or product-behavior limit.
            let capacity = max(2, Int(ceil(captureFormat.sampleRate / Double(maxFrames))))
            slots = DispatchSemaphore(value: capacity)
            pool = try (0..<capacity).map { _ in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: captureFormat, frameCapacity: maxFrames) else {
                    throw AudioFailure("cannot allocate audio capture buffer")
                }
                return buffer
            }
            try route.record(frames: requestedFrames) { [weak self] buffer, time in self?.acceptAudio(buffer, time) }
        }
        try route.observe(changed: { [weak self] in self?.validateConfigurationChange() },
                          lost: { [weak self] in self?.interrupted("selected audio input became unavailable: \($0)") })
        requestedHost = HostClock.now()
        if !sources.isEmpty {
            let input = try MidiInputPort(name: "MASC music recording", changed: { [weak self] in
                guard let self else { return }
                do { try self.checkMidiSources() }
                catch { self.interrupted("selected MIDI input became unavailable: \(error)") }
            }, failed: { [weak self] in self?.fail("MIDI input failed: \($0)") }, receive: { [weak self] in self?.acceptMidi($0) })
            midiInput = input
            for recorded in sources { try input.connect(recorded.source.endpoint) }
            try checkMidiSources()
        }
        // Publish the common clock before admission opens. Callbacks can run
        // inside engine.start(), and must never overtake this session header.
        writer.sync {
            if let directory {
                publish(["kind": "recording", "directory": directory.path, "sampleRate": captureFormat.sampleRate,
                  "channels": captureFormat.channelCount, "input": route.input.json, "midiSources": sources.map(\.json),
                  "clock": hostClock.json.merging(["requestedStart": String(requestedHost)]) { _, new in new }])
            }
        }
        state.lock()
        let failure = firstFailure
        if failure == nil { accepting = true }
        state.unlock()
        if let failure { throw AudioFailure(failure) }
        try route.start()
        try route.check()
        state.lock(); let startFailure = firstFailure; state.unlock()
        if let startFailure { throw AudioFailure(startFailure) }
        if let output = route.output {
            var info = try route.monitorTiming().fields
            info["state"] = "active"
            info["input"] = route.input.json
            info["output"] = output.json
            info["sampleRate"] = captureFormat.sampleRate
            info["channels"] = captureFormat.channelCount
            monitoringSnapshot = info
            publish(["kind": "monitoring", "monitoring": info])
        }
    }

    func acceptAudio(_ incoming: AVAudioPCMBuffer, _ time: AVAudioTime) {
        guard beginCallback() else { return }
        defer { callbacks.leave() }
        guard let slots else { fail("audio capture buffers are unavailable"); return }
        guard time.isHostTimeValid, time.isSampleTimeValid else { fail("audio block has no hardware clock timestamp"); return }
        if let expected = nextAudioSample, expected != time.sampleTime {
            fail("audio device sample timeline is discontinuous: expected \(expected), received \(time.sampleTime)")
            return
        }
        let (nextSample, overflow) = time.sampleTime.addingReportingOverflow(AVAudioFramePosition(incoming.frameLength))
        guard !overflow else { fail("audio device sample timeline overflowed"); return }
        guard slots.wait(timeout: .now()) == .success else { fail("audio writer overrun; recording stopped without hiding lost input"); return }
        let buffer = pool[poolIndex]; poolIndex = (poolIndex + 1) % pool.count
        guard incoming.format.sampleRate == buffer.format.sampleRate,
              incoming.format.channelCount == buffer.format.channelCount,
              incoming.format.commonFormat == .pcmFormatFloat32,
              !incoming.format.isInterleaved,
              incoming.frameLength <= buffer.frameCapacity,
              let from = incoming.floatChannelData, let to = buffer.floatChannelData else {
            slots.signal(); fail("audio input format changed or exceeded its capture-buffer capacity"); return
        }
        nextAudioSample = nextSample
        buffer.frameLength = incoming.frameLength
        for channel in 0..<Int(incoming.format.channelCount) {
            memcpy(to[channel], from[channel], Int(incoming.frameLength) * MemoryLayout<Float>.size)
        }
        let host = time.hostTime, sample = time.sampleTime
        writer.async {
            defer { slots.signal() }
            do {
                try self.audio?.write(from: buffer)
                guard let samples = buffer.floatChannelData else { throw AudioFailure("recorded audio has no Float32 samples") }
                let count = Int(buffer.frameLength)
                let peaks = (0..<Int(buffer.format.channelCount)).map { channel -> [Float] in
                    var low: Float = 0, high: Float = 0
                    for index in 0..<count {
                        let value = samples[channel][index]
                        low = min(low, value); high = max(high, value)
                    }
                    return [low, high]
                }
                let row: [String: Any] = ["kind": "audio", "hostTime": String(host),
                    "deviceSampleTime": String(sample), "frameOffset": String(self.frames),
                    "frameCount": count, "peaks": peaks]
                try self.blocks?.write(contentsOf: encoded(row))
                self.firstAudioHost = self.firstAudioHost ?? host
                self.frames += UInt64(count)
                self.publish(row)
            } catch { self.fail("audio write failed: \(error)") }
        }
    }

    func acceptMidi(_ delivery: MidiDelivery) {
        guard beginCallback() else { return }
        defer { callbacks.leave() }
        guard let endpoint = delivery.source else { fail("MIDI callback has no selected source identity"); return }
        guard let recorded = sources.first(where: { $0.source.endpoint == endpoint }) else { return }
        guard let wire = delivery.wire else { fail("MIDI input arrived in an unknown protocol"); return }
        for packet in delivery.packets {
            guard midiSlots.wait(timeout: .now()) == .success else { fail("MIDI writer overrun; recording stopped without hiding lost input"); return }
            let row: [String: Any] = ["kind": "midi", "source": String(recorded.source.uid),
                "protocol": wire.rawValue, "hostTime": String(packet.host == 0 ? HostClock.now() : packet.host),
                "timestampOrigin": packet.host == 0 ? "received" : "packet", "words": packet.words]
            writer.async {
                defer { self.midiSlots.signal() }
                do {
                    try self.midi?.write(contentsOf: encoded(row))
                    self.midiPackets += 1
                    self.publish(row)
                } catch { self.fail("MIDI write failed: \(error)") }
            }
        }
    }

    func stop(exitProcess: Bool = true) {
        // Audio/MIDI callbacks and writer failures only schedule this method.
        // Never drain a queue from itself or exit from inside a writer block.
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.stop(exitProcess: exitProcess) }
            return
        }
        state.lock()
        if stopping || finished { state.unlock(); return }
        let wasAccepting = accepting
        stopping = true
        state.unlock()
        if wasAccepting {
            // A pending main-queue device notification must not let an
            // operator stop publish an already interrupted capture as success.
            do { try route.check(); try checkMidiSources() }
            catch { fail("capture device became unavailable: \(error)") }
        }
        // Until it has stopped, the route hands over sound it has recorded.
        route.stop()
        state.lock(); accepting = false; state.unlock()
        try? midiInput?.close(); midiInput = nil
        callbacks.wait()
        do { try route.close() } catch { fail("monitor route cleanup failed: \(error)") }
        writer.sync {
            audio = nil // finalize the WAVE container before publishing its manifest
            for handle in [midi, blocks] {
                do { try handle?.synchronize() }
                catch { self.fail("cannot synchronize recording data: \(error)") }
                do { try handle?.close() }
                catch { self.fail("cannot close recording data: \(error)") }
            }
            midi = nil; blocks = nil
            guard createdDirectory, let directory else {
                state.lock(); let failure = firstFailure; state.unlock()
                do { try emit(["kind": "stopped", "session": ["state": failure == nil ? "monitored" : "failed",
                                  "failure": failure as Any? ?? NSNull()]]) }
                catch { self.fail("monitor event output failed: \(error)") }
                return
            }
            do {
                state.lock(); let failure = firstFailure; state.unlock()
                var manifest: [String: Any] = ["schemaVersion": 1, "state": failure == nil ? "recorded" : "failed",
                    "failure": failure as Any? ?? NSNull(), "clock": hostClock.json.merging(["requestedStart": String(requestedHost),
                        "firstAudioHostTime": firstAudioHost.map(String.init) as Any? ?? NSNull()]) { _, new in new },
                    "audioFrames": String(frames), "midiPacketCount": String(midiPackets),
                    "audio": "audio.wav", "audioBlocks": "audio-blocks.jsonl", "midi": "midi.ump.jsonl",
                    "input": route.input.json, "midiSources": sources.map(\.json), "monitoring": monitoringSnapshot]
                // Opening can fail after creating the directory. A failed
                // manifest records the cause without inventing an input format.
                if let format = route.format {
                    manifest["sampleRate"] = format.sampleRate
                    manifest["channels"] = format.channelCount
                }
                try encoded(manifest).write(to: directory.appendingPathComponent("session.json"), options: [.atomic])
                do { try emit(["kind": "stopped", "directory": directory.path, "session": manifest]) }
                catch {
                    self.fail("capture event output failed: \(error)")
                    state.lock(); let failure = firstFailure; state.unlock()
                    manifest["state"] = "failed"
                    manifest["failure"] = failure as Any? ?? NSNull()
                    // Do not recursively publish another event to the same
                    // broken pipe. Preserve failure even if this was the first
                    // output error, during the final acknowledgement itself.
                    try encoded(manifest).write(to: directory.appendingPathComponent("session.json"), options: [.atomic])
                }
            } catch {
                self.fail("cannot finalize recording manifest: \(error)")
                try? emit(["kind": "error", "message": "cannot finalize recording: \(error)"])
            }
        }
        state.lock(); finished = true; let failed = firstFailure != nil; state.unlock()
        if exitProcess { exit(failed ? 1 : 0) }
    }
}

func option(_ name: String) -> String? {
    guard let index = CommandLine.arguments.firstIndex(of: name), index + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[index + 1]
}

#if !MUSIC_INPUT_LIBRARY
@main enum MusicInputMain {
static func main() {
// A parent can close its event pipe while recording still owns files. The
// write then throws, and Capture finalizes a failed session.
_ = signal(SIGPIPE, SIG_IGN)
if reportRuntimeIfRequested("music-native") { return }
do {
    switch CommandLine.arguments.dropFirst().first {
    case "devices":
        try emit(["kind": "devices", "audio": try audioDevices().map(\.json), "midi": try midiSources().map(\.json)])
    case "audio-devices":
        try emit(["kind": "devices", "audio": try audioDevices().map(\.json), "midi": []])
    case "record", "monitor":
        let recording = CommandLine.arguments[1] == "record"
        guard let uid = option("--input"), !recording || option("--directory") != nil else {
            throw AudioFailure("record requires --input UID and --directory NEW_PATH; monitor requires --input UID and --monitor-output UID")
        }
        let selectedOutput: AudioDevice?
        if let output = option("--monitor-output") {
            guard let found = try audioDevices().first(where: { $0.uid == output && $0.outputs > 0 }) else {
                throw AudioFailure("selected monitoring output is unavailable")
            }
            selectedOutput = found
        } else { selectedOutput = nil }
        guard recording || selectedOutput != nil else { throw AudioFailure("monitor requires --monitor-output UID") }
        guard let input = try audioDevices().first(where: { $0.uid == uid && $0.inputs > 0 }) else {
            throw AudioFailure("selected input device is unavailable")
        }
        let midiSelection = recording ? (option("--midi") ?? "all") : "none"
        let available = midiSelection == "none" ? [] : try midiSources()
        let selected: [RecordedSource]
        switch midiSelection {
        case "none": selected = []
        case "all": selected = available
        default:
            selected = available.filter { String($0.source.uid) == midiSelection }
            if selected.isEmpty { throw AudioFailure("selected MIDI input is unavailable") }
        }
        let capture = try Capture(directory: recording ? option("--directory").map { URL(fileURLWithPath: $0) } : nil,
                              input: input, sources: selected, monitorOutput: selectedOutput)
        capture.signalSources = onStopSignals { capture.stop() }
        try capture.start()
        readCommands { if $0 == "stop" { capture.stop() } } end: { capture.stop() }
        RunLoop.main.run()
    default:
        throw AudioFailure("usage: masc-music-native devices | audio-devices | record --input UID --directory NEW_PATH [--midi all|none|UID] [--monitor-output UID] | monitor --input UID --monitor-output UID")
    }
} catch {
    try? emit(["kind": "error", "message": String(describing: error)])
    exit(1)
}

}
}
#endif
