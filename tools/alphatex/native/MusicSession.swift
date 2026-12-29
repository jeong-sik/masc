// CoreAudio and CoreMIDI share the mach host clock. Keep the original clock
// observations beside every audio block and UMP packet; do not infer musical
// timing from the UI timer or callback delivery time.
import Foundation
import AVFoundation
import AudioToolbox
import CoreAudio

struct AudioDevice {
    let object: AudioObjectID
    let uid: String
    let name: String
    let inputs: Int
    let outputs: Int
    var json: [String: Any] { ["id": uid, "name": name, "inputs": inputs, "outputs": outputs] }
}

func audioDevices() throws -> [AudioDevice] {
    try audioObjects().map { id in
        AudioDevice(object: id, uid: try deviceString(id, kAudioDevicePropertyDeviceUID),
                    name: try deviceString(id, kAudioObjectPropertyName),
                    inputs: try deviceChannels(id, kAudioObjectPropertyScopeInput),
                    outputs: try deviceChannels(id, kAudioObjectPropertyScopeOutput))
    }
}

// AVAudioFormat.h: the channel-count initializers return nil above two
// channels, so a wider stream carries a DiscreteInOrder layout. The mixer
// copies discrete channel N to output channel N, but renders a discrete
// source into an unlabelled mono/stereo output as silence. A monitor output
// fed by a wider input is therefore discrete as well.
let unlabelledChannelLimit = 2

func floatStreamFormat(sampleRate: Double, channels: Int, discrete: Bool) -> AVAudioFormat? {
    guard discrete else {
        return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                             channels: AVAudioChannelCount(channels), interleaved: false)
    }
    // DiscreteInOrder keeps its channel count in the low 16 bits of the tag.
    guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | AudioChannelLayoutTag(channels)),
          layout.channelCount == AVAudioChannelCount(channels) else {
        return nil
    }
    return AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, interleaved: false, channelLayout: layout)
}

func captureStreamFormat(sampleRate: Double, inputs: Int) -> AVAudioFormat? {
    floatStreamFormat(sampleRate: sampleRate, channels: inputs, discrete: inputs > unlabelledChannelLimit)
}

func monitorStreamFormat(sampleRate: Double, inputs: Int, outputs: Int) -> AVAudioFormat? {
    floatStreamFormat(sampleRate: sampleRate, channels: outputs,
                      discrete: inputs > unlabelledChannelLimit || outputs > unlabelledChannelLimit)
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
    let monitorOutput: AudioDevice?
    let input: AudioDevice
    let sources: [RecordedSource]
    let hostClock: HostClock
    let engine = AVAudioEngine()
    let writer = DispatchQueue(label: "masc.music.writer")
    let state = NSLock()
    let callbacks = DispatchGroup()
    var accepting = false
    var stopping = false
    var finished = false
    var createdDirectory = false
    var tapInstalled = false
    var configurationObserver: NSObjectProtocol?
    let listeners = DeviceListeners()
    var aggregate: AudioObjectID = 0
    var routeDevice: AudioObjectID { aggregate == 0 ? input.object : aggregate }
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
    var format: AVAudioFormat?
    var pool: [AVAudioPCMBuffer] = []
    var poolIndex = 0 // one audio-tap producer
    var nextAudioSample: AVAudioFramePosition? // same producer; reset only with a new Capture
    var slots: DispatchSemaphore?
    let midiSlots = DispatchSemaphore(value: 1024)

    init(directory: URL?, input: AudioDevice, sources: [RecordedSource], monitorOutput: AudioDevice? = nil) throws {
        self.directory = directory; self.input = input; self.sources = sources; self.monitorOutput = monitorOutput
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

    func checkInputAlive() throws {
        guard try deviceNumber(input.object, kAudioDevicePropertyDeviceIsAlive) != 0 else {
            throw AudioFailure("selected input device is no longer alive")
        }
        guard try deviceString(input.object, kAudioDevicePropertyDeviceUID) == input.uid else {
            throw AudioFailure("selected input device identity changed")
        }
    }

    func checkInputConfiguration() throws {
        try checkInputAlive()
        guard engine.isRunning else { throw AudioFailure("audio engine stopped during recording") }
        let node = engine.inputNode
        guard try withIOUnit(node, { $0 != nil }), deviceID(of: node) == routeDevice else {
            throw AudioFailure("audio engine changed the selected input device")
        }
        if let output = monitorOutput {
            guard try deviceNumber(output.object, kAudioDevicePropertyDeviceIsAlive) != 0, deviceID(of: engine.outputNode) == routeDevice else {
                throw AudioFailure("selected monitoring output is unavailable or changed")
            }
            guard try deviceString(output.object, kAudioDevicePropertyDeviceUID) == output.uid else {
                throw AudioFailure("selected monitoring output identity changed")
            }
        }
        if aggregate != 0, let output = monitorOutput {
            try withIOUnit(node) { unit in
                guard let unit else { return }
                for (bus, expected) in [(UInt32(1), (0..<input.inputs).map(Int32.init)),
                                        (UInt32(0), [Int32](repeating: -1, count: input.outputs) + (0..<output.outputs).map(Int32.init))] {
                    var size: UInt32 = 0
                    try audioChecked(AudioUnitGetPropertyInfo(unit, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, bus, &size, nil), "read monitor channel map size")
                    guard Int(size) == expected.count * MemoryLayout<Int32>.size else { throw AudioFailure("monitor channel map size changed") }
                    var actual = [Int32](repeating: -1, count: expected.count)
                    try audioChecked(AudioUnitGetProperty(unit, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, bus, &actual, &size), "read monitor channel map")
                    guard actual == expected else { throw AudioFailure("monitor channel map changed") }
                }
            }
        }
        let hardware = node.inputFormat(forBus: 0)
        guard let format, hardware.sampleRate == format.sampleRate,
              hardware.channelCount == (aggregate == 0 ? input.inputs : input.inputs + (monitorOutput?.inputs ?? 0)) else {
            throw AudioFailure("selected audio input sample rate or channel count changed")
        }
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
            do { try self.checkInputConfiguration() }
            catch { self.interrupted("audio engine configuration interrupted recording: \(error)") }
        }
    }

    func monitorInput() throws {
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
                self?.validateConfigurationChange()
            }
        let alive = address(kAudioDevicePropertyDeviceIsAlive)
        try listeners.observe(input.object, alive) { [weak self] in
            guard let self else { return }
            do { try self.checkInputAlive() }
            catch { self.interrupted("selected audio input became unavailable: \(error)") }
        }
        if let output = monitorOutput {
            try listeners.observe(output.object, alive) { [weak self] in self?.validateConfigurationChange() }
        }
        try checkInputAlive()
    }

    var monitoring: [String: Any] {
        guard let output = monitorOutput else { return ["state": "off"] }
        return ["state": "active", "input": input.json, "output": output.json,
                "sampleRate": format?.sampleRate ?? 0, "channels": format?.channelCount ?? 0,
                "latency": ["kind": "device-reported", "inputSeconds": engine.inputNode.presentationLatency,
                            "outputSeconds": engine.outputNode.presentationLatency]]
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
        let node = engine.inputNode
        guard try withIOUnit(node, { $0 != nil }) else { throw AudioFailure("audio input unit is unavailable") }
        if let output = monitorOutput, output.object != input.object {
            // AVAudioEngine has one I/O unit. Two selected devices require a
            // private aggregate; neither system default nor peer channels change.
            let description: [String: Any] = [
                kAudioAggregateDeviceNameKey: "MASC input monitoring",
                kAudioAggregateDeviceUIDKey: "masc-input-" + UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: 1,
                kAudioAggregateDeviceMainSubDeviceKey: output.uid,
                kAudioAggregateDeviceSubDeviceListKey: [
                    [kAudioSubDeviceUIDKey: input.uid, kAudioSubDeviceDriftCompensationKey: 1],
                    [kAudioSubDeviceUIDKey: output.uid]]]
            try audioChecked(AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate), "create private input/output route")
        }
        if monitorOutput != nil { try setDevice(routeDevice, of: engine.outputNode) }
        try setDevice(routeDevice, of: node)
        guard deviceID(of: node) == routeDevice else {
            throw AudioFailure("audio engine did not select the requested input device")
        }
        let hardware = node.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              let captureFormat = captureStreamFormat(sampleRate: hardware.sampleRate, inputs: input.inputs) else {
            throw AudioFailure("input device has no usable audio stream")
        }
        format = captureFormat
        if let output = monitorOutput {
            guard deviceID(of: engine.outputNode) == routeDevice else {
                throw AudioFailure("audio engine did not select the requested monitoring output")
            }
            try connect(engine, node, to: engine.mainMixerNode, format: captureFormat)
            guard let outputFormat = monitorStreamFormat(sampleRate: hardware.sampleRate,
                                                         inputs: input.inputs, outputs: output.outputs) else {
                throw AudioFailure("monitor output has no usable audio stream")
            }
            try connect(engine, engine.mainMixerNode, to: engine.outputNode, format: outputFormat)
            if aggregate != 0 {
                try withIOUnit(node) { unit in
                    guard let unit else { throw AudioFailure("monitor I/O unit is unavailable") }
                    var inputMap = (0..<input.inputs).map(Int32.init)
                    try audioChecked(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 1,
                        &inputMap, UInt32(inputMap.count * MemoryLayout<Int32>.size)), "select aggregate input channels")
                    var outputMap = [Int32](repeating: -1, count: input.outputs) + (0..<output.outputs).map(Int32.init)
                    try audioChecked(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 0,
                        &outputMap, UInt32(outputMap.count * MemoryLayout<Int32>.size)), "select aggregate output channels")
                }
            }
        }
        if let directory {
            audio = try AVAudioFile(forWriting: directory.appendingPathComponent("audio.wav"),
                settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: captureFormat.sampleRate,
                           AVNumberOfChannelsKey: captureFormat.channelCount, AVLinearPCMBitDepthKey: 32,
                           AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false],
                commonFormat: .pcmFormatFloat32, interleaved: false)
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
            try installTap(on: node, frames: requestedFrames, format: captureFormat) { [weak self] buffer, time in
                self?.acceptAudio(buffer, time)
            }
            tapInstalled = true
        }
        try monitorInput()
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
                  "channels": captureFormat.channelCount, "input": input.json, "midiSources": sources.map(\.json),
                  "clock": hostClock.json.merging(["requestedStart": String(requestedHost)]) { _, new in new }])
            }
        }
        state.lock()
        let failure = firstFailure
        if failure == nil { accepting = true }
        state.unlock()
        if let failure { throw AudioFailure(failure) }
        try engine.start()
        try checkInputConfiguration()
        state.lock(); let startFailure = firstFailure; state.unlock()
        if let startFailure { throw AudioFailure(startFailure) }
        if monitorOutput != nil {
            monitoringSnapshot = monitoring
            publish(["kind": "monitoring", "monitoring": monitoringSnapshot])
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
                let count = Int(buffer.frameLength)
                let peaks = (0..<Int(buffer.format.channelCount)).map { channel -> [Float] in
                    var low: Float = 0, high: Float = 0
                    for index in 0..<count {
                        let value = to[channel][index]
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
        stopping = true; accepting = false
        state.unlock()
        if wasAccepting {
            // A pending main-queue device notification must not let an
            // operator stop publish an already interrupted capture as success.
            do { try checkInputConfiguration(); try checkMidiSources() }
            catch { fail("capture device became unavailable: \(error)") }
        }
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
            configurationObserver = nil
        }
        listeners.cancel()
        engine.stop()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        try? midiInput?.close(); midiInput = nil
        callbacks.wait()
        if aggregate != 0 {
            let owned = aggregate
            do {
                try audioChecked(AudioHardwareDestroyAggregateDevice(owned), "destroy private input/output route")
                aggregate = 0
            }
            catch { fail("monitor route cleanup failed: \(error)") }
        }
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
                    "sampleRate": format?.sampleRate ?? 0, "channels": format?.channelCount ?? 0,
                    "audioFrames": String(frames), "midiPacketCount": String(midiPackets),
                    "audio": "audio.wav", "audioBlocks": "audio-blocks.jsonl", "midi": "midi.ump.jsonl",
                    "input": input.json, "midiSources": sources.map(\.json), "monitoring": monitoringSnapshot]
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
