// The installed MIDI programs with MIDI 2.0 ports on the ALSA sequencer:
// check-alsa-midi2.mjs DIRECTORY PORT, where native-programs.mjs installed the
// programs and PORT is test-ump-port.c, compiled. Needs a kernel and an
// alsa-lib that know MIDI 2.0, and a "Midi Through" port.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { importMidiClip } from '../midi-clip-source.mjs'
import { midiClipPlaybackPlan } from '../midi-clip-playback.mjs'
import { giveUpAfter, killPrograms, startProgram } from '../test/helpers/line-program.mjs'

const [installed, portProgram] = process.argv.slice(2)
assert.ok(installed && portProgram, 'usage: check-alsa-midi2.mjs DIRECTORY PORT')
giveUpAfter(120)
const root = await mkdtemp(join(tmpdir(), 'masc-alsa-midi2-'))
const program = name => join(installed, name)
const hex = words => words.map(word => word.toString(16).padStart(8, '0')).join(' ')
function list(name, args, key) {
  const result = spawnSync(program(name), args, { encoding: 'utf8' })
  assert.equal(result.status, 0, result.stdout + result.stderr)
  return JSON.parse(result.stdout)[key]
}
const named = (entries, name) => {
  const found = entries.filter(entry => entry.name === name)
  assert.equal(found.length, 1, `${name} in ${JSON.stringify(entries)}`)
  return found[0]
}
const clipDestination = name => named(list('music-midi-clip', ['destinations'], 'destinations'), name)
const source = name => named(list('music-midi-input', ['--sources'], 'sources'), name).id
async function openPort(name) {
  const port = startProgram(portProgram, [name])
  await port.until(() => port.lines[0] === 'ready', 'port')
  port.received = () => port.lines.slice(1)
  port.play = words => port.child.stdin.write(`${hex(words)}\n`)
  return port
}
const kind = (instance, value) => instance.until(() => instance.lines.some(line => JSON.parse(line).kind === value), value)

// Values that MIDI 1.0 cannot carry: a 16-bit velocity, a note attribute,
// 32-bit controllers and a note of its own pitch bend, on group 3.
const on = [0x43941103, 0xfedc7900], bend = [0x43641100, 0x87654321], control = [0x43b44a00, 0x12345678], off = [0x43841100, 0x12340000]
const tempo = [0xd0100000, 10_000_000, 0, 0]

try {
  const first = await openPort('Alpha'), second = await openPort('Beta')
  assert.equal(clipDestination('Alpha').nativeProtocol, 2)
  assert.equal(clipDestination('Midi Through Port-0').nativeProtocol, 1)
  console.log('PASS told MIDI 2.0 ports from MIDI 1.0 ones')

  const raw = words => { const bytes = Buffer.alloc(words.length * 4); words.forEach((word, index) => bytes.writeUInt32BE(word, index * 4)); return bytes }
  const clip = importMidiClip(Buffer.concat([Buffer.from('SMF2CLIP'), ...[
    [0x00400000], [0x003003e8], tempo, [0x004003e8], [0xf0200000, 0, 0, 0],
    [0x00400000], on, bend, control, [0x004003e8], off, [0x004003e8], [0xf0210000, 0, 0, 0],
  ].map(raw)]))
  const destination = clipDestination('Alpha').id, path = join(root, 'clip.json')
  await writeFile(path, JSON.stringify(midiClipPlaybackPlan(clip, { destination })))
  const player = startProgram(program('music-midi-clip'), ['play', '--file', path, '--destination', destination])
  await kind(player, 'ready')
  player.tell({ kind: 'start' })
  assert.equal(await player.ended, 0, player.text())
  await first.until(() => first.received().includes(hex(off)), 'the end of the clip')
  assert.deepEqual(first.received(), [tempo, on, bend, control, off].map(hex))
  console.log('PASS played a MIDI 2.0 clip word for word')

  const input = startProgram(program('music-midi-input'), ['--source', source('Alpha')])
  const packets = []
  input.onLine = line => {
    const event = JSON.parse(line)
    if (event.kind !== 'midi') return
    packets.push(event)
    input.tell({ kind: 'ack', ordinal: event.ordinal })
  }
  await kind(input, 'midi-input')
  for (const words of [on, bend, off]) first.play(words)
  await input.until(() => packets.flatMap(packet => packet.words).length >= 6, 'the notes')
  assert.deepEqual(packets.flatMap(packet => packet.words), [on, bend, off].flat())
  input.tell({ kind: 'stop' })
  assert.equal(await input.ended, 0, input.text())
  console.log('PASS recorded MIDI 2.0 input word for word')

  const plan = join(root, 'live.json')
  await writeFile(plan, JSON.stringify({ schemaVersion: 1, reserved: [],
    routes: [{ key: 'keys', source: source('Alpha'), destination: clipDestination('Beta').id, scope: { kind: 'endpoint' } }] }))
  const live = startProgram(program('music-midi-live'), ['--plan', plan])
  await kind(live, 'monitoring')
  for (const words of [on, bend, control, off]) first.play(words)
  await second.until(() => second.received().includes(hex(off)), 'the last note')
  assert.deepEqual(second.received(), [on, bend, control, off].map(hex))
  live.tell({ kind: 'stop' })
  assert.equal(await live.ended, 0, live.text())
  console.log('PASS passed MIDI 2.0 notes from one port to another')
} finally {
  killPrograms()
  await rm(root, { recursive: true, force: true })
}
