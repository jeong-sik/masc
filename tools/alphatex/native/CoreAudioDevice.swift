import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

// The macOS audio device calls the music programs share.
//
// macOS 27 puts a node's audio unit behind a borrowing closure and lets
// connecting, tapping and playing report failure. Each Mac compiles these
// sources at install. An SDK before macOS 27 (its AVFAudio module version is
// below 794) or an older running system keeps the earlier calls, which act on
// the same device and unit.
func deviceID(of node: AVAudioNode) -> AudioDeviceID {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { return node.withAUAudioUnit { $0.deviceID } }
    else { return node.auAudioUnit.deviceID }
#else
    return node.auAudioUnit.deviceID
#endif
}

func setDevice(_ device: AudioDeviceID, of node: AVAudioNode) throws {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { try node.withAUAudioUnit { try $0.setDeviceID(device) } }
    else { try node.auAudioUnit.setDeviceID(device) }
#else
    try node.auAudioUnit.setDeviceID(device)
#endif
}

func connect(_ engine: AVAudioEngine, _ source: AVAudioNode, to destination: AVAudioNode,
                     format: AVAudioFormat?) throws {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { try engine.connectNode(source, to: destination, format: format) }
    else { engine.connect(source, to: destination, format: format) }
#else
    engine.connect(source, to: destination, format: format)
#endif
}

func withIOUnit<R>(_ node: AVAudioIONode, _ body: (AudioUnit?) throws -> R) throws -> R {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { return try node.withAudioUnit { unit throws -> R in try body(copy unit) } }
    else { return try body(node.audioUnit) }
#else
    return try body(node.audioUnit)
#endif
}

// Not private: test-music-session-format.mjs records through this tap.
func installTap(on node: AVAudioNode, frames: AVAudioFrameCount, format: AVAudioFormat,
                _ block: @escaping (AVAudioPCMBuffer, AVAudioTime) -> Void) throws {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) {
        // The read-only block is copied into a buffer of its own format; the
        // receiver then copies that into its writer pool, as with the old tap.
        try node.installAudioTap(onBus: 0, bufferSize: frames, format: format) { buffer, time in
            block(AVAudioPCMBuffer(copying: buffer), time)
        }
    } else {
        node.installTap(onBus: 0, bufferSize: frames, format: format, block: block)
    }
#else
    node.installTap(onBus: 0, bufferSize: frames, format: format, block: block)
#endif
}

func maximumFramesToRender(_ node: AVAudioNode) -> AUAudioFrameCount {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { return node.withAUAudioUnit { $0.maximumFramesToRender } }
    else { return node.auAudioUnit.maximumFramesToRender }
#else
    return node.auAudioUnit.maximumFramesToRender
#endif
}

func addRenderObserver(_ node: AVAudioNode, _ observer: @escaping AURenderObserver) -> Int {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { return node.withAUAudioUnit { $0.token(byAddingRenderObserver: observer) } }
    else { return node.auAudioUnit.token(byAddingRenderObserver: observer) }
#else
    return node.auAudioUnit.token(byAddingRenderObserver: observer)
#endif
}

func removeRenderObserver(_ node: AVAudioNode, _ token: Int) {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { node.withAUAudioUnit { $0.removeRenderObserver(token) } }
    else { node.auAudioUnit.removeRenderObserver(token) }
#else
    node.auAudioUnit.removeRenderObserver(token)
#endif
}

func play(_ player: AVAudioPlayerNode, at when: AVAudioTime? = nil) throws {
#if canImport(AVFAudio, _version: 794)
    if #available(macOS 27.0, *) { try player.playAudio(at: when) }
    else { player.play(at: when) }
#else
    player.play(at: when)
#endif
}

func audioChecked(_ value: OSStatus, _ operation: String) throws {
    if value != noErr { throw AudioFailure("\(operation): OSStatus \(value)") }
}
func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
func deviceNumber(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> UInt32 {
    var key = address(selector), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
    try audioChecked(AudioObjectGetPropertyData(object, &key, 0, nil, &size, &value), "read audio device property")
    return value
}
func deviceString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
    var key = address(selector), size = UInt32(MemoryLayout<UnsafeRawPointer?>.size), value: UnsafeRawPointer?
    try audioChecked(AudioObjectGetPropertyData(object, &key, 0, nil, &size, &value), "read audio device identity")
    guard let value else { throw AudioFailure("audio device identity is unavailable") }
    return Unmanaged<CFString>.fromOpaque(value).takeRetainedValue() as String
}
// A device without streams in this direction has no channels.
func deviceChannels(_ object: AudioObjectID, _ scope: AudioObjectPropertyScope) throws -> Int {
    var key = address(kAudioDevicePropertyStreamConfiguration, scope), size: UInt32 = 0
    try audioChecked(AudioObjectGetPropertyDataSize(object, &key, 0, nil, &size), "read audio stream configuration size")
    let bytes = max(Int(size), MemoryLayout<AudioBufferList>.size)
    let memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { memory.deallocate() }
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    try audioChecked(AudioObjectGetPropertyData(object, &key, 0, nil, &size, memory), "read audio stream configuration")
    return UnsafeMutableAudioBufferListPointer(memory.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
}
func audioObjects() throws -> [AudioObjectID] {
    let system = AudioObjectID(kAudioObjectSystemObject)
    var key = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
    try audioChecked(AudioObjectGetPropertyDataSize(system, &key, 0, nil, &size), "list audio devices")
    var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    try audioChecked(AudioObjectGetPropertyData(system, &key, 0, nil, &size, &objects), "read audio devices")
    return objects
}

// The output chosen by its exact UID, or the system's default output.
struct OutputDevice {
    let object: AudioObjectID
    let uid: String
    let name: String
    let channels: Int
    var json: [String: Any] { ["id": uid, "name": name, "outputs": channels] }
    init(_ requested: String?) throws {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var object = AudioObjectID(kAudioObjectUnknown)
        if let requested {
            var key = address(kAudioHardwarePropertyTranslateUIDToDevice), uid = requested as CFString
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            try withUnsafePointer(to: &uid) { pointer in
                try audioChecked(AudioObjectGetPropertyData(system, &key, UInt32(MemoryLayout<CFString>.size), pointer, &size, &object),
                                 "resolve selected output UID")
            }
        } else { object = try deviceNumber(system, kAudioHardwarePropertyDefaultOutputDevice) }
        guard object != kAudioObjectUnknown else { throw AudioFailure("selected audio output is unavailable") }
        self.object = object
        uid = try deviceString(object, kAudioDevicePropertyDeviceUID)
        name = try deviceString(object, kAudioObjectPropertyName)
        channels = try deviceChannels(object, kAudioObjectPropertyScopeOutput)
        guard channels > 0, requested == nil || requested == uid else { throw AudioFailure("selected device has no matching audio output") }
    }
    func select(for engine: AVAudioEngine) throws { try setDevice(object, of: engine.outputNode) }
    // The device is still the selected one and `engine` still plays to it.
    func check(_ engine: AVAudioEngine) throws {
        guard try deviceNumber(object, kAudioDevicePropertyDeviceIsAlive) != 0, try deviceString(object, kAudioDevicePropertyDeviceUID) == uid else {
            throw AudioFailure("selected audio output was removed or changed")
        }
        guard deviceID(of: engine.outputNode) == object else { throw AudioFailure("audio engine did not retain the selected output") }
    }
    func currentChannels() throws -> Int { try deviceChannels(object, kAudioObjectPropertyScopeOutput) }
    func bufferFrames() throws -> UInt32 { try deviceNumber(object, kAudioDevicePropertyBufferFrameSize) }
}

// Property listeners of one owner. They run on the main queue and are removed
// together.
final class DeviceListeners {
    private var listening: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    func observe(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ changed: @escaping () -> Void) throws {
        var key = address
        let listener: AudioObjectPropertyListenerBlock = { _, _ in changed() }
        try audioChecked(AudioObjectAddPropertyListenerBlock(object, &key, .main, listener), "observe audio device")
        listening.append((object, key, listener))
    }
    // Everything about an output that can change under its player.
    func observe(_ device: OutputDevice, _ changed: @escaping () -> Void) throws {
        for key in [address(kAudioDevicePropertyDeviceIsAlive), address(kAudioDevicePropertyDeviceUID), address(kAudioDevicePropertyBufferFrameSize),
                    address(kAudioDevicePropertyNominalSampleRate), address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput)] {
            try observe(device.object, key, changed)
        }
        try observe(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDevices), changed)
    }
    func cancel() {
        for (object, address, listener) in listening {
            var key = address
            AudioObjectRemovePropertyListenerBlock(object, &key, .main, listener)
        }
        listening.removeAll()
    }
}

// A node that asks `render` for stereo Float32 frames on the audio thread. It
// gets the host time at which the first of them is heard, when that is known,
// and returns whether it is silent. `refused` learns of a callback that does
// not have the stereo format.
func stereoSource(_ format: AVAudioFormat, refused: @escaping (Int) -> Void,
                  render: @escaping (Int, UInt64?, UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Bool) -> AVAudioSourceNode {
    AVAudioSourceNode(format: format) { silent, timestamp, count, output in
        let buffers = UnsafeMutableAudioBufferListPointer(output)
        guard buffers.count == 2, buffers.allSatisfy({ $0.mNumberChannels == 1 && $0.mDataByteSize >= count * 4 }),
              let left = buffers[0].mData, let right = buffers[1].mData else {
            refused(Int(count))
            return kAudio_ParamError
        }
        let host = timestamp.pointee.mFlags.contains(.hostTimeValid) ? timestamp.pointee.mHostTime : nil
        silent.pointee = ObjCBool(render(Int(count), host, left.assumingMemoryBound(to: Float.self), right.assumingMemoryBound(to: Float.self)))
        return noErr
    }
}

// Pulls source buffers through a sample-rate and channel conversion.
// `channelMap` names the source channel of each output channel, or -1.
final class SampleConverter {
    private let converter: AVAudioConverter
    init(from source: AVAudioFormat, to target: AVAudioFormat, channelMap: [Int]) throws {
        guard let converter = AVAudioConverter(from: source, to: target) else { throw AudioFailure("unsupported WAV export sample conversion") }
        converter.channelMap = channelMap.map { NSNumber(value: $0) }
        self.converter = converter
    }
    // Fills `output` and returns whether the source has ended. `next` supplies
    // up to the requested frames, or nil after its last.
    func read(into output: AVAudioPCMBuffer, _ next: @escaping (AVAudioFrameCount) throws -> AVAudioPCMBuffer?) throws -> Bool {
        var conversionError: NSError?, sourceError: Error?
        let status = converter.convert(to: output, error: &conversionError) { requested, state in
            do {
                if let buffer = try next(requested) { state.pointee = .haveData; return buffer }
            } catch { sourceError = error }
            state.pointee = .endOfStream; return nil
        }
        if let sourceError { throw sourceError }
        if let conversionError { throw conversionError }
        switch status {
        case .haveData: return false
        case .endOfStream: return true
        case .inputRanDry: throw AudioFailure("WAV conversion exhausted its admitted source")
        case .error: throw AudioFailure("WAV conversion failed")
        @unknown default: throw AudioFailure("unknown WAV conversion status")
        }
    }
}
