import { expect, it, onTestFinished, vi } from 'vitest'
import { openWaveExport } from '../../../../tools/alphatex/studio-web/wave-export.mjs'

function setup() {
  const host = document.createElement('div')
  document.body.append(host)
  const controller = new AbortController(), requests = [], downloads = []
  const encode = vi.fn(() => ({ bytes: Uint8Array.of(64), bars: [{ tick: 21, end: 84 }] }))
  const closed = vi.fn()
  const panel = openWaveExport(host, {
    title: 'A/B<svg>', tracks: [{ id: 0, name: 'Lead' }, { id: 1, name: 'Bass' }],
    ranges: [{ label: '선택', ticks: ({ bars }) => ({ startTick: bars[0].tick, endTick: bars[0].end }) }],
    performance: encode, closed,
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
  const run = async () => {
    get('run').click()
    await Promise.resolve()
    return requests.at(-1)
  }
  return { get, run, controller, closed, downloads, blob, url, encode, host }
}

it('exports the selected part and occurrence, then the whole mix without changing playback', async () => {
  const { get, run, encode, url, blob, downloads, host } = setup()
  expect(host.querySelector('svg')).toBeNull()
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

it('discards late progress and audio after cancellation, close or switching project', async () => {
  const { run, get, controller, closed, downloads, blob, host } = setup()
  const first = await run()
  get('cancel').click()
  expect(first.signal.aborted).toBe(true)
  const last = await run()
  last.onProgress(0.2)
  first.onProgress(0.9)
  first.resolve(blob)
  await Promise.resolve()
  expect(get('progress').value).toBe(0.2)
  controller.abort()
  expect(last.signal.aborted).toBe(true)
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
