import { afterEach, expect, it, vi } from 'vitest'
import * as zip from 'fflate'
import { openWaveExport } from '../../../../tools/alphatex/studio-web/wave-export.mjs'

const open = []
afterEach(() => {
  for (const panel of open.splice(0)) panel.destroy()
  document.body.replaceChildren()
  vi.restoreAllMocks()
})

const mastering = { enabled: true, drive: 1, compression: 2, reverb: 3, bass: 0, mid: 0, treble: 0, gain: 0 }
const tracks = [{ id: 0, name: 'Part' }, { id: 7, name: 'Part' }]
const section = { startTick: 240, endTick: 1920 }
const bars = [{ tick: 0, end: 240, index: 0 }, { tick: 240, end: 1920, index: 1 }, { tick: 1920, end: 3600, index: 1 }]
const pcm = new Blob([Uint8Array.of(0, 1)], { type: 'audio/wav' })
const encoded = new Blob([Uint8Array.of(2, 3)])
const recording = {
  name: 'Studio.wav', volume: 1,
  source: { clip: { sampleRate: 44100, channels: [Float32Array.of(0.5, 0)] }, points: [{ tick: 0, seconds: 0 }] },
}
const deferred = () => {
  let resolve, reject
  const promise = new Promise((yes, no) => { resolve = yes; reject = no })
  return { promise, resolve, reject }
}

function setup({ parts = tracks, master, bridge = {}, backing } = {}) {
  const host = document.createElement('div')
  document.body.append(host)
  const controller = new AbortController(), downloads = []
  const renderWave = vi.fn(async () => pcm), encodeAudio = vi.fn(async () => encoded)
  const performance = vi.fn(id => ({ bytes: Uint8Array.of(id ?? 255), bars }))
  const ranges = [{ label: '구간', ticks: vi.fn(({ bars }) => ({ startTick: bars[1].tick, endTick: bars[1].end })) }]
  const panel = openWaveExport(host, {
    title: 'Study', tracks: parts, ranges, performance, mastering: master, backing, closed() {},
    bridge: { signal: controller.signal, loadScoreArchive: async () => zip, renderWave, encodeAudio, ...bridge },
  })
  open.push(panel)
  const url = vi.spyOn(URL, 'createObjectURL').mockReturnValue('blob:audio')
  vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function () {
    downloads.push({ name: this.download, blob: url.mock.calls.at(-1)[0] })
  })
  const get = key => host.querySelector('[data-wave="' + key + '"]')
  const choose = (key, value) => {
    get(key).value = String(value)
    get(key).dispatchEvent(new Event('change', { bubbles: true }))
  }
  const run = () => get('run').click()
  return { get, choose, run, downloads, performance, renderWave, encodeAudio, controller, ranges }
}

it('keeps the original mix and WAV options when optional codecs and ZIP are absent', async () => {
  const { get, run, performance, renderWave, downloads } = setup({
    bridge: { encodeAudio: undefined, loadScoreArchive: undefined },
  })
  expect([...get('format').options].map(item => item.value)).toEqual(['wav'])
  expect([...get('track').options].map(item => item.value)).toEqual(['0', '1', '2'])
  run()
  await vi.waitFor(() => expect(downloads).toHaveLength(1))
  expect(performance).toHaveBeenCalledWith(undefined)
  expect(renderWave.mock.calls[0][2]).toEqual({ normalize: true, mastering: null, range: null, onProgress: expect.any(Function) })
  expect(downloads[0].name).toBe('Study.wav')
  expect(downloads[0].blob).toBe(pcm)
})

it('uses the approved mix for the encoder without handing it the recording or inheriting consent', async () => {
  const { get, choose, run, performance, renderWave, encodeAudio, downloads } = setup({ backing: recording, master: mastering })
  get('backing').click()
  choose('format', 'flac')
  choose('compression', 6)
  choose('level', 'rms')
  run()
  await vi.waitFor(() => expect(downloads).toHaveLength(1))
  expect(performance.mock.calls[0]).toEqual([undefined, { backing: true }])
  expect(renderWave.mock.calls[0][2]).toEqual({ backing: { source: recording.source, volume: 1 },
    range: null, normalize: false, rmsDb: -18, mastering, onProgress: expect.any(Function) })
  expect(encodeAudio.mock.calls[0]).toEqual([pcm, { kind: 'flac', compression: 6 },
    renderWave.mock.calls[0][1], expect.any(Function)])
  expect(downloads[0]).toEqual({ name: 'Study.flac', blob: encoded })
  expect(get('backing').checked).toBe(false)
  run()
  await vi.waitFor(() => expect(downloads).toHaveLength(2))
  expect(performance.mock.calls[1]).toEqual([undefined])
  expect(renderWave.mock.calls[1][2]).not.toHaveProperty('backing')
})

it('never mixes backing into a single part or ZIP and requires a fresh choice after switching back', async () => {
  const { get, choose, run, performance, renderWave, downloads } = setup({ backing: recording })
  const include = get('backing')
  for (const [track, count] of [['1', 1], ['stems', 2]]) {
    include.click()
    expect(include.checked).toBe(true)
    choose('track', track)
    expect(include.disabled).toBe(true)
    expect(include.checked).toBe(false)
    // A stale checkbox alone cannot override the actual export target.
    include.checked = true
    run()
    await vi.waitFor(() => expect(downloads).toHaveLength(count))
    expect(include.disabled).toBe(true)
    choose('track', 0)
    expect(include.disabled).toBe(false)
    expect(include.checked).toBe(false)
  }
  run()
  await vi.waitFor(() => expect(downloads).toHaveLength(3))
  expect(performance.mock.calls).toEqual([[0], [0], [7], [undefined]])
  for (const [, , options] of renderWave.mock.calls) expect(options).not.toHaveProperty('backing')
})

it.each([
  ['aiff', {}, { kind: 'aiff' }],
  ['mp3', { mp3Mode: 'cbr', kbps: 320 }, { kind: 'mp3', rateControl: { mode: 'cbr', kbps: 320 } }],
  ['mp3', { mp3Mode: 'vbr', mp3Quality: 0 }, { kind: 'mp3', rateControl: { mode: 'vbr', quality: 0 } }],
  ['ogg', { oggQuality: -1 }, { kind: 'ogg', quality: -1 }],
  ['flac', { compression: 8 }, { kind: 'flac', compression: 8 }],
])('converts a rendered, selected part to %s with its own codec choices', async (extension, fields, format) => {
  const { get, choose, run, renderWave, encodeAudio, performance, downloads } = setup({ master: mastering })
  choose('track', 2)
  choose('range', 1)
  choose('format', extension)
  for (const [key, value] of Object.entries(fields)) {
    expect(get(key).parentElement.hidden).toBe(false)
    choose(key, value)
  }
  choose('level', 'rms')
  choose('rmsDb', -18.5)
  get('metronome').click()
  get('countIn').click()
  run()
  await vi.waitFor(() => expect(downloads).toHaveLength(1))
  expect(performance).toHaveBeenCalledWith(7)
  const [bytes, signal, options] = renderWave.mock.calls[0]
  expect(bytes).toEqual(Uint8Array.of(7))
  expect(options).toEqual({ normalize: false, mastering, range: section, rmsDb: -18.5,
    countIn: true, metronome: true, onProgress: expect.any(Function) })
  expect(encodeAudio).toHaveBeenCalledWith(pcm, format, signal, expect.any(Function))
  expect(downloads[0].name).toBe('Study-2-Part-구간.' + extension)
  expect(downloads[0].blob).toBe(encoded)
})

it('rejects empty and out-of-range RMS targets before preparing the score, and accepts zero with effects disabled', async () => {
  const { get, choose, run, performance, renderWave, downloads } = setup({ master: mastering })
  expect(get('level').value).toBe('playback')
  choose('level', 'rms')
  for (const value of ['', -61, 1]) {
    choose('rmsDb', value)
    run()
    expect(get('message').classList.contains('is-error')).toBe(true)
  }
  expect(performance).not.toHaveBeenCalled()
  choose('rmsDb', 0)
  choose('master', 'dry')
  run()
  await vi.waitFor(() => expect(downloads).toHaveLength(1))
  expect(renderWave.mock.calls[0][2]).toEqual({ normalize: false, mastering: null, range: null,
    rmsDb: 0, onProgress: expect.any(Function) })
})

it('clears a rejected level while editing and exports the corrected stems on the first press', async () => {
  const { get, choose, run, renderWave, downloads } = setup()
  choose('track', 'stems')
  choose('level', 'rms')
  const level = get('rmsDb')
  level.value = '2'
  run()
  expect(renderWave).not.toHaveBeenCalled()
  expect(get('message').classList.contains('is-error')).toBe(true)
  expect(level.getAttribute('aria-invalid')).toBe('true')

  level.value = '-36'
  level.dispatchEvent(new Event('input', { bubbles: true }))
  expect(level.hasAttribute('aria-invalid')).toBe(false)
  expect(get('message').textContent).toBe('')
  run()
  await vi.waitFor(() => expect(downloads).toHaveLength(1))
  expect(downloads[0].name).toMatch(/\.zip$/)
  expect(renderWave.mock.calls.map(([, , options]) => options.rmsDb)).toEqual([-36, -36])
})

it('renders each track by id, computes the selected range for each and packages only the encoded bytes', async () => {
  const { get, choose, run, renderWave, encodeAudio, performance, downloads, ranges } = setup()
  choose('track', 'stems')
  choose('range', 1)
  choose('format', 'flac')
  expect(get('relative').hidden).toBe(false)
  choose('level', 'playback')
  expect(get('relative').hidden).toBe(true)
  get('countIn').click()
  renderWave.mockImplementation(async bytes => new Blob([bytes]))
  encodeAudio.mockImplementation(async blob => new Blob([Uint8Array.of(42), await blob.arrayBuffer()]))
  run()
  await vi.waitFor(() => expect(downloads).toHaveLength(1))
  expect(performance.mock.calls).toEqual([[0], [7]])
  expect(ranges[0].ticks).toHaveBeenCalledTimes(2)
  for (const [, , options] of renderWave.mock.calls) {
    expect(options).toEqual({ range: section, countIn: true, normalize: false, mastering: null,
      stems: true, onProgress: expect.any(Function) })
  }
  expect(downloads[0].name.endsWith('.zip')).toBe(true)
  const files = zip.unzipSync(new Uint8Array(await downloads[0].blob.arrayBuffer()))
  const parts = Object.keys(files).filter(name => name.endsWith('.flac'))
  expect(parts).toHaveLength(2)
  expect(parts.map(key => [...files[key]])).toEqual([[42, 0], [42, 7]])
})

it('stops a failed batch before the next track or any download', async () => {
  const many = setup()
  many.choose('track', 'stems')
  many.choose('format', 'aiff')
  many.encodeAudio.mockRejectedValueOnce(new Error('인코딩 실패'))
  many.run()
  await vi.waitFor(() => expect(many.get('message').classList.contains('is-error')).toBe(true))
  expect(many.performance.mock.calls).toEqual([[0]])
  expect(many.downloads).toHaveLength(0)
})

it('allows a one-track WAV ZIP even without an optional codec', async () => {
  const single = setup({ parts: tracks.slice(0, 1), bridge: { encodeAudio: undefined } })
  single.performance.mockReturnValue({ bytes: Uint8Array.of(0) })
  single.choose('track', 'stems')
  single.run()
  await vi.waitFor(() => expect(single.downloads).toHaveLength(1))
  expect(single.renderWave.mock.calls[0][2].stems).toBe(true)
  expect(single.renderWave.mock.calls[0][2].range).toBeNull()
  expect(single.encodeAudio).not.toHaveBeenCalled()
})

it('uses the end of the final GP repeat for every full stem while leaving a single track release intact', async () => {
  const { choose, run, renderWave, downloads } = setup()
  choose('track', 'stems')
  run()
  await vi.waitFor(() => expect(downloads).toHaveLength(1))
  expect(renderWave.mock.calls.map(([, , options]) => options.range)).toEqual([
    { startTick: 0, endTick: 3600 }, { startTick: 0, endTick: 3600 },
  ])
  choose('track', 1)
  run()
  await vi.waitFor(() => expect(downloads).toHaveLength(2))
  expect(renderWave.mock.calls[2][2].range).toBeNull()
})

it('reports the current conversion phase and discards an earlier codec response after a retry', async () => {
  const { choose, get, run, renderWave, encodeAudio, downloads } = setup()
  const first = deferred(), next = deferred()
  encodeAudio.mockReturnValueOnce(first.promise)
  choose('format', 'ogg')
  run()
  await vi.waitFor(() => expect(encodeAudio).toHaveBeenCalledTimes(1))
  const [, , signal, progress] = encodeAudio.mock.calls[0]
  expect(get('format').disabled).toBe(true)
  expect(get('progress').value).toBe(0.5)
  progress(0.6)
  renderWave.mock.calls[0][2].onProgress(0.9)
  expect(get('progress').value).toBeCloseTo(0.8)
  progress(0.99)
  expect(get('progress').value).toBeCloseTo(0.995)
  expect(get('progress').getAttribute('aria-valuetext')).toBe('99%')
  get('cancel').click()
  expect(signal.aborted).toBe(true)
  choose('format', 'wav')
  renderWave.mockReturnValueOnce(next.promise)
  run()
  await vi.waitFor(() => expect(renderWave).toHaveBeenCalledTimes(2))
  renderWave.mock.calls[1][2].onProgress(0.25)
  progress(1)
  first.resolve(encoded)
  await first.promise
  expect(downloads).toHaveLength(0)
  expect(get('progress').value).toBe(0.25)
  expect(get('format').disabled).toBe(true)
  next.resolve(pcm)
  await vi.waitFor(() => expect(downloads).toHaveLength(1))
  expect(downloads[0].blob).toBe(pcm)
})

it('does not start another stage when the score or renderer resolves after cancellation', async () => {
  const { choose, get, run, performance, renderWave, encodeAudio, downloads } = setup({ backing: recording })
  const input = deferred(), sound = deferred()
  choose('format', 'flac')
  performance.mockReturnValueOnce(input.promise)
  get('backing').click()
  run()
  expect(performance.mock.calls[0]).toEqual([undefined, { backing: true }])
  get('cancel').click()
  expect(get('backing').checked).toBe(false)
  input.resolve({ bytes: Uint8Array.of(1) })
  await input.promise
  expect(renderWave).not.toHaveBeenCalled()
  renderWave.mockReturnValueOnce(sound.promise)
  run()
  await vi.waitFor(() => expect(renderWave).toHaveBeenCalledTimes(1))
  expect(renderWave.mock.calls[0][2]).not.toHaveProperty('backing')
  get('close').click()
  sound.resolve(pcm)
  await sound.promise
  expect(encodeAudio).not.toHaveBeenCalled()
  expect(downloads).toHaveLength(0)
})

it('releases a ZIP job waiting for the archive library when the Studio closes', async () => {
  const library = deferred()
  const { choose, run, controller, performance, downloads } = setup({ bridge: {
    loadScoreArchive: () => library.promise,
  } })
  choose('track', 'stems')
  run()
  controller.abort()
  library.resolve(zip)
  await library.promise
  expect(performance).not.toHaveBeenCalled()
  expect(downloads).toHaveLength(0)
})

it('keeps the chosen level, mastering controls and format together while waiting for the score', async () => {
  const master = { ...mastering }
  const { choose, get, run, performance, renderWave, encodeAudio, downloads } = setup({ master })
  const input = deferred()
  performance.mockReturnValueOnce(input.promise)
  choose('level', 'rms')
  choose('rmsDb', -60)
  choose('format', 'mp3')
  run()
  expect(get('level').disabled).toBe(true)
  expect(get('master').disabled).toBe(true)
  expect(get('kbps').disabled).toBe(true)
  master.gain = 4
  get('format').value = 'wav'
  get('level').value = 'peak'
  input.resolve({ bytes: Uint8Array.of(1) })
  await vi.waitFor(() => expect(downloads).toHaveLength(1))
  expect(renderWave.mock.calls[0][2]).toEqual({ range: null, normalize: false, rmsDb: -60, mastering,
    onProgress: expect.any(Function) })
  expect(encodeAudio.mock.calls[0][1]).toEqual({ kind: 'mp3', rateControl: { mode: 'cbr', kbps: 192 } })
  expect(downloads[0].name).toBe('Study.mp3')
})

it('keeps the dialog open for retry if an encoder returns no bytes', async () => {
  const { choose, get, run, encodeAudio, downloads } = setup()
  choose('format', 'aiff')
  encodeAudio.mockResolvedValueOnce(new Blob())
  run()
  await vi.waitFor(() => expect(get('message').classList.contains('is-error')).toBe(true))
  expect(downloads).toHaveLength(0)
  expect(get('run').hidden).toBe(false)
  run()
  await vi.waitFor(() => expect(downloads).toHaveLength(1))
  expect(downloads[0].blob).toBe(encoded)
})
