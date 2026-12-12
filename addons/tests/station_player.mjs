// Exercise the shipped player with an audio clock that can outrun the UI thread.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'

const controls = new Map()
function element(id) {
  if (!controls.has(id)) controls.set(id, {
    addEventListener(name, action) { this[name] = action },
    setAttribute() {},
  })
  return controls.get(id)
}
const body = { dataset: {}, classList: { add() {}, remove() {} } }
let now = 100
let correction = 0
const jobs = []
function later(fn, ms) { jobs.push({ at: now + ms / 1000, fn }) }
const settle = () => new Promise(resolve => setImmediate(resolve))
async function tick(second) {
  now = second
  const ready = jobs.filter(job => job.at <= now)
  for (const job of ready) {
    jobs.splice(jobs.indexOf(job), 1)
    await job.fn()
  }
  await settle()
}

const starts = []
const stops = []
class Audio {
  state = 'running'
  get currentTime() { return now - 100 }
  resume() {}
  close() {}
  createGain() { return { gain: {}, connect() {} } }
  createBuffer(channels, frames, rate) {
    const data = Array.from({ length: channels }, () => new Float32Array(frames))
    return { duration: frames / rate, getChannelData: channel => data[channel] }
  }
  createBufferSource() {
    return {
      connect() {},
      stop() { stops.push(this.buffer.getChannelData(0)[0] * 32768) },
      start(at, offset = 0) {
        starts.push({ at: at + 100, offset, sample: this.buffer.getChannelData(0)[0] * 32768 })
      },
    }
  }
}

const rate = 44100
const state = second => ({
  rate, second, source: 'memory', label: '음원 ' + second, elapsed: 0, duration: 7200,
  edition: { programme: {title: '회차'}, local: '2026-12-12T00:00', end: '2026-12-12T02:00' },
  listener_backup: second < 106,
})
let send
async function fetch(path) {
  if (path === '/now') return { ok: true, json: async () => state(now) }
  const body = new ReadableStream({ start(controller) {
    send = seconds => {
      const packets = seconds.map(second => {
        const pcm = Buffer.alloc(rate * 4)
        pcm.writeInt16LE(second)
        if (path === '/stream') return pcm
        return Buffer.concat([Buffer.from(JSON.stringify(state(second)) + '\n'), pcm])
      })
      const all = Buffer.concat(packets)
      // A chunk boundary can fall inside the UTF-8 title or the PCM payload.
      const cut = all.indexOf('음') + 1
      if (cut > 0) controller.enqueue(all.subarray(0, cut))
      controller.enqueue(all.subarray(cut, cut + 512))
      controller.enqueue(all.subarray(cut + 512))
    }
  } })
  return { ok: true, body, headers: new Headers({'Content-Type': 'application/vnd.masc.radio-frames.v1'}) }
}
runInNewContext(readFileSync(new URL('../radio-station/player/station.js', import.meta.url), 'utf8'), {
  document: { body, getElementById: element }, window: { addEventListener() {} },
  location: { hash: '#fixture' }, AudioContext: Audio, fetch, AbortController, TextDecoder,
  Date: class extends Date { static now() { return (now + correction) * 1000 } }, setTimeout: later,
})
await settle()
element('listen').click()
await settle()
send([100])
await tick(102)
assert.equal(starts[0].sample, 100)

// The receiver kept sending while JS was stalled. The previous five seconds
// ended before the UI resumed and must never be played after the live return.
now = 108
send([101, 102, 103, 104, 105, 106, 107])
await settle()
await tick(108)
assert.deepEqual(starts.map(x => x.sample), [100, 106, 107])
assert.equal(element('cue').textContent, '음원 106')
assert.equal(element('badge').textContent, '비상 음원')
await tick(109)
assert.equal(element('cue').textContent, '음원 107')
assert.equal(starts[2].at - starts[1].at, 1)
now = 110.25
send([108])
await settle()
assert.equal(starts.at(-1).offset, 0.25)
assert.equal(starts.at(-1).at, 110.25)

// Wall time can be corrected independently of the running audio clock.
// After a rollback the station waits for a fresh second before publishing.
now = 116
correction = -5
send([110])
await settle()
assert.equal(starts.at(-1).sample, 110)
assert.equal(starts.at(-1).at, 117)

// A forward correction must not leave the old cue scheduled alongside it.
now = 116.25
correction = 5
send([120])
await settle()
assert.ok(stops.includes(110))
assert.equal(starts.at(-1).at, 117)
await tick(117)
assert.equal(element('cue').textContent, '음원 120')
element('listen').click()
