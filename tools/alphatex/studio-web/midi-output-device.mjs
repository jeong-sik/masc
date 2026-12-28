import { channelBytes } from '../midi-source.mjs'

const noteOff = 0x80, noteOn = 0x90, control = 0xb0, pitchBend = 0xe0
const sustain = 64, allSoundOff = 120, allNotesOff = 123, center = 64
const channelMask = 0x0f, commandMask = 0xf0
// Refresh several times within the queued window. The port timestamps,
// not the refresh rate, determine when the individual notes sound.
const aheadMs = 100, refreshMs = 25

// A port can finish opening after stop(), or close after another play().
// Order those commands per output, including across dialog lifetimes.
// A slow port must not delay the selection of a different device.
const ports = new WeakMap()
function portCommand(output, operation, command) {
  const queue = ports.get(output) ?? { next: Promise.resolve() }
  const work = queue.next.then(() => {
    // A queued replacement cannot assume that a rejected close took
    // effect. Pass its error to the replacement before sending any notes.
    if (operation === 'open' && queue.closeError) throw queue.closeError
    return command()
  })
  function settled() {
    if (queue.next === barrier) ports.delete(output)
  }
  const barrier = work.then(settled, error => {
    if (operation === 'close') queue.closeError = errorOf(error)
    settled()
  })
  queue.next = barrier
  ports.set(output, queue)
  return work
}

function voiceOf(channels, channel) {
  if (!channels.has(channel)) channels.set(channel, { keys: new Map(), pedal: false, bend: false })
  return channels.get(channel)
}

function remember(channels, [status, key, value]) {
  const voice = voiceOf(channels, status & channelMask), kind = status & commandMask
  if (kind === noteOn || kind === noteOff) {
    const count = voice.keys.get(key) ?? 0
    if (kind === noteOn && value) voice.keys.set(key, count + 1)
    else if (count > 1) voice.keys.set(key, count - 1)
    else voice.keys.delete(key)
  } else if (kind === control) {
    if (key === sustain) voice.pedal = value !== 0
    if (key === allSoundOff || key === allNotesOff) voice.keys.clear()
  } else if (kind === pitchBend) voice.bend = key !== 0 || value !== center
}

// A loop only needs the releases missing from the passage. When the user
// stops, also silence the channel in case the device missed a release.
function* releases(channels, reason) {
  const stop = reason !== 'loop'
  for (const [channel, { keys, pedal, bend }] of channels) {
    if (stop || pedal) yield [control | channel, sustain, 0]
    for (const [key, count] of keys) for (let i = 0; i < count; i++) yield [noteOff | channel, key, 0]
    if (stop) yield [control | channel, allNotesOff, 0]
    if (reason === 'interrupted') yield [control | channel, allSoundOff, 0]
    if (stop || bend) yield [pitchBend | channel, 0, center]
  }
}

function snapshot(plan, loop) {
  const { channels, duration, events } = plan
  if (typeof loop !== 'boolean' || !Number.isFinite(duration) || duration <= 0 || duration > Number.MAX_SAFE_INTEGER ||
      !Array.isArray(events) || !events.length || !Array.isArray(channels) || !channels.length)
    throw new Error('외부 MIDI로 연주할 구간과 채널을 확인하세요.')
  const allowed = new Set()
  for (const channel of channels) {
    if (!Number.isInteger(channel) || channel < 0 || channel > channelMask || allowed.has(channel))
      throw new Error('외부 MIDI 채널이 겹치거나 범위를 벗어납니다.')
    allowed.add(channel)
  }
  const messages = [], final = new Map()
  for (const event of events) {
    const at = event?.at
    if (!Number.isFinite(at) || at < (messages.at(-1)?.at ?? 0) || at > duration)
      throw new Error('외부 MIDI 메시지 순서와 연주 시각을 확인하세요.')
    if (!Array.isArray(event.bytes) && !(event.bytes instanceof Uint8Array))
      throw new Error('MIDI 채널 메시지의 바이트를 확인하세요.')
    const bytes = channelBytes(Array.from(event.bytes))
    if (!allowed.has(bytes[0] & channelMask)) throw new Error('선택하지 않은 채널의 MIDI 메시지가 있습니다.')
    messages.push({ at, bytes })
    if (loop) remember(final, bytes)
  }
  if (loop) for (const bytes of releases(final, 'loop')) messages.push({ at: duration, bytes })
  return { duration, messages, loop }
}

const connected = output => output.state === 'connected' && output.connection === 'open'
const lostPort = 'MIDI 출력 기기의 연결이 끊겼습니다.'
const errorOf = value => value instanceof Error ? value : new Error(String(value))

// A note-off already queued for a later tick will itself be cancelled by
// clear(). Count only the attacks and releases whose time actually came.
function account(session, time) {
  const { queued, sounding } = session
  let count = 0
  while (count < queued.length && queued[count].at <= time) remember(sounding, queued[count++].bytes)
  if (count) queued.splice(0, count)
}

export function midiOutputDevice({ changed, ended, failed,
  now = () => performance.now(), schedule = setTimeout, cancel = clearTimeout }) {
  let current, dead = false
  const live = session => !dead && current === session && !session.closing

  function clock(session) {
    const time = now()
    if (!Number.isFinite(time) || time < (session.lastTime ?? 0)) throw new Error('MIDI 출력 시각을 확인할 수 없습니다.')
    session.lastTime = time
    return time
  }

  async function finish(session, completed, error) {
    const { output } = session
    session.closing = true
    const issues = error ? [errorOf(error)] : []
    function attempt(action) {
      try { action() } catch (problem) { issues.push(errorOf(problem)) }
    }
    if (session.timer !== undefined) attempt(() => cancel(session.timer))
    if (session.started !== undefined) {
      attempt(() => clock(session))
      account(session, session.lastTime)
      attempt(() => output.clear())
      // send() can implicitly reopen a closed output. Never reconnect a
      // device which was unplugged or closed outside this session.
      if (connected(output)) {
        for (const bytes of releases(session.sounding, completed ? 'ended' : 'interrupted')) {
          if (!connected(output)) break
          attempt(() => output.send(bytes))
        }
      }
    }
    if (session.requested) {
      try { await portCommand(output, 'close', () => output.close()) }
      catch (problem) { issues.push(errorOf(problem)) }
    }
    if (dead || current !== session) return
    current = null
    if (issues.length) {
      const messages = [...new Set(issues.map(issue => issue.message))]
      failed(new Error('외부 MIDI 연주를 중지했습니다. ' + messages.join(' · '), { cause: issues[0] }))
    } else if (completed && !session.cancelled) ended()
  }

  function close(session, completed, error) {
    if (!session.closing) session.closed = finish(session, completed, error)
    return session.closed
  }
  function stop() {
    if (!current) return Promise.resolve()
    current.cancelled = true
    return close(current, false)
  }

  function pump(session, first) {
    if (!live(session)) return
    session.timer = undefined
    try {
      const { output, messages, started, duration, loop } = session
      if (!connected(output)) throw new Error(lostPort)
      const time = first ?? clock(session)
      account(session, time)
      // Bound the queue to one period even for a very short loop.
      const horizon = time + Math.min(aheadMs, duration)
      while (session.index < messages.length) {
        const { at, bytes } = messages[session.index]
        const base = started + session.lap * duration
        const end = started + (session.lap + 1) * duration
        if (!(end > base)) throw new Error('반복할 MIDI 구간이 너무 짧습니다.')
        const timestamp = at === duration ? end : base + at
        if (timestamp > horizon) break
        if (timestamp < time) throw new Error('전송 시각을 놓쳤습니다. 연주할 구간을 다시 시작하세요.')
        if (!connected(output)) throw new Error(lostPort)
        voiceOf(session.sounding, bytes[0] & channelMask)
        session.queued.push({ at: timestamp, bytes })
        output.send(bytes, timestamp)
        if (!live(session)) return
        session.index++
        if (loop && session.index === messages.length) {
          session.index = 0
          session.lap++
        }
      }
      // Use the very same origin as the scheduled messages, including
      // when subtracting fractional milliseconds rounds across a boundary.
      let lap = loop ? Math.floor((time - started) / duration) : 0
      if (loop && time >= started + (lap + 1) * duration) lap++
      else if (loop && time < started + lap * duration) lap--
      const complete = !loop && time >= started + duration
      const elapsed = complete ? duration : time - (started + lap * duration)
      changed({ elapsed, pass: lap + 1 })
      if (!live(session)) return
      if (complete) return close(session, true)
      const delay = Math.min(refreshMs, loop ? duration / 2 : duration - elapsed)
      session.timer = schedule(() => pump(session), Math.max(1, Math.ceil(delay)))
    } catch (error) {
      if (live(session)) return close(session, false, errorOf(error))
    }
  }

  async function play(output, plan, loop = false) {
    if (dead) return
    stop()
    const session = current = { output, index: 0, lap: 0, sounding: new Map(), queued: [] }
    try {
      Object.assign(session, snapshot(plan, loop))
      if (output?.state !== 'connected' || ['open', 'send', 'clear', 'close'].some(key => typeof output[key] !== 'function'))
        throw new Error('사용할 수 있는 MIDI 출력 기기를 선택하세요.')
      await portCommand(output, 'open', () => {
        if (!live(session)) return
        if (output.state !== 'connected') throw new Error(lostPort)
        session.requested = true
        return output.open()
      })
      if (!live(session)) return
      if (!connected(output)) throw new Error('MIDI 출력 포트를 열지 못했습니다.')
      session.started = clock(session)
      return pump(session, session.started)
    } catch (error) {
      if (live(session)) return close(session, false, errorOf(error))
    }
  }

  function destroy() {
    dead = true
    return stop()
  }
  return { play, stop, destroy }
}
