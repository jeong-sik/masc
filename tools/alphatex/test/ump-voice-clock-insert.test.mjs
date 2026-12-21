import test from 'node:test'
import assert from 'node:assert/strict'
import { Worker } from 'node:worker_threads'
import { once } from 'node:events'
import { mkdir, readFile, rm, stat } from 'node:fs/promises'
import { dirname, join } from 'node:path'
import JZZ from 'jzz'
import { packet, capturedMidiFixture } from './helpers/captured-midi-fixture.mjs'
import { newUmpEditor, umpEditorCommand } from '../ump-editor.mjs'
import { materializeUmp, umpVoiceForNote, umpOnset, editUmpTimes } from '../ump-source.mjs'
import { readCapture } from '../session-data.mjs'
import { captureRange } from '../capture-time.mjs'
import { arrangementEditor, arrangementCommand, arrangementImported } from '../arrangement-editor.mjs'

const hash = 'a'.repeat(64)
const origin = 10000000000000000000n
const asset = {
  name: 'Voice and clock take',
  parts: { midi: { sha256: hash } },
  midiTime: { first: String(origin), last: String(origin + 12000000n) },
  manifest: {
    sampleRate: 48000,
    audioFrames: '0',
    midiPacketCount: '4',
    clock: { numer: 125, denom: 3, requestedStart: String(origin), firstAudioHostTime: null },
  },
}
const cmd = (editor, line) => umpEditorCommand(editor, line).editor
const voicePackets = () => [
  packet(0n, 'A', [
    JZZ.UMP.umpPnRPN(3, 5, 60, 3, 0x7b123456),
    JZZ.UMP.umpNoteOn(3, 5, 60, 0x9001),
  ]),
  packet(2400000n, 'B', [JZZ.UMP.umpNoteOn(9, 2, 64, 0x4000)]),
  packet(4800000n, 'A', [
    JZZ.UMP.umpPnPitchBend(3, 5, 60, 0x87654321),
    JZZ.UMP.umpAftertouch(3, 5, 60, 0xabcdef01),
  ]),
  packet(9600000n, 'B', [JZZ.UMP.umpNoteOff(9, 2, 64, 0)]),
  packet(12000000n, 'A', [
    JZZ.UMP([0x43, 0xf5, 60, 3, 0, 0, 0, 0]),
    JZZ.UMP.umpNoteOff(3, 5, 60, 0xfedc),
  ]),
]

test('automatic voice pairing moves pre-attack setup, attack, mid-span followers, management and release atomically', () => {
  const packets = voicePackets(), initial = newUmpEditor(asset, packets, { tempo: 120 })
  const selected = umpEditorCommand(initial, 'select-voice 0:2')
  assert.deepEqual(selected.voice.memberIds, ['0:0', '0:2', '2:0', '2:2', '4:0', '4:2'])
  assert.deepEqual(selected.editor.eventSelection, selected.voice.memberIds)

  const shifted = cmd(selected.editor, 'voice-shift-ticks 1000')
  assert.equal(shifted.undo.length, 1)
  const byId = new Map(shifted.events.map(event => [event.id, event.hostTime]))
  assert.equal(byId.get('0:0'), String(origin + 1000n))
  assert.equal(byId.get('0:2'), String(origin + 1000n))
  assert.equal(byId.get('2:0'), String(origin + 4801000n))
  assert.equal(byId.get('2:2'), String(origin + 4801000n))
  assert.equal(byId.get('4:0'), String(origin + 12001000n))
  assert.equal(byId.get('4:2'), String(origin + 12001000n))
  assert.equal(byId.get('1:0'), String(origin + 2400000n))

  const moved = cmd(shifted, 'voice-at-beats 1/2') // 0.25s = 6,000,000 ticks @ 125/3 ns
  assert.equal(moved.events.find(e => e.id === '0:2').hostTime, String(origin + 6000000n))
  assert.equal(moved.events.find(e => e.id === '4:2').hostTime, String(origin + 18000000n))

  const stretched = cmd(initial, 'voice-stretch 3/2')
  assert.equal(stretched.events.find(e => e.id === '2:0').hostTime, String(origin + 7200000n))
  assert.equal(stretched.events.find(e => e.id === '4:2').hostTime, String(origin + 18000000n))

  const shortened = cmd(initial, 'voice-duration-ticks 6000000')
  assert.equal(shortened.events.find(e => e.id === '4:0').hostTime, String(origin + 6000000n))
  assert.equal(shortened.events.find(e => e.id === '4:2').hostTime, String(origin + 6000000n))
  assert.throws(() => cmd(initial, 'voice-duration-ticks 1000'), /precede/)

  const removed = cmd(initial, 'remove-voice 0:2')
  assert.deepEqual(removed.events.map(e => e.id), ['1:0', '3:0'])
  assert.deepEqual(cmd(removed, 'undo').asset, asset)
})

test('voice pairing fails closed on overlapping attacks, missing NoteOff and orphan per-note messages', () => {
  const overlap = [
    packet(0n, 'A', [JZZ.UMP.umpNoteOn(0, 0, 60, 0x8000)]),
    packet(100n, 'A', [JZZ.UMP.umpNoteOn(0, 0, 60, 0x8000)]),
    packet(200n, 'A', [JZZ.UMP.umpNoteOff(0, 0, 60, 0)]),
  ]
  assert.throws(() => umpVoiceForNote(overlap, undefined, hash, '0:0'), /overlapping-attack/)

  const unclosed = [packet(0n, 'A', [JZZ.UMP.umpNoteOn(0, 0, 60, 0x8000)])]
  assert.throws(() => umpVoiceForNote(unclosed, undefined, hash, '0:0'), /missing-note-off/)

  const orphan = [
    packet(0n, 'A', [JZZ.UMP.umpNoteOn(0, 0, 60, 0x8000)]),
    packet(100n, 'A', [JZZ.UMP.umpNoteOff(0, 0, 60, 0)]),
    packet(500n, 'A', [JZZ.UMP.umpPnPitchBend(0, 0, 60, 0x80000000)]),
  ]
  assert.throws(() => umpVoiceForNote(orphan, undefined, hash, '0:0'), /orphan-expression/)
})

test('message insertion and removal preserve original packet:word identities and update derived capture manifests', () => capturedMidiFixture(async ({ root, path, imported }) => {
  const directory = join(root, 'scratch'); await mkdir(directory)
  const worker = new Worker(new URL('../arrangement-worker.mjs', import.meta.url)); let id = 0
  const options = { sourceRoot: dirname(path), directory }
  const request = async job => {
    const response = once(worker, 'message'); worker.postMessage({ ...job, id: ++id })
    const [message] = await response; assert.equal(message.ok, true, message.error); return message.result
  }
  try {
    const source = await request({ kind: 'prepare-ump', project: imported.project, asset: imported.asset, ...options })
    let editor = newUmpEditor(source.asset, source.packets, { tempo: 120 })
    const insertedNote = umpEditorCommand(editor, 'insert-note-ticks A 4 6 62 62.5 40000 10000000000014000000 2000000')
    assert.deepEqual(insertedNote.inserted, ['ins-1', 'ins-2'])
    editor = insertedNote.editor
    editor = cmd(editor, 'insert-expression-ticks A 4 6 62 nrpn 12 321000 10000000000015000000')
    editor = cmd(editor, 'insert-ump A 10000000000017000000 0x2090487f')
    editor = cmd(editor, 'remove-event 1:0')
    assert.equal(editor.events.some(event => event.id === '1:0'), false)
    assert.equal(editor.events.some(event => event.id === '0:0'), true)
    assert.throws(() => cmd(cmd(editor, 'select ins-1'), 'reset-note'), /no recorded baseline/)
    assert.throws(() => cmd(cmd(editor, 'select-event 0:0'), 'remove-event 0:0 0:0'), /Duplicate/)

    const variant = await request({ kind: 'import-ump', project: imported.project, asset: imported.asset, ump: editor.asset.ump, ...options })
    const parent = arrangementCommand(arrangementImported(arrangementEditor(imported.project), variant), `place ${variant.asset} 0`).editor
    const variantAsset = parent.project.assets.at(-1)
    assert.equal(captureRange(variantAsset).extent, '17000001')

    const snapshot = await request({ kind: 'prepare-take', project: parent.project, asset: variant.asset, ...options })
    const read = await readCapture(snapshot.directory)
    const materialized = materializeUmp(source.packets, editor.asset.ump, source.asset.parts.midi.sha256)
    assert.equal(read.manifest.midiPacketCount, String(materialized.length))
    assert.equal(materialized.filter(row => row.timestampOrigin === 'inserted').length, 4)
    assert.ok(materialized.filter(row => row.timestampOrigin === 'inserted').every(row => row.recordedHostTime === undefined))

    const exportDir = join(root, 'exported-ump')
    await request({ kind: 'export-ump', project: parent.project, asset: variant.asset, path: exportDir, ...options })
    const exportedMeta = JSON.parse(await readFile(join(exportDir, 'ump-source.json'), 'utf8'))
    assert.equal(exportedMeta.kind, 'capture-ump-variant')
    assert.equal(exportedMeta.ump.inserted.length, 4)
    assert.deepEqual(exportedMeta.ump.removed, [{ packet: 1, word: 0 }])
    assert.equal((await stat(join(exportDir, 'midi.ump.jsonl'))).mode & 0o777, 0o444)
  } finally { await worker.terminate() }
}, voicePackets()))

test('embedded JR/DCTPQ/delta-clock editor edits, inserts, resets and strips clocks to unlock host-time edits', () => {
  const packets = [
    { ...packet(0n, 'A', []), words: [0x00101234] },
    { ...packet(1n, 'A', []), words: [0x00202345] },
    { ...packet(2n, 'A', []), words: [0x00300060] },
    { ...packet(3n, 'A', []), words: [0x00400001] },
    packet(4n, 'A', [JZZ.UMP.umpNoteOn(0, 0, 60, 0x8000)]),
    packet(8n, 'A', [JZZ.UMP.umpNoteOff(0, 0, 60, 0)]),
  ]
  let editor = newUmpEditor(asset, packets, { tempo: 120 })
  editor = cmd(editor, 'clocks')
  assert.equal(editor.clocks.length, 4)
  assert.equal(editor.clocks[0].kind, 'jr-clock')
  assert.equal(editor.clocks[0].value, 0x1234)
  editor = cmd(editor, 'jr-clock 4321')
  assert.equal(editor.clocks[0].value, 4321)
  assert.throws(() => cmd(editor, 'jr-timestamp 1'), /jr-clock/)
  editor = cmd(cmd(editor, 'select-clock 1:0'), 'jr-timestamp 999')
  editor = cmd(cmd(editor, 'select-clock 2:0'), 'dctpq 480')
  editor = cmd(cmd(editor, 'select-clock 3:0'), 'delta-clock 500000')
  assert.throws(() => cmd(editor, 'delta-clock 1048576'), /value/)
  assert.equal(cmd(cmd(editor, 'select-clock 0:0'), 'reset-clock').clocks[0].value, 0x1234)

  // Host-time edits remain refused while active clocks remain on source A.
  assert.throws(() => cmd(cmd(editor, 'select 4:0'), 'shift-time 10'), /[Ee]mbedded/)

  // Stripping embedded clocks unlocks host-time and voice edits cleanly.
  const stripped = cmd(editor, 'strip-clocks A')
  assert.equal(stripped.clocks.length, 0)
  const moved = cmd(cmd(stripped, 'select 4:0'), 'voice-shift-ticks 100')
  assert.equal(moved.notes[0].hostTime, String(origin + 104n))
  assert.equal(moved.events.find(e => e.id === '5:0').hostTime, String(origin + 108n))

  // Cannot insert a clock onto a source that already has active host-time edits.
  assert.throws(() => cmd(moved, 'insert-clock jr-clock A 10000000000000000000 10'), /host-time/)
  // insert-clock rejects non-decimal integer syntax just like setClock.
  assert.throws(() => cmd(stripped, 'insert-clock jr-clock A 10000000000000000000 0x10'), /Invalid/)
  assert.throws(() => cmd(stripped, 'insert-clock jr-clock A 10000000000000000000 1e2'), /Invalid/)
  // insert-clock enforces per-kind max bounds via umpClockMax and rejects prototype/unknown kinds.
  for (const kind of ['jr-clock', 'jr-timestamp', 'dctpq']) {
    const ok = cmd(stripped, `insert-clock ${kind} A 10000000000000000000 65535`)
    assert.equal(ok.clocks[0].kind, kind)
    assert.equal(ok.clocks[0].value, 65535)
    assert.throws(() => cmd(stripped, `insert-clock ${kind} A 10000000000000000000 65536`), /Invalid/)
  }
  const okDelta = cmd(stripped, 'insert-clock delta-clock A 10000000000000000000 1048575')
  assert.equal(okDelta.clocks[0].value, 1048575)
  assert.throws(() => cmd(stripped, 'insert-clock delta-clock A 10000000000000000000 1048576'), /Invalid/)
  assert.throws(() => cmd(stripped, 'insert-clock toString A 10000000000000000000 0'), /Unknown embedded clock/)
  assert.throws(() => cmd(stripped, 'insert-clock constructor A 10000000000000000000 0'), /Unknown embedded clock/)
  assert.throws(() => cmd(stripped, 'insert-clock bogus A 10000000000000000000 0'), /Unknown embedded clock/)
})

test('equal-tick ties place inserted NoteOff before original NoteOn, attach post-NoteOff management, keep BigInt ins-IDs, and preserve inserted provenance on retime', () => {
  // Back-to-back inserted note ending at exact start tick of original 0:0 NoteOn.
  const base = [
    packet(100n, 'A', [JZZ.UMP.umpNoteOn(0, 0, 60, 0x8000)]),
    packet(200n, 'A', [JZZ.UMP.umpNoteOff(0, 0, 60, 0), JZZ.UMP([0x40, 0xf0, 60, 3, 0, 0, 0, 0])]),
  ]
  // Post-NoteOff Per-Note Management (status 15) at exact release tick attaches cleanly to voice 0:0.
  const postMgmt = umpVoiceForNote(base, undefined, hash, '0:0')
  assert.deepEqual(postMgmt.memberIds, ['0:0', '1:0', '1:2'])

  let editor = newUmpEditor(asset, base, { tempo: 120 })
  editor = cmd(editor, `insert-note-ticks A 1 1 60 60 40000 ${origin + 50n} 50`)
  const materialized = materializeUmp(base, editor.asset.ump, hash)
  assert.deepEqual(materialized.map(row => [row.hostTime, row.words[0] >>> 20 & 15, row.timestampOrigin]), [
    [String(origin + 50n), 9, 'inserted'],
    [String(origin + 100n), 8, 'inserted'],
    [String(origin + 100n), 9, 'packet'],
    [String(origin + 200n), 8, 'packet'],
    [String(origin + 200n), 15, 'packet'],
  ])
  assert.deepEqual(umpVoiceForNote(base, editor.asset.ump, hash, 'ins-1').memberIds, ['ins-1', 'ins-2'])
  assert.deepEqual(umpVoiceForNote(base, editor.asset.ump, hash, '0:0').memberIds, ['0:0', '1:0', '1:2'])

  // Retiming a reimported inserted packet preserves recordedTimestampOrigin: 'inserted'.
  const retimed = editUmpTimes(materialized, undefined, hash, [{ kind: 'time', id: '0:0', hostTime: String(origin + 60n) }])
  const reMaterialized = materializeUmp(materialized, retimed, hash)
  const movedRow = reMaterialized.find(row => row.hostTime === String(origin + 60n))
  assert.equal(movedRow.timestampOrigin, 'authored')
  assert.equal(movedRow.recordedTimestampOrigin, 'inserted')
  assert.equal(movedRow.recordedHostTime, String(origin + 50n))

  // BigInt ID allocation beyond Number.MAX_SAFE_INTEGER and numeric umpOnset ordering.
  const hugeSeed = {
    schemaVersion: 1, midiSha256: hash, notes: [],
    inserted: [{ id: 'ins-9007199254740991', hostTime: String(origin), source: 'A', words: [0x40903c00, 0x80000000] }],
  }
  const afterHuge = umpEditorCommand(
    newUmpEditor({ ...asset, ump: hugeSeed }, base, { tempo: 120 }),
    `insert-ump A ${origin} 0x40903e00 0x80000000`,
  )
  assert.deepEqual(afterHuge.inserted, ['ins-9007199254740992'])
  const onsetNotes = [
    { id: 'ins-10', inserted: true, source: 'A', group: 0, channel: 0, hostTime: String(origin), pitch: 60 * 512 },
    { id: 'ins-2', inserted: true, source: 'A', group: 0, channel: 0, hostTime: String(origin), pitch: 60 * 512 },
  ]
  assert.deepEqual(umpOnset(onsetNotes, 'ins-10').map(n => n.id), ['ins-2', 'ins-10'])
})

test('voice edits fail closed when post-edit pairing would overlap or alter membership on the same key', () => {
  const sameKey = [
    packet(0n, 'A', [JZZ.UMP.umpNoteOn(0, 0, 60, 0x8000)]),
    packet(100n, 'A', [JZZ.UMP.umpNoteOff(0, 0, 60, 0)]),
    packet(200n, 'A', [JZZ.UMP.umpNoteOn(0, 0, 60, 0x7000)]),
    packet(300n, 'A', [JZZ.UMP.umpNoteOff(0, 0, 60, 0)]),
  ]
  const editor = cmd(newUmpEditor(asset, sameKey, { tempo: 120 }), 'select 0:0')
  assert.throws(() => cmd(editor, 'voice-shift-ticks 250'), /ambiguous \(overlapping-attack\)|alter MIDI2 voice pairing/)
  assert.throws(() => cmd(editor, `voice-at-ticks ${origin + 250n}`), /ambiguous \(overlapping-attack\)|alter MIDI2 voice pairing/)
  assert.throws(() => cmd(editor, 'voice-stretch 3'), /ambiguous \(overlapping-attack\)|alter MIDI2 voice pairing/)
  assert.throws(() => cmd(editor, 'voice-duration-ticks 250'), /ambiguous \(overlapping-attack\)|alter MIDI2 voice pairing/)

  const moved = cmd(editor, 'voice-shift-ticks 50')
  const movedAgain = cmd(cmd(moved, 'select-voice 0:0'), 'voice-shift-ticks -20')
  assert.equal(movedAgain.events.find(e => e.id === '0:0').hostTime, String(origin + 30n))
  const movedSecond = cmd(cmd(movedAgain, 'select-voice 2:0'), 'voice-shift-ticks 20')
  assert.equal(movedSecond.events.find(e => e.id === '2:0').hostTime, String(origin + 220n))

  // Extending voice 1 to end at voice 2's start tick must not steal voice 2's pre-attack status 15 message.
  const stealPreAttack = [
    packet(0n, 'A', [JZZ.UMP.umpNoteOn(0, 0, 60, 0x8000)]),
    packet(100n, 'A', [JZZ.UMP.umpNoteOff(0, 0, 60, 0)]),
    packet(200n, 'A', [JZZ.UMP([0x40, 0xf0, 60, 3, 0, 0, 0, 0]), JZZ.UMP.umpNoteOn(0, 0, 60, 0x7000)]),
    packet(300n, 'A', [JZZ.UMP.umpNoteOff(0, 0, 60, 0)]),
  ]
  const stealEditor = cmd(newUmpEditor(asset, stealPreAttack, { tempo: 120 }), 'select 0:0')
  assert.throws(() => cmd(stealEditor, 'voice-duration-ticks 200'), /alter MIDI2 voice pairing/)
})

test('zero-length voice duration keeps pre-attack and mid followers at onset while moving NoteOff and post-release management', () => {
  const zeroLength = [
    packet(0n, 'A', [
      JZZ.UMP.umpPnRPN(0, 0, 60, 3, 1),
      JZZ.UMP.umpNoteOn(0, 0, 60, 0x8000),
      JZZ.UMP.umpPnPitchBend(0, 0, 60, 0x80001234),
      JZZ.UMP.umpNoteOff(0, 0, 60, 0),
      JZZ.UMP([0x40, 0xf0, 60, 3, 0, 0, 0, 0]),
    ]),
  ]
  const initialVoice = umpVoiceForNote(zeroLength, undefined, hash, '0:2')
  assert.deepEqual(initialVoice.preAttack.map(e => e.id), ['0:0'])
  assert.deepEqual(initialVoice.mid.map(e => e.id), ['0:4'])
  assert.deepEqual(initialVoice.postRelease.map(e => e.id), ['0:8'])
  assert.deepEqual(initialVoice.memberIds, ['0:0', '0:2', '0:4', '0:6', '0:8'])

  const lengthened = cmd(cmd(newUmpEditor(asset, zeroLength, { tempo: 120 }), 'select 0:2'), 'voice-duration-ticks 500')
  const byId = new Map(lengthened.events.map(event => [event.id, event.hostTime]))
  assert.equal(byId.get('0:0'), String(origin))
  assert.equal(byId.get('0:2'), String(origin))
  assert.equal(byId.get('0:4'), String(origin))
  assert.equal(byId.get('0:6'), String(origin + 500n))
  assert.equal(byId.get('0:8'), String(origin + 500n))
  const afterVoice = umpVoiceForNote(zeroLength, lengthened.asset.ump, hash, '0:2')
  assert.deepEqual(afterVoice.memberIds, ['0:0', '0:2', '0:4', '0:6', '0:8'])
  assert.deepEqual(afterVoice.postRelease.map(e => e.id), ['0:8'])
})
