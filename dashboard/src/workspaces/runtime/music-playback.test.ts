import { afterEach, beforeEach, expect, it, vi } from 'vitest'
// @ts-expect-error The Music Studio add-on ships as browser ES modules.
import { mountStudio } from '../../../../tools/alphatex/studio-web/studio.mjs'
// @ts-expect-error The page and the host share these plain ES modules.
import { applySourceEdits, describePerformance, normalizeParts } from '../../../../tools/alphatex/studio-performance.mjs'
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

interface Performance {
  ticks: number
  notes: { id: string; port: number; channel: number; pitch: number }[]
  events: { id?: string; kind: string; port: number; bytes: number[] }[]
}

/** Each note's pitch with the instrument and volume of its channel when it starts. */
const sounds = ({ notes, events }: Performance) => notes.map(({ id, port, channel, pitch }) => {
  const before = events.slice(0, events.findIndex(event => event.id === id))
    .filter(event => event.kind === 'channel' && event.port === port && (event.bytes[0]! & 15) === channel).map(event => event.bytes)
  return [pitch, before.filter(bytes => bytes[0]! >> 4 === 0xc).at(-1)?.[1],
    before.filter(bytes => bytes[0]! >> 4 === 0xb && bytes[1] === 7).at(-1)?.[2]]
})

/** The page with one opened song, the songs it played and the pitches of each. */
async function studio(song: { id: string }, firstTrack: string, reply?: (request: { op: string }) => unknown, drafts = new Map<string, unknown>()) {
  const heard: number[][] = [], files: Performance[] = [], previews: unknown[] = [], players: { tickPosition: number; countInVolume?: number; metronomeVolume?: number }[] = []
  let moved: (event: { currentTick: number }) => void = () => {}, announce = () => {}
  const host = document.createElement('main')
  document.body.append(host)
  const command = vi.fn(async (request: { op: string }) => {
    const answer = reply?.(request)
    if (answer) return answer
    switch (request.op) {
      case 'list': return { projects: [song] }
      case 'open': return song
      case 'save': return { ...song, revision: 'r2' }
      default: throw new Error('Unexpected command: ' + request.op)
    }
  })
  const paused = 0, playing = 1
  close = mountStudio(host, {
    command, recordDiagnostic: async () => {}, signal: new AbortController().signal, project: song.id,
    remember: (id: string, state: unknown) => { drafts.set(id, state) }, recall: (id: string) => drafts.get(id), playingState: playing, follow: (changed: () => void) => { announce = changed },
    loadSoundFont: async () => new Uint8Array(),
    previewMidi: (_channel: number, sound: unknown) => { previews.push(sound); return { notes: [] } },
    readSmf: (bytes: Uint8Array) => midiSourcePattern(importMidiSource(bytes)),
    swapSong: (synth: { loadMidiFile(song: Performance): void }, song: Performance) => synth.loadMidiFile(song),
    createSynth() {
      let changed: (event: { state: number }) => void = () => {}
      const player = {
        positionChanged: { on(listener: typeof moved) { moved = listener } }, finished: { on() {} },
        stateChanged: { on(listener: typeof changed) { changed = listener } },
        tickPosition: 0, loadSoundFont() {}, stop() {}, destroy() {}, pause() { changed({ state: paused }) },
        loadMidiFile(file: Performance) {
          if (!file.notes.length) return
          files.push(file)
          heard.push(file.notes.map(note => note.pitch))
        },
        play() { changed({ state: playing }); return true },
      }
      players.push(player)
      return player
    },
  })
  const field = (id: string) => host.querySelector<HTMLInputElement>('[data-el=' + id + ']')!
  await vi.waitFor(() => expect(field('trackName').textContent).toBe(firstTrack))
  return { host, field, heard, files, previews, command, players, moveTo: (currentTick: number) => moved({ currentTick }), announce: () => announce() }
}

type Edit = { kind: string; id: string } & Partial<Record<'track' | 'channel' | 'tick' | 'duration' | 'pitch' | 'velocity', number>>
type Notes = { channel?: number; notes: { id?: string; tick: number; pitch: number }[] }
/** A song as the host keeps it: a save must name the revision it was made from. */
function savedSong(midi: object, parts: Notes[] = [], song = { id: 'song', kind: 'midi' }) {
  let saved = { midi, parts, revision: 1 }
  const open = () => ({ ...song, title: 'Song', source: null, revision: 'r' + saved.revision, parts: normalizeParts(saved.parts) as Notes[], midi: saved.midi,
    ...describePerformance({ kind: 'midi' }, saved.midi) as { tracks: { notes: { id: string; tick: number; pitch: number }[] }[] } })
  function save(edits: Edit[], revision = 'r' + saved.revision, parts = saved.parts) {
    if (revision !== 'r' + saved.revision) throw Object.assign(new Error('Saved by another editor'), { code: 'conflict', studioSaveDisposition: 'rejected' })
    saved = { midi: applySourceEdits('midi', saved.midi, edits), parts, revision: saved.revision + 1 }
    return open()
  }
  const reply = (request: { op: string; edits?: Edit[]; revision?: string; parts?: Notes[] }) => {
    switch (request.op) {
      case 'open': return open()
      case 'revision': return { revision: open().revision }
      case 'save': return save(request.edits!, request.revision, request.parts)
      default: return undefined
    }
  }
  const notes = () => [...open().tracks, ...saved.parts].map((track) => track.notes.map(({ tick, pitch }) => [tick, pitch]))
  return { open, save, reply, notes }
}

/** The notes of the page over four beats of 200px; C4 sits twelve rows of 10px below the top. */
function notesOf(field: (id: string) => HTMLInputElement) {
  field('zoom').value = '4'
  field('zoom').dispatchEvent(new Event('change'))
  const roll = field('roll').querySelector('canvas')!
  vi.spyOn(roll, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 862, 333))
  vi.spyOn(roll, 'getContext').mockReturnValue(null)
  Object.defineProperty(roll, 'setPointerCapture', { value() {} })
  return { roll, pointer: (type: string, clientX: number, clientY: number) =>
    roll.dispatchEvent(new PointerEvent(type, { button: 0, buttons: type === 'pointerup' ? 0 : 1, pointerId: 1, clientX, clientY })) }
}

it('plays, mutes and edits an opened song without asking the host again', async () => {
  const midi = midiSourceFromTracks([track(0, 'Bass', 60), track(1, 'Keys', 72)], { ppq: 480 })
  const { host, field, heard, command } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  const { roll, pointer } = notesOf(field)
  field('play').click()
  await vi.waitFor(() => expect(heard).toEqual([[60, 72]]))
  host.querySelector<HTMLButtonElement>('[aria-label="Keys 음소거"]')!.click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60]))
  pointer('pointerdown', 68, 150)
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }))
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([61]))
  expect(new Set(command.mock.calls.map(([request]) => request.op))).toEqual(new Set(['list', 'open']))
})

it('plays slower, repeats, clicks and counts in as chosen before, while it is prepared and while it plays', async () => {
  const midi = midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 })
  const { field, players } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  const choose = (speed: string) => {
    field('speed').value = speed
    field('speed').dispatchEvent(new Event('change'))
  }
  field('countIn').click()
  field('play').click()
  const [player] = players
  choose('.7')
  field('loop').click()
  field('seek').value = '960'
  field('seek').dispatchEvent(new Event('input'))
  // alphaTab cannot go to a place in a player without a song.
  expect(player).toMatchObject({ tickPosition: 0 })
  expect(player).not.toHaveProperty('playbackSpeed')
  expect(player).not.toHaveProperty('playbackRange')
  await vi.waitFor(() => expect(field('play').textContent).toBe('일시정지'))
  expect(player).toMatchObject({ playbackSpeed: 0.7, metronomeVolume: 0, playbackRange: { startTick: 0, endTick: 1920 }, isLooping: true, tickPosition: 960 })
  expect(player!.countInVolume).toBeGreaterThan(0)
  choose('.5')
  field('countIn').click()
  field('metronome').click()
  expect(player).toMatchObject({ playbackSpeed: 0.5, countInVolume: 0 })
  expect(player!.metronomeVolume).toBeGreaterThan(0)
  expect(players).toHaveLength(1)
})

it('turns the page of a playing song only after a drag, which would carry the notes along', async () => {
  const midi = midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 })
  const { field, heard, command, moveTo } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  const { pointer } = notesOf(field)
  field('play').click()
  await vi.waitFor(() => expect(heard).toEqual([[60]]))
  pointer('pointerdown', 68, 150)
  pointer('pointermove', 68, 130)
  moveTo(4 * 480)
  pointer('pointerup', 68, 130)
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([62]))
  field('save').click()
  await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({ op: 'save', edits: [expect.objectContaining({ tick: 0, pitch: 62 })] })))
})

it('plays a track with the instrument and volume chosen for it, and saves them', async () => {
  // Both tracks are on one channel, as many MIDI files have them, and the file sets its volume and pan.
  const mix = [[7, 80], [10, 20]].map(([controller, value]) => ({ tick: 0, kind: 'channel', bytes: [0xb0, controller, value] }))
  const midi = midiSourceFromTracks([[...mix, ...track(0, 'Bass', 40)], track(0, 'Keys', 72)], { ppq: 480 })
  const { field, files, previews, command } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  const choose = (id: string, value: string) => {
    field(id).value = value
    field(id).dispatchEvent(new Event('change'))
  }
  choose('program', '33')
  await vi.waitFor(() => expect(previews.at(-1)).toEqual({ program: 33, level: 80, pan: 20 }))
  // Each change is heard at once, also while a range repeats.
  field('loopB').value = '2'
  field('loop').click()
  field('play').click()
  await vi.waitFor(() => expect(sounds(files.at(-1)!)).toEqual([[40, 33, 80], [72, undefined, 80]]))
  choose('level', '50')
  await vi.waitFor(() => expect(sounds(files.at(-1)!)).toEqual([[40, 33, 40], [72, undefined, 80]]))
  field('undo').click()
  await vi.waitFor(() => expect(sounds(files.at(-1)!)).toEqual([[40, 33, 80], [72, undefined, 80]]))
  expect(field('level').value).toBe('100')
  field('save').click()
  await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({ op: 'save', sounds: { 'track-0-0': { program: 33 } } })))
})

it('plays a new part before it is saved, and gives a phrase file no second drum part', async () => {
  const kit = { id: 'kit', name: 'Kit', channel: 9, program: 0, level: 30, pan: 0, muted: false, solo: false,
    notes: [{ id: 'snare', pitch: 38, tick: 0, duration: 240, velocity: 90 }] }
  const midi = midiSourceFromTracks([[{ tick: 1920, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const phrase = { title: 'Phrase', revision: 'r1', kind: 'phrase', source: null, midi,
    ...describePerformance({ kind: 'midi' }, midi), tracks: [], parts: [kit] }
  const song = await studio({ id: 'song', ...phrase }, 'Kit')
  song.field('instrument').value = 'drums'
  song.field('addTrack').click()
  await vi.waitFor(() => expect(song.field('trackName').textContent).toBe('Drums'))
  expect(song.host.querySelectorAll('[aria-label$="음소거"]')).toHaveLength(2)
  close?.()
  song.host.remove()

  const { host, field, heard } = await studio({ id: 'native-phrase', ...phrase }, 'Kit')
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

it('shows and plays what a Keeper saved, with an unsaved edit on top, and undo leads back', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60), track(1, 'Keys', 72)], { ppq: 480 }))
  const { field, heard, announce } = await studio(kept.open(), 'Bass', kept.reply)
  const { roll, pointer } = notesOf(field)
  field('play').click()
  await vi.waitFor(() => expect(heard).toEqual([[60, 72]]))
  pointer('pointerdown', 68, 150)
  pointer('pointerup', 68, 150)
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }))
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([61, 72]))

  const [struck] = kept.open().tracks[1]!.notes
  kept.save([{ kind: 'remove', id: struck!.id }, { kind: 'insert', id: 'new:keeper', track: 1, channel: 1, tick: 480, duration: 240, pitch: 76, velocity: 90 }])
  announce()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([61, 76]))
  expect(field('message').textContent).toContain(': Keys.')
  // The first step back is the Keeper's save, the second the edit made here.
  field('undo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([61, 72]))
  field('undo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 72]))
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[0, 60]], [[0, 72]]]))
  // A save leaves both ways open.
  await vi.waitFor(() => expect(field('message').textContent).toBe('저장했습니다.'))
  field('redo').click()
  field('redo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([61, 76]))
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[0, 61]], [[480, 76]]]))
})

it('brings back a note that was taken away before a save', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 }))
  const { field } = await studio(kept.open(), 'Bass', kept.reply)
  const { pointer } = notesOf(field)
  pointer('pointerdown', 68, 150)
  pointer('pointerup', 68, 150)
  field('delete').click()
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toBe('저장했습니다.'))
  expect(kept.notes()).toEqual([[]])
  field('undo').click()
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[0, 60]]]))
})

it('brings back a tie and a louder note that were undone before a save', async () => {
  const notes = [0, 240, 960].flatMap(tick => [{ tick, kind: 'channel', bytes: [0x90, 60, 90] }, { tick: tick + 240, kind: 'channel', bytes: [0x80, 60, 0] }])
  const [name, , , end] = track(0, 'Bass', 60)
  const kept = savedSong(midiSourceFromTracks([[name, ...notes, end]], { ppq: 480 }))
  const { field } = await studio(kept.open(), 'Bass', kept.reply)
  const { pointer } = notesOf(field)
  const press = async (...buttons: string[]) => {
    for (const button of buttons) field(button).click()
    if (buttons.at(-1) === 'save') await vi.waitFor(() => expect(field('saved').textContent).toBe('저장됨'))
  }
  pointer('pointerdown', 468, 150)
  pointer('pointerup', 468, 150)
  field('velocity').value = '120'
  await press('apply', 'save')
  pointer('pointerdown', 68, 150)
  pointer('pointerup', 68, 150)
  await press('tie', 'undo', 'undo', 'save')
  await press('redo', 'redo', 'save')
  expect(kept.open().tracks[0]!.notes).toEqual([
    expect.objectContaining({ tick: 0, duration: 480, velocity: 90 }), expect.objectContaining({ tick: 960, duration: 240, velocity: 120 })])
})

it('leaves a drag and a typed value alone when a save comes in', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60), track(1, 'Keys', 72)], { ppq: 480 }))
  const { field, announce, command } = await studio(kept.open(), 'Bass', kept.reply)
  const { pointer } = notesOf(field)
  const read = () => command.mock.calls.filter(([{ op }]) => op === 'open').length
  const keeperSays = (pitch: number) => {
    kept.save([{ kind: 'change', id: kept.open().tracks[1]!.notes[0]!.id, pitch }])
    announce()
  }
  pointer('pointerdown', 68, 150)
  pointer('pointermove', 68, 130)
  keeperSays(74)
  await vi.waitFor(() => expect(read()).toBe(2))
  await new Promise(resolve => setTimeout(resolve))
  expect(field('message').textContent).toBe('')
  pointer('pointerup', 68, 130)
  await vi.waitFor(() => expect(field('message').textContent).toContain(': Keys.'))
  expect(field('pitch').value).toBe('62')

  field('duration').value = '1'
  field('velocity').focus()
  field('velocity').value = '33'
  field('message').textContent = ''
  keeperSays(76)
  await vi.waitFor(() => expect(field('message').textContent).toContain(': Keys.'))
  field('apply').click()
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[0, 62]], [[0, 76]]]))
  expect(command).toHaveBeenCalledWith(expect.objectContaining({ op: 'save', edits: [expect.objectContaining({ pitch: 62, duration: 480, velocity: 33 })] }))

  // A menu of the system takes the release of the press that opened it.
  await vi.waitFor(() => expect(field('message').textContent).toBe('저장했습니다.'))
  pointer('pointerdown', 300, 150)
  keeperSays(77)
  await new Promise(resolve => setTimeout(resolve))
  window.dispatchEvent(new PointerEvent('pointermove', { pointerId: 1 }))
  await vi.waitFor(() => expect(field('message').textContent).toContain(': Keys.'))
})

it('puts a save under what was undone here, and redo on top of it', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60), track(1, 'Keys', 72)], { ppq: 480 }))
  const { field, heard, announce } = await studio(kept.open(), 'Bass', kept.reply)
  kept.save([{ kind: 'change', id: kept.open().tracks[1]!.notes[0]!.id, pitch: 76 }])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain(': Keys.'))
  // Undone to hear how it was, while the Keeper goes on.
  field('undo').click()
  field('play').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 72]))
  kept.save([{ kind: 'insert', id: 'new:keeper', track: 0, channel: 0, tick: 480, duration: 240, pitch: 62, velocity: 90 }])
  announce()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 72, 62]))
  field('redo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 76, 62]))
  expect(field('saved').textContent).toBe('저장됨')
})

const lead = { id: 'lead', name: 'Lead', channel: 1, program: 80, notes: [{ id: 'high', tick: 0, duration: 240, pitch: 84, velocity: 90 }] }

it('lets a part go that was taken away elsewhere, and plays the others if it was soloed', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 }), [lead])
  const { host, field, heard, announce } = await studio(kept.open(), 'Bass', kept.reply)
  const choose = (name: string) => [...host.querySelectorAll<HTMLButtonElement>('.ms-track-row button')].find(row => row.textContent === name)!.click()
  choose('Lead')
  field('level').value = '70'
  field('level').dispatchEvent(new Event('change'))
  choose('Bass')
  const { roll, pointer } = notesOf(field)
  pointer('pointerdown', 68, 150)
  pointer('pointerup', 68, 150)
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }))
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toBe('저장했습니다.'))
  // Back behind the save with the bass, while the part is as it was saved.
  field('undo').click()
  host.querySelector<HTMLButtonElement>('[aria-label="Lead 솔로"]')!.click()
  field('play').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([84]))
  kept.save([], undefined, [])
  announce()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60]))
  expect(field('message').textContent).toContain(': Lead.')
})

it('keeps a phrase file as it is here while two new parts would share a channel', async () => {
  const kept = savedSong(midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 }), [], { id: 'native-riff', kind: 'phrase' })
  const { field, announce } = await studio(kept.open(), '', kept.reply)
  field('instrument').value = 'bass'
  field('addTrack').click()
  kept.save([], undefined, [{ ...lead, channel: 0 }])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  expect(field('trackName').textContent).toBe('Bass')
  // Once the part added here is gone, the other one comes in.
  field('undo').click()
  await vi.waitFor(() => expect(field('trackName').textContent).toBe('Lead'))
  expect(field('saved').textContent).toBe('저장됨')
})

it('opens a song that has unsaved edits as it was saved meanwhile, with the edits on top', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60), track(1, 'Keys', 72), track(2, 'Lead', 67)], { ppq: 480 })), drafts = new Map<string, unknown>()
  const before = await studio(kept.open(), 'Bass', kept.reply, drafts)
  notesOf(before.field).pointer('pointerdown', 68, 150)
  before.field('roll').querySelector('canvas')!.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }))
  close?.()
  before.host.remove()
  kept.save([{ kind: 'remove', id: kept.open().tracks[1]!.notes[0]!.id }])

  const { field } = await studio(kept.open(), 'Bass', kept.reply, drafts)
  await vi.waitFor(() => expect(field('message').textContent).toContain(': Keys.'))
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[0, 61]], [], [[0, 67]]]))
  await vi.waitFor(() => expect(field('undo').disabled).toBe(false))
  field('undo').click()
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[0, 61]], [[0, 72]], [[0, 67]]]))
})

it('puts an unsaved edit on a save that came first, and saves both at the next try', async () => {
  // A Keeper stores the notes of a part without IDs.
  const part = (...pitches: number[]) => ({ id: 'bass', name: 'Bass', channel: 0, program: 33,
    notes: pitches.map((pitch, index) => ({ tick: index * 480, duration: 240, pitch, velocity: 90 })) })
  const kept = savedSong(midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 }), [part(60, 60)])
  const { field } = await studio(kept.open(), 'Bass', kept.reply)
  const { roll, pointer } = notesOf(field)
  pointer('pointerdown', 68, 150)
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }))
  kept.save([], undefined, [part(60, 60, 67)])
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toContain('다시 저장하세요'))
  expect(kept.notes()).toEqual([[[0, 60], [480, 60], [960, 67]]])
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[0, 61], [480, 60], [960, 67]]]))
})

it('says that a save whose answer was lost is there, or what came in after it', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60), track(1, 'Keys', 72)], { ppq: 480 }))
  const { field } = await studio(kept.open(), 'Bass', (request) => {
    const answer = kept.reply(request)
    if (request.op === 'save') throw new Error('Network connection was lost')
    return answer
  })
  const { roll, pointer } = notesOf(field)
  pointer('pointerdown', 68, 150)
  pointer('pointerup', 68, 150)
  const raise = async () => {
    roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }))
    field('save').click()
    await vi.waitFor(() => expect(field('message').textContent).toContain('Network connection was lost'))
  }
  await raise()
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toBe('저장했습니다.'))
  await raise()
  kept.save([{ kind: 'change', id: kept.open().tracks[1]!.notes[0]!.id, pitch: 76 }])
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toContain('불러왔습니다: Keys.'))
  expect(field('saved').textContent).toBe('저장됨')
  expect(kept.notes()).toEqual([[[0, 62]], [[0, 76]]])
})

it('keeps an unsaved note where a save put another on its key, and says so', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 }))
  const { field, heard, announce, command } = await studio(kept.open(), 'Bass', kept.reply)
  for (const beat of ['4', '2', '6']) {
    field('tick').value = beat
    field('insert').click()
  }
  kept.save([{ kind: 'insert', id: 'new:keeper', track: 0, channel: 0, tick: 960, duration: 240, pitch: 60, velocity: 90 },
    { kind: 'insert', id: 'new:other', track: 0, channel: 0, tick: 0, duration: 240, pitch: 67, velocity: 90 }])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  field('save').click()
  await vi.waitFor(() => expect(command.mock.calls.filter(([{ op }]) => op === 'save')).toEqual([[expect.objectContaining({
    revision: 'r1', edits: [1920, 960, 2880].map(tick => expect.objectContaining({ kind: 'insert', tick, pitch: 60 })) })]]))
  await vi.waitFor(() => expect(field('undo').disabled).toBe(false))
  field('play').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 60, 60, 60]))

  // Without them the save comes in. Done again, the first goes on top of it.
  for (let steps = 0; steps < 3; steps++) field('undo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 67, 60]))
  field('redo').click()
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toBe('저장했습니다.'))
  expect(kept.notes()).toEqual([[[0, 60], [0, 67], [960, 60], [1920, 60]]])
  // The others go in its place.
  field('redo').click()
  field('redo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 60, 60, 60]))
  expect(field('message').textContent).toContain('다른 곳에서 저장한 변경을 뺐습니다')
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toBe('저장했습니다.'))
  expect(kept.notes()).toEqual([[[0, 60], [960, 60], [1920, 60], [2880, 60]]])
  // Now that they are saved, they lack nothing.
  field('undo').click()
  expect(field('message').textContent).not.toContain('뺐습니다')
})

it('says so of each save that a redo leaves out, also once the song is saved without one of them', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 }))
  const { field, heard, announce } = await studio(kept.open(), 'Bass', kept.reply)
  field('play').click()
  for (const beat of ['2', '4']) {
    field('tick').value = beat
    field('insert').click()
  }
  field('undo').click()
  field('undo').click()
  // Each save puts a note where one of the two was.
  for (const [count, tick] of [960, 1920].entries()) {
    kept.save([{ kind: 'insert', id: 'new:keeper' + tick, track: 0, channel: 0, tick, duration: 240, pitch: 60, velocity: 90 }])
    announce()
    await vi.waitFor(() => expect(heard.at(-1)).toHaveLength(count + 2))
  }
  field('redo').click()
  expect(field('message').textContent).toContain('다른 곳에서 저장한 변경을 뺐습니다')
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toBe('저장했습니다.'))
  field('redo').click()
  expect(field('message').textContent).toContain('다른 곳에서 저장한 변경을 뺐습니다')
  // One that could not come in is told of for as long as it waits.
  field('tick').value = '6'
  field('insert').click()
  kept.save([{ kind: 'insert', id: 'new:keeper2880', track: 0, channel: 0, tick: 2880, duration: 240, pitch: 60, velocity: 90 }])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  field('undo').click()
  expect(field('message').textContent).toContain('합치지 못했습니다')
  expect(field('message').textContent).toContain('다른 곳에서 저장한 변경을 뺐습니다')
})

it('takes in a recording that was changed elsewhere once the edit here is undone, and brings that back', async () => {
  const recording = (revision: string, gainDb: number) => ({ id: 'take', title: 'Take', kind: 'audio', revision, source: { name: 'take.wav' },
    audio: { sampleRate: 8000, channels: 1, frames: 2, peaks: [[0, 0]], edit: { startFrame: 0, endFrame: 2, gainDb, fadeInFrames: 0, fadeOutFrames: 0 } } })
  let saved = recording('r1', 0)
  const { host, field, announce } = await studio(saved, '', ({ op }) => op === 'open' || op === 'revision' ? saved : undefined)
  await vi.waitFor(() => expect(field('audio').hidden).toBe(false))
  const part = (name: string) => host.querySelector<HTMLInputElement>('[data-a=' + name + ']')!
  part('gain').value = '-6'
  part('gain').dispatchEvent(new Event('change'))
  saved = recording('r2', -3)
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  part('undo').click()
  await vi.waitFor(() => expect(part('gain').value).toBe('-3'))
  for (let times = 0; times < 2; times++) {
    part('redo').click()
    expect(part('gain').value).toBe('-6')
    expect(field('message').textContent).toContain('다른 곳에서 저장한 변경을 뺐습니다')
    part('undo').click()
    expect(part('gain').value).toBe('-3')
    expect(field('message').textContent).toBe('')
    expect(field('saved').textContent).toBe('저장됨')
  }
  // An edit of what lacks a save lacks it too.
  part('redo').click()
  part('gain').value = '-9'
  part('gain').dispatchEvent(new Event('change'))
  part('undo').click()
  part('undo').click()
  part('redo').click()
  part('redo').click()
  expect(part('gain').value).toBe('-9')
  expect(field('message').textContent).toContain('다른 곳에서 저장한 변경을 뺐습니다')
})

it('repeats a range to its end when the notes before it stop earlier', async () => {
  const notes = [0, 3360].map(tick => ({ id: 'at ' + tick, tick, pitch: 60, duration: 480, velocity: 90 }))
  const midi = midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const { field, files } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'phrase', source: null, midi,
    ...describePerformance({ kind: 'midi' }, midi), tracks: [], parts: [{ id: 'bass', name: 'Bass', channel: 0, notes }] }, 'Bass')
  const roll = field('roll').querySelector('canvas')!
  vi.spyOn(roll, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 862, 333))
  vi.spyOn(roll, 'getContext').mockReturnValue(null)
  Object.defineProperty(roll, 'setPointerCapture', { value() {} })
  field('zoom').value = '16'
  field('zoom').dispatchEvent(new Event('change'))
  field('loopB').value = '8'
  field('loop').click()
  field('play').click()
  await vi.waitFor(() => expect(files.at(-1)?.notes).toHaveLength(2))
  // Sixteen 50px beats after the keys, and C4 in the middle. The last note is on beat seven.
  roll.dispatchEvent(new PointerEvent('pointerdown', { button: 0, pointerId: 1, clientX: 62 + 7.5 * 50, clientY: 150 }))
  field('delete').click()
  await vi.waitFor(() => expect(files.at(-1)?.notes).toHaveLength(1))
  expect(files.at(-1)?.ticks).toBe(8 * 480)
  // Played again, the range is still that of the song.
  field('stop').click()
  field('play').click()
  await vi.waitFor(() => expect(files).toHaveLength(3))
  expect(field('loop').getAttribute('aria-pressed')).toBe('true')
})

// The player finishes only by playing the last tick. Started after it, it waits in silence.
it('starts where the page stands, and over again where nothing is left to play', async () => {
  const midi = midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 })
  const { field, players } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  const goTo = (tick: string) => {
    field('seek').value = tick
    field('seek').dispatchEvent(new Event('input'))
  }
  goTo('1920')
  field('play').click()
  await vi.waitFor(() => expect(field('play').textContent).toBe('일시정지'))
  expect(players[0]!.tickPosition).toBe(0)
  goTo('1920')
  expect(players[0]!.tickPosition).toBe(1919)

  field('play').click()
  field('loopA').value = '1'
  field('loopB').value = '2'
  field('loop').click()
  goTo('1200')
  field('play').click()
  expect(field('play').textContent).toBe('일시정지')
  expect(players[0]!.tickPosition).toBe(480)
  // Placed before the range, the player would play it once and then nothing.
  goTo('0')
  expect(players[0]!.tickPosition).toBe(480)

  // After the range in the pause, which is then taken off.
  field('play').click()
  goTo('1200')
  expect(players[0]!.tickPosition).toBe(959)
  field('loop').click()
  field('play').click()
  expect(players[0]!.tickPosition).toBe(1200)

  field('stop').click()
  field('play').click()
  goTo('1920')
  await vi.waitFor(() => expect(field('play').textContent).toBe('일시정지'))
  expect(players[1]!.tickPosition).toBe(1919)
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
