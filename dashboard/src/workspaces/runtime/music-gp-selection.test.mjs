// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { readSmf } from '../../lib/music-player/smf'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { showGpEditor } from '../../../../tools/alphatex/studio-web/gp-editor.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { setChord } from '../../../../tools/alphatex/studio-web/gp-chord.mjs'
import { playedSelection, selectedBars } from '../../../../tools/alphatex/studio-web/gp-selection.mjs'
import { embedBacking } from '../../../../tools/alphatex/studio-web/backing-gp.mjs'

const threeBars = String.raw`\track "Test" \instrument 25 :4 0.1 r r r | 0.1 r r r | 0.1 r r r`

function editor({ command, project, player, renderWave, bytes = threeBars } = {}) {
  const host = document.createElement('section')
  document.body.append(host)
  const modal = Object.getOwnPropertyDescriptor(HTMLDialogElement.prototype, 'showModal')
  Object.defineProperty(HTMLDialogElement.prototype, 'showModal', {
    configurable: true, value() { this.setAttribute('open', '') },
  })
  vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
  let current
  const plays = []
  const bridge = {
    notationEngine: engine, signal: new AbortController().signal,
    command, renderWave, encode: data => data,
    drawScore(paper, score) {
      current = score
      paper.replaceChildren()
      return new Map(score.masterBars.map(bar => [bar.index, { x: 10 + 90 * bar.index, y: 5, w: 90, h: 40 }]))
    },
    createPlayer() { return player ?? { stop() {}, close() {}, play(make, wish, start) { plays.push({ start, repeat: wish.repeat }) } } },
  }
  const panel = showGpEditor(host, { bridge, zip, bytes, title: 'Three', position: {}, project, saved() {}, closed() {} })
  onTestFinished(() => {
    panel.destroy()
    host.remove()
    vi.unstubAllGlobals()
    if (modal) Object.defineProperty(HTMLDialogElement.prototype, 'showModal', modal)
    else Reflect.deleteProperty(HTMLDialogElement.prototype, 'showModal')
  })
  const field = key => host.querySelector('[data-gp-field=' + key + ']')
  const action = key => host.querySelector('[data-gp-action=' + key + ']')
  const pick = key => host.querySelector('[data-gp=' + key + ']')
  const key = (name, modifiers = {}) => pick('paper').dispatchEvent(
    new KeyboardEvent('keydown', { key: name, bubbles: true, cancelable: true, ...modifiers }))
  return { host, plays, current: () => current, field, pick, action, key, panel }
}

it('inserts several bars from the measure panel and one from search, landing at the first empty bar', () => {
  const { host, field, action, pick, key, current, panel } = editor()
  host.querySelector('[data-panel=measures]').click()
  field('blankBars').value = '2'
  action('insertBeforeBar').click()
  const empty = () => current().tracks[0].staves[0].bars.map(b => b.isEmpty)
  expect(empty()).toEqual([true, true, false, false, false])
  expect(pick('bar').value).toBe('1')
  pick('undo').click()
  expect(empty()).toEqual([false, false, false])
  expect(panel.dirty()).toBe(false)
  pick('redo').click()
  expect(empty()).toEqual([true, true, false, false, false])
  pick('undo').click()
  key('?')
  const search = host.querySelector('[data-command=search]')
  search.value = 'insert before measure'
  search.dispatchEvent(new Event('input'))
  search.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
  expect(empty()).toEqual([true, false, false, false])
  pick('undo').click()
  host.querySelector('[data-panel=measures]').click()
  field('blankBars').value = '2'
  action('insertBar').click()
  expect(pick('bar').value).toBe('2')
  expect(empty()).toEqual([false, true, true, false, false])
})

it('enters an instrument chord at the selected GP beat, undoes the whole edit and saves only after redo', async () => {
  const command = vi.fn(async () => ({ id: 'saved', title: 'Copy' }))
  const { pick, key, panel, current, plays } = editor({ command })
  const input = id => pick('instrument').querySelector('[data-input="' + id + '"]')
  const press = pitch => pick('instrument').querySelector('[data-key-pitch="' + pitch + '"]').click()
  const notes = score => score.tracks[0].staves[0].bars[0].voices[0].beats[2].notes.map(n => n.realValue)
  pick('beat').value = '2'
  pick('beat').dispatchEvent(new Event('change'))
  expect(key('F6', { ctrlKey: true })).toBe(false)
  expect(pick('instrument').hidden).toBe(false)
  press(60)
  expect(plays).toHaveLength(1)
  expect(panel.dirty()).toBe(false)
  input('stack').click()
  press(60)
  press(64)
  expect(notes(current())).toEqual([])
  input('commit').click()
  expect(notes(current())).toEqual([60, 64])
  expect(pick('beat').value).toBe('3')
  expect(command).not.toHaveBeenCalled()
  pick('undo').click()
  expect(pick('beat').value).toBe('2')
  expect(notes(current())).toEqual([])
  expect(panel.dirty()).toBe(false)
  pick('redo').click()
  expect(pick('beat').value).toBe('3')
  pick('save').click()
  expect(command).toHaveBeenCalledOnce()
  const [copy] = command.mock.calls[0]
  expect(copy).toMatchObject({ op: 'import', gpCopy: true })
  expect(notes(openGpArchive(copy.data, { engine, zip }).current.score)).toEqual([60, 64])
  await vi.waitFor(() => expect(panel.dirty()).toBe(false))
})

it('drops staged instrument input when a GP overlay, playback or reading view takes over', () => {
  const { host, pick, key, panel } = editor({ renderWave: vi.fn() })
  const controls = () => pick('instrument').querySelector('[data-gp-instrument=controls]')
  const input = id => controls().querySelector('[data-input="' + id + '"]')
  const stage = () => {
    expect(controls().open).toBe(true)
    input('stack').click()
    controls().querySelector('[data-key-pitch="60"]').click()
    expect(input('commit').disabled).toBe(false)
  }
  key('F6', { metaKey: true })
  stage()
  pick('commands').click()
  expect(controls().open).toBe(false)
  host.querySelector('[data-command=close]').click()
  expect(input('commit').disabled).toBe(true)
  stage()
  pick('play').click()
  expect(input('step').disabled).toBe(true)
  expect(input('commit').disabled).toBe(true)
  pick('play').click()
  expect(input('step').disabled).toBe(false)
  stage()
  pick('focus').click()
  expect(controls().open).toBe(false)
  pick('focus').click()
  expect(input('commit').disabled).toBe(true)
  stage()
  pick('format').value = 'wav'
  pick('download').click()
  expect(controls().open).toBe(false)
  host.querySelector('[data-wave=close]').click()
  expect(controls().open).toBe(true)
  expect(input('commit').disabled).toBe(true)
  stage()
  const other = host.appendChild(document.createElement('dialog'))
  const button = other.appendChild(document.createElement('button'))
  other.showModal()
  button.focus()
  expect(controls().open).toBe(false)
  other.remove()
  pick('paper').focus()
  expect(controls().open).toBe(true)
  expect(input('commit').disabled).toBe(true)
  expect(panel.dirty()).toBe(false)
})

it('expands in reverse, repeats the exact measures, and restores the cursor on undo and redo', () => {
  const { host, plays, current, field, action, key, pick, panel } = editor()
  pick('after').click()
  pick('after').click()
  key('ArrowLeft', { shiftKey: true })
  expect([field('fromBar').value, field('toBar').value]).toEqual(['2', '3'])
  expect(host.querySelectorAll('.ms-gp-range-bar:not([hidden])')).toHaveLength(1)
  pick('repeat').click()
  expect(plays[0]).toEqual({ start: 3840, repeat: { startTick: 3840, endTick: 11520 } })
  pick('repeat').click()
  key('c', { metaKey: true })
  expect(panel.dirty()).toBe(false)
  key('v', { ctrlKey: true })
  expect(current().masterBars).toHaveLength(5)
  expect([field('fromBar').value, field('toBar').value]).toEqual(['4', '5'])
  pick('undo').click()
  expect(panel.dirty()).toBe(false)
  expect([field('fromBar').value, field('toBar').value]).toEqual(['2', '3'])
  expect(pick('bar').value).toBe('2')
  pick('redo').click()
  expect([field('fromBar').value, field('toBar').value]).toEqual(['4', '5'])
  field('beforeBar').value = '1'
  action('moveBars').click()
  expect([field('fromBar').value, field('toBar').value]).toEqual(['1', '2'])
  action('cutBars').click()
  expect(current().masterBars).toHaveLength(3)
  action('pasteBars').click()
  expect(current().masterBars).toHaveLength(5)
})

it('checks and fills only the selected voice on the stored measures in one undo step', () => {
  const { host, pick, action, current } = editor()
  host.querySelector('[data-panel=notes]').click()
  action('deleteBeat').click()
  const voice = () => current().tracks[0].staves[0].bars[0].voices[0]
  expect(voice().beats).toHaveLength(3)
  expect(pick('meter').dataset.meter).toBe('under')
  pick('meter').click()
  action('allBars').click()
  action('fillBars').click()
  expect(voice().beats).toHaveLength(4)
  expect(voice().beats.at(-1).isRest).toBe(true)
  expect(action('fillBars').disabled).toBe(true)
  pick('undo').click()
  expect(voice().beats).toHaveLength(3)
})

it('loops two beats, cuts them into rests, pastes them twice, and restores the loop on undo', () => {
  const { pick, action, field, key, plays, current } = editor()
  const notes = () => current().tracks[0].staves[0].bars[0].voices[0].beats.map(b => b.notes.length)
  pick('unit').value = 'beats'
  pick('unit').dispatchEvent(new Event('change'))
  key('ArrowRight', { shiftKey: true })
  pick('repeat').click()
  expect(plays[0]).toEqual({ start: 0, repeat: { startTick: 0, endTick: 1920 } })
  pick('repeat').click()
  key('x', { metaKey: true })
  expect(notes()).toEqual([0, 0, 0, 0])
  field('pasteMode').value = 'replace'
  field('beatCopies').value = '2'
  action('pasteBeats').click()
  expect(notes()).toEqual([1, 0, 1, 0])
  expect(current().masterBars).toHaveLength(3)
  pick('undo').click()
  expect(notes()).toEqual([0, 0, 0, 0])
  pick('undo').click()
  expect(notes()).toEqual([1, 0, 0, 0])
  pick('repeat').click()
  expect(plays[1]).toEqual(plays[0])
})

it('tracks the recorded second bar in the editor, including insertion, removal and undo', async () => {
  const archive = openGpArchive(threeBars, { engine, zip })
  const { bars } = archive.performance()
  const take = new Uint8Array(48)
  take.set([82, 73, 70, 70, 40, 0, 0, 0, 87, 65, 86, 69])
  const original = embedBacking(archive.current.bytes, {
    engine, zip, bars, bytes: take, name: 'recording.wav', duration: 8,
    markers: [{ bar: 1, seconds: 0 }, { bar: 2, seconds: 2.5 }],
  })
  const before = original.slice()
  const audio = new Float32Array(80).fill(0.25)
  const decode = vi.fn(async () => ({ length: 80, sampleRate: 10, numberOfChannels: 1, getChannelData: () => audio }))
  vi.stubGlobal('OfflineAudioContext', class { decodeAudioData(input) { return decode(input) } })
  const player = { play: vi.fn(), stop() {}, close() {}, setBacking: vi.fn(), setBackingVolume: vi.fn(), change: vi.fn() }
  const renderWave = vi.fn((_bytes, signal) => new Promise(resolve =>
    signal.addEventListener('abort', () => resolve(null), { once: true })))
  const { host, pick, panel, action } = editor({ player, bytes: original, renderWave })
  const tab = key => host.querySelector('[data-panel=' + key + ']').click()
  const field = key => pick('recording').querySelector('[data-backing=' + key + ']')
  const attached = () => player.setBacking.mock.calls.at(-1)[0]
  tab('backing')
  expect(decode).not.toHaveBeenCalled()
  await field('embedded').onclick()
  expect(new Uint8Array(decode.mock.calls[0][0])).toEqual(take)
  expect(panel.dirty()).toBe(false)
  pick('beat').value = '1'
  pick('beat').dispatchEvent(new Event('change'))
  field('here').click()
  expect(field('bar').valueAsNumber).toBe(1)
  expect(field('percent').valueAsNumber).toBe(25)
  field('seconds').value = '0.65'
  field('apply').form.requestSubmit()
  expect(player.setBacking).not.toHaveBeenCalled()
  pick('repeat').click()
  expect(player.play).toHaveBeenCalledOnce()
  expect(attached().points).toEqual([{ tick: 0, seconds: 0 },
    { tick: 960, seconds: 0.65 }, { tick: bars[1].tick, seconds: 2.5 }])
  expect(panel.dirty()).toBe(false)
  field('undo').click()
  expect(player.change).toHaveBeenCalledOnce()
  expect(attached().points).toEqual([{ tick: 0, seconds: 0 }, { tick: bars[1].tick, seconds: 2.5 }])
  expect(player.setBackingVolume).toHaveBeenCalledWith(0.65)
  field('solo').click()
  expect(attached().solo).toBe(true)
  expect(player.change).toHaveBeenCalledTimes(2)
  expect(player.play).toHaveBeenCalledOnce()
  tab('measures')
  action('insertBar').click()
  expect(attached().points[1]).toEqual({ tick: bars[2].tick, seconds: 2.5 })
  expect(field('list').children[1].textContent).toContain('3마디')
  pick('undo').click()
  expect(attached().points[1].tick).toBe(bars[1].tick)
  pick('after').click()
  action('removeBar').click()
  expect(attached()).toBeNull()
  expect(field('saveSettings').disabled).toBe(true)
  pick('undo').click()
  expect(attached().points[1].tick).toBe(bars[1].tick)
  pick('format').value = 'wav'
  pick('download').click()
  const wave = key => host.querySelector('[data-wave=' + key + ']')
  expect(wave('backing').checked).toBe(false)
  wave('backing').click()
  wave('run').click()
  await Promise.resolve()
  const { backing } = renderWave.mock.calls[0][2]
  expect(backing).toEqual({ source: attached(), volume: 0.65 })
  expect(backing.source.clip.channels[0]).toBe(audio)
  wave('cancel').click()
  wave('close').click()
  expect(original).toEqual(before)
  expect(panel.dirty()).toBe(false)
  panel.destroy()
  expect(attached()).toBeNull()
})

it('leaves no attachment when the GP changes before a local recording has been read', async () => {
  const waiting = Promise.withResolvers()
  const { host, pick, action } = editor()
  const decode = vi.fn()
  vi.stubGlobal('OfflineAudioContext', class { decodeAudioData(input) { return decode(input) } })
  host.querySelector('[data-panel=backing]').click()
  const box = pick('recording')
  const file = box.querySelector('[data-backing=file]')
  Object.defineProperty(file, 'files', { value: [{ name: 'late.wav', arrayBuffer: () => waiting.promise }] })
  const pending = file.onchange()
  host.querySelector('[data-panel=measures]').click()
  action('duplicateBar').click()
  waiting.resolve(new ArrayBuffer(48))
  await pending
  expect(decode).not.toHaveBeenCalled()
  expect(box.querySelector('section').hidden).toBe(true)
  expect(box.querySelector('[role=alert]').textContent).toContain('악보가 바뀌어')
})

it('sends the same single Scottish eighth to the loop and WAV renderer, including isolated parts', async () => {
  const archive = openGpArchive(String.raw`\track "Lead" \instrument 25 :8 0.1 0.2 :4 r r r
    \track "Pulse" \instrument 25 :4 0.3 r r r`, { engine, zip })
  archive.edit(setMeasure({ track: 0, staff: 0, bar: 0, voice: 0, beat: 0, note: 0 }, { feel: 'Scottish8th' }))
  const player = { play: vi.fn(), stop() {}, close() {} }
  const renderWave = vi.fn((_bytes, signal) => new Promise(resolve =>
    signal.addEventListener('abort', () => resolve(null), { once: true })))
  const { pick, host, panel } = editor({ bytes: archive.current.bytes, player, renderWave })
  pick('unit').value = 'beats'
  pick('unit').dispatchEvent(new Event('change'))
  pick('repeat').click()
  const [make, { repeat }] = player.play.mock.calls[0]
  expect(repeat).toEqual({ startTick: 0, endTick: 240 })
  pick('format').value = 'wav'
  pick('download').click()
  const wave = key => host.querySelector('[data-wave=' + key + ']')
  wave('range').value = '1'
  for (const [track, pitches] of [['0', [55, 64]], ['1', [64]], ['2', [55]], ['0', [55, 64]]]) {
    wave('track').value = track
    wave('run').click()
    await Promise.resolve()
    const [bytes, signal, { range }] = renderWave.mock.calls.at(-1)
    expect(signal.aborted).toBe(false)
    expect(range).toEqual(repeat)
    if (track === '0') expect(bytes).toBe(make())
    const { notes } = midiSourcePattern(importMidiSource(bytes))
    const within = notes.filter(n => n.start >= range.startTick && n.start < range.endTick)
    expect(within.map(n => n.pitch).sort((a, b) => a - b)).toEqual(pitches)
    wave('cancel').click()
    expect(signal.aborted).toBe(true)
  }
  wave('close').click()
  expect(panel.dirty()).toBe(false)
})

it('arranges a reverse selection from the passage panel without filling its free-time bar', () => {
  const source = openGpArchive(String.raw`\track "Test" \instrument 25 :4 0.1 | :8 1.1 | :4 2.1`, { engine, zip })
  source.edit(setMeasure({ track: 0, staff: 0, bar: 1, voice: 0, beat: 0, note: 0 }, { free: true }))
  const { host, pick, action, key, current } = editor({ bytes: source.current.bytes })
  const written = () => current().tracks[0].staves[0].bars.map(bar =>
    bar.voices[0].beats.map(beat => beat.notes[0]?.fret ?? 'rest'))
  pick('after').click()
  pick('after').click()
  key('ArrowLeft', { shiftKey: true })
  key('ArrowLeft', { shiftKey: true })
  host.querySelector('[data-panel=passage]').click()
  action('rebar').click()
  expect(written()).toEqual([[0, 'rest'], [1], [2, 'rest']])
  expect(current().masterBars[1].isFreeTime).toBe(true)
  expect(pick('meter').dataset.meter).toBe('full')
  pick('undo').click()
  expect(written()).toEqual([[0], [1], [2]])
  expect(pick('meter').dataset.meter).toBe('under')
})

it('marks only chosen strings, copies into a fourth voice, and checks all staves from the passage panel', () => {
  const { host, pick, action, field, key, current } = editor()
  const first = () => current().tracks[0].staves[0].bars[0]
  host.querySelector('[data-panel=passage]').click()
  for (const b of host.querySelectorAll('[data-passage=lines] input')) b.checked = b.value === '1'
  action('markStrings').click()
  expect(first().voices[0].beats[0].notes[0].isPalmMute).toBe(true)
  field('otherVoice').value = '3'
  action('copyVoice').click()
  expect(pick('voice').value).toBe('3')
  expect(first().voices[3].beats[0].notes[0].realValue).toBe(64)
  action('clearStrings').click()
  expect(first().voices[3].beats[0].notes[0].isPalmMute).toBe(false)
  expect(first().voices[0].beats[0].notes[0].isPalmMute).toBe(true)
  key('Delete', { shiftKey: true })
  action('scanBars').click()
  const result = host.querySelector('[data-selection=meters] [data-meter=under]')
  expect(result).toBeTruthy()
  result.click()
  expect(pick('voice').value).toBe('3')
  action('rebar').click()
  expect(pick('meter').dataset.meter).toBe('full')
  key('1', { ctrlKey: true })
  expect(pick('voice').value).toBe('0')
})

it('confirms pending frets before applying the assigned command and rejects collisions', () => {
  const storageKey = 'masc.music.gp.shortcuts'
  onTestFinished(() => window.localStorage.removeItem(storageKey))
  const { host, key, current, pick, panel } = editor()
  const note = () => current().tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0]
  const command = id => host.querySelector('[data-command=' + id + ']')
  const find = value => {
    command('search').value = value
    command('search').dispatchEvent(new Event('input'))
  }
  const bind = value => {
    command('binding').value = value
    command('binding').dispatchEvent(new Event('change'))
  }
  key('?')
  find('팜 뮤트')
  expect(command('matches').firstElementChild.dataset.commandId).toBe('mark.PalmMuted')
  bind('q')
  find('let ring')
  bind('q')
  expect(command('binding').value).toBe('')
  command('close').click()
  expect(document.activeElement).toBe(pick('paper'))
  key('5')
  key('q')
  expect(note()).toMatchObject({ fret: 5, isPalmMute: true, isLetRing: false })
  key('z', { ctrlKey: true })
  expect(note()).toMatchObject({ fret: 5, isPalmMute: false })
  key('1')
  key('z', { ctrlKey: true })
  expect(note().fret).toBe(5)
  pick('undo').click()
  expect(panel.dirty()).toBe(false)
  key('ArrowDown')
  key('e', { ctrlKey: true })
  find('palm mute')
  expect(command('matches').firstElementChild.getAttribute('aria-disabled')).toBe('true')
  command('matches').firstElementChild.click()
  expect(command('search')).toBeTruthy()
  expect(panel.dirty()).toBe(false)
  bind('')
  command('close').click()
  key('ArrowUp')
  key('q')
  expect(panel.dirty()).toBe(false)
})

it('opens note sound on Shift+F, confirms a fret first and releases the binding to a custom command', () => {
  const storageKey = 'masc.music.gp.shortcuts'
  onTestFinished(() => window.localStorage.removeItem(storageKey))
  const { host, key, current, pick, field, action, panel } = editor()
  const shortcut = () => key('ㄹ', { code: 'KeyF', shiftKey: true })
  key('5')
  shortcut()
  expect(current().tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0].fret).toBe(5)
  expect(document.activeElement).toBe(field('performanceDuration'))
  const length = field('performanceDuration')
  length.value = '125'
  length.dispatchEvent(new Event('input'))
  action('applyPerformance').click()
  expect(field('performanceDuration').valueAsNumber).toBe(125)
  pick('undo').click()
  expect(field('performanceDuration').valueAsNumber).toBe(100)
  pick('undo').click()
  expect(panel.dirty()).toBe(false)
  key('?')
  const search = host.querySelector('[data-command=search]')
  search.value = 'insert measure'
  search.dispatchEvent(new Event('input'))
  const binding = host.querySelector('[data-command=binding]')
  binding.value = 'shift+f'
  binding.dispatchEvent(new Event('change'))
  host.querySelector('[data-command=close]').click()
  shortcut()
  expect(current().masterBars).toHaveLength(4)
  expect(host.querySelector('[data-panel=performance]').hasAttribute('aria-keyshortcuts')).toBe(false)
})

it.each(['insert measure', '빈 마디 추가'])('defaults a generic search for %s to the bar after the cursor', query => {
  const { host, pick, key, current } = editor()
  pick('after').click()
  expect(pick('bar').value).toBe('2')
  key('?')
  const search = host.querySelector('[data-command=search]')
  search.value = query
  search.dispatchEvent(new Event('input'))
  search.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
  expect(current().tracks[0].staves[0].bars.map(bar => bar.isEmpty)).toEqual([false, false, true, false])
  expect(pick('bar').value).toBe('3')
  pick('undo').click()
  expect(pick('bar').value).toBe('2')
  expect(current().masterBars).toHaveLength(3)
})

it('keeps the command dialog usable with unreadable preferences and ignores repeats and IME', () => {
  const storageKey = 'masc.music.gp.shortcuts'
  window.localStorage.setItem(storageKey, JSON.stringify([['save', 'r']]))
  onTestFinished(() => window.localStorage.removeItem(storageKey))
  const { host, pick, key, current } = editor()
  key('?', { repeat: true })
  key('?', { isComposing: true })
  expect(host.querySelector('[data-command=search]')).toBeNull()
  pick('commands').click()
  const search = host.querySelector('[data-command=search]')
  search.value = 'insert measure'
  search.dispatchEvent(new Event('input'))
  search.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }))
  expect(current().masterBars).toHaveLength(4)
  expect(pick('bar').value).toBe('2')
  expect(document.activeElement).toBe(pick('paper'))
})

it('compares a written beat range and jumps to the next chord without playing, typing or saving', async () => {
  const archive = openGpArchive(threeBars, { engine, zip })
  const at = { track: 0, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
  archive.edit(setMeasure(at, { key: -1 }))
  archive.edit(setChord(at, { name: 'Dm7' }))
  archive.edit(setChord({ ...at, beat: 1 }, { name: 'G7' }))
  archive.edit(setChord({ ...at, bar: 1 }, { name: 'F/A' }))
  const bytes = archive.current.bytes, before = bytes.slice(), command = vi.fn()
  const { host, panel, key, plays, pick } = editor({ bytes, command })
  const field = id => host.querySelector('[data-compose=' + id + ']')
  pick('unit').value = 'beats'
  pick('unit').dispatchEvent(new Event('change'))
  key('ArrowRight', { shiftKey: true })
  host.querySelector('[data-panel=compose]').click()
  const map = field('measures')
  const rows = () => [...map.querySelectorAll('[data-measure-tick]')]
  expect(rows()).toHaveLength(0)
  field('write').click()
  map.open = true
  await vi.waitFor(() => expect(rows()).toHaveLength(2))
  const [first, next] = rows()
  expect(first.textContent).toMatch(/1마디.*일부.*Dm7.*마디 안에서 바뀜/)
  expect(first.textContent).toContain('다음과 공통 A · F · C')
  expect(next.textContent).toMatch(/다음 2마디.*F\/A.*GP 코드/)
  expect(pick('bar').value).toBe('1')
  next.click()
  expect(pick('bar').value).toBe('2')
  expect(pick('unit').value).toBe('bars')
  expect(pick('beat').value).toBe('0')
  expect(field('scope').textContent).toBe('2마디')
  expect(field('detected').textContent).toContain('F/A (GP 코드)')
  expect(field('write').getAttribute('aria-pressed')).toBe('false')
  expect(map.open).toBe(false)
  expect(rows()).toHaveLength(0)
  first.click()
  expect(pick('bar').value).toBe('2')
  expect(panel.dirty()).toBe(false)
  expect(plays).toHaveLength(0)
  expect(command).not.toHaveBeenCalled()
  expect(bytes).toEqual(before)
})

it('keeps harmony attached to the written range, auditions without an edit and saves only explicit changes', async () => {
  let resolveSave
  const command = vi.fn(() => new Promise(resolve => { resolveSave = resolve }))
  const { host, panel, key, plays, current, pick } = editor({ command })
  const part = () => current().tracks[0].staves[0]
  const field = id => host.querySelector('[data-compose=' + id + ']')
  const taps = () => part().bars.map(bar => bar.voices[0].beats[0].notes.map(n => n.realValue))
  host.querySelector('[data-panel=compose]').click()
  expect(pick('compose').hidden).toBe(false)
  const fret = host.querySelector('[data-string="2"][data-fret="6"]')
  fret.click()
  expect(plays).toHaveLength(1)
  expect(panel.dirty()).toBe(false)
  expect(command).not.toHaveBeenCalled()
  key('ArrowRight', { shiftKey: true })
  expect(pick('compose').hidden).toBe(false)
  field('tonic').value = 'C'
  field('scale').value = 'major'
  field('chord').value = 'C'
  field('apply').click()
  expect(fret.dataset.tone).toBe('tension')
  expect(taps()).toEqual([[64], [64], [64]])
  field('genre').value = 'rock'
  field('genre').dispatchEvent(new Event('change'))
  const hear = host.querySelector('button[data-idea]')
  hear.click()
  expect(plays).toHaveLength(2)
  const prior = current()
  host.querySelector('[data-insert-idea]').click()
  expect(pick('bar').value).toBe('3')
  expect(taps()[2]).toContain(Number(hear.dataset.pitch))
  expect(taps()[2]).toHaveLength(2)
  expect(prior.tracks[0].staves[0].bars[2].voices[0].beats[0].notes).toHaveLength(1)
  pick('undo').click()
  expect(pick('bar').value).toBe('2')
  expect(taps()[2]).toEqual([64])
  pick('save').click()
  expect(command).toHaveBeenCalledTimes(1)
  const request = command.mock.calls[0][0]
  expect(request.gpHarmony).toEqual([0, 1].map(index => ({ index, tonic: 'C', scale: 'major', chord: 'C' })))
  expect(pick('compose').inert).toBe(true)
  resolveSave({ id: 'studio-copy', kind: 'gp', title: 'Saved' })
  await vi.waitFor(() => expect(panel.dirty()).toBe(false))
  expect(pick('compose').inert).toBe(false)
  pick('undo').click()
  expect(panel.dirty()).toBe(true)
  expect(field('reset').disabled).toBe(true)
})

it('switches from a TAB-only staff to two piano staves without carrying a blank view or a fret number', () => {
  const { host, field, action, pick, current } = editor()
  pick('profile').value = 'tab'
  pick('profile').dispatchEvent(new Event('change'))
  host.querySelector('[data-panel=track]').click()
  field('newTrackKind').value = 'piano'
  field('newTrackKind').dispatchEvent(new Event('change'))
  action('addTrack').click()
  expect(pick('staff').options).toHaveLength(2)
  expect(pick('profile').value).toBe('score-tab')
  expect(pick('profile').querySelector('[value=tab]').disabled).toBe(true)
  host.querySelector('[data-panel=compose]').click()
  const piano = host.querySelector('.ms-chromatic')
  const target = piano.querySelector('[data-pitch="60"]')
  host.querySelector('[data-compose=write]').click()
  target.click()
  const inserted = current().tracks[1].staves[0].bars[0].voices[0].beats[0].notes
  expect(inserted.map(n => [n.isStringed, n.realValue])).toEqual([[false, 60]])
  pick('undo').click()
  expect(current().tracks[1].staves[0].bars[0].voices[0].beats[0].notes).toHaveLength(0)
})

it('keeps a playing loop while moving a control point and restores the mix after a failed edit', async () => {
  const player = { play: vi.fn(), change: vi.fn(), stop: vi.fn(), close: vi.fn(), setMastering: vi.fn() }
  const { host, pick, panel } = editor({ player })
  const curve = id => host.querySelector('[data-curve=' + id + ']')
  const change = (name, value) => {
    curve(name).value = value
    curve(name).dispatchEvent(new Event('change'))
  }
  host.querySelector('[data-panel=mix]').click()
  pick('repeat').click()
  player.stop.mockClear()
  change('kind', 'pan')
  curve('position').value = '25'
  curve('value').value = '51'
  curve('apply').click()
  expect(curve('point').options).toHaveLength(2)
  expect(curve('position').valueAsNumber).toBe(25)
  curve('position').value = '50'
  curve('apply').click()
  expect(curve('point').options).toHaveLength(2)
  expect(curve('position').valueAsNumber).toBe(50)
  expect(player.play).toHaveBeenCalledTimes(1)
  expect(player.change).toHaveBeenCalledTimes(2)
  expect(player.change.mock.calls[1][1].repeat).toEqual({ startTick: 0, endTick: 3840 })
  expect(player.stop).not.toHaveBeenCalled()
  expect(await player.change.mock.calls[1][0]()).toBeInstanceOf(Uint8Array)
  change('point', '')
  curve('position').value = '50'
  curve('apply').click()
  expect(curve('point').options).toHaveLength(2)
  expect(pick('message').classList.contains('is-error')).toBe(true)
  expect(player.stop).not.toHaveBeenCalled()
  expect(player.change).toHaveBeenCalledTimes(2)
  pick('undo').click()
  expect(player.stop).not.toHaveBeenCalled()
  expect(player.change).toHaveBeenCalledTimes(3)
  expect(player.change.mock.lastCall[1].repeat).toEqual({ startTick: 0, endTick: 3840 })
  change('point', '0')
  expect(curve('position').valueAsNumber).toBe(25)
  curve('delete').click()
  expect(curve('point').options).toHaveLength(1)
  pick('undo').click()
  pick('undo').click()
  expect(panel.dirty()).toBe(false)
})

it('changes live tempo and pedal through undo and redo, but stops when the written passage changes', () => {
  const player = { play: vi.fn(), change: vi.fn(), stop: vi.fn(), close: vi.fn() }
  const { host, pick, field, action } = editor({ player })
  host.querySelector('[data-panel=text]').click()
  pick('repeat').click()
  player.stop.mockClear()
  const last = () => readSmf(player.change.mock.lastCall[0]())
  const pedal = () => last().messages.filter(e => (e.status & 0xf0) === 0xb0 && e.first === 64)
    .map(e => [e.tick, e.second])
  const tempo = () => last().tempos.findLast(t => t.tick === 0).quarter
  const original = readSmf(player.play.mock.lastCall[0]()).tempos.findLast(t => t.tick === 0).quarter
  field('unit').value = '2'
  field('tempo').value = '60'
  action('tempo').click()
  expect(tempo()).toBe(1000000)
  field('pedal').value = 'down'
  action('pedal').click()
  expect(pedal()).toEqual([[0, 127], [11520, 0]])
  pick('undo').click()
  expect(pedal()).toEqual([])
  expect(tempo()).toBe(1000000)
  pick('undo').click()
  expect(tempo()).toBe(original)
  pick('redo').click()
  expect(tempo()).toBe(1000000)
  pick('redo').click()
  expect(pedal()).toEqual([[0, 127], [11520, 0]])
  expect(player.play).toHaveBeenCalledTimes(1)
  expect(player.stop).not.toHaveBeenCalled()
  expect(player.change).toHaveBeenCalledTimes(6)
  for (const [, wish] of player.change.mock.calls) expect(wish.repeat).toEqual({ startTick: 0, endTick: 3840 })
  host.querySelector('[data-panel=measures]').click()
  action('insertBar').click()
  expect(player.stop).toHaveBeenCalled()
  const { length } = player.change.mock.calls
  pick('play').click()
  player.stop.mockClear()
  pick('undo').click()
  expect(player.stop).toHaveBeenCalledOnce()
  expect(player.change).toHaveBeenCalledTimes(length)
})

it('reserves space on a settings disclosure for the native keyboard action', () => {
  const { host, plays } = editor()
  host.querySelector('[data-panel=practice]').click()
  const summary = host.querySelector('[data-practice=settings] summary')
  const event = new KeyboardEvent('keydown', { key: ' ', code: 'Space', bubbles: true, cancelable: true })
  expect(summary.dispatchEvent(event)).toBe(true)
  expect(plays).toEqual([])
})

it('changes the live master and restores a local preset without changing GP or requesting input access', () => {
  const storageKey = 'masc.music.gp.masterPresets'
  onTestFinished(() => window.localStorage.removeItem(storageKey))
  const player = { play: vi.fn(), stop: vi.fn(), close: vi.fn(), setMastering: vi.fn() }
  const { host, pick, panel } = editor({ player })
  const field = id => host.querySelector('[data-master=' + id + ']')
  const mode = id => host.querySelector('[data-mix-mode=' + id + ']').click()
  host.querySelector('[data-panel=mix]').click()
  mode('master')
  pick('play').click()
  field('reverb').value = '35'
  field('reverb').dispatchEvent(new Event('input'))
  expect(player.setMastering.mock.calls.at(-1)[0]).toMatchObject({ enabled: true, reverb: 35 })
  field('name').value = 'Verse'
  field('store').click()
  const saved = field('preset').selectedIndex
  field('reset').click()
  expect(player.setMastering.mock.calls.at(-1)[0]).toMatchObject({ enabled: false, reverb: 0 })
  field('preset').selectedIndex = saved
  field('preset').dispatchEvent(new Event('change'))
  expect(player.setMastering.mock.calls.at(-1)[0]).toMatchObject({ enabled: true, reverb: 35 })
  expect(player.play).toHaveBeenCalledTimes(1)
  expect(panel.dirty()).toBe(false)
})

it('resolves a played window without including a skipped first ending', () => {
  const bars = [0, 1, 0, 2].map((index, i) => ({ index, tick: 100 * i, end: 100 * (i + 1) }))
  expect(playedSelection(selectedBars({ bar: 1 }), bars)).toEqual({ startTick: 100, endTick: 200 })
  expect(playedSelection({ first: 0, last: 2 }, bars)).toEqual({ startTick: 0, endTick: 400 })
  expect(() => playedSelection({ first: 1, last: 2 }, bars)).toThrow()
  expect(() => playedSelection({ first: 4, last: 4 }, bars)).toThrow()
})

it('writes a key signature chosen by name, and goes from the chosen bars to transposing them', () => {
  const { host, field, action, pick, key, current } = editor()
  key('ArrowRight', { shiftKey: true })
  host.querySelector('[data-panel=measures]').click()
  const named = [...field('key').options].find(option => option.textContent.includes('C단조'))
  field('key').value = named.value
  field('minor').checked = true
  action('meter').click()
  const written = current().tracks[0].staves[0].bars.map(bar => [bar.keySignature, bar.keySignatureType])
  expect(written).toContainEqual([-3, engine.model.KeySignatureType.Minor])
  host.querySelector('[data-panel=range]').click()
  action('transposeBars').click()
  expect(host.querySelector('[data-panel=transpose]').getAttribute('aria-pressed')).toBe('true')
  // Folding the other tools does not close the one in use.
  pick('moreTabs').click()
  pick('moreTabs').click()
  expect(pick('moreTabs').getAttribute('aria-expanded')).toBe('false')
  expect(host.querySelector('[data-panel=transpose]').getAttribute('aria-pressed')).toBe('true')
})

it('has the keys of Guitar Pro for a repeat, a tie and a slide, and takes a mark off with the same key', () => {
  const { key, current, pick, panel } = editor({ bytes: String.raw`\track "Test" \instrument 25 :4 5.2 r r r` })
  const beats = (bar = 0) => current().tracks[0].staves[0].bars[bar].voices[0].beats
  const frets = () => beats().map(beat => beat.notes.map(note => note.fret))
  key('c')
  expect(frets()).toEqual([[5], [5], [], []])
  expect(pick('beat').selectedIndex).toBe(1)
  key('ArrowRight')
  key('l')
  expect(frets()).toEqual([[5], [5], [5], []])
  expect(beats()[2].notes[0].isTieDestination).toBe(true)
  key('l')
  expect(beats()[2].notes[0].isTieDestination).toBe(false)
  // A slide needs a note to go to.
  key('ArrowLeft')
  key('s')
  expect(beats()[1].notes[0].slideOutType).toBe(engine.model.SlideOutType.Legato)
  key('s')
  expect(beats()[1].notes[0].slideOutType).toBe(engine.model.SlideOutType.None)
  for (let i = 0; i < 5; i++) pick('undo').click()
  expect(panel.dirty()).toBe(false)
})
