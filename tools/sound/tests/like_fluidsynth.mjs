// node like_fluidsynth.mjs <sound.wasm> <font.sf2>...
//
// FluidSynth is the answer sheet: every instrument of a font has to give the
// wave FluidSynth gives, and so does a song that moves its controllers. The
// sound comes from the module of the rules and the WebAssembly that a page
// loads. The WebAssembly is built with the feature `fluidsynth-pitch`, and
// `fluidsynth` has to be on the path. Before the fonts it compares one of its own,
// whose recordings name the part that goes round in odd ways.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { basename, join } from 'node:path'
import { isMainThread, parentPort, Worker, workerData } from 'node:worker_threads'
import { oddLoops } from './odd_loops.mjs'
import { arithmetic, BLOCK, Player } from './player.mjs'

const RATE = 44100
// Ticks of a quarter note, which takes half a second. A tick is a millisecond,
// the step in which FluidSynth follows the time of a file.
const DIVISION = 500

// How alike two windows have to be: 1 is the same wave.
const ALIKE = 0.99
// How far apart their levels may be, in decibels.
const LEVEL = 0.5
// One window in this many may differ by more, for a sound that is over within
// a block or a sharp filter that sweeps far inside one. None may differ by more
// than the two after it.
const RARE = 200
const LEAST_ALIKE = 0.9
const MOST_LEVEL = 1
const WINDOW = 1500
// A window in which both are quieter than this, in decibels under full scale,
// is not compared.
const QUIET = -80

const AT_ONCE = 4
const DRUMS = 128

// ---- The two sounds. A message is [block, status, first, second]. ----

/** A MIDI file whose messages lie in the millisecond in which their block starts. */
function file(messages, blocks) {
  const tick = (block) => Math.floor((block * BLOCK * 1000) / RATE)
  const track = []
  let now = 0
  const wait = (until) => {
    const delta = until - now
    now = until
    for (const shift of [21, 14, 7]) if (delta >> shift > 0) track.push(((delta >> shift) & 127) | 128)
    track.push(delta & 127)
  }
  for (const [block, status, first, second] of messages) {
    wait(tick(block))
    track.push(status, first)
    if (![0xc, 0xd].includes(status >> 4)) track.push(second)
  }
  wait(tick(blocks))
  track.push(0xff, 0x2f, 0)
  const head = Buffer.alloc(22)
  head.write('MThd', 0, 'latin1')
  head.writeUInt32BE(6, 4)
  head.writeUInt16BE(1, 10)
  head.writeUInt16BE(DIVISION, 12)
  head.write('MTrk', 14, 'latin1')
  head.writeUInt32BE(track.length, 18)
  return Buffer.concat([head, Buffer.from(track)])
}

function fluidsynth(font, messages, blocks) {
  const folder = mkdtempSync(join(tmpdir(), 'like-fluidsynth-'))
  try {
    const [midi, wave] = [join(folder, 'song.mid'), join(folder, 'song.raw')]
    writeFileSync(midi, file(messages, blocks))
    const how = ['-niq', '-g', '0.2', '-r', String(RATE)]
    const many = ['-o', 'synth.polyphony=4096']
    const as = ['-T', 'raw', '-O', 'float', '-F', wave]
    execFileSync('fluidsynth', [...how, ...many, ...as, font, midi], { stdio: 'ignore' })
    const bytes = readFileSync(wave)
    return new Float32Array(bytes.buffer, bytes.byteOffset, bytes.length >> 2)
  } finally {
    rmSync(folder, { recursive: true })
  }
}

/** FluidSynth takes up messages between blocks, and lets them be heard one later. */
function ours(module, font, messages, blocks) {
  const player = new Player(module, RATE)
  player.prepare(readFileSync(font), messages.map(([, ...message]) => [0, ...message]))
  const out = new Float32Array(2 * BLOCK * blocks)
  let next = 0
  for (let block = 0; block < blocks; block++) {
    for (; next < messages.length && messages[next][0] < block; next++) {
      const [, status, first, second] = messages[next]
      player.hear(0, status, first, second)
    }
    player.play(out.subarray(2 * BLOCK * block, 2 * BLOCK * (block + 1)))
  }
  return out
}

// ---- What is played ----

/** The bank and program of every preset. */
function presets(bytes) {
  const at = bytes.indexOf('phdr', bytes.lastIndexOf('pdta'), 'latin1')
  const count = bytes.readUInt32LE(at + 4) / 38 - 1
  const one = (i) => [bytes.readUInt16LE(at + 8 + 38 * i + 22), bytes.readUInt16LE(at + 8 + 38 * i + 20)]
  return Array.from({ length: count }, (_, i) => one(i)).sort((a, b) => a[0] - b[0] || a[1] - b[1])
}

const NOTES = [[36, 100], [48, 60], [60, 100], [67, 40], [72, 110], [84, 90]]

/** Every preset plays these notes, each held for 0.6 s. The drums play nine. */
function everyInstrument(presets, notes = NOTES) {
  const NEXT = 900
  const HELD = 413
  const drums = [35, 36, 38, 42, 46, 49, 51, 45, 56].map((key) => [key, 100])
  const messages = []
  const windows = []
  let block = 2
  for (const [bank, program] of presets) {
    const channel = bank === DRUMS ? 9 : 0
    if (channel === 0) messages.push([block, 0xb0, 0, bank])
    messages.push([block, 0xc0 | channel, program, 0])
    for (const [key, velocity] of channel === 9 ? drums : notes) {
      messages.push([block, 0x90 | channel, key, velocity], [block + HELD, 0x80 | channel, key, 0])
      for (const ms of [0, 100, 300, 550, 610, 800]) {
        const frame = (block + 1) * BLOCK + Math.floor((ms * RATE) / 1000)
        windows.push([`bank ${bank} program ${program} key ${key} at ${ms} ms`, frame])
      }
      block += NEXT
    }
  }
  return { messages, windows, blocks: block }
}

const on = (at, key, velocity) => [at, 0x90, key, velocity]
const off = (at, key) => [at, 0x80, key, 0]
const set = (at, which, value) => [at, 0xb0, which, value]
const bend = (at, high) => [at, 0xe0, 0, high]
// A registered parameter: which one, then its coarse and its fine value.
const parameter = (at, which, coarse, fine) => [
  set(at, 101, 0),
  set(at, 100, which),
  set(at, 6, coarse),
  set(at, 38, fine),
]

// What a player can do to a note that sounds. Each scene says at which block of
// its own what is sent.
const SCENES = {
  bend: [on(0, 60, 100), bend(100, 127), bend(200, 0), bend(300, 64), off(400, 60)],
  'bend over an octave': [
    ...parameter(0, 0, 12, 50),
    ...[on(1, 60, 100), bend(120, 127), bend(240, 20), off(400, 60)],
    ...parameter(700, 0, 2, 0),
  ],
  tuning: [
    ...parameter(0, 1, 80, 5),
    ...parameter(0, 2, 67, 0),
    ...[on(1, 48, 100), off(400, 48)],
    ...parameter(700, 1, 64, 0),
    ...parameter(700, 2, 64, 0),
  ],
  'volume, expression and place': [
    ...[on(0, 48, 100), on(0, 67, 80), set(80, 7, 40), set(160, 11, 60), set(240, 10, 20)],
    ...[set(320, 10, 127), off(400, 48), off(400, 67), set(700, 7, 100), set(700, 10, 64)],
  ],
  wheel: [set(0, 1, 127), on(1, 60, 100), set(400, 1, 0), off(550, 60)],
  pedal: [
    ...[set(0, 64, 127), on(1, 60, 100), off(100, 60), on(120, 64, 70), off(200, 64)],
    set(350, 64, 0),
  ],
  'the same key under the pedal': [
    ...[set(0, 64, 127), on(1, 60, 100), off(100, 60), on(150, 60, 100), set(300, 64, 0)],
    off(400, 60),
  ],
  'the same key twice': [on(0, 60, 100), on(150, 60, 60), off(300, 60)],
  reset: [
    ...[set(0, 1, 127), set(0, 11, 30), bend(0, 100), on(1, 60, 100), set(200, 121, 0)],
    off(400, 60),
  ],
  'all notes off': [on(0, 60, 100), on(0, 67, 100), set(200, 123, 0)],
  pressure: [on(0, 60, 100), [100, 0xd0, 127, 0], [350, 0xd0, 0, 0], off(400, 60)],
  'a chord of soft and loud': [[43, 1], [55, 30], [62, 64], [67, 90], [74, 127]].flatMap(
    ([key, velocity]) => [on(0, key, velocity), off(300, key)],
  ),
  'a room': [
    ...[set(0, 91, 127), on(1, 60, 100), off(40, 60), set(300, 91, 0), on(301, 60, 100)],
    off(340, 60),
  ],
  'a chorus': [set(0, 93, 127), on(1, 60, 100), off(400, 60), set(700, 93, 0)],
  'hats that end each other': [[0, 46], [150, 42], [200, 46], [300, 44], [400, 49]].map(
    ([at, key]) => [at, 0x99, key, 100],
  ),
}

function controllers(program) {
  const NEXT = 1000
  const messages = [[1, 0xc0, program, 0]]
  const windows = []
  Object.entries(SCENES).forEach(([scene, own], i) => {
    const start = 2 + i * NEXT
    messages.push(...own.map(([at, ...message]) => [start + at, ...message]))
    // Nothing of a scene is heard in the next.
    messages.push(set(start + NEXT - 100, 120, 0), set(start + NEXT - 100, 121, 0))
    for (let at = 0; at < (NEXT - 100) * BLOCK - WINDOW; at += WINDOW) {
      const ms = Math.floor((at * 1000) / RATE)
      windows.push([`program ${program}, ${scene}, at ${ms} ms`, (start + 1) * BLOCK + at])
    }
  })
  messages.sort((a, b) => a[0] - b[0])
  return { messages, windows, blocks: 2 + Object.keys(SCENES).length * NEXT }
}

// ---- How alike ----

const decibels = (energy) => 10 * Math.log10(Math.max(energy / (2 * WINDOW), 1e-30))

/** How alike the waves of a window are and how much louder ours is, or nothing
 *  for a window without a sound in either. */
function compare(theirs, ours, frame) {
  let [both, there, here] = [0, 0, 0]
  for (let i = 2 * frame; i < 2 * (frame + WINDOW); i++) {
    both += theirs[i] * ours[i]
    there += theirs[i] * theirs[i]
    here += ours[i] * ours[i]
  }
  assert.ok(Number.isFinite(both + there + here), `no number at frame ${frame}`)
  if (decibels(Math.max(there, here)) < QUIET) return null
  const alike = both / Math.sqrt(Math.max(there * here, 1e-30))
  return [alike, decibels(here) - decibels(there)]
}

/** Says what is wrong when more windows differ than may, or one by more than it may. */
function judge(name, seen) {
  const differ = (alike, level) => seen.filter((w) => w[1] < alike || Math.abs(w[2]) > level)
  const some = differ(ALIKE, LEVEL)
  for (const [where, alike, level] of some) {
    console.log(`${where}: ${alike.toFixed(4)}, ${level.toFixed(2)} dB`)
  }
  console.log(`${name}: ${some.length} of ${seen.length} windows differ`)
  if (some.length * RARE > seen.length) return [`${name}: too many differ`]
  return differ(LEAST_ALIKE, MOST_LEVEL).length > 0 ? [`${name}: one differs too much`] : []
}

if (!isMainThread) {
  const { module, font, messages, windows, blocks } = workerData
  const theirs = fluidsynth(font, messages, blocks)
  const own = ours(module, font, messages, blocks)
  const seen = windows.map(([where, frame]) => [where, compare(theirs, own, frame)])
  parentPort.postMessage(seen.filter((w) => w[1] !== null).map(([where, how]) => [where, ...how]))
} else {
  const [wasm, ...fonts] = process.argv.slice(2)
  assert.ok(wasm && fonts.length > 0, 'name the WebAssembly and the fonts to compare with')
  const module = arithmetic(wasm)
  const listen = (font, song) =>
    new Promise((done, failed) => {
      const worker = new Worker(new URL(import.meta.url), { workerData: { module, font, ...song } })
      worker.once('message', done)
      worker.once('error', failed)
    })
  const wrong = []
  const folder = mkdtempSync(join(tmpdir(), 'odd-loops-'))
  try {
    const { font, notes } = oddLoops()
    const path = join(folder, 'odd.sf2')
    writeFileSync(path, font)
    const all = presets(font)
    const song = everyInstrument(all, notes)
    // Without the room only the recordings are compared.
    song.messages.unshift(set(0, 91, 0), set(0, 93, 0))
    const seen = await listen(path, song)
    assert.ok(seen.length > all.length * 3, `odd loops: only ${seen.length} windows had sound`)
    wrong.push(...judge('odd loops', seen))
  } finally {
    rmSync(folder, { recursive: true })
  }
  for (const font of fonts) {
    const name = basename(font)
    const all = presets(readFileSync(font))
    const size = Math.ceil(all.length / AT_ONCE)
    const parts = Array.from({ length: AT_ONCE }, (_, i) => all.slice(i * size, (i + 1) * size))
    const played = parts.filter((p) => p.length > 0).map((p) => listen(font, everyInstrument(p)))
    const notes = (await Promise.all(played)).flat()
    assert.ok(notes.length > all.length * 6, `${name}: only ${notes.length} windows had sound`)
    wrong.push(...judge(`${name}, every instrument`, notes))
    const moved = [0, 33, 48, 73].map((program) => listen(font, controllers(program)))
    const scenes = (await Promise.all(moved)).flat()
    const least = moved.length * Object.keys(SCENES).length * 6
    assert.ok(scenes.length > least, `${name}: only ${scenes.length} windows of the scenes had sound`)
    wrong.push(...judge(`${name}, controllers`, scenes))
  }
  assert.deepEqual(wrong, [])
}
