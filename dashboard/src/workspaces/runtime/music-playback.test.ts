import { afterEach, beforeEach, expect, it, vi } from 'vitest'
// @ts-expect-error The Music Studio add-on ships as browser ES modules.
import { mountStudio } from '../../../../tools/alphatex/studio-web/studio.mjs'
// @ts-expect-error The page and the host share these plain ES modules.
import { describePerformance } from '../../../../tools/alphatex/studio-performance.mjs'
// @ts-expect-error The page and the host share these plain ES modules.
import { importMidiSource, midiSourceFromTracks, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'

const track = (channel: number, name: string, key: number) => [
  { tick: 0, kind: 'meta', type: 3, data: [...new TextEncoder().encode(name)] },
  { tick: 0, kind: 'channel', bytes: [0x90 | channel, key, 90] },
  { tick: 240, kind: 'channel', bytes: [0x80 | channel, key, 0] },
  { tick: 1920, kind: 'meta', type: 0x2f, data: [] },
]

let close: (() => void) | undefined
beforeEach(() => {
  vi.stubGlobal('Option', function (text: string, value: string) {
    const option = document.createElement('option')
    option.text = text
    option.value = value
    return option
  })
})
afterEach(() => { close?.(); close = undefined; document.body.replaceChildren(); vi.unstubAllGlobals() })

/** The page with one opened song, and the pitches it played each time. */
async function studio(song: { id: string }, firstTrack: string) {
  const heard: number[][] = []
  let moved: (event: { currentTick: number }) => void = () => {}
  const host = document.createElement('main')
  document.body.append(host)
  const command = vi.fn(async (request: { op: string }) => {
    switch (request.op) {
      case 'list': return { projects: [song] }
      case 'open': return song
      default: throw new Error('Unexpected command: ' + request.op)
    }
  })
  const playing = 1
  close = mountStudio(host, {
    command, recordDiagnostic: async () => {}, signal: new AbortController().signal, project: song.id,
    remember() {}, recall() {}, playingState: playing,
    loadSoundFont: async () => new Uint8Array(),
    previewMidi: () => ({ notes: [] }),
    readSmf: (bytes: Uint8Array) => midiSourcePattern(importMidiSource(bytes)),
    createSynth() {
      let changed: (event: { state: number }) => void = () => {}
      return {
        positionChanged: { on(listener: typeof moved) { moved = listener } }, finished: { on() {} },
        stateChanged: { on(listener: typeof changed) { changed = listener } },
        loadSoundFont() {}, stop() {}, destroy() {}, pause() {},
        loadMidiFile(file: { notes: { pitch: number }[] }) {
          if (file.notes.length) heard.push(file.notes.map(note => note.pitch))
        },
        play() { changed({ state: playing }); return true },
      }
    },
  })
  const field = (id: string) => host.querySelector<HTMLInputElement>('[data-el=' + id + ']')!
  await vi.waitFor(() => expect(field('trackName').textContent).toBe(firstTrack))
  return { host, field, heard, command, moveTo: (currentTick: number) => moved({ currentTick }) }
}

it('plays, mutes and edits an opened song without asking the host again', async () => {
  const midi = midiSourceFromTracks([track(0, 'Bass', 60), track(1, 'Keys', 72)], { ppq: 480 })
  const { host, field, heard, command } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  field('zoom').value = '4'
  field('zoom').dispatchEvent(new Event('change'))
  const roll = field('roll').querySelector('canvas')!
  vi.spyOn(roll, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 862, 333))
  vi.spyOn(roll, 'getContext').mockReturnValue(null)
  Object.defineProperty(roll, 'setPointerCapture', { value() {} })

  field('play').click()
  await vi.waitFor(() => expect(heard).toEqual([[60, 72]]))
  host.querySelector<HTMLButtonElement>('[aria-label="Keys 음소거"]')!.click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60]))
  roll.dispatchEvent(new PointerEvent('pointerdown', { button: 0, pointerId: 1, clientX: 68, clientY: 150 }))
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }))
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([61]))
  expect(new Set(command.mock.calls.map(([request]) => request.op))).toEqual(new Set(['list', 'open']))
})

it('plays a new part before it is saved, and gives a phrase no second drum part', async () => {
  const kit = { id: 'kit', name: 'Kit', channel: 9, program: 0, level: 30, pan: 0, muted: false, solo: false,
    notes: [{ id: 'snare', pitch: 38, tick: 0, duration: 240, velocity: 90 }] }
  const midi = midiSourceFromTracks([[{ tick: 1920, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const { host, field, heard } = await studio({ id: 'phrase', title: 'Phrase', revision: 'r1', kind: 'phrase', source: null, midi,
    ...describePerformance({ kind: 'midi' }, midi), tracks: [], parts: [kit] }, 'Kit')
  const add = (instrument: string) => {
    field('instrument').value = instrument
    field('addTrack').click()
  }
  add('drums')
  await vi.waitFor(() => expect(field('message').textContent).toContain('드럼 파트가 이미 있습니다'))
  expect(host.querySelectorAll('[aria-label$="음소거"]')).toHaveLength(1)

  add('bass')
  await vi.waitFor(() => expect(field('trackName').textContent).toBe('Bass'))
  field('pitch').value = '40'
  field('insert').click()
  field('play').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([38, 40]))
})

// Beside a band's score each of these has Chrome lay the page out again for 30 ms,
// and the song that plays runs out of sound.
it('moves the playhead without a new text node or a question for sizes', async () => {
  const midi = midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 })
  const { field, heard, moveTo } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  field('play').click()
  await vi.waitFor(() => expect(heard).toEqual([[60]]))
  const text = field('time').firstChild, asked = vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect')
  moveTo(480)
  expect(field('time').textContent).toBe('001.02')
  expect(field('time').firstChild).toBe(text)
  expect(asked).not.toHaveBeenCalled()
})
