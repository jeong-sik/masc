import test from 'node:test'
import assert from 'node:assert/strict'
import { midiOutputDevice } from '../studio-web/midi-output-device.mjs'

const event = (at, ...bytes) => ({ at, bytes })
const score = (duration = 500) => ({ channels: [2], duration, events: [
  event(0, 0xc2, 24), event(0, 0x92, 60, 89), event(duration, 0x82, 60, 0),
] })

function clock(start = 1500.25) {
  let time = start, next = 0
  const timers = new Map()
  function schedule(run, delay) {
    assert.ok(delay > 0)
    const id = next++
    timers.set(id, { at: time + delay, run })
    return id
  }
  // Advance by a normal series of callbacks or one delayed wake-up.
  async function advance(ms, late = false) {
    const target = time + ms
    while (timers.size) {
      assert.equal(timers.size, 1)
      const [id, { at, run }] = timers.entries().next().value
      if (at > target) break
      time = late ? target : at
      timers.delete(id)
      await run()
    }
    time = target
  }
  return { now: () => time, schedule, cancel: id => timers.delete(id), timers, advance }
}

function port(time, actions = {}) {
  const calls = [], scheduled = [], queue = [], played = [], immediate = []
  function flush() {
    while (queue.length && queue[0].at <= time.now()) played.push(queue.shift().bytes)
  }
  return {
    calls, scheduled, played, queue, immediate, state: 'connected', connection: 'closed',
    async open() {
      calls.push('open')
      await actions.open?.()
      this.connection = 'open'
      return this
    },
    send(bytes, at) {
      assert.equal(this.connection, 'open')
      assert.equal(this.state, 'connected')
      calls.push('send')
      actions.send?.(bytes)
      if (at === undefined) {
        immediate.push([...bytes])
        played.push([...bytes])
      } else {
        assert.ok(at >= time.now())
        const message = event(at, ...bytes)
        scheduled.push(message)
        queue.push(message)
        flush()
      }
    },
    clear() {
      calls.push('clear')
      flush()
      queue.length = 0
      actions.clear?.()
    },
    async close() {
      calls.push('close')
      await actions.close?.()
      this.connection = 'closed'
      return this
    },
  }
}

function harness(time = clock(), options = {}) {
  const changes = [], failures = [], ends = []
  const device = midiOutputDevice({ ...time, changed: point => changes.push(point),
    failed: error => failures.push(error), ended: () => ends.push(time.now()), ...options })
  return { time, device, changes, failures, ends }
}

test('schedules only nearby events, retains simultaneous ordering and snapshots bytes before opening', async () => {
  const { time, device, changes, ends, failures } = harness()
  const output = port(time), start = time.now(), source = score(475)
  source.events.splice(2, 0, event(275, 0x82, 60, 0), event(275, 0x92, 60, 103))
  const expected = source.events.map(e => event(start + e.at, ...e.bytes))
  const opening = device.play(output, source, false)
  source.events[1].bytes[1] = 40
  source.events[2].at = 420
  source.channels[0] = 7
  source.events.pop()
  source.duration = 1
  await opening
  assert.deepEqual(changes, [{ elapsed: 0, pass: 1 }])
  assert.deepEqual(output.scheduled, expected.slice(0, 2))
  await time.advance(474)
  assert.deepEqual(output.scheduled, expected)
  assert.deepEqual(ends, [])
  await time.advance(1)
  assert.deepEqual(output.played.slice(0, 5), expected.map(e => e.bytes))
  assert.deepEqual(changes.at(-1), { elapsed: 475, pass: 1 })
  assert.deepEqual(ends, [start + 475])
  assert.deepEqual(output.immediate, [[0xb2, 64, 0], [0xb2, 123, 0], [0xe2, 0, 64]])
  assert.equal(output.calls.at(-1), 'close')
  assert.equal(time.timers.size, 0)
  assert.deepEqual(failures, [])
})

test('stop cancels a queued release and future attack and silences just the sounding channel', async () => {
  const { time, device, ends, failures } = harness()
  const output = port(time)
  await device.play(output, { channels: [7], duration: 300, events: [
    event(0, 0xb7, 64, 127), event(0, 0xe7, 10, 71), event(5, 0x97, 62, 80),
    event(60, 0x87, 62, 0), event(80, 0x97, 64, 93),
  ] })
  await time.advance(20)
  const stale = time.timers.get(0).run
  await device.stop()
  assert.equal(output.queue.length, 0)
  assert.equal(time.timers.size, 0)
  assert.deepEqual(output.immediate, [[0xb7, 64, 0], [0x87, 62, 0], [0xb7, 123, 0], [0xb7, 120, 0], [0xe7, 0, 64]])
  assert.deepEqual(output.calls.slice(-7), ['clear', 'send', 'send', 'send', 'send', 'send', 'close'])
  assert.equal(output.played.some(([status, pitch]) => status === 0x97 && pitch === 64), false)
  const count = output.calls.length
  stale()
  await device.stop()
  await device.destroy()
  await device.play(output, score())
  assert.equal(output.calls.length, count)
  assert.deepEqual([...ends, ...failures], [])
})

test('fractional loop periods follow the original clock despite jitter and release before each new attack', async () => {
  const { time, device, changes, ends, failures } = harness()
  const start = time.now(), output = port(time), duration = 125.375
  await device.play(output, { duration, channels: [0], events: [
    event(0, 0x90, 48, 91), event(40, 0xb0, 64, 127), event(50, 0xe0, 0, 70),
  ] }, true)
  for (let i = 0; i < 60; i++) await time.advance(i % 2 ? 36 : 43, true)
  const attacks = output.scheduled.filter(e => e.bytes[0] === 0x90)
  assert.ok(attacks.length > 15)
  for (const [pass, attack] of attacks.entries()) {
    assert.equal(attack.at, start + pass * duration)
    if (pass) assert.deepEqual(output.scheduled.filter(e => e.at === attack.at).map(e => e.bytes),
      [[0xb0, 64, 0], [0x80, 48, 0], [0xe0, 0, 64], [0x90, 48, 91]])
  }
  const total = time.now() - start
  assert.deepEqual(changes.at(-1), { elapsed: total % duration, pass: Math.floor(total / duration) + 1 })
  await device.stop()
  assert.deepEqual([...ends, ...failures], [])
})

test('short loops keep only a period queued and a zero-velocity release is not an extra attack', async () => {
  const { time, device, changes } = harness()
  const output = port(time), start = time.now()
  await device.play(output, { channels: [9], duration: 10,
    events: [event(0, 0x99, 38, 112), event(6, 0x99, 38, 0)] }, true)
  assert.deepEqual(output.scheduled.map(e => e.at - start), [0, 6, 10])
  await time.advance(20)
  assert.deepEqual(changes.at(-1), { elapsed: 0, pass: 3 })
  assert.equal(output.scheduled.at(-1).at, start + 30)
  await time.advance(9)
  await device.stop()
  assert.ok(!output.immediate.some(e => e[0] === 0x89))
})

test('a missed attack stops output without playing a burst, but an unbroken rest can span a late wake-up', async () => {
  const { time, device, failures, ends } = harness()
  const output = port(time)
  await device.play(output, { channels: [1], duration: 800, events: [
    event(0, 0x91, 48, 81), event(225, 0x81, 48, 0), event(250, 0x91, 50, 92),
  ] })
  await time.advance(450, true)
  assert.equal(output.scheduled.length, 1)
  assert.deepEqual(output.immediate[1], [0x81, 48, 0])
  assert.match(failures[0].message, /시각/)
  assert.equal(ends.length, 0)
  await device.play(output, score(1000))
  await time.advance(675, true)
  await time.advance(325)
  assert.equal(ends.length, 1)
  assert.equal(failures.length, 1)
})

test('a late open closes without sending and never holds up a different output', async () => {
  const { time, device, failures, changes } = harness()
  const gate = Promise.withResolvers()
  const first = port(time, { open: () => gate.promise }), second = port(time)
  const starting = device.play(first, score())
  await Promise.resolve()
  assert.deepEqual(first.calls, ['open'])
  const closing = device.stop()
  await device.play(second, score())
  assert.ok(second.scheduled.length)
  gate.resolve()
  await Promise.all([starting, closing])
  assert.deepEqual(first.calls, ['open', 'close'])
  assert.equal(second.connection, 'open')
  assert.deepEqual(changes, [{ pass: 1, elapsed: 0 }])
  await device.destroy()
  assert.equal(second.connection, 'closed')
  assert.deepEqual(failures, [])
})

test('a new dialog using the same output waits for the cancelled open and close', async () => {
  const time = clock(), first = harness(time), next = harness(time)
  const opening = Promise.withResolvers(), closing = Promise.withResolvers(), beganClose = Promise.withResolvers()
  const output = port(time, {
    open: () => opening.promise,
    close() { beganClose.resolve(); return closing.promise },
  })
  const start = first.device.play(output, score())
  await Promise.resolve()
  const stop = first.device.destroy()
  const restart = next.device.play(output, score())
  opening.resolve()
  await beganClose.promise
  assert.deepEqual(output.calls, ['open', 'close'])
  closing.resolve()
  await Promise.all([start, stop, restart])
  assert.deepEqual(output.calls.slice(0, 3), ['open', 'close', 'open'])
  assert.equal(output.connection, 'open')
  assert.equal(first.changes.length, 0)
  assert.equal(next.changes.length, 1)
  await next.device.stop()
})

test('a direct restart cannot send into a port whose previous close failed', async () => {
  const { time, device, failures, ends } = harness()
  const output = port(time, { close() { throw new Error('still in use') } })
  await device.play(output, score())
  const before = output.scheduled.length
  await device.play(output, score())
  assert.equal(output.scheduled.length, before)
  assert.deepEqual(output.calls.filter(c => c !== 'send'), ['open', 'clear', 'close'])
  assert.equal(failures.length, 1)
  assert.match(failures[0].message, /still in use/)
  assert.deepEqual(ends, [])
})

test('a synchronous stop from the change listener cannot re-arm the timer', async () => {
  const time = clock()
  let stopped
  const { device, ends, failures } = harness(time, { changed() { stopped = device.stop() } })
  const output = port(time)
  await device.play(output, score())
  await stopped
  assert.equal(output.connection, 'closed')
  assert.equal(time.timers.size, 0)
  assert.deepEqual([...ends, ...failures], [])
})

test('a failed release does not prevent clearing, silencing other channels or closing the device', async () => {
  const { time, device, failures, ends } = harness()
  const output = port(time, {
    send(bytes) { if (bytes[0] === 0x80) throw new Error('off rejected') },
    clear() { throw new Error('clear rejected') },
    close() { throw new Error('close rejected') },
  })
  await device.play(output, { duration: 700, channels: [0, 3], events: [event(0, 0x90, 60, 98), event(0, 0x93, 67, 99)] })
  await device.stop()
  assert.equal(output.calls.at(-1), 'close')
  assert.deepEqual(output.immediate.at(-1), [0xe3, 0, 64])
  assert.equal(ends.length, 0)
  assert.equal(failures.length, 1)
  for (const reason of ['off rejected', 'clear rejected', 'close rejected']) assert.ok(failures[0].message.includes(reason))
})

test('a rejected open, send failure and externally closed output each complete as one error', async () => {
  for (const fault of ['open', 'send', 'closed', 'disconnected', 'timer', 'clock']) {
    const reject = () => { throw new Error(fault) }
    const time = clock(), start = time.now()
    const { device, failures, ends } = harness(time, {
      schedule: fault === 'timer' ? reject : time.schedule,
      now: () => fault === 'clock' && time.now() > start ? NaN : time.now(),
    })
    const output = port(time, { [fault]: reject })
    await device.play(output, score())
    if (fault === 'clock') {
      await time.advance(25)
      assert.deepEqual(output.immediate[1], [0x82, 60, 0])
    }
    if (fault === 'closed' || fault === 'disconnected') {
      if (fault === 'closed') output.connection = 'closed'
      else output.state = 'disconnected'
      await time.advance(25)
      assert.equal(output.immediate.length, 0)
    }
    assert.equal(output.calls.at(-1), 'close')
    assert.equal(failures.length, 1)
    assert.ok(failures[0] instanceof Error)
    assert.equal(ends.length, 0)
    assert.equal(time.timers.size, 0)
  }
})

test('invalid timing, routes, SysEx, running status and concatenated messages never reach open()', async () => {
  const { time, device, failures } = harness()
  const output = port(time)
  const invalid = [{ duration: 0 }, { duration: Infinity }, { channels: [2, 2] }, { channels: [16] },
    { channels: [1] }, { events: [] }, { events: [event(4, 0xc2, 0), event(2, 0xc2, 1)] },
    ...[NaN, -1, 501].map(at => ({ events: [event(at, 0xc2, 1)] })),
    ...[[0xf0, 0, 0xf7], [0xff], [61, 0], [0x92, 60, 128], [0x92, , 0], [0xc2, 4, 0xc2, 5]]
      .map(bytes => ({ events: [{ at: 0, bytes }] }))]
  for (const bad of invalid) await device.play(output, { ...score(), ...bad })
  assert.equal(failures.length, invalid.length)
  assert.deepEqual(output.calls, [])
})
