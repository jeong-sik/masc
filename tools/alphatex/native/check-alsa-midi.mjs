// The installed MIDI programs against the ALSA sequencer of a Linux system:
// check-alsa-midi.mjs DIRECTORY, where native-programs.mjs installed them.
// Needs /dev/snd/seq, two "Midi Through" ports (snd-seq-dummy ports=2) and
// aseqdump, which reports what a program that is not ours received.
import assert from 'node:assert/strict'
import { spawn, spawnSync } from 'node:child_process'
import { mkdtemp, rm, writeFile } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as delay } from 'node:timers/promises'

const waitMilliseconds = 10_000
const [installed] = process.argv.slice(2)
assert.ok(installed, 'usage: check-alsa-midi.mjs DIRECTORY')
const root = await mkdtemp(join(tmpdir(), 'masc-alsa-midi-'))
const running = new Set()

// One program that prints lines, with its lines kept in order.
function start(command, args = []) {
  const child = spawn(command, args, { stdio: ['pipe', 'pipe', 'pipe'] })
  const lines = []
  let rest = '', errors = ''
  running.add(child)
  const ended = new Promise((resolve, reject) => {
    child.once('error', reject)
    child.once('close', (code, signal) => { running.delete(child); resolve(code ?? signal) })
  })
  const program = {
    child, lines, ended, onLine() {},
    json: () => lines.map(line => JSON.parse(line)),
    tell: value => child.stdin.write(JSON.stringify(value) + '\n'),
    async until(test, what) {
      const deadline = Date.now() + waitMilliseconds
      while (!test()) {
        if (Date.now() > deadline) assert.fail(`${command} ${args.join(' ')}: no ${what}\n${lines.join('\n')}\n${errors}`)
        await delay(5)
      }
    },
  }
  child.stdin.on('error', () => {})
  child.stderr.setEncoding('utf8').on('data', text => { errors += text })
  child.stdout.setEncoding('utf8').on('data', text => {
    const parts = (rest + text).split('\n')
    rest = parts.pop()
    for (const line of parts) { lines.push(line); program.onLine(line) }
  })
  return program
}
const programs = Object.fromEntries(['music-midi', 'music-midi-clip', 'music-midi-input', 'music-midi-live'].map(name => [name, join(installed, name)]))
function list(name, args, key) {
  const result = spawnSync(programs[name], args, { encoding: 'utf8' })
  assert.equal(result.status, 0, result.stdout + result.stderr)
  return JSON.parse(result.stdout)[key]
}
async function offeredPort(program, name) {
  await program.until(() => program.lines.length > 0, 'MIDI selection catalog')
  const catalog = program.json()[0]
  assert.equal(catalog.kind, 'midi-select', program.lines.join('\n'))
  const options = catalog.ports.filter(port => port.name === name)
  assert.equal(options.length, 1, `${name} in ${JSON.stringify(catalog.ports)}`)
  return options[0].choice
}

// Arms the input program and acknowledges each packet as a consumer does.
async function record(name) {
  const input = start(programs['music-midi-input'], ['--source', 'choose'])
  input.tell(await offeredPort(input, name))
  input.packets = []
  input.onLine = line => {
    const event = JSON.parse(line)
    if (event.kind !== 'midi') return
    input.packets.push(event)
    input.tell({ kind: 'ack', ordinal: event.ordinal })
  }
  await input.until(() => input.lines.length > 1, 'header')
  assert.equal(input.json()[1].kind, 'midi-input')
  input.finish = async () => {
    input.tell({ kind: 'stop' })
    assert.equal(await input.ended, 0, input.lines.join('\n'))
    const last = input.json().at(-1)
    assert.deepEqual([last.kind, last.success, last.discardedPackets], ['stopped', true, '0'])
    return input.packets
  }
  return input
}
async function play(timeline, name) {
  const path = join(root, 'timeline.json')
  await writeFile(path, JSON.stringify(timeline))
  const program = start(programs['music-midi'], ['play', '--file', path, '--destination', 'choose'])
  program.tell(await offeredPort(program, name))
  return program
}
const phrase = seconds => ({ schemaVersion: 1, duration: seconds, events: [
  { kind: 'program', seconds: 0, channel: 1, program: 5 },
  { kind: 'control', seconds: 0, channel: 1, controller: 7, value: 100 },
  { kind: 'on', seconds: 0, channel: 1, pitch: 60, velocity: 100 },
  { kind: 'off', seconds: seconds / 2, channel: 1, pitch: 60 },
] })

try {
  const names = ['Midi Through Port-0', 'Midi Through Port-1']
  for (const [program, args, key] of [['music-midi', ['destinations'], 'destinations'], ['music-midi-input', ['--sources'], 'sources']]) {
    const ports = list(program, args, key)
    for (const name of names) {
      const entry = ports.find(port => port.name === name)
      assert.equal(entry?.selection, 'live')
      assert.equal(entry?.id, undefined)
    }
  }
  console.log('PASS listed the ports')

  // A phrase that one program plays reaches the other one, on time.
  const input = await record(names[0])
  const player = await play(phrase(1), names[0])
  assert.equal(await player.ended, 0, player.lines.join('\n'))
  const heard = await input.finish()
  const find = (word, value) => {
    const found = heard.find(packet => packet.words[0] === word && (value === undefined || packet.words[1] === value))
    assert.ok(found, `${word.toString(16)} in ${JSON.stringify(heard.map(packet => packet.words.map(value => value.toString(16))))}`)
    return found
  }
  find(0x40c10000, 0x05000000)
  find(0x40b10700)
  const on = find(0x40913c00), off = find(0x40813c00)
  const held = Number(BigInt(off.hostTime) - BigInt(on.hostTime)) / 1e9
  assert.ok(Math.abs(held - 0.5) < 0.1, `held for ${held} s`)
  assert.equal(on.timestampOrigin, 'received')
  console.log(`PASS played a phrase into the other program; the note lasted ${held.toFixed(4)} s of 0.5 s`)

  // A SysEx message longer than one ALSA piece arrives whole.
  const payload = Array.from({ length: 700 }, (_, index) => index % 128)
  const dump = await record(names[1])
  const sender = await play({ schemaVersion: 2, duration: 0.5, bindings: [{ port: 0, destination: 'choose' }],
    events: [{ seconds: 0, port: 0, bytes: [0xf0, ...payload, 0xf7] }] }, names[1])
  assert.equal(await sender.ended, 0, sender.lines.join('\n'))
  const received = (await dump.finish()).flatMap(packet => packet.words)
  const bytes = []
  for (let at = 0; at < received.length; at += 2) {
    const [first, second] = [received[at], received[at + 1]]
    if (first >>> 28 !== 3) continue
    const all = [first >>> 8, first, second >>> 24, second >>> 16, second >>> 8, second].map(value => value & 255)
    bytes.push(...all.slice(0, first >>> 16 & 15))
  }
  assert.deepEqual(bytes, payload)
  console.log(`PASS sent ${payload.length} bytes of SysEx whole`)

  // Removing A and opening an identically named B invalidates A's pending choice.
  const listen = async () => {
    const instance = start('stdbuf', ['-oL', 'aseqdump'])
    await instance.until(() => instance.lines.some(line => line.includes('Waiting for data')), 'aseqdump port')
    return instance
  }
  const stalePath = join(root, 'stale-selection.json')
  await writeFile(stalePath, JSON.stringify(phrase(0.1)))
  const a = await listen()
  const stale = start(programs['music-midi'], ['play', '--file', stalePath, '--destination', 'choose'])
  const choice = await offeredPort(stale, 'aseqdump')
  a.child.kill('SIGTERM')
  await a.ended
  const b = await listen()
  stale.tell(choice)
  assert.equal(await stale.ended, 1, stale.lines.join('\n'))
  assert.match(stale.json().at(-1).message, /MIDI catalog changed/)
  const saved = spawnSync(programs['music-midi'],
    ['play', '--file', stalePath, '--destination', '123456'], { encoding: 'utf8' })
  assert.equal(saved.status, 1, saved.stdout + saved.stderr)
  assert.match(saved.stdout + saved.stderr, /does not restore saved device IDs/)
  assert.ok(!b.lines.some(line => /Note on/i.test(line)))
  b.child.kill('SIGTERM')
  await b.ended

  // A program that is not ours hears the same notes; when it goes away, the
  // player stops and says so instead of playing to nobody.
  const listener = start('stdbuf', ['-oL', 'aseqdump'])
  await listener.until(() => listener.lines.some(line => line.includes('Waiting for data')), 'aseqdump port')
  const longer = await play(phrase(60), 'aseqdump')
  await listener.until(() => listener.lines.some(line => /Note on.*1, note 60, velocity 100/.test(line)), 'note')
  assert.ok(listener.lines.some(line => /Program change.*1, program 5/.test(line)), listener.lines.join('\n'))
  listener.child.kill('SIGTERM')
  assert.equal(await longer.ended, 1, longer.lines.join('\n'))
  const last = longer.json().at(-1)
  assert.equal(last.reason, 'destination-unavailable', longer.lines.join('\n'))
  console.log('PASS played to aseqdump and stopped when it left')
} finally {
  for (const child of running) child.kill('SIGKILL')
  await rm(root, { recursive: true, force: true })
}
