// Inserted UMP packet -> Worker snapshot -> native UmpTransport -> private CoreMIDI MIDI2 destination.
import assert from 'node:assert/strict'
import { mkdtemp, mkdir, readFile, writeFile, rm } from 'node:fs/promises'
import { join, dirname } from 'node:path'
import { tmpdir } from 'node:os'
import { spawnSync } from 'node:child_process'
import { Worker } from 'node:worker_threads'
import { once } from 'node:events'
import { fileURLToPath } from 'node:url'
import JZZ from 'jzz'
import { capturedMidiFixture, packet } from '../test/helpers/captured-midi-fixture.mjs'
import { newUmpEditor, umpEditorCommand } from '../ump-editor.mjs'
import { prepareCapturedPlayback } from '../capture-playback.mjs'

const directory = await mkdtemp(join(tmpdir(), 'masc-inserted-ump-wire-'))
try {
  const main = String.raw`import Foundation
import CoreMIDI

@main enum Probe {
 static func require(_ value:Bool,_ message:String)throws {if !value {throw MidiFailure(message)}}
 static func main() throws {
  struct Input:Decodable {let timeline:UmpTimeline;let invalid:UmpTimeline;let expected:[UInt32]}
  let path=CommandLine.arguments[1]
  let input=try JSONDecoder().decode(Input.self,from:Data(contentsOf:URL(fileURLWithPath:path)))
  do {
   _ = try input.invalid.timedEvents()
   throw MidiFailure("invalid inserted packet with recorded provenance was accepted")
  } catch {}
  var client=MIDIClientRef(),endpoint=MIDIEndpointRef()
  try checked(MIDIClientCreate("MASC inserted UMP wire probe" as CFString,nil,nil,&client),"create client")
  defer {MIDIEndpointDispose(endpoint);MIDIClientDispose(client)}
  let lock=NSLock();var received:[UInt32]=[]
  try checked(MIDIDestinationCreateWithProtocol(client,"MASC inserted \(UUID().uuidString)" as CFString,._2_0,&endpoint,{list,_ in
   let raw=UnsafeRawPointer(list)
   let count=raw.loadUnaligned(fromByteOffset:MemoryLayout<MIDIEventList>.offset(of:\.numPackets)!,as:UInt32.self)
   var pointer=raw.advanced(by:MemoryLayout<MIDIEventList>.offset(of:\.packet)!)
   var words:[UInt32]=[]
   for _ in 0..<count {
    let size=Int(pointer.loadUnaligned(fromByteOffset:MemoryLayout<MIDIEventPacket>.offset(of:\.wordCount)!,as:UInt32.self))
    let data=pointer.advanced(by:MemoryLayout<MIDIEventPacket>.offset(of:\.words)!)
    words += (0..<size).map {data.loadUnaligned(fromByteOffset:$0*MemoryLayout<UInt32>.stride,as:UInt32.self)}
    pointer=UnsafeRawPointer(MIDIEventPacketNext(pointer.assumingMemoryBound(to:MIDIEventPacket.self)))
   }
   lock.lock();received += words;lock.unlock()
  }),"create destination")
  var uid:Int32=0
  try checked(MIDIObjectGetIntegerProperty(endpoint,kMIDIPropertyUniqueID,&uid),"read uid")
  let bound=UmpTimeline(schemaVersion:input.timeline.schemaVersion,duration:input.timeline.duration,
   clock:input.timeline.clock,bindings:[UmpBinding(source:"A",destination:String(uid))],packets:input.timeline.packets)
  let transport=try UmpTransport(timeline:bound)
  defer {transport.finish(reason:"probe-cleanup",error:nil,publish:false)}
  try transport.prepare();try transport.stageCoordinated(at:0)
  try transport.runCoordinated(anchorNanoseconds:DispatchTime.now().uptimeNanoseconds+100_000_000)
  let deadline=Date().addingTimeInterval(5)
  while (transport.state != .ended && transport.state != .stopped) || (lock.lock(),received.count,lock.unlock()).1 < input.expected.count {
   try require(Date()<deadline,"timeout waiting for inserted UMP delivery")
   _ = RunLoop.current.run(mode:.default,before:Date().addingTimeInterval(0.01))
  }
  try require(transport.state == .ended && transport.terminalFailure == nil,"transport failed")
  try require(received == input.expected,"received mismatch: \(received) != \(input.expected)")
  print("INSERTED_UMP_NATIVE_WIRE_PASS: inserted packets delivered over CoreMIDI MIDI2 and invalid provenance refused")
 }
}`
  await writeFile(join(directory, 'Probe.swift'), main)
  const built = spawnSync('xcrun', ['swiftc', '-parse-as-library', '-D', 'MIDI_LIBRARY',
    ...['MidiTransport', 'UmpTransport', 'UmpOutput', 'UmpState'].map(name => fileURLToPath(new URL(`${name}.swift`, import.meta.url))),
    join(directory, 'Probe.swift'), '-o', join(directory, 'probe'), '-framework', 'CoreMIDI'], { encoding: 'utf8' })
  assert.equal(built.status, 0, built.stderr)

  const rows = [
    packet(0n, 'A', [JZZ.UMP.umpNoteOn(0, 0, 60, 0x8000)]),
    packet(4800000n, 'A', [JZZ.UMP.umpNoteOff(0, 0, 60, 0)]),
  ]
  await capturedMidiFixture(async ({ root, path, imported }) => {
    const worker = new Worker(new URL('../arrangement-worker.mjs', import.meta.url)); let id = 0
    const scratch = join(root, 'scratch'); await mkdir(scratch)
    const request = async job => {
      const response = once(worker, 'message'); worker.postMessage({ ...job, id: ++id })
      const [message] = await response; assert.equal(message.ok, true, message.error); return message.result
    }
    try {
      const options = { sourceRoot: dirname(path), directory: scratch }
      const source = await request({ kind: 'prepare-ump', project: imported.project, asset: imported.asset, ...options })
      let editor = newUmpEditor(source.asset, source.packets, { tempo: 120 })
      editor = umpEditorCommand(editor, 'insert-note-ticks A 1 1 62 62.5 40000 10000000000002400000 2400000').editor
      const variant = await request({ kind: 'import-ump', project: imported.project, asset: imported.asset, ump: editor.asset.ump, ...options })
      const snapshot = await request({ kind: 'prepare-take', project: variant.project, asset: variant.asset, ...options })
      const playback = await prepareCapturedPlayback(snapshot.directory, { directory: scratch, sourceBindings: [{ source: 'A', destination: '1' }] })
      const timeline = JSON.parse(await readFile(playback.path)).ump
      const inserted = timeline.packets.filter(p => p.timestampOrigin === 'inserted')
      assert.equal(inserted.length, 2)
      assert.ok(inserted.every(p => p.recordedHostTime === undefined && p.recordedTimestampOrigin === undefined))
      const invalid = structuredClone(timeline)
      invalid.packets[1].recordedHostTime = invalid.packets[1].hostTime
      const expected = timeline.packets.flatMap(p => p.words)
      const file = join(directory, 'timeline.json')
      await writeFile(file, JSON.stringify({ timeline, invalid, expected }))
      const result = spawnSync(join(directory, 'probe'), [file], { encoding: 'utf8' })
      assert.equal(result.status, 0, result.stdout + result.stderr)
      process.stdout.write(result.stdout)
    } finally { await worker.terminate() }
  }, rows)
} finally { await rm(directory, { recursive: true, force: true }) }
