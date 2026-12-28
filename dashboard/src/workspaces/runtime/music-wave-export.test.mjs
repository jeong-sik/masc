import { expect, it, onTestFinished, vi } from 'vitest'
import { openWaveExport } from '../../../../tools/alphatex/studio-web/wave-export.mjs'

function recording(solo = false) {
  return {
    name: 'My <svg> track.wav', volume: 0.65,
    source: { solo, points: [{ tick: 0, seconds: 0 }],
      clip: { sampleRate: 48000, channels: [Float32Array.of(0, 0.25, -0.25, 0)] } },
  }
}

function setup(backing) {
  const host = document.createElement('div')
  document.body.append(host)
  const controller = new AbortController(), requests = [], downloads = []
  const encode = vi.fn(() => ({ bytes: Uint8Array.of(64), bars: [{ tick: 21, end: 84 }] }))
  const closed = vi.fn()
  const panel = openWaveExport(host, {
    title: 'A/B<svg>', tracks: [{ id: 0, name: 'Lead' }, { id: 1, name: 'Bass' }],
    ranges: [{ label: '선택', ticks: ({ bars }) => ({ startTick: bars[0].tick, endTick: bars[0].end }) }],
    performance: encode, closed, backing,
    bridge: {
      signal: controller.signal,
      renderWave: (bytes, signal, options) => new Promise((resolve, reject) => {
        requests.push({ bytes, signal, ...options, resolve, reject })
      }),
    },
  })
  const blob = new Blob(['PCM'], { type: 'audio/wav' })
  const url = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:wave')
  vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function () {
    downloads.push(this.download)
  })
  onTestFinished(() => {
    panel.destroy()
    host.remove()
    vi.restoreAllMocks()
  })
  const get = name => host.querySelector('[data-wave=' + name + ']')
  const choose = (name, value) => {
    get(name).value = value
    get(name).dispatchEvent(new Event('change', { bubbles: true }))
  }
  const run = async () => {
    get('run').click()
    await Promise.resolve()
    return requests.at(-1)
  }
  return { get, choose, run, controller, closed, downloads, blob, url, encode, host }
}

it('exports the selected part and occurrence, then the whole mix without changing playback', async () => {
  const { get, run, encode, url, blob, downloads, host } = setup()
  expect(host.querySelector('svg')).toBeNull()
  expect(get('backingRow').hidden).toBe(true)
  expect(get('backing').disabled).toBe(true)
  get('track').value = '1'
  get('range').value = '1'
  const part = await run()
  expect(encode).toHaveBeenCalledWith(0)
  expect(part.range).toEqual({ startTick: 21, endTick: 84 })
  expect(part.bytes).toEqual(Uint8Array.of(64))
  part.onProgress(0.6)
  expect(get('progress').value).toBe(0.6)
  part.resolve(blob)
  await Promise.resolve()
  expect(url).toHaveBeenCalledWith(blob)
  expect(downloads).toEqual(['A-B<svg>-1-Lead-선택.wav'])
  get('track').value = get('range').value = '0'
  const full = await run()
  expect(encode).toHaveBeenLastCalledWith(undefined)
  expect(full.range).toBeNull()
  full.resolve(blob)
  await Promise.resolve()
  expect(downloads[1]).toBe('A-B<svg>.wav')
})

it('requires a fresh mix choice for each range and export while retaining the original sample buffers', async () => {
  const backing = recording(true)
  const { get, choose, run, encode, blob, host, downloads } = setup(backing)
  const include = get('backing')
  expect(get('backingRow').hidden).toBe(false)
  expect(get('backingName').textContent).toContain(backing.name)
  expect(get('backingName').textContent).toContain('65%')
  expect(host.querySelector('svg')).toBeNull()
  expect(get('backingSolo').hidden).toBe(false)
  expect(include.getAttribute('aria-description')).toContain(get('backingSolo').textContent)
  expect(include.checked).toBe(false)
  const dry = await run()
  expect(dry).not.toHaveProperty('backing')
  expect(encode.mock.calls[0]).toEqual([undefined])
  dry.resolve(blob)
  await Promise.resolve()

  include.click()
  expect(include.checked).toBe(true)
  choose('range', '1')
  expect(include.checked).toBe(false)
  include.click()
  get('metronome').click()
  get('countIn').click()
  const take = await run()
  expect(include.disabled).toBe(true)
  expect(encode.mock.calls[1]).toEqual([undefined, { backing: true }])
  expect(take.range).toEqual({ startTick: 21, endTick: 84 })
  expect(take.backing).toEqual({ source: backing.source, volume: backing.volume })
  expect(take.backing.source.clip.channels[0]).toBe(backing.source.clip.channels[0])
  expect(take.countIn).toBe(true)
  expect(take.metronome).toBe(true)
  take.resolve(blob)
  await Promise.resolve()
  expect(downloads).toHaveLength(2)
  expect(include.checked).toBe(false)
  expect(include.disabled).toBe(false)
  const again = await run()
  expect(again).not.toHaveProperty('backing')
  expect(encode.mock.calls[2]).toEqual([undefined])
})

it('drops backing consent on cancel, validation failure or render failure and ignores a late result', async () => {
  const { get, choose, run, encode, downloads, blob } = setup(recording())
  expect(get('backingSolo').hidden).toBe(true)
  const include = get('backing')
  include.click()
  choose('level', 'rms')
  get('rmsDb').value = '2'
  get('run').click()
  expect(encode).not.toHaveBeenCalled()
  expect(get('rmsDb').getAttribute('aria-invalid')).toBe('true')
  expect(include.checked).toBe(false)
  choose('level', 'playback')
  include.click()
  const cancelled = await run()
  expect(cancelled.backing.source.solo).toBe(false)
  get('cancel').click()
  expect(cancelled.signal.aborted).toBe(true)
  expect(include.checked).toBe(false)
  const clean = await run()
  expect(clean).not.toHaveProperty('backing')
  get('cancel').click()
  include.click()
  const retry = await run()
  cancelled.resolve(blob)
  clean.resolve(blob)
  await Promise.resolve()
  expect(downloads).toHaveLength(0)
  expect(include.checked).toBe(true)
  expect(include.disabled).toBe(true)
  retry.reject(new Error('반주 동기화점 오류'))
  await Promise.resolve()
  expect(include.checked).toBe(false)
  expect(include.disabled).toBe(false)
  expect(await run()).not.toHaveProperty('backing')
})

it.each([0, -1, 1.1, NaN])('keeps an unavailable backing gain %s out of the mix', async volume => {
  const { get, run, encode } = setup({ ...recording(), volume })
  expect(get('backing').disabled).toBe(true)
  get('backing').checked = true
  expect(await run()).not.toHaveProperty('backing')
  expect(encode).toHaveBeenCalledWith(undefined)
})

it('discards late progress and audio after cancellation, close or switching project', async () => {
  const { run, get, controller, closed, downloads, blob, host } = setup(recording())
  const first = await run()
  get('cancel').click()
  expect(first.signal.aborted).toBe(true)
  const include = get('backing')
  include.click()
  const last = await run()
  expect(last.backing.volume).toBe(0.65)
  last.onProgress(0.2)
  first.onProgress(0.9)
  first.resolve(blob)
  await Promise.resolve()
  expect(get('progress').value).toBe(0.2)
  controller.abort()
  expect(last.signal.aborted).toBe(true)
  expect(include.checked).toBe(false)
  last.resolve(blob)
  await Promise.resolve()
  expect(closed).toHaveBeenCalledTimes(1)
  expect(host.querySelector('dialog')).toBeNull()
  expect(downloads).toHaveLength(0)
})

it('keeps conversion errors visible and allows another attempt', async () => {
  const { run, get, downloads } = setup()
  const failed = await run()
  failed.reject(new Error('준비 실패'))
  await Promise.resolve()
  expect(get('message').textContent).toContain('준비 실패')
  expect(get('run').hidden).toBe(false)
  const pending = await run()
  get('close').click()
  expect(pending.signal.aborted).toBe(true)
  expect(downloads).toHaveLength(0)
})
