import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

// The macOS calls of the recorder: its devices, stream formats and the route
// from the selected input to the recording and to a monitoring output.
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

func recordingFile(_ url: URL, format: AVAudioFormat) throws -> AVAudioFile {
    try AVAudioFile(forWriting: url,
        settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                   AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: 32,
                   AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false],
        commonFormat: .pcmFormatFloat32, interleaved: false)
}

final class CaptureRoute {
    let input: AudioDevice, output: AudioDevice?
    private(set) var format: AVAudioFormat?
    private let engine = AVAudioEngine(), listeners = DeviceListeners()
    private var configurationObserver: NSObjectProtocol?
    private var tapInstalled = false
    private var aggregate: AudioObjectID = 0
    private var routeDevice: AudioObjectID { aggregate == 0 ? input.object : aggregate }
    func monitorTiming() throws -> MonitorTiming {
        let input = engine.inputNode.presentationLatency, output = engine.outputNode.presentationLatency
        guard input.isFinite, input >= 0, output.isFinite, output >= 0 else {
            throw AudioFailure("invalid presentation latency on the selected monitoring route")
        }
        return .presentation(input: input, output: output)
    }
    init(input: AudioDevice, output: AudioDevice?) { self.input = input; self.output = output }

    // Selects the devices and returns the format of the recorded blocks.
    func open() throws -> AVAudioFormat {
        let node = engine.inputNode
        guard try withIOUnit(node, { $0 != nil }) else { throw AudioFailure("audio input unit is unavailable") }
        if let output, output.object != input.object {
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
        if output != nil { try setDevice(routeDevice, of: engine.outputNode) }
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
        if let output {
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
        return captureFormat
    }
    // Blocks of about `frames` frames, on an audio thread.
    func record(frames: AVAudioFrameCount, _ receive: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) throws {
        guard let format else { throw AudioFailure("the recording route is not open") }
        try installTap(on: engine.inputNode, frames: frames, format: format, receive)
        tapInstalled = true
    }
    // `changed` asks for a `check`; `lost` says why the input is gone.
    func observe(changed: @escaping () -> Void, lost: @escaping (Error) -> Void) throws {
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in changed() }
        let alive = address(kAudioDevicePropertyDeviceIsAlive)
        try listeners.observe(input.object, alive) { [weak self] in
            do { try self?.checkInput() } catch { lost(error) }
        }
        if let output { try listeners.observe(output.object, alive, changed) }
        try checkInput()
    }
    func start() throws { try engine.start() }
    private func checkInput() throws {
        guard try deviceNumber(input.object, kAudioDevicePropertyDeviceIsAlive) != 0 else {
            throw AudioFailure("selected input device is no longer alive")
        }
        guard try deviceString(input.object, kAudioDevicePropertyDeviceUID) == input.uid else {
            throw AudioFailure("selected input device identity changed")
        }
    }

    // The selected devices still play and record through this route.
    func check() throws {
        try checkInput()
        guard engine.isRunning else { throw AudioFailure("audio engine stopped during recording") }
        let node = engine.inputNode
        guard try withIOUnit(node, { $0 != nil }), deviceID(of: node) == routeDevice else {
            throw AudioFailure("audio engine changed the selected input device")
        }
        if let output {
            guard try deviceNumber(output.object, kAudioDevicePropertyDeviceIsAlive) != 0, deviceID(of: engine.outputNode) == routeDevice else {
                throw AudioFailure("selected monitoring output is unavailable or changed")
            }
            guard try deviceString(output.object, kAudioDevicePropertyDeviceUID) == output.uid else {
                throw AudioFailure("selected monitoring output identity changed")
            }
        }
        if aggregate != 0, let output {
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
              hardware.channelCount == (aggregate == 0 ? input.inputs : input.inputs + (output?.inputs ?? 0)) else {
            throw AudioFailure("selected audio input sample rate or channel count changed")
        }
    }

    // No block arrives after this returns, except one already under way.
    func stop() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        listeners.cancel()
        engine.stop()
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
    }
    // Releases the private device, once no block is under way.
    func close() throws {
        guard aggregate != 0 else { return }
        try audioChecked(AudioHardwareDestroyAggregateDevice(aggregate), "destroy private input/output route")
        aggregate = 0
    }
}
