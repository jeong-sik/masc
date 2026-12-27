// @vitest-environment jsdom
// This meter uses negative dBFS. happy-dom clamps every reading to [0, 1].
import { afterEach, expect, it, vi } from 'vitest'
import { lineInput } from '../../../../tools/alphatex/studio-web/line-input.mjs'

let current
afterEach(() => {
  current?.destroy()
  current = null
  document.body.replaceChildren()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

const field = name => document.querySelector('[data-line="' + name + '"]')
const click = name => field(name).click()
const select = (name, value) => {
  field(name).value = value
  field(name).dispatchEvent(new Event('change', { bubbles: true }))
}
const slide = (name, value) => {
  field(name).value = String(value)
  field(name).dispatchEvent(new Event('input', { bubbles: true }))
}

function stream(deviceId = 'usb', channelCount = 2) {
  const track = Object.assign(new EventTarget(), {
    label: deviceId, readyState: 'live', muted: false,
    stop: vi.fn(() => { track.readyState = 'ended' }),
    getSettings: () => ({ deviceId, channelCount }),
  })
  return { track, getTracks: () => [track], getAudioTracks: () => [track] }
}

const param = () => ({
  value: 0, cancelScheduledValues() {},
  setValueAtTime(value) { this.value = value },
  setTargetAtTime(value) { this.value = value },
})

// Follow actual node connections. An accidental parallel route would let
// a bypassed effect or a muted input reach the output.
class Clock extends EventTarget {
  currentTime = 0
  state = 'running'
  nodes = []
  samples = [0.5, 0.25]
  destination = { kind: 'destination' }
  close = vi.fn(async () => { this.state = 'closed' })
  resume = vi.fn(async () => { this.state = 'running' })
  node(kind, props) {
    const node = {
      kind, ...props, target: null,
      connect(target, index = 0) {
        if (this.target) throw new Error('Unexpected parallel path from ' + this.kind)
        this.target = target
        this.index = index
        return target
      },
      disconnect() { this.target = null },
    }
    this.nodes.push(node)
    return node
  }
  path() {
    const result = []
    for (let node = this.source; node; node = node.target) {
      if (result.includes(node)) throw new Error('Feedback connection')
      result.push(node)
    }
    return result
  }
  createMediaStreamSource(stream) { return this.source = this.node('input', { stream }) }
  createChannelSplitter(count) { return this.split = this.node('split', { count }) }
  createAnalyser() {
    return this.meter = this.node('meter', {
      getFloatTimeDomainData: vi.fn(buffer => buffer.fill(this.samples[this.split?.index ?? 0])),
    })
  }
  createGain() { return this.node('gain', { gain: param() }) }
  createWaveShaper() { return this.node('shape') }
  createBiquadFilter() { return this.node('eq', { gain: param(), frequency: param() }) }
  createDynamicsCompressor() {
    return this.limiter = this.node('compressor', {
      threshold: param(), knee: param(), ratio: param(), attack: param(), release: param(),
    })
  }
}

function panel() {
  const clocks = [], frames = new Map()
  let sequence = 0
  const report = vi.fn(), life = new AbortController()
  const media = Object.assign(new EventTarget(), {
    getUserMedia: vi.fn(),
    enumerateDevices: vi.fn(async () => [
      { kind: 'audioinput', deviceId: 'usb', label: 'Interface' },
      { kind: 'audioinput', deviceId: 'other', label: 'Interface' },
      { kind: 'videoinput', deviceId: 'video', label: 'Camera' },
    ]),
  })
  vi.stubGlobal('navigator', { mediaDevices: media })
  vi.stubGlobal('AudioContext', class extends Clock {
    constructor() { super(); clocks.push(this) }
  })
  vi.stubGlobal('requestAnimationFrame', callback => {
    frames.set(++sequence, callback)
    return sequence
  })
  vi.stubGlobal('cancelAnimationFrame', id => frames.delete(id))
  const host = document.createElement('div')
  document.body.append(host)
  current = lineInput(host, { signal: life.signal, report })
  const draw = () => {
    const ready = [...frames.values()]
    frames.clear()
    for (const callback of ready) callback()
  }
  async function discover() {
    click('refresh')
    await vi.waitFor(() => expect(field('device').querySelector('[value=usb]')).toBeTruthy())
  }
  async function start(input) {
    media.getUserMedia.mockResolvedValueOnce(input)
    click('connect')
    await vi.waitFor(() => expect(field('controls').hidden).toBe(false))
    return clocks.at(-1)
  }
  return { host, life, report, media, clocks, frames, discover, start, draw }
}

function released(clock, input, frames) {
  expect(input.track.stop).toHaveBeenCalledTimes(1)
  expect(clock.close).toHaveBeenCalledTimes(1)
  expect(frames.size).toBe(0)
  expect(clock.nodes.every(node => !node.target)).toBe(true)
}

it('opens only the exact selected device on a click and meters unprocessed peaks without an output route', async () => {
  const { media, clocks, discover, start, draw, frames } = panel()
  await discover()
  expect(field('device').querySelector('[value=video]')).toBeNull()
  select('device', 'usb')
  expect(media.getUserMedia).not.toHaveBeenCalled()
  expect(clocks).toHaveLength(0)
  const input = stream()
  const audio = await start(input)
  expect(media.getUserMedia).toHaveBeenCalledWith({ video: false, audio: expect.objectContaining({
    deviceId: { exact: 'usb' }, autoGainControl: false, echoCancellation: false, noiseSuppression: false,
  }) })
  expect(audio.path().at(-1)).toBe(audio.meter)
  expect(audio.split.count).toBe(2)
  expect(field('level').value).toBeCloseTo(-6.02)
  click('freeze')
  expect(frames.size).toBe(0)
  audio.samples[0] = 1
  draw()
  expect(field('level').value).toBeCloseTo(-6.02)
  click('freeze')
  expect(field('level').value).toBe(0)
  expect(field('clip').hidden).toBe(false)
  click('connect')
  released(audio, input, frames)
})

it('routes the requested effects independently of the limiter, then mutes when changing channels', async () => {
  const { start, draw } = panel()
  const audio = await start(stream())
  click('monitor')
  expect(audio.path().at(-1)).toBe(audio.destination)
  const output = audio.path().at(-2)
  expect(output.gain.value).toBeGreaterThan(0)
  expect(output.gain.value).toBeLessThan(0.1)
  expect(audio.path()).toContain(audio.limiter)
  expect(audio.path().some(n => n.kind === 'eq')).toBe(false)
  click('bypass')
  slide('low', 6)
  slide('mid', -5)
  slide('high', 3)
  slide('drive', 12)
  expect(audio.path().filter(n => n.kind === 'eq').map(n => n.gain.value)).toEqual([6, -5, 3])
  expect(audio.path().find(n => n.kind === 'gain').gain.value).toBeCloseTo(10 ** (12 / 20))
  slide('volume', -6)
  expect(output.gain.value).toBeCloseTo(10 ** (-6 / 20))
  click('bypass')
  expect(audio.path().some(n => n.kind === 'eq')).toBe(false)
  expect(audio.path()).toContain(audio.limiter)
  click('limiter')
  expect(audio.path()).not.toContain(audio.limiter)
  expect(audio.path().at(-1)).toBe(audio.destination)
  click('monitor')
  expect(audio.path().at(-1)).toBe(audio.meter)
  audio.samples[0] = 0.1
  draw()
  expect(field('level').value).toBeCloseTo(-20)
  click('monitor')
  expect(output.gain.value).toBeLessThan(0.1)
  select('channel', '1')
  expect(audio.split.index).toBe(1)
  expect(field('level').value).toBeCloseTo(-12.04)
  expect(audio.path().at(-1)).toBe(audio.meter)
  expect(output.target).toBeNull()
})

it('recovers from denial and stops a late grant without disturbing its replacement', async () => {
  const { media, clocks, start, report } = panel()
  media.getUserMedia.mockRejectedValueOnce(new DOMException('Denied', 'NotAllowedError'))
  click('connect')
  await vi.waitFor(() => expect(report).toHaveBeenCalledWith(expect.any(String), true))
  expect(clocks[0].close).toHaveBeenCalledTimes(1)
  const pending = Promise.withResolvers()
  media.getUserMedia.mockReturnValueOnce(pending.promise)
  click('connect')
  click('connect')
  expect(clocks[1].close).toHaveBeenCalledTimes(1)
  const active = stream('other'), stale = stream()
  const audio = await start(active)
  pending.resolve(stale)
  await vi.waitFor(() => expect(stale.track.stop).toHaveBeenCalledTimes(1))
  expect(active.track.stop).not.toHaveBeenCalled()
  expect(audio.source.stream).toBe(active)
  expect(audio.path().at(-1)).toBe(audio.meter)
})

it('releases a grant after the owner aborts while permission is pending', async () => {
  const { media, clocks, life, frames } = panel()
  const pending = Promise.withResolvers(), late = stream()
  media.getUserMedia.mockReturnValueOnce(pending.promise)
  click('connect')
  life.abort()
  pending.resolve(late)
  await vi.waitFor(() => expect(late.track.stop).toHaveBeenCalledTimes(1))
  expect(clocks[0].source).toBeUndefined()
  released(clocks[0], late, frames)
})

it('requires a new connection after choosing another device, unplugging or ending a track', async () => {
  const { discover, media, frames, start } = panel()
  await discover()
  select('device', 'usb')
  const first = stream(), next = stream('other')
  const original = await start(first)
  click('monitor')
  select('device', 'other')
  released(original, first, frames)
  expect(media.getUserMedia).toHaveBeenCalledTimes(1)
  const audio = await start(next)
  expect(audio.path().at(-1)).toBe(audio.meter)
  first.track.dispatchEvent(new Event('ended'))
  expect(next.track.stop).not.toHaveBeenCalled()
  media.dispatchEvent(new Event('devicechange'))
  released(audio, next, frames)
  expect(media.getUserMedia).toHaveBeenCalledTimes(2)
  const last = stream('other')
  const final = await start(last)
  last.track.dispatchEvent(new Event('ended'))
  released(final, last, frames)
})

it('discards an old device list and releases the active input if the selected ID later disappears', async () => {
  const { media, start, discover, frames } = panel()
  await discover()
  select('device', 'usb')
  const old = Promise.withResolvers()
  media.enumerateDevices.mockReturnValueOnce(old.promise)
  click('refresh')
  const input = stream()
  const audio = await start(input)
  old.resolve([])
  await old.promise
  expect(field('device').value).toBe('usb')
  expect(input.track.stop).not.toHaveBeenCalled()
  media.enumerateDevices.mockResolvedValueOnce([])
  click('refresh')
  await vi.waitFor(() => expect(input.track.stop).toHaveBeenCalledTimes(1))
  released(audio, input, frames)
  expect(media.getUserMedia).toHaveBeenCalledTimes(1)
})

it('does not accept a different interface and uses a mono return without creating silent channels', async () => {
  const { media, discover, clocks, start, frames } = panel()
  await discover()
  select('device', 'usb')
  const wrong = stream('other')
  media.getUserMedia.mockResolvedValueOnce(wrong)
  click('connect')
  await vi.waitFor(() => expect(wrong.track.stop).toHaveBeenCalledTimes(1))
  released(clocks[0], wrong, frames)
  expect(clocks[0].source).toBeUndefined()
  const audio = await start(stream('usb', 1))
  expect(field('channel').disabled).toBe(true)
  expect(audio.source.target).toBe(audio.meter)
  expect(field('level').value).toBeCloseTo(-6.02)
})

it('pauses metering and disconnects monitoring on track mute and audio interruption', async () => {
  const { frames, start } = panel()
  const input = stream()
  const audio = await start(input)
  click('monitor')
  input.track.muted = true
  input.track.dispatchEvent(new Event('mute'))
  expect(frames.size).toBe(0)
  expect(audio.path()).not.toContain(audio.destination)
  input.track.muted = false
  input.track.dispatchEvent(new Event('unmute'))
  expect(frames.size).toBe(1)
  expect(audio.path()).not.toContain(audio.destination)
  click('monitor')
  audio.state = 'suspended'
  audio.dispatchEvent(new Event('statechange'))
  expect(frames.size).toBe(0)
  expect(audio.path()).not.toContain(audio.destination)
  click('resume')
  await vi.waitFor(() => expect(frames.size).toBe(1))
  expect(audio.resume).toHaveBeenCalledTimes(1)
  expect(audio.path()).not.toContain(audio.destination)
})

it.each(['hidden', 'pagehide', 'abort', 'destroy', 'tool tab'])('releases an active stream on %s even with the meter paused', async reason => {
  const { host, life, start, frames, media } = panel()
  const input = stream()
  const audio = await start(input)
  click('monitor')
  click('freeze')
  if (reason === 'hidden') {
    vi.spyOn(document, 'hidden', 'get').mockReturnValue(true)
    document.dispatchEvent(new Event('visibilitychange'))
  } else if (reason === 'tool tab') {
    host.hidden = true
    await vi.waitFor(() => expect(input.track.stop).toHaveBeenCalledTimes(1))
  } else if (reason === 'pagehide') window.dispatchEvent(new Event('pagehide'))
  else if (reason === 'abort') life.abort()
  else current.destroy()
  expect(input.track.stop).toHaveBeenCalledTimes(1)
  current.destroy()
  released(audio, input, frames)
  expect(media.getUserMedia).toHaveBeenCalledTimes(1)
})

it('stops a failed graph or invalid meter and allows a clean later connection', async () => {
  const { media, clocks, report, start, frames, draw } = panel()
  const bad = stream()
  vi.spyOn(Clock.prototype, 'createBiquadFilter').mockImplementationOnce(() => { throw new Error('No filter') })
  media.getUserMedia.mockResolvedValueOnce(bad)
  click('connect')
  await vi.waitFor(() => expect(report).toHaveBeenCalledTimes(1))
  released(clocks[0], bad, frames)
  const next = stream()
  const sound = await start(next)
  sound.samples[0] = Number.NaN
  draw()
  released(sound, next, frames)
  expect(report).toHaveBeenCalledTimes(2)
})
