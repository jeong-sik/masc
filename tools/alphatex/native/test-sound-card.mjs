// Which sound card a saved ID opens after devices were connected again.
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { sourcePaths } from '../native-programs.mjs'
import { runSwift } from '../test/helpers/swift-harness.mjs'

const root = await mkdtemp(join(tmpdir(), 'masc-sound-card-'))
try {
  const main = join(root, 'main.swift')
  await writeFile(main, `import Foundation

func card(_ index: Int32, _ id: String, _ name: String, usb: String? = nil) -> SoundCard {
    SoundCard(index: index, id: id, name: name, usb: usb.map { UsbIdentity.connection(value: $0, label: $0) } ?? .elsewhere)
}
func refused(_ uid: String, _ cards: [SoundCard], _ line: UInt = #line) {
    do { let found = try SoundCard.find(uid, in: { cards }); preconditionFailure("line \\(line): opened \\(found.pcm)") } catch {}
}
func opens(_ uid: String, _ pcm: String, _ cards: [SoundCard], _ line: UInt = #line) throws {
    let found = try SoundCard.find(uid, in: { cards })
    precondition(found.pcm == pcm, "line \\(line): \\(found.pcm)")
}
let board = card(0, "PCH", "HDA Intel PCH")
let first = card(1, "Device", "USB Audio", usb: "A"), second = card(2, "Device_1", "USB Audio", usb: "B")
let ids = [first, second].map { $0.uid(device: 0) }
precondition(ids[0] != ids[1] && first.uid(device: 0) != first.uid(device: 1))
try opens(ids[0], "plughw:CARD=Device,DEV=0", [board, first, second])
try opens(ids[1], "plughw:CARD=Device_1,DEV=0", [board, first, second])
// The other one was connected first this time.
let turned = [board, card(1, "Device", "USB Audio", usb: "B"), card(2, "Device_1", "USB Audio", usb: "A")]
try opens(ids[0], "plughw:CARD=Device_1,DEV=0", turned)
// Another device of the model has the ALSA name of the one that left.
refused(ids[0], [board, card(1, "Device", "USB Audio", usb: "C")])
refused("plughw:CARD=Device,DEV=0", [board, first])
refused("hw:1,0", [board, first])
refused(ids[0], [first, card(2, "Device_1", "USB Audio", usb: "A")])
refused("usb:", [first])
// Nothing tells this one from the next device of its model.
let hidden = SoundCard(index: 3, id: "Device_2", name: "USB Audio", usb: .unknown)
precondition(!ids.contains(hidden.uid(device: 0)))
refused(hidden.uid(device: 0), [board, first, hidden])
refused("plughw:CARD=Device_2,DEV=0", [hidden])
// A card that is not on USB keeps its name, and the system its default.
try opens(board.uid(device: 3), "plughw:CARD=PCH,DEV=3", [first, board])
refused(board.uid(device: 3), [first])
let system = try SoundCard.find("default", in: { preconditionFailure("the default needs no card") })
precondition(system.card == nil && system.pcm == "default")
print("SOUND_CARD_PASS")
`)
  console.log(runSwift([main, ...sourcePaths(['AudioFailure', 'Digest', 'UsbIdentity', 'linux/SoundCard'])], join(root, 'card')))
} finally { await rm(root, { recursive: true, force: true }) }
