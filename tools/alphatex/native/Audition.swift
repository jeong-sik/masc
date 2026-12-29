import Foundation
import AVFoundation

/// A warm SoundFont sampler for editor note entry. CoreAudio owns rendering;
/// the command stream only selects presets and starts or releases notes.
func audition(_ args: [String]) throws {
    guard (args.count == 2 || args.count == 4), args[0] == "--font",
          args.count != 4 || args[2] == "--output" else {
        throw AudioFailure("audition --font SF2 [--output UID]")
    }
    let font = URL(fileURLWithPath: args[1])
    let device = try OutputDevice(args.count == 4 ? args[3] : nil)
    let engine = AVAudioEngine(), sampler = AVAudioUnitSampler()
    engine.attach(sampler)
    try device.select(for: engine)
    try connect(engine, sampler, to: engine.mainMixerNode, format: nil)
    try engine.start()
    defer { engine.stop() }
    struct Note: Decodable {
        enum Kind: String, Decodable { case on, off }
        let kind: Kind
        let id: Int
        let channel, program, pitch, velocity: UInt8?
    }
    var previous: (pitch: UInt8, channel: UInt8, id: Int)?
    var lastBank: UInt8?, lastProgram: UInt8?
    try emit(["kind": "ready", "device": device.json])
    while let line = readLine() {
        let note = try JSONDecoder().decode(Note.self, from: Data(line.utf8))
        switch note.kind {
        case .on:
            guard let channel = note.channel, channel < 16, let pitch = note.pitch, pitch < 128,
                  let velocity = note.velocity, velocity > 0 && velocity < 128,
                  let program = note.program, program < 128 else { throw AudioFailure("Invalid audition note") }
            if let prior = previous { sampler.stopNote(prior.pitch, onChannel: prior.channel) }
            let bank = UInt8(channel == 9 ? kAUSampler_DefaultPercussionBankMSB : kAUSampler_DefaultMelodicBankMSB)
            if bank != lastBank || program != lastProgram {
                try sampler.loadSoundBankInstrument(at: font, program: program, bankMSB: bank,
                                                    bankLSB: UInt8(kAUSampler_DefaultBankLSB))
                lastBank = bank; lastProgram = program
            }
            sampler.startNote(pitch, withVelocity: velocity, onChannel: channel)
            previous = (pitch, channel, note.id)
            try emit(["kind": "on", "id": note.id])
        case .off:
            if let prior = previous, note.id == prior.id {
                sampler.stopNote(prior.pitch, onChannel: prior.channel); previous = nil
            }
        }
    }
    if let prior = previous { sampler.stopNote(prior.pitch, onChannel: prior.channel) }
}
