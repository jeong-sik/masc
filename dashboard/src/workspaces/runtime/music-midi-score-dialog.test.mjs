// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { exportMidiSource, importMidiSource, midiSourceFromTracks, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openMidiScore } from '../../../../tools/alphatex/studio-web/midi-score.mjs'
import { midiScoreFile } from '../../../../tools/alphatex/studio-web/midi-score-source.mjs'

function track(channel, pitch, tick) {
  return [
    { kind: 'channel', bytes: [0x90 + channel, pitch, 95], tick },
    { kind: 'channel', bytes: [0x80 + channel, pitch, 0], tick: tick + 480 },
    { kind: 'meta', type: 0x2f, data: [], tick: 1920 },
  ]
}
const input = () => exportMidiSource(midiSourceFromTracks([track(0, 64, 17), track(1, 55, 0)], { ppq: 480 }))
const attacks = async result => midiSourcePattern(importMidiSource(await result)).notes.map(n => [n.pitch, n.start])

function fixture({ withProject = true, drawScore } = {}) {
  const host = document.createElement('section')
  document.body.append(host)
  const modal = Object.getOwnPropertyDescriptor(HTMLDialogElement.prototype, 'showModal')
  Object.defineProperty(HTMLDialogElement.prototype, 'showModal', {
    configurable: true, value() { this.setAttribute('open', '') },
  })
  let resize
  vi.stubGlobal('ResizeObserver', class {
    constructor(notify) { resize = notify }
    observe() {}
    disconnect() { resize = undefined }
  })
  vi.useFakeTimers()
  const take = input(), song = midiScoreFile(take, 'Play.mid').read()
  const play = vi.fn(make => make()), stop = vi.fn(), close = vi.fn()
  const edit = vi.fn(), closed = vi.fn(), command = vi.fn()
  const bridge = {
    signal: new AbortController().signal, notationEngine: engine,
    command, createPlayer: () => ({ play, stop, close }),
    drawScore: drawScore ?? ((paper, score, index) => {
      paper.textContent = score.tracks[index].name
      return new Map()
    }),
  }
  const current = vi.fn(() => song)
  const dialog = openMidiScore(host, { bridge, zip, current: withProject ? current : undefined, edit, closed })
  onTestFinished(() => {
    dialog.destroy()
    host.remove()
    if (modal) Object.defineProperty(HTMLDialogElement.prototype, 'showModal', modal)
    else Reflect.deleteProperty(HTMLDialogElement.prototype, 'showModal')
    vi.useRealTimers()
    vi.unstubAllGlobals()
  })
  const ui = key => host.querySelector('[data-midi="' + key + '"]')
  const change = (key, value) => {
    ui(key).value = String(value)
    ui(key).dispatchEvent(new Event('change'))
  }
  const frame = () => vi.advanceTimersToNextFrame()
  const upload = arrayBuffer => {
    Object.defineProperty(ui('file'), 'files', { configurable: true, value: [{ name: 'Local.mid', arrayBuffer }] })
    ui('file').dispatchEvent(new Event('change'))
  }
  return { host, ui, change, upload, frame, play, close, stop, command, closed, edit, song, take, current,
    resize: () => resize() }
}

it('keeps the first measure or the reader’s own position when replacing the score clears both offsets', () => {
  const drawScore = vi.fn(node => {
    node.replaceChildren()
    node.scrollTop = node.scrollLeft = 0
    return new Map([[0, { x: 0, y: 150, w: node.clientWidth, h: 100 }]])
  })
  const { ui, change, resize, frame } = fixture({ drawScore })
  const paper = ui('paper')
  let width = 380, height = 140
  Object.defineProperties(paper, {
    clientWidth: { get: () => width },
    clientHeight: { get: () => height },
    scrollHeight: { get: () => 400 },
  })
  change('grid', 16)
  frame()
  expect(paper.scrollTop).toBe(130)
  // A scrollbar narrows the paper after the first paint.
  width = 365
  resize()
  resize()
  expect(drawScore).toHaveBeenCalledOnce()
  frame()
  expect(drawScore).toHaveBeenCalledTimes(2)
  expect(paper.scrollTop).toBe(130)
  height = 120
  resize()
  frame()
  expect(paper.scrollTop).toBe(140)
  expect(drawScore).toHaveBeenCalledTimes(2)
  paper.scrollTop -= 1
  paper.scrollLeft = 24
  width = 310
  resize()
  frame()
  expect(drawScore).toHaveBeenCalledTimes(3)
  expect(paper.scrollTop).toBe(139)
  expect(paper.scrollLeft).toBe(24)
  width = 370
  resize()
  ui('close').click()
  frame()
  expect(drawScore).toHaveBeenCalledTimes(3)
})

it('disables stale copies immediately and compares the selected input lane with the rounded GP', async () => {
  const { host, ui, change, frame, play, stop, close, command, edit, song, take } = fixture()
  expect(song.tracks.map(t => t.index)).toEqual([1, 0])
  const lanes = host.querySelectorAll('[data-midi-choose]')
  expect([...lanes].map(el => el.dataset.midiChoose)).toEqual(['track-0-0', 'track-1-1'])
  expect(lanes[0].getAttribute('aria-pressed')).toBe('true')
  frame()
  expect(ui('status').getAttribute('role')).toBe('alert')
  expect(ui('edit').disabled).toBe(true)
  change('grid', 16)
  frame()
  expect(ui('download').disabled, ui('status').textContent).toBe(false)
  expect(ui('changed').textContent).toContain('17 + 480 → 0 + 960')
  ui('original').click()
  expect(await attacks(play.mock.results.at(-1).value)).toEqual([[64, 17]])
  ui('converted').click()
  expect(await attacks(play.mock.results.at(-1).value)).toEqual([[64, 0]])
  ui('edit').click()
  expect(edit).toHaveBeenCalledTimes(1)
  const { bytes, position } = edit.mock.calls[0][0]
  expect(position.track).toBe(0)
  expect(engine.importer.ScoreLoader.loadScoreFromBytes(bytes).tracks).toHaveLength(2)
  ui('converted').click()
  stop.mockClear()
  change('grid', 0)
  expect(stop).toHaveBeenCalled()
  expect(ui('edit').disabled).toBe(true)
  expect(ui('converted').disabled).toBe(true)
  expect(ui('changed').textContent).toBe('')
  frame()
  expect(ui('paper').childNodes).toHaveLength(0)
  ui('close').click()
  expect(close).toHaveBeenCalledOnce()
  expect(Array.from(exportMidiSource(song.midi))).toEqual(Array.from(take))
  expect(command).not.toHaveBeenCalled()
})

it('merges destinations on the current preview, applies rhythm to all and restores the other track on deselection', () => {
  const { host, ui, change, edit, frame } = fixture()
  change('grid', 8)
  ui('same').click()
  const to = host.querySelector('[data-midi-destination="track-1-1"]')
  to.value = 'track-0-0'
  to.dispatchEvent(new Event('change'))
  change('staff', 'tab')
  change('tuning', 'Drop D')
  frame()
  expect(ui('status').getAttribute('role'), ui('status').textContent).toBe('status')
  ui('edit').click()
  const score = engine.importer.ScoreLoader.loadScoreFromBytes(edit.mock.calls[0][0].bytes)
  expect(score.tracks).toHaveLength(1)
  expect(score.tracks[0].staves[0].tuning.at(-1)).toBe(38)
  expect(score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes).toHaveLength(2)
  host.querySelector('[data-midi-source="track-0-0"]').click()
  frame()
  expect(ui('grid').value).toBe('8')
  expect(ui('staff').value).toBe('auto')
  expect(to.value).toBe('track-1-1')
  ui('none').click()
  expect(ui('edit').disabled).toBe(true)
  ui('all').click()
  frame()
  expect(ui('edit').disabled).toBe(false)
})

it.each(['read', 'parse'])('keeps the last input and track choices after a %s failure', async failure => {
  const { host, ui, change, upload, frame, take, edit } = fixture()
  upload(async () => take.buffer)
  await Promise.resolve()
  change('grid', 8)
  ui('same').click()
  const destination = () => host.querySelector('[data-midi-destination="track-1-1"]')
  destination().value = 'track-0-0'
  destination().dispatchEvent(new Event('change'))
  frame()
  expect(ui('edit').disabled, ui('status').textContent).toBe(false)

  upload(async () => {
    if (failure === 'read') throw new Error('File unavailable')
    return new ArrayBuffer(0)
  })
  expect(ui('edit').disabled).toBe(true)
  await Promise.resolve()
  frame()
  expect(ui('status').getAttribute('role')).toBe('alert')
  expect(ui('title').textContent).toBe('Local')
  expect(ui('settings').hidden).toBe(false)
  expect(destination().value).toBe('track-0-0')
  expect(ui('grid').value).toBe('8')
  expect(ui('download').disabled).toBe(true)

  expect(ui('paper').hidden).toBe(true)
  expect(ui('recovery').hidden).toBe(false)
  expect(ui('rebuild').hidden).toBe(false)
  ui('reason').open = true
  expect(ui('cause').textContent).not.toBe('')
  ui('rebuild').focus()
  ui('rebuild').click()
  frame()
  expect(document.activeElement).toBe(ui('paper'))
  expect(ui('recovery').hidden).toBe(true)
  expect(ui('reason').open).toBe(false)
  expect(ui('cause').textContent).toBe('')
  ui('edit').click()
  expect(edit).toHaveBeenCalledOnce()
  const copy = edit.mock.calls[0][0]
  expect(copy.title).toBe('Local')
  const score = engine.importer.ScoreLoader.loadScoreFromBytes(copy.bytes)
  expect(score.tracks).toHaveLength(1)
  expect(score.tracks[0].staves[0].bars[0].voices[0].beats[0].notes).toHaveLength(2)
})

it('keeps the local take and its controls together if the project cannot supply track settings', async () => {
  const { host, ui, take, current, song, upload, change, edit, frame } = fixture()
  upload(async () => take.buffer)
  await Promise.resolve()
  change('grid', 16)
  frame()
  expect(ui('edit').disabled).toBe(false)
  current.mockReturnValueOnce({ ...song, tracks: [{ ...song.tracks[0], notes: null }] })
  ui('project').click()
  expect(ui('status').getAttribute('role')).toBe('alert')
  expect(ui('title').textContent).toBe('Local')
  expect(ui('download').disabled).toBe(true)
  host.querySelector('[data-midi-choose="track-0-0"]').click()
  frame()
  ui('edit').click()
  expect(edit).toHaveBeenCalledOnce()
  const copy = edit.mock.calls[0][0]
  expect(copy.title).toBe('Local')
  expect(engine.importer.ScoreLoader.loadScoreFromBytes(copy.bytes).tracks).toHaveLength(2)
})

it('offers no previous settings after the first read fails', async () => {
  const { ui, upload, frame, take, change } = fixture({ withProject: false })
  upload(async () => new ArrayBuffer(0))
  await Promise.resolve()
  expect(ui('recovery').hidden).toBe(false)
  expect(ui('rebuild').hidden).toBe(true)
  expect(ui('download').disabled).toBe(true)
  upload(async () => take.buffer)
  await Promise.resolve()
  change('grid', 16)
  frame()
  expect(ui('recovery').hidden).toBe(true)
  expect(ui('download').disabled).toBe(false)
})

function independentPatterns(take) {
  const patterns = take.slice()
  // Set the SMF header's format field to 2 to use the two tracks independently.
  new DataView(patterns.buffer, patterns.byteOffset).setUint16(8, 2)
  return patterns.buffer
}

it('lets the previous tracks build a copy until a new pattern has been chosen', async () => {
  const { host, ui, take, upload, change, frame, edit } = fixture()
  change('grid', 8)
  ui('same').click()
  frame()
  expect(ui('edit').disabled).toBe(false)
  upload(async () => independentPatterns(take))
  await Promise.resolve()
  change('pattern', '')
  frame()
  expect(ui('pattern').value).toBe('')
  expect(ui('title').textContent).toBe('Play')
  expect(ui('settings').hidden).toBe(false)
  expect(ui('download').disabled).toBe(true)
  expect(ui('edit').disabled).toBe(true)
  expect(ui('recovery').hidden).toBe(false)
  expect(ui('reason').hidden).toBe(true)
  host.querySelector('[data-midi-choose="track-1-1"]').click()
  frame()
  expect(ui('grid').value).toBe('8')
  ui('edit').click()
  expect(edit).toHaveBeenCalledOnce()
  const previous = edit.mock.calls[0][0]
  expect(previous.title).toBe('Play')
  expect(previous.position.track).toBe(1)
  expect(engine.importer.ScoreLoader.loadScoreFromBytes(previous.bytes).tracks).toHaveLength(2)

  change('pattern', 1)
  expect(ui('edit').disabled).toBe(true)
  change('grid', 16)
  frame()
  ui('edit').click()
  expect(edit).toHaveBeenCalledTimes(2)
  const replacement = edit.mock.calls[1][0]
  expect(replacement.title).toBe('Local')
  expect(engine.importer.ScoreLoader.loadScoreFromBytes(replacement.bytes).tracks).toHaveLength(1)
})

it('waits for a first pattern without offering to rebuild an absent input', async () => {
  const { ui, take, upload, frame, change } = fixture({ withProject: false })
  upload(async () => independentPatterns(take))
  await Promise.resolve()
  frame()
  expect(ui('pattern').value).toBe('')
  expect(ui('recovery').hidden).toBe(true)
  expect(ui('settings').hidden).toBe(true)
  expect(ui('download').disabled).toBe(true)
  change('pattern', 1)
  change('grid', 16)
  frame()
  expect(ui('settings').hidden).toBe(false)
  expect(ui('download').disabled).toBe(false)
})

it('keeps an independent pattern selectable until a replacement is readable', async () => {
  const { ui, take, upload, change, frame, edit } = fixture()
  upload(async () => independentPatterns(take))
  await Promise.resolve()
  expect(ui('pattern').parentElement.hidden).toBe(false)
  expect(ui('edit').disabled).toBe(true)
  change('pattern', 0)
  change('grid', 16)
  frame()
  expect(ui('edit').disabled, ui('status').textContent).toBe(false)

  upload(async () => new ArrayBuffer(0))
  await Promise.resolve()
  expect(ui('pattern').value).toBe('0')
  expect(ui('grid').value).toBe('16')
  change('pattern', 1)
  expect(ui('recovery').hidden).toBe(true)
  change('grid', 16)
  frame()
  ui('edit').click()
  expect(edit).toHaveBeenCalledOnce()
  const score = engine.importer.ScoreLoader.loadScoreFromBytes(edit.mock.calls[0][0].bytes)
  expect(score.tracks).toHaveLength(1)

  ui('project').click()
  frame()
  expect(ui('title').textContent).toBe('Play')
  expect(ui('pattern').parentElement.hidden).toBe(true)
})

it('ignores a failed read after a newer input has been converted', async () => {
  const { ui, upload, frame, take, change } = fixture()
  const first = Promise.withResolvers()
  upload(() => first.promise)
  upload(async () => take.buffer)
  await Promise.resolve()
  change('grid', 16)
  frame()
  expect(ui('download').disabled).toBe(false)
  first.reject(new Error('Older file unavailable'))
  await Promise.resolve()
  frame()
  expect(ui('recovery').hidden).toBe(true)
  expect(ui('title').textContent).toBe('Local')
  expect(ui('status').getAttribute('role')).toBe('status')
  expect(ui('download').disabled).toBe(false)
})

it('ignores slow reads after opening the project again or closing the dialog', async () => {
  const { ui, upload, host, frame, closed, command, take } = fixture()
  const first = Promise.withResolvers()
  upload(() => first.promise)
  ui('project').click()
  first.resolve(take.buffer)
  await first.promise
  frame()
  expect(ui('title').textContent).toBe('Play')
  const last = Promise.withResolvers()
  upload(() => last.promise)
  ui('close').click()
  last.resolve(take.buffer)
  await last.promise
  frame()
  expect(host.childElementCount).toBe(0)
  expect(closed).toHaveBeenCalledOnce()
  expect(command).not.toHaveBeenCalled()
})
