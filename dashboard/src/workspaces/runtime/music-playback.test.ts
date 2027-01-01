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
  notes: { id: string; start: number; port: number; channel: number; pitch: number; velocity: number }[]
  events: { id?: string; kind: string; port: number; bytes: number[] }[]
}

/** Each note's pitch with the instrument and volume of its channel when it starts. */
const sounds = ({ notes, events }: Performance) => notes.map(({ id, port, channel, pitch }) => {
  const before = events.slice(0, events.findIndex(event => event.id === id))
    .filter(event => event.kind === 'channel' && event.port === port && (event.bytes[0]! & 15) === channel).map(event => event.bytes)
  return [pitch, before.filter(bytes => bytes[0]! >> 4 === 0xc).at(-1)?.[1],
    before.filter(bytes => bytes[0]! >> 4 === 0xb && bytes[1] === 7).at(-1)?.[2]]
})

interface Wish { repeat: { startTick: number; endTick: number } | null; speed: number; metronome: boolean; countIn: boolean }
type Asked = { how: 'play' | 'move'; tick: number; wish: Wish } | { how: 'change'; wish: Wish }
interface Listener { began(): void; place(tick: number): void; ended(): void; loading(count: number): void; failed(error: Error, playing: boolean): void }

/** A player without a sound, what it was asked for, and each song that it was given. */
function quietPlayer(listener: Listener, given: (song: Performance) => void) {
  const asked: Asked[] = []
  let last = 0, busy = false, song: Uint8Array | null = null
  async function tell(make: () => Promise<Uint8Array>, order: Asked) {
    const id = ++last, waits = asked.push(order) && (order.how !== 'change' || !busy)
    busy = true
    const bytes = await make()
    if (id !== last) return
    if (bytes !== song) given(midiSourcePattern(importMidiSource(bytes)) as Performance)
    song = bytes
    if (waits) listener.began()
  }
  return {
    asked, listener,
    play: (make: () => Promise<Uint8Array>, wish: Wish, tick: number) => void tell(make, { how: 'play', wish, tick }),
    change: (make: () => Promise<Uint8Array>, wish: Wish) => { if (busy) void tell(make, { how: 'change', wish }) },
    move: (make: () => Promise<Uint8Array>, wish: Wish, tick: number) => { if (busy) void tell(make, { how: 'move', wish, tick }) },
    stop() { last += 1; busy = false },
    close() {},
  }
}

/** How the only note of a preview sounds. */
const soundOf = ({ events }: Performance) => {
  const last = (status: number, controller?: number) => events
    .filter(({ kind, bytes }) => kind === 'channel' && bytes[0]! >> 4 === status && (controller === undefined || bytes[1] === controller)).at(-1)!.bytes
  return { program: last(0xc)[1], level: last(0xb, 7)[2], pan: last(0xb, 10)[2] }
}

interface SourceView {
  score(bytes: Uint8Array): unknown
  drawScore(host: HTMLElement, score: unknown, index: number, profile: string): Map<number, unknown>
}

/** The page with one opened song, the songs it played and the pitches of each. */
async function studio(song: { id: string }, firstTrack: string, reply?: (request: { op: string }) => unknown,
  drafts = new Map<string, unknown>(), notation?: SourceView) {
  const heard: number[][] = [], files: Performance[] = [], previews: unknown[] = [], players: ReturnType<typeof quietPlayer>[] = []
  let announce = () => {}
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
  close = mountStudio(host, {
    ...notation,
    command, recordDiagnostic: async () => {}, signal: new AbortController().signal, project: song.id,
    remember: (id: string, state: unknown) => { drafts.set(id, state) }, recall: (id: string) => drafts.get(id), follow: (changed: () => void) => { announce = changed },
    createPlayer(listener: Listener) {
      // Single notes and the song have their own players. A/B listening
      // adds a player only when the musician requests a passage.
      const player = players.length === 0
        ? quietPlayer(listener, note => previews.push(soundOf(note)))
        : quietPlayer(listener, file => { files.push(file); heard.push(file.notes.map(note => note.pitch)) })
      players.push(player)
      return player
    },
  })
  const [, player] = players
  const field = (id: string) => host.querySelector<HTMLInputElement>('[data-el=' + id + ']')!
  await vi.waitFor(() => expect(field('trackName').textContent).toBe(firstTrack))
  return { host, field, heard, files, previews, command, asked: player!.asked, moveTo: (tick: number) => player!.listener.place(tick), listener: player!.listener, announce: () => announce() }
}

const conflict = () => Object.assign(new Error('Saved by another editor'), { code: 'conflict', studioSaveDisposition: 'rejected' })
type Edit = { kind: string; id: string } & Partial<Record<'track' | 'channel' | 'tick' | 'duration' | 'pitch' | 'velocity', number>>
type Notes = { channel?: number; notes: { id?: string; tick: number; pitch: number }[] }
/** A song as the host keeps it: a save must name the revision it was made from. */
function savedSong(midi: object, parts: Notes[] = [], song = { id: 'song', kind: 'midi' }) {
  let saved = { midi, parts, revision: 1 }
  // A phrase file is known by what it holds.
  const known = () => song.kind === 'phrase' ? JSON.stringify(saved.parts) : 'r' + saved.revision
  const open = () => ({ ...song, title: 'Song', source: null, revision: known(), parts: normalizeParts(saved.parts) as Notes[], midi: saved.midi,
    ...describePerformance({ kind: 'midi' }, saved.midi) as { tracks: { notes: { id: string; tick: number; pitch: number }[] }[] } })
  function save(edits: Edit[], revision = known(), parts = saved.parts) {
    if (revision !== known()) throw conflict()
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
  const wheel = ({ deltaY = 100, ...options }: WheelEventInit) => {
    const mouse = { clientX: 262, clientY: 150, altKey: false, shiftKey: false, ...options }
    const event = new WheelEvent('wheel', { deltaY, cancelable: true, ...mouse })
    // happy-dom's WheelEvent extends UIEvent and drops the MouseEvent fields.
    if (!('clientX' in event)) Object.assign(event, mouse)
    return roll.dispatchEvent(event)
  }
  return { roll, wheel, pointer: (type: string, clientX: number, clientY: number) =>
    roll.dispatchEvent(new PointerEvent(type, { button: 0, buttons: type === 'pointerup' ? 0 : 1, pointerId: 1, clientX, clientY })) }
}

it('moves pending note preparation to the chosen track and releases it when the editor closes', async () => {
  const pending = new Set<number>()
  let token = 0
  vi.stubGlobal('requestIdleCallback', () => {
    pending.add(token)
    return token++
  })
  vi.stubGlobal('cancelIdleCallback', (id: number) => pending.delete(id))
  const sequence = (channel: number, name: string, pitch: number) => {
    const events = track(channel, name, pitch)
    return [
      ...events.slice(0, 1),
      ...Array.from({ length: 96 }, (_, i) =>
        events.slice(1, 3).map(event => ({ ...event, tick: event.tick + i * 480 }))).flat(),
      { tick: 96 * 480, kind: 'meta', type: 0x2f, data: [] },
    ]
  }
  const song = savedSong(midiSourceFromTracks([sequence(0, 'Keys', 60), sequence(1, 'Lead', 72)], { ppq: 480 }))
  const { host, field } = await studio(song.open(), 'Keys', song.reply)
  expect(pending.size).toBe(1)
  const [first] = pending
  const menu = host.querySelector<HTMLSelectElement>('[data-el=trackChoice]')!
  const choose = (i: number) => {
    menu.value = menu.options[i]!.value
    menu.dispatchEvent(new Event('change'))
  }
  choose(1)
  expect(pending.has(first!)).toBe(false)
  expect(pending.size).toBe(1)
  // No idle callback has run. Pick and edit the note immediately.
  const { roll, pointer } = notesOf(field)
  pointer('pointerdown', 68, 150)
  pointer('pointerup', 68, 150)
  expect(field('pitch').valueAsNumber).toBe(72)
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp' }))
  expect(field('pitch').valueAsNumber).toBe(73)
  field('undo').click()
  expect(field('pitch').valueAsNumber).toBe(72)
  choose(0)
  expect(pending.size).toBe(1)
  close?.()
  close = undefined
  expect(pending.size).toBe(0)
})

it('chooses by track ID while collapsed and keeps the scrolled page and its register through an edit', async () => {
  const split = [...track(1, 'Keys', 36).slice(0, 3),
    ...track(1, 'Keys', 84).slice(1).map(event => ({ ...event, tick: event.tick + 1920 }))]
  const song = savedSong(midiSourceFromTracks([track(0, 'Keys', 60), split], { ppq: 480 }))
  const { host, field } = await studio(song.open(), 'Keys', song.reply)
  const { roll, pointer } = notesOf(field)
  const menu = host.querySelector<HTMLSelectElement>('[data-el=trackChoice]')!
  const second = menu.options[1]!
  expect(menu.hidden).toBe(false)
  expect(second.text).not.toBe(menu.options[0]!.text)
  field('toggleTracks').click()
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'PageDown' }))
  menu.value = second.value
  menu.dispatchEvent(new Event('change'))
  expect(field('tracks').hidden).toBe(true)
  expect(field('seek').valueAsNumber).toBe(0)
  pointer('pointerdown', 68, 150)
  pointer('pointerup', 68, 150)
  expect(field('pitch').value).toBe('84')
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp' }))
  expect(field('pitch').value).toBe('85')
  expect(menu.options[1]).toBe(second)
  field('save').click()
  await vi.waitFor(() => expect(song.notes()).toEqual([[[0, 60]], [[0, 36], [1920, 85]]]))
  expect(menu.value).toBe(second.value)
})

it('moves up and down from track names and lanes without seeking or mixing and keeps lane arrow commands', async () => {
  const first = track(0, 'Keys', 60)
  first.at(-1)!.tick = 3840
  const song = savedSong(midiSourceFromTracks([first, track(1, 'Bass', 45), track(2, 'Lead', 72)], { ppq: 480 }))
  const { host, field, asked } = await studio(song.open(), 'Keys', song.reply)
  const menu = host.querySelector<HTMLSelectElement>('[data-el=trackChoice]')!
  const names = host.querySelectorAll<HTMLButtonElement>('.ms-track-row button[aria-current]')
  const lanes = host.querySelectorAll<HTMLCanvasElement>('.ms-track-lane canvas')
  const press = (node: HTMLElement, key: string, shiftKey = false) =>
    node.dispatchEvent(new KeyboardEvent('keydown', { key, shiftKey, cancelable: true, bubbles: true }))
  names[0]!.focus()
  press(names[0]!, 'End')
  expect(document.activeElement).toBe(names[2])
  expect(menu.selectedIndex).toBe(2)
  press(names[2]!, 'ArrowDown')
  press(names[2]!, 'ArrowUp', true)
  expect(menu.selectedIndex).toBe(2)
  lanes[2]!.focus()
  press(lanes[2]!, 'ArrowUp')
  expect(document.activeElement).toBe(lanes[1])
  expect(field('trackName').textContent).toBe('Bass')
  expect(menu.selectedIndex).toBe(1)
  press(lanes[1]!, 'Home')
  expect(document.activeElement).toBe(lanes[0])
  expect(menu.selectedIndex).toBe(0)
  expect(asked).toEqual([])
  expect(field('seek').valueAsNumber).toBe(0)
  press(lanes[0]!, 'ArrowRight')
  expect(field('seek').valueAsNumber).toBe(1920)
})

it('clears one picked note and its range before a blank click can write, including after another render', async () => {
  const song = savedSong(midiSourceFromTracks([track(2, 'Bass', 60)], { ppq: 480 }))
  const { host, field, previews } = await studio(song.open(), 'Bass', song.reply)
  const { roll, pointer } = notesOf(field)
  const tool = (name: string) => host.querySelector<HTMLButtonElement>('[data-tool=' + name + ']')!
  const click = (x: number) => {
    pointer('pointerdown', x, 150)
    pointer('pointerup', x, 150)
  }
  click(68)
  expect(field('delete').disabled).toBe(false)
  click(510)
  expect(field('delete').disabled).toBe(true)
  expect(tool('clear').disabled).toBe(true)
  expect(tool('pick').disabled).toBe(true)
  expect(host.querySelector<HTMLElement>('.ms-lane-selection')!.hidden).toBe(true)
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'Delete', bubbles: true }))
  expect(field('undo').disabled).toBe(true)
  await vi.waitFor(() => expect(previews).toHaveLength(1))
  const mute = () => field('tracks').querySelector<HTMLButtonElement>('[aria-label="Bass 음소거"]')!
  mute().click()
  expect(tool('pick').disabled).toBe(true)
  mute().click()
  expect(tool('pick').disabled).toBe(true)
  click(68)
  expect(field('velocity').value).toBe('90')
  await vi.waitFor(() => expect(previews).toHaveLength(2))
  tool('clear').click()
  expect(field('delete').disabled).toBe(true)
  click(510)
  expect(field('undo').disabled).toBe(false)
  field('undo').click()
  expect(field('undo').disabled).toBe(true)
})

it('shows the snapped roll edit before release, then discards a cancelled move or saves the drop', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Keys', 60)], { ppq: 480 }))
  const { host, field, files } = await studio(kept.open(), 'Keys', kept.reply)
  const { roll, pointer } = notesOf(field)
  field('snap').value = '16'
  field('feel').value = 'straight'
  field('snap').dispatchEvent(new Event('change'))
  const read = (name: string) => host.querySelector('.ms-roll-' + name)?.textContent
  const move = async () => {
    pointer('pointerdown', 80, 150)
    pointer('pointermove', 332, 130)
    await vi.waitFor(() => expect(read('pitch')).toContain('D4'))
    expect(read('time')).toContain('1마디 2박 +120틱')
    expect(field('tick').valueAsNumber).toBe(0)
    expect(field('save').disabled).toBe(true)
  }
  await move()
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
  pointer('pointerup', 332, 130)
  expect(read('pitch')).toContain('C4')
  expect(field('undo').disabled).toBe(true)
  await move()
  // Releasing back at the origin accepts no edit but must end the preview.
  pointer('pointerup', 80, 150)
  expect(read('pitch')).toContain('C4')
  expect(field('undo').disabled).toBe(true)
  await move()
  // The preview already has the correct coordinates. A trip through
  // the old ones here makes the canvas lay out the editor again.
  const observer = new MutationObserver(() => {})
  for (const part of ['pitch', 'time']) {
    observer.observe(host.querySelector('.ms-roll-' + part)!, { characterData: true, childList: true, subtree: true })
  }
  pointer('pointerup', 332, 130)
  const changes = observer.takeRecords()
  observer.disconnect()
  expect(changes).toHaveLength(0)
  expect(read('pitch')).toContain('D4')
  expect(field('pitch').valueAsNumber).toBe(62)
  expect(field('tick').valueAsNumber).toBe(1.25)
  // A lost pointer while stretching must leave the move intact.
  pointer('pointerdown', 410, 130)
  pointer('pointermove', 510, 130)
  await vi.waitFor(() => expect(read('length')).toContain('480틱'))
  pointer('pointercancel', 510, 130)
  expect(read('length')).toContain('240틱')
  pointer('pointerdown', 315, 297)
  pointer('pointermove', 315, 284)
  await vi.waitFor(() => expect(read('velocity')).toContain('127'))
  pointer('pointerup', 315, 284)
  field('play').click()
  await vi.waitFor(() => expect(files.at(-1)?.notes).toMatchObject([
    { start: 600, pitch: 62, velocity: 127 },
  ]))
  field('stop').click()
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[600, 62]]]))
})

it('restores the selected note and its properties after a drop onto an occupied pitch', async () => {
  const kept = savedSong(midiSourceFromTracks([[...track(0, 'Keys', 60).slice(0, -1),
    { kind: 'channel', tick: 480, bytes: [0x90, 62, 90] },
    { kind: 'channel', tick: 720, bytes: [0x80, 62, 0] },
    { kind: 'meta', tick: 1920, type: 0x2f, data: [] },
  ]], { ppq: 480 }))
  const { host, field, files } = await studio(kept.open(), 'Keys', kept.reply)
  const { pointer } = notesOf(field)
  const properties = host.querySelector<HTMLButtonElement>('.ms-roll-properties')!
  const pitch = host.querySelector('.ms-roll-pitch')!
  field('snap').value = '16'
  field('feel').value = 'straight'
  field('snap').dispatchEvent(new Event('change'))
  pointer('pointerdown', 80, 150)
  pointer('pointermove', 280, 130)
  await vi.waitFor(() => expect(pitch.textContent).toContain('D4'))
  expect(host.querySelector('.ms-roll-time')!.textContent).toContain('1마디 2박')
  expect(properties.hidden).toBe(true)
  pointer('pointerup', 280, 130)
  expect(properties.hidden).toBe(false)
  expect(pitch.textContent).toContain('C4')
  expect(field('pitch').valueAsNumber).toBe(60)
  expect(field('tick').valueAsNumber).toBe(0)
  expect(field('undo').disabled).toBe(true)
  expect(field('message').textContent).toContain('겹칩니다')
  field('play').click()
  await vi.waitFor(() => expect(files.at(-1)?.notes).toMatchObject([
    { start: 0, pitch: 60 }, { start: 480, pitch: 62 },
  ]))
})

it('keeps a moved note addressable across distant pages, deletion, undo and reselecting its neighbour', async () => {
  const events = Array.from({ length: 96 }, (_, i) => [
    { tick: i * 480, kind: 'channel', bytes: [0x90, 60, 90] },
    { tick: i * 480 + 240, kind: 'channel', bytes: [0x80, 60, 0] },
  ]).flat()
  const kept = savedSong(midiSourceFromTracks([[
    { tick: 0, kind: 'meta', type: 3, data: [...new TextEncoder().encode('Keys')] },
    ...events, { tick: 96 * 480, kind: 'meta', type: 0x2f, data: [] },
  ]], { ppq: 480 }))
  const { field, files } = await studio(kept.open(), 'Keys', kept.reply)
  const { pointer, roll } = notesOf(field)
  const press = (key: string) => roll.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true }))
  const pick = (y: number) => {
    pointer('pointerdown', 80, y)
    pointer('pointerup', 80, y)
  }
  pick(150)
  field('velocity').value = '76'
  field('pitch').value = '62'
  field('apply').click()
  field('tick').value = '72'
  field('apply').click()
  // The original first note now sounds above the seventy-third one.
  pick(150)
  expect(field('tick').valueAsNumber).toBe(72)
  expect(field('velocity').valueAsNumber).toBe(90)
  pick(130)
  expect(field('velocity').valueAsNumber).toBe(76)
  expect(field('pitch').valueAsNumber).toBe(62)
  press('Delete')
  pick(150)
  press('ArrowUp')
  field('play').click()
  await vi.waitFor(() => expect(files.at(-1)?.notes.filter(n => n.start === 72 * 480))
    .toMatchObject([{ pitch: 61, velocity: 90 }]))
  field('stop').click()
  field('undo').click()
  field('undo').click()
  pick(130)
  expect(field('velocity').valueAsNumber).toBe(76)
  field('undo').click()
  expect(field('tick').valueAsNumber).toBe(0)
  field('redo').click()
  expect(field('tick').valueAsNumber).toBe(72)
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()[0]?.filter(([tick]) => tick === 72 * 480).map(([, pitch]) => pitch).sort())
    .toEqual([60, 62]))
  expect(kept.notes()[0]).toHaveLength(96)
})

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

it('plays the TAB entry on its chosen string, loops the duplicated bar and saves the same notes after a change of view', async () => {
  const midi = midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const guitar = { name: 'Guitar', id: 'lead', channel: 0, program: 27, notes: [] }
  const { host, field, files, asked, command } = await studio({ id: 'guitar', title: 'Etude', revision: 'r1', kind: 'phrase',
    midi, ...describePerformance({ kind: 'phrase' }, midi), tracks: [], parts: [guitar] }, 'Guitar')
  const tool = (id: string) => host.querySelector<HTMLButtonElement>('[data-tool=' + id + ']')!
  const key = (key: string) => field('paper').dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  field('scoreView').click()
  // Both notes and the rest must fit in the first bar at this resolution.
  tool('palette').querySelector<HTMLButtonElement>('[aria-label="16분음표"]')!.click()
  key('ArrowDown')
  key('5')
  key('Enter')
  expect(field('tick').valueAsNumber).toBe(0.25)
  key('r')
  expect(field('tick').valueAsNumber).toBe(0.5)
  key('7')
  key('Enter')
  expect(field('tick').valueAsNumber).toBe(0.75)
  field('profile').value = 'score'
  field('profile').dispatchEvent(new Event('change'))
  tool('duplicate').click()
  tool('loop').click()
  await vi.waitFor(() => expect(files.at(-1)?.notes.map(n => n.pitch)).toEqual([64, 66, 64, 66]))
  expect(files.at(-1)?.ticks).toBe(3840)
  expect(asked.find(order => order.how === 'play')).toMatchObject({
    tick: 1920, wish: { repeat: { startTick: 1920, endTick: 3840 } },
  })
  field('stop').click()
  field('rollView').click()
  tool('octDown').click()
  field('undo').click()
  field('save').click()
  await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({
    op: 'save', revision: 'r1',
    parts: [expect.objectContaining({ id: 'lead', notes: [
      expect.objectContaining({ tick: 0, pitch: 64 }), expect.objectContaining({ tick: 240, pitch: 66 }),
      expect.objectContaining({ tick: 1920, pitch: 64 }), expect.objectContaining({ tick: 2160, pitch: 66 }),
    ] })],
    sheet: expect.objectContaining({ staves: [expect.objectContaining({
      id: 'lead', positions: expect.arrayContaining([expect.objectContaining({ string: 2 })]),
    })] }),
  })))
})

it.each(['Enter', 'r'])('continues on the selected TAB string after %s even if another string can play the same pitch', async key => {
  const midi = midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const note = { id: 'upper', tick: 0, pitch: 64, velocity: 80, duration: 240 }
  const part = { name: 'Guitar', id: 'lead', channel: 0, program: 27, notes: [note] }
  const instrument = { tuning: [64, 59, 55, 50, 45, 40], clef: 'treble8', capo: 0, frets: 24 }
  const staves = [{ id: part.id, instrument, positions: [{ id: note.id, string: 2 }] }]
  const { field, heard, command } = await studio({ id: 'continue', title: 'Etude', revision: 'r1', kind: 'phrase', midi,
    ...describePerformance({ kind: 'phrase' }, midi), tracks: [], parts: [part],
    sheet: { clock: null, endTick: 0, sections: [], staves } }, 'Guitar')
  field('scoreView').click()
  field('scoreTools').querySelector<HTMLButtonElement>('[aria-label="8분음표"]')!.click()
  field('scoreTools').querySelector<HTMLButtonElement>('[data-tool=pick]')!.click()
  const press = (value: string) => field('paper').dispatchEvent(new KeyboardEvent('keydown', { key: value, bubbles: true, cancelable: true }))
  press(key)
  expect(field('tick').valueAsNumber).toBe(0.5)
  press('7')
  press('Enter')
  field('play').click()
  await vi.waitFor(() => expect(heard).toEqual([key === 'Enter' ? [64, 66] : [66]]))
  field('stop').click()
  field('save').click()
  const positions = key === 'Enter' ? [{ id: note.id, string: 2 }] : []
  await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({
    op: 'save', sheet: expect.objectContaining({ staves: [{ id: part.id, instrument,
      positions: [...positions, { id: expect.any(String), string: 2 }] }] }),
  })))
})

it('plays the chosen scale on the active Studio track without changing its MIDI or sections', async () => {
  const midi = midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const part = { name: 'Lead', id: 'lead', channel: 0, program: 27, notes: [
    { id: 'a', tick: 0, pitch: 66, velocity: 90, duration: 240 },
  ] }
  const sheet = { endTick: 1920, clock: null, staves: [], sections: [
    { startTick: 0, endTick: 1920, tonic: 'C', scale: '1 3 5 b7', chord: null },
  ] }
  const { host, field, files } = await studio({ id: 'scale', title: 'Intervals', revision: 'r1', kind: 'phrase',
    midi, ...describePerformance({ kind: 'phrase', sheet }, midi), tracks: [], parts: [part], sheet }, 'Lead')
  field('scoreView').click()
  host.querySelector<HTMLDetailsElement>('.ms-composition')!.open = true
  const finder = host.querySelector<HTMLDetailsElement>('[data-compose=find]')!
  finder.open = true
  await vi.waitFor(() => expect(finder.querySelector('[data-find=summary]')!.textContent).toContain('1 3 5 b7'))
  finder.querySelector<HTMLButtonElement>('[data-find=listen]')!.click()
  await vi.waitFor(() => expect(files.length).toBe(1))
  expect(files[0]!.notes.map(note => note.pitch % 12)).toEqual([0, 4, 7, 10, 0])
  expect(files[0]!.notes.map(note => note.start)).toEqual([0, 240, 480, 720, 960])
  expect(soundOf(files[0]!).program).toBe(27)
  finder.querySelector<HTMLButtonElement>('[data-find=close]')!.click()
  expect(field('save').disabled).toBe(true)
  expect(part.notes.map(n => n.pitch)).toEqual([66])
  expect(sheet.sections[0]!.scale).toBe('1 3 5 b7')
})

it('auditions the next note with its lead-in before committing it at the next bar line', async () => {
  const midi = midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const part = { name: 'Guitar', id: 'lead', channel: 0, program: 27, notes: [
    { id: 'a', tick: 1440, pitch: 64, velocity: 87, duration: 480 },
  ] }
  const sheet = { endTick: 1920, clock: null, staves: [], sections: [
    { startTick: 0, endTick: 1920, tonic: 'C', scale: 'major', chord: 'C' },
  ] }
  const { host, field, command, files } = await studio({ id: 'next', title: 'Next', revision: 'r1', kind: 'phrase',
    midi, ...describePerformance({ kind: 'phrase', sheet }, midi), tracks: [], parts: [part], sheet }, 'Guitar')
  field('scoreView').click()
  host.querySelector<HTMLDetailsElement>('.ms-composition')!.open = true
  const hear = () => host.querySelector<HTMLButtonElement>('[data-idea=land]')
  await vi.waitFor(() => expect(hear()).toBeTruthy())
  const pitch = Number(hear()!.dataset.pitch)
  host.querySelector<HTMLButtonElement>('[data-compose=ahead]')!.click()
  const selected = host.querySelector<HTMLButtonElement>('.ms-picked-pitch[data-pitch="' + pitch + '"]')!
  const finger = Number(selected.dataset.string)
  expect(pitch).toBe([64, 59, 55, 50, 45, 40][finger - 1]! + Number(selected.dataset.fret))
  host.querySelector<HTMLInputElement>('[data-compose=leadIn]')!.checked = true
  hear()!.click()
  await vi.waitFor(() => expect(files.at(-1)?.notes.map(n => n.pitch)).toEqual([64, pitch]))
  expect(field('save').disabled).toBe(true)
  host.querySelector<HTMLButtonElement>('[data-insert-idea=land]')!.click()
  field('save').click()
  await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({
    op: 'save', parts: [expect.objectContaining({ notes: [
      expect.objectContaining({ tick: 1440, pitch: 64 }), expect.objectContaining({ tick: 1920, pitch }),
    ] })],
    sheet: expect.objectContaining({ staves: [expect.objectContaining({
      id: 'lead', positions: [expect.objectContaining({ string: finger })],
    })] }),
  })))
})

function recordRulerInk(container: HTMLElement) {
  const ruler = container.querySelector('canvas')!
  const labels: string[] = []
  Object.defineProperty(ruler, 'getBoundingClientRect', { value: () => new DOMRect(0, 0, 800, 30) })
  Object.defineProperty(ruler, 'getContext', { value: () => ({
    fillStyle: '', setTransform() {}, clearRect() {}, fillRect() {},
    fillText(this: { fillStyle: string }) { labels.push(this.fillStyle) },
  }) })
  return labels
}

it('repaints for a local palette, replacement of its colours and return to the same base theme', async () => {
  const midi = midiSourceFromTracks([track(0, 'Lead', 60)], { ppq: 480 })
  const { host, field, command } = await studio(savedSong(midi).open(), 'Lead')
  const root = document.documentElement
  const style = document.createElement('style')
  const previous = { preset: root.dataset.themePreset, palette: root.dataset.localPalette, style: root.getAttribute('style') }
  style.textContent = `
    :root[data-local-palette] { --local-ink: var(--palette-text); }
    .studio-host { --fg-2: var(--local-ink, silver); }
  `
  host.classList.add('studio-host')
  document.head.append(style)
  try {
    root.dataset.themePreset = 'dark'
    root.style.setProperty('--palette-text', 'lavender')
    await Promise.resolve()
    const labels = recordRulerInk(field('ruler'))
    // Selecting a palette can change only the ID. Installing another
    // one writes its ID first and its colours in the same turn.
    root.dataset.localPalette = 'a'
    await vi.waitFor(() => expect(labels.at(-1)).toBe('lavender'))
    root.dataset.localPalette = 'b'
    root.style.setProperty('--palette-text', 'wheat')
    await vi.waitFor(() => expect(labels.at(-1)).toBe('wheat'))
    root.style.setProperty('--palette-text', 'ivory')
    await vi.waitFor(() => expect(labels.at(-1)).toBe('ivory'))
    const painted = labels.length
    root.style.setProperty('--chat-font-size', '17px')
    await Promise.resolve()
    expect(labels).toHaveLength(painted)
    delete root.dataset.localPalette
    root.style.removeProperty('--palette-text')
    await vi.waitFor(() => expect(labels.at(-1)).toBe('silver'))
    expect(command.mock.calls.some(([request]) => request.op === 'save')).toBe(false)
  } finally {
    style.remove()
    if (previous.preset === undefined) delete root.dataset.themePreset
    else root.dataset.themePreset = previous.preset
    if (previous.palette === undefined) delete root.dataset.localPalette
    else root.dataset.localPalette = previous.palette
    if (previous.style === null) root.removeAttribute('style')
    else root.setAttribute('style', previous.style)
  }
})

it('repaints the ruler when only a Dashboard picture changes without restarting playback or losing a picked note', async () => {
  const midi = midiSourceFromTracks([track(0, 'Lead', 60)], { ppq: 480 })
  const { host, field, asked, moveTo, command } = await studio(savedSong(midi).open(), 'Lead')
  field('scoreView').click()
  field('scoreTools').querySelector<HTMLButtonElement>('[data-tool=pick]')!.click()
  field('play').click()
  await vi.waitFor(() => expect(field('play').dataset.mode).toBe('playing'))
  moveTo(120)
  const paper = field('paper')
  const picked = paper.querySelector('[data-part=staff].is-picked')
  expect(picked).toBeTruthy()
  const labels = recordRulerInk(field('ruler'))
  const root = document.documentElement
  const previous = root.dataset.dashboardLook
  const style = document.createElement('style')
  style.textContent = `
    :root[data-dashboard-look="ink"] { --picture-ink: indigo; }
    .studio-host { --fg-2: var(--picture-ink, black); }
  `
  host.classList.add('studio-host')
  document.head.append(style)
  try {
    root.dataset.dashboardLook = 'ink'
    await vi.waitFor(() => expect(labels.at(-1)).toBe('indigo'))
    // High contrast hides the picture while the saved preset stays the same.
    delete root.dataset.dashboardLook
    await vi.waitFor(() => expect(labels.at(-1)).toBe('black'))
    root.dataset.dashboardLook = 'ink'
    await vi.waitFor(() => expect(labels.at(-1)).toBe('indigo'))
    expect(paper.querySelector('[data-part=staff].is-picked')).toBe(picked)
    expect(field('seek').valueAsNumber).toBe(120)
    expect(field('play').dataset.mode).toBe('playing')
    expect(asked.map(order => order.how)).toEqual(['play'])
    expect(field('save').disabled).toBe(true)
    expect(command.mock.calls.some(([request]) => request.op === 'save')).toBe(false)
  } finally {
    style.remove()
    if (previous === undefined) delete root.dataset.dashboardLook
    else root.dataset.dashboardLook = previous
  }
})

it('extends a loop in either direction through a page and a meter change, then shortens it from the moving end', async () => {
  const ppq = 480
  const bar12 = 11 * 4 * ppq, bar13 = bar12 + 4 * ppq, bar14 = bar13 + 3 * ppq, bar15 = bar14 + 3 * ppq
  const midi = midiSourceFromTracks([[
    { tick: bar13, kind: 'meta', type: 0x58, data: [3, 2, 24, 8] },
    { tick: bar15, kind: 'meta', type: 0x2f, data: [] },
  ]], { ppq })
  const guitar = { name: 'Guitar', id: 'guitar', channel: 0, program: 27,
    notes: [bar12, bar13, bar14].map((tick, i) => ({ id: 'n' + i, tick, pitch: 60 + i, velocity: 80, duration: ppq })) }
  const { field, asked } = await studio({ id: 'meter', title: 'Meter', revision: 'r1', kind: 'phrase',
    midi, ...describePerformance({ kind: 'phrase' }, midi), tracks: [], parts: [guitar] }, 'Guitar')
  field('scoreView').click()
  const tools = field('scoreTools'), paper = field('paper')
  function jump(bar: number) {
    tools.querySelector<HTMLDetailsElement>('[data-tool=jump]')!.open = true
    tools.querySelector<HTMLInputElement>('[data-tool=from]')!.value = String(bar)
    tools.querySelector<HTMLInputElement>('[data-tool=until]')!.value = ''
    tools.querySelector<HTMLFormElement>('[data-tool=chooseBars]')!.requestSubmit()
  }
  const extend = (key: string) => paper.dispatchEvent(new KeyboardEvent('keydown', { key, shiftKey: true, bubbles: true, cancelable: true }))
  function expectLoop(startTick: number, endTick: number) {
    const loop = tools.querySelector<HTMLButtonElement>('[data-tool=loop]')!
    loop.click()
    expect(asked.at(-1)).toMatchObject({ how: 'play', tick: startTick, wish: { repeat: { startTick, endTick } } })
    field('stop').click()
    loop.click()
  }
  jump(12)
  field('play').click()
  await vi.waitFor(() => expect(field('play').dataset.mode).toBe('playing'))
  extend('ArrowRight')
  expect(asked.at(-1)).toMatchObject({ how: 'move', tick: bar13, wish: { repeat: null } })
  field('stop').click()
  extend('ArrowRight')
  expect(field('seek').valueAsNumber).toBe(bar14)
  expect(paper.querySelector('[data-note-id=n2]')).toBeTruthy()
  expectLoop(bar12, bar15)
  jump(14)
  extend('ArrowLeft')
  extend('ArrowLeft')
  expect(field('seek').valueAsNumber).toBe(bar12)
  expect(paper.querySelector('[data-note-id=n0]')).toBeTruthy()
  extend('ArrowRight')
  expectLoop(bar13, bar15)
  // Carry the last 3/4 bar beyond the page without creating a 4/4 gap.
  jump(14)
  const command = (key: string) => paper.dispatchEvent(new KeyboardEvent('keydown', {
    key, metaKey: true, bubbles: true, cancelable: true,
  }))
  command('c')
  command('ArrowRight')
  expect(Number(field('seek').max)).toBe(bar15)
  command('v')
  expectLoop(bar15, bar15 + 3 * ppq)
  field('undo').click()
  expect(Number(field('seek').max)).toBe(bar15)
})

it('transposes the bar selected with a timeline arrow after notes in a different bar were picked', async () => {
  const midi = midiSourceFromTracks([[{ tick: 3840, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const part = { name: 'Guitar', id: 'lead', channel: 0, program: 27, notes: [
    { id: 'first', tick: 0, pitch: 60, velocity: 80, duration: 240 },
    { id: 'second', tick: 1920, pitch: 64, velocity: 80, duration: 240 },
  ] }
  const { field, heard, command } = await studio({ id: 'edit', title: 'Study', revision: 'r1', kind: 'phrase',
    midi, ...describePerformance({ kind: 'phrase' }, midi), tracks: [], parts: [part] }, 'Guitar')
  field('scoreView').click()
  const tools = field('scoreTools')
  tools.querySelector<HTMLButtonElement>('[data-tool=pick]')!.click()
  field('tracks').querySelector('canvas[data-range]')!.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight' }))
  tools.querySelector<HTMLButtonElement>('[data-tool=octUp]')!.click()
  field('play').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 76]))
  field('stop').click()
  field('save').click()
  await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({
    op: 'save', parts: [expect.objectContaining({ notes: [part.notes[0], { ...part.notes[1], pitch: 76 }] })],
  })))
})

it('finishes a staff drag even if playback crosses the hidden piano roll viewport', async () => {
  const midi = midiSourceFromTracks([[{ tick: 3840, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const part = { name: 'Guitar', id: 'lead', channel: 0, program: 27, notes: [
    { id: 'open', tick: 0, pitch: 64, velocity: 87, duration: 240 },
  ] }
  const { field, heard, moveTo } = await studio({ id: 'drag', title: 'Test', revision: 'r1', kind: 'phrase',
    midi, ...describePerformance({ kind: 'phrase' }, midi), tracks: [], parts: [part] }, 'Guitar')
  field('zoom').value = '4'
  field('zoom').dispatchEvent(new Event('change'))
  const paper = field('paper')
  Object.defineProperties(paper, { clientWidth: { value: 900 }, clientHeight: { value: 600 }, setPointerCapture: { value() {} } })
  field('scoreView').click()
  field('paperZoom').value = '1'
  field('paperZoom').dispatchEvent(new Event('change'))
  field('play').click()
  await vi.waitFor(() => expect(heard).toEqual([[64]]))
  const head = paper.querySelector<SVGRectElement>('[data-part=staff] .ms-sheet-hit')!
  const x = Number(head.getAttribute('x')) + Number(head.getAttribute('width')) / 2 - paper.scrollLeft
  const y = Number(head.getAttribute('y')) + Number(head.getAttribute('height')) / 2 - paper.scrollTop
  const source = { pointerId: 1, bubbles: true, button: 0, clientX: x, clientY: y }
  head.dispatchEvent(new PointerEvent('pointerdown', source))
  paper.dispatchEvent(new PointerEvent('pointermove', { ...source, clientY: y - 5 }))
  moveTo(1920)
  paper.dispatchEvent(new PointerEvent('pointerup', { ...source, clientY: y - 5 }))
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([65]))
  field('undo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([64]))
})

it('moves a staff head at double scale, then cuts, pastes and repeats it on the same string in TAB', async () => {
  const midi = midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const part = { name: 'Guitar', id: 'lead', channel: 0, program: 27, notes: [
    { id: 'open', tick: 0, pitch: 64, velocity: 87, duration: 240 },
  ] }
  const instrument = { tuning: [64, 59, 55, 50, 45, 40], clef: 'treble8', capo: 0, frets: 24 }
  const staves = [{ id: part.id, instrument, positions: [{ id: 'open', string: 2 }] }]
  const { field, command, heard } = await studio({ id: 'copy', title: 'Copy', revision: 'r1', kind: 'phrase',
    midi, ...describePerformance({ kind: 'phrase' }, midi), tracks: [], parts: [part],
    sheet: { clock: null, endTick: 0, sections: [], staves } }, 'Guitar')
  const paper = field('paper')
  Object.defineProperties(paper, { clientWidth: { value: 900 }, clientHeight: { value: 600 },
    setPointerCapture: { value() {} } })
  const scale = 2
  field('paperZoom').value = String(scale)
  field('paperZoom').dispatchEvent(new Event('change'))
  const head = paper.querySelector<SVGRectElement>('[data-part=staff] .ms-sheet-hit')!
  const x = scale * (Number(head.getAttribute('x')) + Number(head.getAttribute('width')) / 2) - paper.scrollLeft
  const y = scale * (Number(head.getAttribute('y')) + Number(head.getAttribute('height')) / 2) - paper.scrollTop
  const drag = (stop: 'pointercancel' | 'pointerup') => {
    const init = { pointerId: 1, bubbles: true, button: 0, clientX: x, clientY: y }
    head.dispatchEvent(new PointerEvent('pointerdown', init))
    paper.dispatchEvent(new PointerEvent('pointermove', { ...init, clientY: y - 5 * scale }))
    paper.dispatchEvent(new PointerEvent(stop, { ...init, clientY: y - 5 * scale }))
  }
  drag('pointercancel')
  expect(field('save').disabled).toBe(true)
  drag('pointerup')
  field('profile').value = 'tab'
  field('profile').dispatchEvent(new Event('change'))
  for (const key of ['x', 'v', 'd']) {
    paper.dispatchEvent(new KeyboardEvent('keydown', { key, metaKey: true, bubbles: true, cancelable: true }))
  }
  field('play').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([65, 65]))
  field('save').click()
  await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({
    op: 'save', parts: [expect.objectContaining({ notes: [
      expect.objectContaining({ pitch: 65, tick: 0 }), expect.objectContaining({ pitch: 65, tick: 480 }),
    ] })],
    sheet: expect.objectContaining({ staves: [expect.objectContaining({ positions: [
      expect.objectContaining({ string: 2 }), expect.objectContaining({ string: 2 }),
    ] })] }),
  })))
})

it('keeps the draft unchanged on an impossible fret and inserts the next note from the fretboard with the capo', async () => {
  const midi = midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const part = { name: 'Guitar', id: 'lead', channel: 0, program: 27, notes: [] }
  const { host, field, heard } = await studio({ id: 'study', title: 'Study', revision: 'r1', kind: 'phrase', midi,
    ...describePerformance({ kind: 'phrase' }, midi), tracks: [], parts: [part] }, 'Guitar')
  field('scoreView').click()
  for (const key of ['2', '5', 'Enter']) field('paper').dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true }))
  expect(field('save').disabled).toBe(true)
  const tuning = host.querySelector<HTMLDetailsElement>('[data-tool=settings]')!
  tuning.open = true
  const capo = host.querySelector<HTMLInputElement>('[data-tool=capo]')!
  await vi.waitFor(() => expect(capo.value).toBe('0'))
  capo.value = '2'
  host.querySelector<HTMLFormElement>('[data-tool=stringsForm]')!.requestSubmit()
  host.querySelector<HTMLDetailsElement>('.ms-composition')!.open = true
  const played = () => host.querySelector<HTMLButtonElement>('[data-string="2"][data-fret="3"]')
  await vi.waitFor(() => expect(played()).toBeTruthy())
  host.querySelector<HTMLButtonElement>('[data-compose=write]')!.click()
  played()!.click()
  field('play').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([64]))
})

it('reloads tuning before applying a capo when a remote save arrived with the settings open', async () => {
  const midi = midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const part = { name: 'Guitar', id: 'lead', channel: 0, program: 27, notes: [] }
  const song = { id: 'tuning', title: 'Tuning', revision: 'r1', kind: 'phrase', midi,
    ...describePerformance({ kind: 'phrase' }, midi), tracks: [], parts: [part] }
  const instrument = { tuning: [64, 59, 55, 50, 45, 38], clef: 'treble8', capo: 0, frets: 24 }
  const drop = { ...song, revision: 'r2', sheet: { clock: null, endTick: 0, sections: [],
    staves: [{ id: part.id, positions: [], instrument }] } }
  let remote = false
  const { host, field, command, announce } = await studio(song, 'Guitar', request => {
    if (remote && request.op === 'open') return drop
    if (remote && request.op === 'revision') return { revision: drop.revision }
    return undefined
  })
  const settings = host.querySelector<HTMLDetailsElement>('[data-tool=settings]')!
  const tuning = host.querySelector<HTMLInputElement>('[data-tool=open]')!
  const capo = host.querySelector<HTMLInputElement>('[data-tool=capo]')!
  settings.open = true
  await vi.waitFor(() => expect(tuning.value).toBe('64 59 55 50 45 40'))
  capo.value = '3'
  remote = true
  announce()
  await vi.waitFor(() => expect(settings.open).toBe(false))
  settings.open = true
  await vi.waitFor(() => expect(tuning.value).toBe('64 59 55 50 45 38'))
  capo.value = '2'
  host.querySelector<HTMLFormElement>('[data-tool=stringsForm]')!.requestSubmit()
  field('save').click()
  await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({
    op: 'save', revision: 'r2', sheet: { ...drop.sheet, staves: [{ id: part.id, positions: [], instrument: { ...instrument, capo: 2 } }] },
  })))
})

it('refuses a move to a different MIDI port and a split attack and release before changing the draft', async () => {
  const midi = midiSourceFromTracks([[
    ...track(0, 'Lead', 60).slice(0, -1),
    { tick: 2160, kind: 'meta', type: 0x21, data: [2] },
    { tick: 3840, kind: 'meta', type: 0x2f, data: [] },
  ]], { ppq: 480 })
  const kept = savedSong(midi)
  const { field, files } = await studio(kept.open(), 'Lead', kept.reply)
  field('rollView').click()
  const { pointer } = notesOf(field)
  pointer('pointerdown', 68, 150)
  pointer('pointerup', 68, 150)
  field('tick').value = '5'
  field('apply').click()
  await vi.waitFor(() => expect(field('message').textContent).toContain('source port'))
  expect(field('undo').disabled).toBe(true)
  field('tick').value = '4'
  field('duration').value = '0.5'
  field('insert').click()
  await vi.waitFor(() => expect(field('message').textContent).toContain('MIDI 포트'))
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
  field('tick').value = '4.5'
  field('insert').click()
  // A newly written note follows the port at its new tick until saved.
  pointer('pointerdown', 172, 150)
  pointer('pointerup', 172, 150)
  expect(field('tick').valueAsNumber).toBe(4.5)
  field('tick').value = '3'
  field('apply').click()
  field('play').click()
  await vi.waitFor(() => expect(files.at(-1)?.notes.map(n => [n.start, n.pitch, n.port])).toEqual([[0, 60, 0], [1440, 60, 0]]))
  field('stop').click()
  field('undo').click()
  field('play').click()
  await vi.waitFor(() => expect(files.at(-1)?.notes.map(n => [n.pitch, n.port])).toEqual([[60, 0], [60, 2]]))
  field('stop').click()
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[0, 60], [2160, 60]]]))
})

it('plays a constant dynamic and a diminuendo from the same selection, with undo between them', async () => {
  const [name] = track(0, 'Lead', 64)
  const midi = midiSourceFromTracks([[name, ...[0, 480, 960].flatMap(tick => [
    { tick, kind: 'channel', bytes: [0x90, 64, 90] },
    { tick: tick + 240, kind: 'channel', bytes: [0x80, 64, 0] },
  ]), { tick: 1920, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const saved = savedSong(midi)
  const { host, field, files, command } = await studio(saved.open(), 'Lead', saved.reply)
  field('scoreView').click()
  const menu = host.querySelector<HTMLDetailsElement>('[data-tool=transform]')!
  menu.open = true
  menu.querySelector<HTMLButtonElement>('[data-dynamic=pp]')!.click()
  field('play').click()
  const velocities = () => files.at(-1)?.notes.map(n => n.velocity)
  await vi.waitFor(() => expect(velocities()).toEqual([31, 31, 31]))
  field('stop').click()
  field('undo').click()
  expect(field('save').disabled).toBe(true)
  menu.open = true
  menu.querySelector<HTMLSelectElement>('[data-tool=dynamicStart]')!.value = 'fff'
  menu.querySelector<HTMLSelectElement>('[data-tool=dynamicEnd]')!.value = 'ppp'
  menu.querySelector<HTMLFormElement>('[data-tool=dynamicForm]')!.requestSubmit()
  field('play').click()
  await vi.waitFor(() => expect(velocities()).toEqual([127, 71, 15]))
  field('stop').click()
  field('save').click()
  await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({
    op: 'save', edits: [127, 71, 15].map(velocity => expect.objectContaining({ kind: 'change', velocity })),
  })))
})

it('follows chord changes inside a bar and writes a fretted note at the live tick between changes', async () => {
  const midi = midiSourceFromTracks([[{ tick: 1920, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const sections = [{ startTick: 0, endTick: 1920, tonic: 'C', scale: 'major', chord: null }]
  const sheet = { clock: null, endTick: 1920, sections, staves: [] }
  const guitar = { name: 'Guitar', id: 'lead', channel: 0, program: 27, notes: [] }
  const keys = { name: 'Keys', id: 'keys', channel: 1, program: 0, notes:
    [[48, 52, 55], [50, 53, 57]].flatMap((chord, i) => chord.map(pitch => ({
      id: 'key-' + pitch, tick: i * 960, pitch, velocity: 80, duration: 960,
    }))) }
  const { host, field, command, heard, moveTo } = await studio({ id: 'live', title: 'Study', revision: 'r1', kind: 'phrase',
    midi, ...describePerformance({ kind: 'phrase', sheet }, midi), sheet, tracks: [], parts: [guitar, keys] }, 'Guitar')
  field('scoreView').click()
  field('scoreTools').querySelector<HTMLButtonElement>('[aria-label="8분음표"]')!.click()
  host.querySelector<HTMLDetailsElement>('.ms-composition')!.open = true
  const fret = (string: number, position: number) =>
    host.querySelector<HTMLButtonElement>('[data-string="' + string + '"][data-fret="' + position + '"]')!
  await vi.waitFor(() => expect(fret(2, 1).dataset.tone).toBe('chord'))
  field('play').click()
  await vi.waitFor(() => expect(heard).toHaveLength(1))
  moveTo(960)
  expect(fret(2, 1).dataset.tone).toBe('scale')
  expect(fret(2, 3).dataset.tone).toBe('chord')
  moveTo(480)
  expect(fret(2, 1).dataset.tone).toBe('chord')
  moveTo(960)
  field('stop').click()
  expect(fret(2, 1).dataset.tone).toBe('chord')
  field('play').click()
  await vi.waitFor(() => expect(heard).toHaveLength(2))
  moveTo(960)
  moveTo(1200)
  host.querySelector<HTMLButtonElement>('[data-compose=write]')!.click()
  fret(1, 3).click()
  field('stop').click()
  field('save').click()
  await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({
    op: 'save', parts: [expect.objectContaining({ id: guitar.id, notes: [
      expect.objectContaining({ pitch: 67, tick: 1200, duration: 240 }),
    ] }), keys],
  })))
})

it('keeps the unfinished chord and label for the selected bars while the fretboard follows playback', async () => {
  const midi = midiSourceFromTracks([track(0, 'Guitar', 60)], { ppq: 480 })
  const sheet = { clock: null, endTick: 3840, sections: [], staves: [] }
  const { host, field, command, heard, moveTo } = await studio({ id: 'section', title: 'Study', revision: 'r1', kind: 'midi',
    midi, ...describePerformance({ kind: 'midi', sheet }, midi), sheet, parts: [] }, 'Guitar')
  field('scoreView').click()
  const tools = field('scoreTools')
  tools.querySelector<HTMLDetailsElement>('[data-tool=jump]')!.open = true
  tools.querySelector<HTMLInputElement>('[data-tool=from]')!.value = '1'
  tools.querySelector<HTMLInputElement>('[data-tool=until]')!.value = '2'
  tools.querySelector<HTMLFormElement>('[data-tool=chooseBars]')!.requestSubmit()
  const form = host.querySelector<HTMLDetailsElement>('.ms-composition')!
  form.open = true
  const section = { label: '후렴', tonic: 'C', scale: 'major', chord: 'Cmaj7' }
  for (const [name, value] of Object.entries(section)) {
    const input = form.querySelector<HTMLInputElement | HTMLSelectElement>('[data-compose=' + name + ']')!
    input.value = value
    input.dispatchEvent(new Event('input', { bubbles: true }))
  }
  const apply = form.querySelector<HTMLButtonElement>('[data-compose=apply]')!
  field('play').click()
  await vi.waitFor(() => expect(heard).toEqual([[60]]))
  moveTo(2040)
  expect(apply.disabled).toBe(true)
  expect(field('save').disabled).toBe(true)
  field('stop').click()
  expect(apply.disabled).toBe(false)
  form.querySelector('form')!.requestSubmit()
  field('save').click()
  await vi.waitFor(() => expect(command).toHaveBeenCalledWith(expect.objectContaining({
    op: 'save', sheet: expect.objectContaining({ sections: [{ ...section, startTick: 0, endTick: 3840 }] }),
  })))
})

it.each(['paste', 'repeat', 'drag', 'nudge', 'score'])('reports a pinned string collision on %s and keeps both notes', async edit => {
  const midi = midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const part = { name: 'Guitar', id: 'lead', channel: 0, program: 27, notes: [
    { id: 'one', tick: 0, pitch: 60, velocity: 80, duration: 240 },
    { id: 'two', tick: 480, pitch: 62, velocity: 80, duration: 240 },
  ] }
  const instrument = { tuning: [64, 59, 55, 50, 45, 40], clef: 'treble8', capo: 0, frets: 24 }
  const staves = [{ id: part.id, instrument, positions: part.notes.map(n => ({ id: n.id, string: 2 })) }]
  const { field, heard } = await studio({ id: 'busy', title: 'Study', revision: 'r1', kind: 'phrase',
    midi, ...describePerformance({ kind: 'phrase' }, midi), tracks: [], parts: [part],
    sheet: { clock: null, endTick: 0, sections: [], staves } }, 'Guitar')
  field('rollView').click()
  const { roll, pointer } = notesOf(field)
  field('snap').value = '4'
  field('snap').dispatchEvent(new Event('change'))
  pointer('pointerdown', 68, 150)
  if (edit === 'drag') {
    pointer('pointermove', 268, 150)
    pointer('pointerup', 268, 150)
  } else {
    pointer('pointerup', 68, 150)
    const press = (key: string, metaKey = false) =>
      (edit === 'score' ? field('paper') : roll).dispatchEvent(new KeyboardEvent('keydown', { key, metaKey, bubbles: true, cancelable: true }))
    if (edit === 'paste') {
      press('c', true)
      field('seek').value = '480'
      field('seek').dispatchEvent(new Event('input'))
      press('v', true)
    } else if (edit === 'repeat') press('d', true)
    else {
      if (edit === 'score') field('scoreView').click()
      press('ArrowRight')
    }
  }
  await vi.waitFor(() => expect(field('message').textContent).toContain('2번 줄'))
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
  field('play').click()
  await vi.waitFor(() => expect(heard).toEqual([[60, 62]]))
})

it('plays with Space wherever the last click was, but not from a text or a button that Tab went to', async () => {
  const midi = midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 })
  const { host, field, asked } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  const plays = () => asked.filter(({ how }) => how === 'play').length
  // The dashboard draws the Studio in a part of the page that can hold the focus.
  const around = document.createElement('div')
  document.body.append(around)
  around.append(host)
  /** Whether Space made the song play. The browser tells how the focus came. */
  const space = async (on: HTMLElement, byKeyboard = false, how: KeyboardEventInit = {}) => {
    field('stop').click()
    const before = plays(), { matches } = HTMLElement.prototype
    vi.spyOn(on, 'matches').mockImplementation(rule => rule === ':focus-visible' ? byKeyboard : matches.call(on, rule))
    on.dispatchEvent(new FocusEvent('focusin', { bubbles: true }))
    on.dispatchEvent(new KeyboardEvent('keydown', { code: 'Space', key: ' ', bubbles: true, cancelable: true, ...how }))
    await Promise.resolve()
    return plays() > before
  }
  expect(await space(document.body)).toBe(true)
  expect(await space(around)).toBe(true)
  expect(await space(around, false, { repeat: true })).toBe(false)
  expect(await space(around, false, { shiftKey: true })).toBe(false)
  expect(await space(field('metronome'))).toBe(true)
  expect(await space(field('speed'))).toBe(true)
  expect(await space(field('metronome'), true)).toBe(false)
  expect(await space(field('title'), true)).toBe(false)
  const chat = document.createElement('textarea'), menu = document.createElement('button')
  document.body.append(chat, menu)
  expect(await space(chat)).toBe(false)
  expect(await space(menu)).toBe(false)
  const dialog = document.createElement('div')
  dialog.setAttribute('role', 'dialog')
  dialog.setAttribute('aria-modal', 'true')
  document.body.append(dialog)
  expect(await space(document.body)).toBe(false)
  dialog.remove()
  field('stop').click()
  const before = plays()
  close!()
  close = undefined
  document.body.dispatchEvent(new KeyboardEvent('keydown', { code: 'Space', key: ' ', bubbles: true }))
  expect(plays()).toBe(before)
})

it('plays slower, repeats, clicks and counts in as chosen before, while it is prepared and while it plays', async () => {
  const midi = midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 })
  const { field, asked } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  const choose = (speed: string) => {
    field('speed').value = speed
    field('speed').dispatchEvent(new Event('change'))
  }
  field('countIn').click()
  field('play').click()
  choose('.7')
  field('loop').click()
  field('seek').value = '960'
  field('seek').dispatchEvent(new Event('input'))
  expect(field('play').textContent).toBe('준비 취소')
  await vi.waitFor(() => expect(field('play').textContent).toBe('일시정지'))
  const repeat = { startTick: 0, endTick: 1920 }
  expect(asked.at(-1)).toEqual({ how: 'move', tick: 960, wish: { speed: 70, metronome: false, countIn: true, repeat } })
  choose('.5')
  field('countIn').click()
  field('metronome').click()
  expect(asked.at(-1)).toEqual({ how: 'change', wish: { speed: 50, metronome: true, countIn: false, repeat } })
})

it('says why nothing is heard, and that a new instrument is on its way', async () => {
  const midi = midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 })
  const { field, listener, asked } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  const shown = () => [field('play').textContent, field('message').textContent]
  field('play').click()
  listener.loading(1)
  listener.loading(0)
  expect(shown()).toEqual(['준비 취소', ''])
  await vi.waitFor(() => expect(field('play').textContent).toBe('일시정지'))
  listener.place(700)
  listener.loading(1)
  expect(shown()).toEqual(['일시정지', '바꾼 악기를 받고 있습니다. 그동안 앞의 소리로 이어집니다.'])
  listener.loading(0)
  expect(shown()).toEqual(['일시정지', ''])
  // The song before goes on, and later it breaks off.
  listener.failed(new Error('악기를 받지 못했습니다.'), true)
  expect(shown()).toEqual(['일시정지', '악기를 받지 못했습니다.'])
  listener.failed(new Error('소리 스레드가 멈췄습니다.'), false)
  expect(shown()).toEqual(['재생', '소리 스레드가 멈췄습니다.'])
  field('play').click()
  expect(asked.at(-1)).toMatchObject({ how: 'play', tick: 700 })
  await vi.waitFor(() => expect(field('play').textContent).toBe('일시정지'))
  listener.ended()
  expect([field('play').textContent, field('seek').value]).toEqual(['재생', '0'])
})

it('keeps the inspected passage under the mouse and preserves unapplied properties when navigating', async () => {
  const kept = savedSong(midiSourceFromTracks([[...track(0, 'Keys', 60).slice(0, -1),
    { kind: 'channel', tick: 2880, bytes: [0x90, 60, 90] },
    { kind: 'channel', tick: 3120, bytes: [0x80, 60, 0] },
    { kind: 'meta', tick: 5760, type: 0x2f, data: [] },
  ]], { ppq: 480 }))
  const { field, files } = await studio(kept.open(), 'Keys', kept.reply)
  const { roll, pointer, wheel } = notesOf(field)
  const key = (key: string) => roll.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  const click = (x: number, y = 150) => {
    pointer('pointerdown', x, y)
    pointer('pointerup', x, y)
  }
  field('scoreView').click()
  field('rollView').click()
  expect(document.activeElement).toBe(roll)
  key('PageDown')
  key('-')
  // The playhead is back at zero. The view must still start at beat four.
  click(270)
  expect(field('tick').valueAsNumber).toBe(6)
  expect(field('undo').disabled).toBe(true)
  field('velocity').value = '73'
  key('+')
  expect(wheel({})).toBe(true)
  expect(wheel({ ctrlKey: true, altKey: true })).toBe(true)
  expect(wheel({ altKey: true })).toBe(false)
  expect(wheel({ shiftKey: true })).toBe(false)
  expect(field('velocity').valueAsNumber).toBe(73)
  field('apply').click()
  // The note stayed under the pointer through both zooms, then shifted by one beat.
  click(170)
  expect(field('delete').disabled).toBe(false)
  click(162, 10)
  field('play').click()
  await vi.waitFor(() => expect(files.at(-1)?.notes).toMatchObject([
    { start: 0, velocity: 90 }, { start: 2880, velocity: 73 },
  ]))
  expect(field('seek').valueAsNumber).toBe(2880)
})

it('brings a selected key and its properties back with V or F without scrolling during a drag or a tab click', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Keys', 60)], { ppq: 480 }))
  const { host, field } = await studio(kept.open(), 'Keys', kept.reply)
  const { roll, pointer } = notesOf(field)
  const key = (target: HTMLElement, key: string) =>
    target.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  const strip = host.querySelector<HTMLElement>('.ms-roll-readout')!
  const reveal = vi.spyOn(strip, 'scrollIntoView')
  pointer('pointerdown', 70, 150)
  key(roll, 'f')
  expect(reveal).not.toHaveBeenCalled()
  pointer('pointerup', 70, 150)
  key(roll, 'v')
  expect(field('paper').hidden).toBe(false)
  expect(field('notePosition').closest('[hidden]')).not.toBeNull()
  field('rollView').click()
  expect(reveal).not.toHaveBeenCalled()
  key(roll, 'v')
  key(field('paper'), 'v')
  expect(reveal).toHaveBeenCalledTimes(1)
  expect(document.activeElement).toBe(roll)
  expect(field('notePosition').closest('[hidden]')).toBeNull()
  key(roll, 'f')
  expect(reveal).toHaveBeenCalledTimes(2)
  key(roll, 'i')
  expect(document.activeElement).toBe(field('pitch'))
  expect(field('pitch').valueAsNumber).toBe(60)
  expect(field('undo').disabled).toBe(true)
  expect(field('save').disabled).toBe(true)
})

it('follows edits and undo across pages and octaves without dropping a drag on a changed grid', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Keys', 60)], { ppq: 480 }))
  const { field, files } = await studio(kept.open(), 'Keys', kept.reply)
  const { roll, pointer } = notesOf(field)
  const key = (key: string, shiftKey = false) => roll.dispatchEvent(new KeyboardEvent('keydown', { key, shiftKey, bubbles: true }))
  const click = (x: number) => {
    pointer('pointerdown', x, 150)
    pointer('pointerup', x, 150)
    expect(field('delete').disabled).toBe(false)
  }
  click(70)
  pointer('pointerdown', 70, 150)
  pointer('pointermove', 270, 130)
  field('snap').value = '8'
  field('snap').dispatchEvent(new Event('change'))
  field('snap').value = '16'
  field('snap').dispatchEvent(new Event('change'))
  pointer('pointerup', 270, 130)
  expect(field('undo').disabled).toBe(true)
  field('pitch').value = '84'
  field('tick').value = '6'
  field('apply').click()
  click(470)
  field('undo').click()
  click(70)
  field('redo').click()
  key('PageDown')
  key('f')
  click(470)
  key('ArrowUp', true)
  key('ArrowRight', true)
  key('ArrowLeft')
  field('play').click()
  await vi.waitFor(() => expect(files.at(-1)?.notes).toMatchObject([
    { start: 2760, pitch: 96, duration: 360 },
  ]))
  field('stop').click()
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[2760, 96]]]))
})

it('respects a hidden group member at each limit and drags the enlarged keys through a 3/8 bar', async () => {
  const kept = savedSong(midiSourceFromTracks([[...track(0, 'Keys', 60).slice(0, -1),
    { kind: 'meta', tick: 1920, type: 0x58, data: [3, 3, 24, 8] },
    { kind: 'channel', tick: 2280, bytes: [0x90, 62, 90] },
    { kind: 'channel', tick: 2520, bytes: [0x80, 62, 0] },
    { kind: 'channel', tick: 2640, bytes: [0x90, 127, 90] },
    { kind: 'channel', tick: 2880, bytes: [0x80, 127, 0] },
    { kind: 'meta', tick: 3360, type: 0x2f, data: [] },
  ]], { ppq: 480 }))
  const { host, field } = await studio(kept.open(), 'Keys', kept.reply)
  const { roll, pointer } = notesOf(field)
  field('snap').value = '16'
  field('feel').value = 'straight'
  field('snap').dispatchEvent(new Event('change'))
  field('next').click()
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'a', ctrlKey: true }))
  // Tick zero is to the left and key 127 above the page. Neither can move further.
  pointer('pointerdown', 230, 130)
  pointer('pointermove', 90, 70)
  await vi.waitFor(() => expect(host.querySelector('.ms-roll-time')?.textContent).toContain('2마디 2박 +120틱'))
  pointer('pointerup', 90, 70)
  expect(field('undo').disabled).toBe(true)
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'z' }))
  // The held D is centered. Two enlarged keys down and one grid step later.
  pointer('pointerdown', 230, 150)
  pointer('pointermove', 280, 188)
  await vi.waitFor(() => expect(host.querySelector('.ms-roll-time')?.textContent).toContain('2마디 3박'))
  pointer('pointerup', 280, 188)
  expect(field('pitch').valueAsNumber).toBe(60)
  expect(field('tick').valueAsNumber).toBe(5)
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[120, 58], [2400, 60], [2760, 125]]]))
})

it('takes a loop from the whole height of the ruler on a phone, where it is as high as a button', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Keys', 60)], { ppq: 480 }))
  const { field } = await studio(kept.open(), 'Keys', kept.reply)
  const { roll, pointer } = notesOf(field)
  field('snap').value = '16'
  field('feel').value = 'straight'
  field('snap').dispatchEvent(new Event('change'))
  vi.mocked(roll.getBoundingClientRect).mockReturnValue(new DOMRect(0, 0, 382, 333))
  pointer('pointerdown', 142, 40)
  pointer('pointermove', 302, 40)
  pointer('pointerup', 302, 40)
  expect([field('loopA').valueAsNumber, field('loopB').valueAsNumber]).toEqual([1, 3])
  expect(field('loop').getAttribute('aria-pressed')).toBe('true')
})

it('previews a backward ruler drag, then sends just the released loop to the player and keeps it through mistakes', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Keys', 60)], { ppq: 480 }))
  const { field, host, asked } = await studio(kept.open(), 'Keys', kept.reply)
  const { pointer, roll } = notesOf(field)
  field('snap').value = '16'
  field('feel').value = 'straight'
  field('snap').dispatchEvent(new Event('change'))
  const key = (key: string, options: KeyboardEventInit = {}) =>
    roll.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...options }))
  const drag = (from: number, to: number) => {
    pointer('pointerdown', from, 12)
    pointer('pointermove', to, 12)
  }
  const values = () => [field('loopA').valueAsNumber, field('loopB').valueAsNumber]
  const positions = () => ['.ms-roll-pitch', '.ms-roll-time'].map(s => host.querySelector(s)?.textContent)
  const first = ['A 1마디 1박 +240틱', 'B 1마디 3박 +240틱']
  vi.mocked(roll.getContext).mockClear()
  drag(564, 164)
  expect(positions()).toEqual(first)
  expect(values()).toEqual([0, 4])
  expect(field('seek').valueAsNumber).toBe(0)
  pointer('pointerup', 164, 12)
  pointer('pointerleave', 164, -1)
  expect(positions()).toEqual(first)
  expect(field('tick').valueAsNumber).toBe(0.5)
  expect(roll.getContext).not.toHaveBeenCalled()
  expect(values()).toEqual([0.5, 2.5])
  expect(asked).toEqual([])
  field('play').click()
  const repeat = { startTick: 240, endTick: 1200 }
  await vi.waitFor(() => expect(asked).toMatchObject([{ how: 'play', tick: 240, wish: { repeat } }]))
  drag(212, 712)
  key('Escape')
  pointer('pointerup', 712, 12)
  expect(positions()).toEqual(first)
  drag(212, 712)
  pointer('pointercancel', 712, 12)
  expect(positions()).toEqual(first)
  drag(110, 122)
  pointer('pointerup', 122, 12)
  // Bringing the menu into view can leave the last hover on a hidden roll.
  pointer('pointermove', 450, 105)
  expect(positions()).not.toEqual(first)
  field('loopA').value = ''
  field('loopA').dispatchEvent(new Event('change'))
  expect(positions()).toEqual(first)
  drag(212, 712)
  const preview = positions()
  expect(preview).not.toEqual(first)
  field('loopB').value = '0.25'
  field('loopB').dispatchEvent(new Event('change'))
  expect(values()).toEqual([0.5, 2.5])
  expect(positions()).toEqual(preview)
  pointer('pointercancel', 712, 12)
  expect(positions()).toEqual(first)
  expect(key('l', { ctrlKey: true })).toBe(true)
  key('l', { repeat: true })
  key('l', { isComposing: true })
  expect(asked).toHaveLength(1)
  // Changing a running loop issues a single move, not a restart between its two endpoints.
  drag(262, 640)
  pointer('pointerup', 1100, 12)
  expect(asked.slice(1)).toMatchObject([{ how: 'move', tick: 480, wish: { repeat: { startTick: 480, endTick: 1920 } } }])
  expect(values()).toEqual([1, 4])
  expect(positions()).toEqual(['A 1마디 2박', 'B 2마디 1박'])
  expect(key('ㅣ', { code: 'KeyL' })).toBe(false)
  expect(positions()).toEqual(['', ''])
  expect(asked.at(-1)).toMatchObject({ how: 'change', wish: { repeat: null } })
  key('l')
  expect(positions()).toEqual(['A 1마디 2박', 'B 2마디 1박'])
  expect(asked.at(-1)).toMatchObject({ how: 'change', wish: { repeat: { startTick: 480, endTick: 1920 } } })
  expect(field('undo').disabled).toBe(true)
  expect(field('save').disabled).toBe(true)
})

it('repeats the actual bars picked on the roll, after moving a note and after undoing it', async () => {
  const kept = savedSong(midiSourceFromTracks([[...track(0, 'Keys', 60).slice(0, -1),
    { tick: 1920, kind: 'channel', bytes: [0x90, 60, 90] },
    { tick: 2160, kind: 'channel', bytes: [0x80, 60, 0] },
    { tick: 5760, kind: 'meta', type: 0x2f, data: [] },
  ]], { ppq: 480 }))
  const { host, field, asked } = await studio(kept.open(), 'Keys', kept.reply)
  const { pointer, roll } = notesOf(field)
  const selectedLoop = () => roll.dispatchEvent(new KeyboardEvent('keydown', {
    key: 'L', shiftKey: true, bubbles: true, cancelable: true,
  }))
  field('next').click()
  pointer('pointerdown', 70, 150)
  pointer('pointerup', 70, 150)
  selectedLoop()
  expect(asked.at(-1)).toMatchObject({ how: 'play', tick: 1920, wish: { repeat: { startTick: 1920, endTick: 3840 } } })
  expect(host.querySelector('.ms-roll-pitch')?.textContent).toContain('C4')
  expect(host.querySelector<HTMLButtonElement>('.ms-roll-properties')!.hidden).toBe(false)
  field('stop').click()
  field('tick').value = '8'
  field('apply').click()
  host.querySelector<HTMLButtonElement>('[data-tool=loop]')!.click()
  expect(asked.at(-1)).toMatchObject({ how: 'play', tick: 3840, wish: { repeat: { startTick: 3840, endTick: 5760 } } })
  field('stop').click()
  field('undo').click()
  selectedLoop()
  expect(asked.at(-1)).toMatchObject({ how: 'play', tick: 1920, wish: { repeat: { startTick: 1920, endTick: 3840 } } })
  field('stop').click()
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'a', ctrlKey: true }))
  selectedLoop()
  expect(asked.at(-1)).toMatchObject({ how: 'play', tick: 0, wish: { repeat: { startTick: 0, endTick: 3840 } } })
})

it('accumulates fine scrolling on a low PPQ file and keeps overlapping strikes paired through a group move', async () => {
  const kept = savedSong(midiSourceFromTracks([[
    { kind: 'meta', tick: 0, type: 3, data: [...new TextEncoder().encode('Keys')] },
    { kind: 'channel', tick: 0, bytes: [0x90, 60, 90] },
    { kind: 'channel', tick: 24, bytes: [0x90, 60, 70] },
    { kind: 'channel', tick: 48, bytes: [0x80, 60, 6] },
    { kind: 'channel', tick: 72, bytes: [0x80, 60, 8] },
    { kind: 'meta', tick: 384, type: 0x2f, data: [] },
  ]], { ppq: 96 }))
  const { field, files } = await studio(kept.open(), 'Keys', kept.reply)
  const { pointer, roll, wheel } = notesOf(field)
  field('snap').value = '16'
  field('feel').value = 'straight'
  field('snap').dispatchEvent(new Event('change'))
  for (let i = 0; i < 13; i++) wheel({ shiftKey: true, deltaY: 1 })
  pointer('pointerdown', 62, 12)
  pointer('pointerup', 62, 12)
  expect(field('seek').valueAsNumber).toBe(6)
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'a', ctrlKey: true }))
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight' }))
  field('play').click()
  await vi.waitFor(() => expect(files.at(-1)?.notes).toMatchObject([
    { pitch: 60, start: 24, duration: 48, velocity: 90 }, { pitch: 60, start: 48, duration: 48, velocity: 70 },
  ]))
  field('stop').click()
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[24, 60], [48, 60]]]))
})

it('keeps a stationary entry at its pressed key but cancels an actual drag when the roll moves', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Keys', 60)], { ppq: 480 }))
  const { field } = await studio(kept.open(), 'Keys', kept.reply)
  const { pointer, roll } = notesOf(field)
  field('snap').value = '16'
  field('feel').value = 'straight'
  field('snap').dispatchEvent(new Event('change'))
  pointer('pointerdown', 370, 150)
  vi.mocked(roll.getBoundingClientRect).mockReturnValue(new DOMRect(0, 40, 862, 373))
  pointer('pointermove', 370, 150)
  pointer('pointerup', 370, 150)
  expect(field('tick').valueAsNumber).toBe(1.5)
  expect(field('pitch').valueAsNumber).toBe(60)
  pointer('pointerdown', 370, 210)
  pointer('pointermove', 440, 186)
  vi.mocked(roll.getBoundingClientRect).mockReturnValue(new DOMRect(0, 50, 862, 405))
  pointer('pointerup', 440, 186)
  expect(field('message').textContent).toContain('끌기를 취소')
  // Inertial scrolling may change only the origin before the first motion.
  field('message').textContent = ''
  pointer('pointerdown', 370, 236)
  vi.mocked(roll.getBoundingClientRect).mockReturnValue(new DOMRect(0, 42, 862, 405))
  pointer('pointermove', 514, 226)
  pointer('pointerup', 514, 226)
  expect(field('message').textContent).toContain('건반 위치')
  expect(field('tick').valueAsNumber).toBe(1.5)
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[0, 60], [720, 60]]]))
})

it('keeps invalid note properties in the editor and remembers a valid edit when switching projects', async () => {
  const midi = midiSourceFromTracks([track(0, 'Keys', 60)], { ppq: 480 })
  const song = savedSong(midi).open()
  const other = { ...song, id: 'other', title: 'Other' }
  const { field, command } = await studio(song, 'Keys', request => {
    if (request.op === 'list') return { projects: [song, other] }
    if (request.op === 'open' && 'id' in request && request.id === other.id) return other
    return undefined
  })
  await vi.waitFor(() => expect(field('library').querySelector('option[value="other"]')).not.toBeNull())
  const { pointer } = notesOf(field)
  pointer('pointerdown', 80, 150)
  pointer('pointerup', 80, 150)
  const switchTo = (id: string) => {
    field('library').value = id
    field('library').dispatchEvent(new Event('change'))
  }
  const typePitch = (pitch: string) => {
    field('pitch').value = pitch
    field('pitch').dispatchEvent(new Event('input', { bubbles: true }))
  }

  typePitch('128')
  switchTo(other.id)
  expect(field('library').value).toBe(song.id)
  expect(field('pitch').value).toBe('128')
  expect(command).not.toHaveBeenCalledWith(expect.objectContaining({ op: 'open', id: other.id }))

  typePitch('65')
  switchTo(other.id)
  await vi.waitFor(() => expect(field('library').value).toBe(other.id))
  switchTo(song.id)
  await vi.waitFor(() => expect(field('library').value).toBe(song.id))
  expect(field('pitch').value).toBe('65')
  expect(field('save').disabled).toBe(false)
})

it('takes a selected note to the inspector, rejects invalid edits and returns to the same editor', async ({ onTestFinished }) => {
  // Dashboard subscribes before the add-on. I opens its incidents drawer
  // only when a focused editor has left the key to the page.
  const incidents = vi.fn()
  const shell = (event: KeyboardEvent) => {
    if (event.key !== 'i' || event.defaultPrevented) return
    event.preventDefault()
    incidents()
  }
  document.addEventListener('keydown', shell)
  onTestFinished(() => document.removeEventListener('keydown', shell))
  const kept = savedSong(midiSourceFromTracks([[
    ...track(0, 'Keys', 60).slice(0, 3),
    { kind: 'channel', tick: 480, bytes: [0x90, 62, 80] },
    { kind: 'channel', tick: 960, bytes: [0x80, 62, 0] },
    { kind: 'meta', tick: 5760, type: 0x2f, data: [] },
  ]], { ppq: 480 }))
  const { host, field, command, moveTo } = await studio(kept.open(), 'Keys', kept.reply)
  const { roll, pointer } = notesOf(field)
  const key = (target: Element, key: string, options: KeyboardEventInit = {}) =>
    target.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...options }))
  const type = (name: string, value: string) => {
    field(name).value = value
    field(name).dispatchEvent(new Event('input', { bubbles: true }))
  }
  const save = () => command.mock.calls.filter(([request]) => request.op === 'save')
  const properties = host.querySelector<HTMLButtonElement>('.ms-roll-properties')!
  expect(properties.hidden).toBe(true)
  expect(key(roll, 'i')).toBe(false)
  expect(incidents).not.toHaveBeenCalled()
  pointer('pointerdown', 80, 150)
  pointer('pointerup', 80, 150)
  expect(properties.hidden).toBe(false)
  properties.click()
  expect(document.activeElement).toBe(field('pitch'))
  type('pitch', '128')
  expect(key(field('pitch'), 'Enter')).toBe(false)
  expect(document.activeElement).toBe(field('pitch'))
  expect(field('undo').disabled).toBe(true)
  type('pitch', '62')
  type('tick', '1')
  expect(field('save').disabled).toBe(false)
  field('save').click()
  expect(save()).toHaveLength(0)
  expect(field('undo').disabled).toBe(true)
  expect(key(field('tick'), 'Escape')).toBe(false)
  expect(field('message').textContent).not.toContain('겹칩니다')
  expect([field('pitch').value, field('tick').value]).toEqual(['60', '0'])
  expect(field('save').disabled).toBe(true)
  expect(document.activeElement).toBe(roll)
  properties.click()
  type('tick', '1.5')
  field('cancelProperties').click()
  expect(field('tick').value).toBe('0')
  expect(document.activeElement).toBe(roll)
  expect(field('undo').disabled).toBe(true)
  expect(key(roll, 'ㅑ', { code: 'KeyI' })).toBe(false)
  expect(document.activeElement).toBe(field('pitch'))
  type('pitch', '65')
  moveTo(2400)
  expect(field('pitch').value).toBe('65')
  key(field('pitch'), 'Enter')
  expect(document.activeElement).toBe(roll)
  expect(field('undo').disabled).toBe(false)
  field('scoreView').click()
  field('scoreTools').querySelector<HTMLButtonElement>('[data-tool=properties]')!.click()
  expect(document.activeElement).toBe(field('pitch'))
  type('velocity', '73')
  key(field('velocity'), 'Enter')
  expect(document.activeElement).toBe(field('paper'))
  key(field('paper'), 'i')
  expect(incidents).not.toHaveBeenCalled()
  expect(document.activeElement).toBe(field('pitch'))
  key(document.body, 'i')
  expect(incidents).toHaveBeenCalledOnce()
  type('velocity', '0')
  expect(key(field('velocity'), 's', { metaKey: true })).toBe(false)
  expect(save()).toHaveLength(0)
  expect(field('velocity').value).toBe('0')
  type('velocity', '75')
  expect(key(field('velocity'), 's', { ctrlKey: true })).toBe(false)
  await vi.waitFor(() => expect(field('save').disabled && !field('editor').inert).toBe(true))
  expect(save()).toHaveLength(1)
  expect(kept.open().tracks[0]!.notes).toMatchObject([
    { tick: 0, pitch: 65, velocity: 75 }, { tick: 480, pitch: 62, velocity: 80 },
  ])
  field('undo').click()
  expect(field('velocity').value).toBe('73')
  field('redo').click()
  expect(field('velocity').value).toBe('75')
})

it('never applies an old inspector to the bar reached on a different page', async () => {
  const kept = savedSong(midiSourceFromTracks([[
    ...track(0, 'Keys', 60).slice(0, 3), { kind: 'meta', tick: 5760, type: 0x2f, data: [] },
  ]], { ppq: 480 }))
  const { field } = await studio(kept.open(), 'Keys', kept.reply)
  const { pointer, roll } = notesOf(field)
  pointer('pointerdown', 80, 150)
  pointer('pointerup', 80, 150)
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp' }))
  field('velocity').value = '37'
  field('velocity').dispatchEvent(new Event('input', { bubbles: true }))
  field('scoreView').click()
  field('rollView').click()
  expect(field('velocity').value).toBe('37')
  const lane = field('tracks').querySelector('canvas[data-range]')!
  lane.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }))
  expect(field('seek').valueAsNumber).toBe(1920)
  expect(field('apply').disabled).toBe(true)
  expect(field('cancelProperties').disabled).toBe(true)
  expect(field('velocity').value).not.toBe('37')
  lane.dispatchEvent(new KeyboardEvent('keydown', { key: 's', ctrlKey: true, bubbles: true, cancelable: true }))
  await vi.waitFor(() => expect(kept.open().tracks[0]!.notes).toMatchObject([{ pitch: 61, velocity: 90 }]))
})

it('switches from zero-based quarter notes to exact ticks without moving the note, including under a 6/8 meter', async () => {
  const kept = savedSong(midiSourceFromTracks([[
    { kind: 'meta', tick: 0, type: 0x58, data: [6, 3, 24, 8] },
    ...track(0, 'Keys', 60),
  ]], { ppq: 480 }))
  const { field, command } = await studio(kept.open(), 'Keys', kept.reply)
  const { pointer } = notesOf(field)
  pointer('pointerdown', 80, 150)
  pointer('pointerup', 80, 150)
  const unit = (name: string) => {
    field('timeUnit').value = name
    field('timeUnit').dispatchEvent(new Event('change', { bubbles: true }))
  }
  const input = (key: string, value: string) => {
    field(key).value = value
    field(key).dispatchEvent(new Event('input', { bubbles: true }))
  }
  unit('tick')
  expect([field('tick').value, field('duration').value]).toEqual(['0', '240'])
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
  input('tick', '601.5')
  unit('beat')
  expect(field('timeUnit').value).toBe('tick')
  field('save').click()
  expect(command.mock.calls.some(([request]) => request.op === 'save')).toBe(false)
  expect(field('tick').value).toBe('601.5')
  expect(field('message').textContent).toContain('정수 틱')
  input('tick', '601')
  expect(field('message').textContent).not.toContain('정수 틱')
  input('duration', '239')
  expect(field('notePosition').textContent).toContain('1마디 3박 +121틱')
  expect(field('notePosition').textContent).toContain('입력 중')
  unit('beat')
  expect(field('tick').valueAsNumber).toBeCloseTo(601 / 480)
  field('scoreView').click()
  unit('tick')
  expect([field('tick').value, field('duration').value]).toEqual(['601', '239'])
  field('apply').click()
  expect(field('notePosition').textContent).not.toContain('입력 중')
  field('undo').click()
  expect([field('tick').value, field('duration').value]).toEqual(['0', '240'])
  field('redo').click()
  field('save').click()
  await vi.waitFor(() => expect(kept.open().tracks[0]!.notes).toMatchObject([{ tick: 601, duration: 239 }]))
  expect(field('timeUnit').value).toBe('tick')
  expect(field('duration').value).toBe('239')
})

it('returns pending note inputs with their project, including after leaving the Studio', async () => {
  const drafts = new Map<string, unknown>()
  const kept = savedSong(midiSourceFromTracks([track(0, 'Keys', 60)], { ppq: 480 }))
  const other = savedSong(midiSourceFromTracks([track(0, 'Bass', 48)], { ppq: 480 }), [], { id: 'other', kind: 'midi' })
  const reply = (request: { op: string; id?: string }) => {
    if (request.op === 'list') return { projects: [kept.open(), other.open()] }
    return request.id === 'other' ? other.reply(request) : kept.reply(request)
  }
  const before = await studio(kept.open(), 'Keys', reply, drafts)
  const { field } = before
  const { pointer } = notesOf(field)
  pointer('pointerdown', 80, 150)
  pointer('pointerup', 80, 150)
  field('pitch').value = '63'
  field('pitch').dispatchEvent(new Event('input', { bubbles: true }))
  const select = async (id: string, name: string) => {
    field('library').value = id
    field('library').dispatchEvent(new Event('change'))
    await vi.waitFor(() => expect(field('trackName').textContent).toBe(name))
  }
  await select('other', 'Bass')
  expect(field('save').disabled).toBe(true)
  await select('song', 'Keys')
  expect(field('pitch').value).toBe('63')
  expect(field('save').disabled).toBe(false)
  expect(field('undo').disabled).toBe(false)
  field('timeUnit').value = 'tick'
  field('timeUnit').dispatchEvent(new Event('change'))
  field('tick').value = '121'
  field('tick').dispatchEvent(new Event('input', { bubbles: true }))
  field('velocity').value = '42'
  field('velocity').dispatchEvent(new Event('input', { bubbles: true }))
  expect(kept.notes()).toEqual([[[0, 60]]])
  close?.()
  before.host.remove()
  const back = await studio(kept.open(), 'Keys', reply, drafts)
  expect(back.field('pitch').value).toBe('63')
  expect(back.field('timeUnit').value).toBe('tick')
  expect(back.field('tick').value).toBe('121')
  expect(back.field('velocity').value).toBe('42')
  expect(back.field('cancelProperties').disabled).toBe(false)
  back.field('save').click()
  await vi.waitFor(() => expect(kept.open().tracks[0]!.notes).toMatchObject([{ tick: 121, pitch: 63, velocity: 42 }]))
  expect(other.notes()).toEqual([[[0, 48]]])
})

it('saves a group edit without filling mixed values or taking shortcuts outside the focused editor', async () => {
  const kept = savedSong(midiSourceFromTracks([[
    ...track(0, 'Keys', 60).slice(0, 3),
    { kind: 'channel', tick: 480, bytes: [0x90, 62, 70] },
    { kind: 'channel', tick: 960, bytes: [0x80, 62, 0] },
    { kind: 'meta', tick: 1920, type: 0x2f, data: [] },
  ]], { ppq: 480 }))
  const { field, command } = await studio(kept.open(), 'Keys', kept.reply)
  const { roll } = notesOf(field)
  const save = (target: Element, options: KeyboardEventInit = {}) => target.dispatchEvent(new KeyboardEvent('keydown',
    { key: 'ㄴ', code: 'KeyS', metaKey: true, bubbles: true, cancelable: true, ...options }))
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'a', ctrlKey: true }))
  expect([field('velocity').value, field('duration').value]).toEqual(['', ''])
  field('timeUnit').value = 'tick'
  field('timeUnit').dispatchEvent(new Event('change'))
  expect([field('tick').value, field('duration').value, field('velocity').value]).toEqual(['480', '', ''])
  expect(field('save').disabled).toBe(true)
  field('pitch').value = '64'
  field('pitch').dispatchEvent(new Event('input', { bubbles: true }))
  expect(save(document.body)).toBe(true)
  expect(save(field('title'))).toBe(true)
  expect(save(roll, { shiftKey: true })).toBe(true)
  expect(save(roll, { isComposing: true })).toBe(true)
  expect(save(roll, { repeat: true })).toBe(false)
  const dialog = document.createElement('dialog')
  dialog.open = true
  document.body.append(dialog)
  expect(save(roll)).toBe(true)
  dialog.remove()
  expect(command.mock.calls.some(([req]) => req.op === 'save')).toBe(false)
  expect(save(roll)).toBe(false)
  await vi.waitFor(() => expect(kept.open().tracks[0]!.notes).toMatchObject([
    { tick: 0, pitch: 62, velocity: 90, duration: 240 }, { tick: 480, pitch: 64, velocity: 70, duration: 480 },
  ]))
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
  field('editTools').querySelector<HTMLButtonElement>('[data-edit=hold]')!.click()
  await press('undo', 'undo', 'save')
  await press('redo', 'redo', 'save')
  expect(kept.open().tracks[0]!.notes).toEqual([
    expect.objectContaining({ tick: 0, duration: 480, velocity: 90 }), expect.objectContaining({ tick: 960, duration: 240, velocity: 120 })])
})

it('changes between versions of a bar while it plays, and keeps them through a save and another page', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60), track(1, 'Keys', 72)], { ppq: 480 })), drafts = new Map<string, unknown>()
  const page = async () => {
    const opened = await studio(kept.open(), 'Bass', kept.reply, drafts)
    return { ...opened, take: (name: string) => opened.host.querySelector<HTMLButtonElement>('[data-take=' + name + ']')! }
  }
  const { host, field, heard, asked, take } = await page(), { pointer, roll } = notesOf(field)
  const swap = (key: string) => roll.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  const tool = <T extends HTMLElement>(name: string) => host.querySelector<T>('[data-tool=' + name + ']')!
  tool<HTMLInputElement>('from').value = '1'
  tool<HTMLInputElement>('until').value = ''
  tool<HTMLFormElement>('chooseBars').requestSubmit()
  swap('b')
  expect(take('B').getAttribute('aria-pressed')).toBe('true')
  expect(document.activeElement).toBe(roll)
  expect(asked).toHaveLength(0)
  field('play').click()
  await vi.waitFor(() => expect(heard).toEqual([[60, 72]]))
  pointer('pointerdown', 68, 150)
  pointer('pointermove', 68, 130)
  pointer('pointerup', 68, 130)
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([62, 72]))
  swap('a')
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 72]))
  // The player is not started over, so it stays on the beat.
  expect(asked.at(-1)!.how).toBe('change')
  take('B').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([62, 72]))
  // Listening left nothing to undo but the edit itself, and that is still an edit of B.
  field('undo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 72]))
  expect(take('B').getAttribute('aria-pressed')).toBe('true')
  field('redo').click()

  take('C').click()
  pointer('pointerdown', 68, 130)
  pointer('pointerup', 68, 130)
  field('delete').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([72]))
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[], [[0, 72]]]))
  await vi.waitFor(() => expect(field('saved').textContent).toBe('저장됨'))
  close?.()
  host.remove()

  const later = await page()
  expect(later.take('C').getAttribute('aria-pressed')).toBe('true')
  // Nothing plays yet, so a version starts the song.
  later.take('B').click()
  await vi.waitFor(() => expect(later.heard.at(-1)).toEqual([62, 72]))
  later.take('A').click()
  await vi.waitFor(() => expect(later.heard.at(-1)).toEqual([60, 72]))
  later.host.querySelector<HTMLButtonElement>('[data-t=end]')!.click()
  expect(later.field('takes').hidden).toBe(true)
  later.field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[0, 60]], [[0, 72]]]))
})

it('goes on comparing when a save from elsewhere leaves the bars alone, and ends once they are changed there', async () => {
  const [name, ...rest] = track(1, 'Keys', 72), later = rest.map(event => ({ ...event, tick: event.tick + 1920 }))
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60), [name, ...later]], { ppq: 480 }))
  const { host, field, announce } = await studio(kept.open(), 'Bass', kept.reply), { pointer } = notesOf(field)
  const take = (name: string) => host.querySelector<HTMLButtonElement>('[data-take=' + name + ']')!
  const keeperSays = (index: number, pitch: number) => {
    kept.save([{ kind: 'change', id: kept.open().tracks[index]!.notes[0]!.id, pitch }])
    announce()
  }
  pointer('pointerdown', 68, 150)
  pointer('pointerup', 68, 150)
  host.querySelector<HTMLButtonElement>('[data-edit=toBars]')!.click()
  host.querySelector<HTMLButtonElement>('[data-edit=compare]')!.click()
  take('B').click()
  field('undo').click()
  keeperSays(1, 74)
  await vi.waitFor(() => expect(field('message').textContent).toContain(': Keys.'))
  expect(field('takes').hidden).toBe(false)
  keeperSays(0, 64)
  await vi.waitFor(() => expect(field('message').textContent).toContain('비교를 끝냈습니다'))
  expect(field('takes').hidden).toBe(true)
  expect(kept.notes()).toEqual([[[0, 64]], [[1920, 74]]])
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

it('puts the second try of a Keeper in place of the first, which was undone', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 }))
  const { field, heard, announce } = await studio(kept.open(), 'Bass', kept.reply)
  const write = (...pitches: number[]) => {
    kept.save([...kept.open().tracks[0]!.notes.map(({ id }) => ({ kind: 'remove', id })),
      ...pitches.map((pitch, index) => ({ kind: 'insert', id: 'new:keeper' + pitch, track: 0, channel: 0, tick: index * 480, duration: 240, pitch, velocity: 90 }))])
    announce()
  }
  field('tick').value = '4'
  field('insert').click()
  field('play').click()
  write(40, 43)
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([40, 43, 60]))
  field('undo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 60]))
  write(33, 36)
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([33, 36, 60]))
  field('save').click()
  await vi.waitFor(() => expect(kept.notes()).toEqual([[[0, 33], [480, 36], [1920, 60]]]))
})

it('brings in all that was saved once the edit that it waits for is undone', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60), track(1, 'Keys', 72)], { ppq: 480 }))
  const { field, heard, announce } = await studio(kept.open(), 'Bass', kept.reply)
  const { roll, pointer } = notesOf(field)
  field('play').click()
  pointer('pointerdown', 68, 150)
  pointer('pointerup', 68, 150)
  roll.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowUp', bubbles: true }))
  const [bass, keys] = kept.open().tracks.map(({ notes }) => notes[0]!.id)
  kept.save([{ kind: 'change', id: keys!, pitch: 76 }])
  announce()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([61, 76]))
  // The Keeper puts another note in place of the one that was raised here.
  kept.save([{ kind: 'remove', id: bass! }, { kind: 'insert', id: 'new:keeper', track: 0, channel: 0, tick: 0, duration: 240, pitch: 64, velocity: 90 }])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  // The way back to the edit leads past what came in after it.
  field('undo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([61, 72]))
  expect(field('message').textContent).toContain('합치지 못했습니다')
  field('undo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([64, 76]))
  expect(field('saved').textContent).toBe('저장됨')
})

it('leads back to all that is saved when a redo passes the edit that a save did not go together with', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60), track(1, 'Keys', 72)], { ppq: 480 }))
  const { field, heard, announce } = await studio(kept.open(), 'Bass', kept.reply)
  const { roll, pointer } = notesOf(field), [bass, keys] = kept.open().tracks.map(({ notes }) => notes[0]!.id)
  field('play').click()
  pointer('pointerdown', 68, 150)
  pointer('pointerup', 68, 150)
  for (const key of ['ArrowUp', 'ArrowDown']) roll.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true }))
  kept.save([{ kind: 'change', id: keys!, pitch: 76 }])
  announce()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 76]))
  field('undo').click()
  field('undo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([61, 72]))
  // The Keeper puts another note in place of the one that is raised here.
  kept.save([{ kind: 'remove', id: bass! }, { kind: 'insert', id: 'new:keeper', track: 0, channel: 0, tick: 0, duration: 240, pitch: 64, velocity: 90 }])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  field('undo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([64, 72]))
  for (const sounds of [[61, 72], [64, 72], [64, 76]]) {
    field('redo').click()
    await vi.waitFor(() => expect(heard.at(-1)).toEqual(sounds))
  }
  expect(field('saved').textContent).toBe('저장됨')
})

it('puts a new source file in only once the edits here are undone', async () => {
  const songOf = (pitch: number, revision: string) => ({ ...savedSong(midiSourceFromTracks([track(0, 'Bass', pitch)], { ppq: 480 })).open(), revision, source: { name: 'song.mid', data: btoa(revision) } })
  let file = songOf(60, 'r1')
  const { field, heard, announce } = await studio(file, 'Bass', ({ op }) => ['open', 'revision'].includes(op) ? file : undefined)
  field('play').click()
  field('tick').value = '1'
  field('insert').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 60]))
  file = songOf(65, 'r2')
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  field('undo').click()
  await vi.waitFor(() => expect(field('message').textContent).toContain('원본 파일이 바뀌어'))
  expect([field('undo').disabled, field('redo').disabled, field('saved').textContent]).toEqual([true, true, '저장됨'])
  field('play').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([65]))
})

it('does not call it saved when a save here meets a new source file', async () => {
  const songOf = (pitch: number, revision: string, data: string) => ({ ...savedSong(midiSourceFromTracks([track(0, 'Bass', pitch)], { ppq: 480 })).open(), revision, source: { name: 'song.mid', data: btoa(data) } })
  let file = songOf(60, 'r1', 'one')
  const { field, announce } = await studio(file, 'Bass', ({ op }) => {
    if (op === 'save') throw conflict()
    return ['open', 'revision'].includes(op) ? file : undefined
  })
  file = songOf(65, 'r2', 'one')
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain(': Bass.'))
  field('undo').click()
  // The new file holds what the page shows.
  file = songOf(60, 'r3', 'two')
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toContain('원본 파일이 바뀌어'))
  expect(field('undo').disabled).toBe(true)
})

const lead = { id: 'lead', name: 'Lead', channel: 1, program: 80, notes: [{ id: 'high', tick: 0, duration: 240, pitch: 84, velocity: 90 }] }
const pads = { ...lead, id: 'pads', name: 'Pads', channel: 0 }
/** A phrase file, which has parts and no tracks. */
const savedPhrase = (...parts: Notes[]) => savedSong(midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 }), parts, { id: 'native-riff', kind: 'phrase' })
const trackNames = (host: HTMLElement) => [...host.querySelectorAll('.ms-track-row button[title*="MIDI Ch"]')].map(row => row.textContent)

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
  const kept = savedPhrase(pads)
  const { host, field, announce } = await studio(kept.open(), 'Pads', kept.reply)
  field('instrument').value = 'bass'
  field('addTrack').click()
  kept.save([], undefined, [pads, lead])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  expect(trackNames(host)).toEqual(['Pads', 'Bass'])
  // Once the part added here is gone, the other one comes in.
  field('undo').click()
  expect(trackNames(host)).toEqual(['Pads', 'Lead'])
  expect(field('saved').textContent).toBe('저장됨')
})

it('waits no more for a save that was taken back in the file', async () => {
  const kept = savedPhrase(pads)
  const { host, field, announce } = await studio(kept.open(), 'Pads', kept.reply)
  const saveAndTakeBack = async () => {
    kept.save([], undefined, [pads, lead])
    announce()
    await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
    kept.save([], undefined, [pads])
  }
  field('instrument').value = 'bass'
  field('addTrack').click()
  await saveAndTakeBack()
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toBe(''))
  field('undo').click()
  expect(trackNames(host)).toEqual(['Pads'])
  // The page saves before it hears of it.
  field('redo').click()
  await saveAndTakeBack()
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toBe('저장했습니다.'))
  field('undo').click()
  expect(trackNames(host)).toEqual(['Pads'])
})

it('goes on waiting for a save that an earlier question to the host did not know of', async () => {
  const kept = savedPhrase(pads)
  let late: Promise<unknown> | undefined, answer = () => {}
  const { host, field, announce } = await studio(kept.open(), 'Pads', request => request.op === 'revision' && late || kept.reply(request))
  field('instrument').value = 'bass'
  field('addTrack').click()
  kept.save([], undefined, [pads, { ...lead, name: 'First try' }])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  // The first try was taken back when the page asked, and there is a second one when the answer comes.
  kept.save([], undefined, [pads])
  const earlier = kept.reply({ op: 'revision' })
  late = new Promise(resolve => { answer = () => resolve(earlier) })
  announce()
  kept.save([], undefined, [pads, lead])
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  late = undefined
  answer()
  await new Promise(resolve => setTimeout(resolve))
  expect(field('message').textContent).toContain('합치지 못했습니다')
  field('undo').click()
  expect(trackNames(host)).toEqual(['Pads', 'Lead'])
})

it('waits no more for a save that is taken back while the page reads it', async () => {
  const kept = savedPhrase(pads)
  let between: (() => void) | undefined, isAway = false
  const { host, field, announce } = await studio(kept.open(), 'Pads', request => {
    if (isAway) throw new Error('The host is away')
    if (request.op === 'open') between?.()
    return kept.reply(request)
  })
  field('instrument').value = 'bass'
  field('addTrack').click()
  const softer = { ...pads, level: 70 }
  kept.save([], undefined, [softer])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain(': Pads.'))
  kept.save([], undefined, [softer, lead])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  // The Keeper's first save is undone too. Its next one is gone again before the page has read it,
  // and what the page asks after that has no answer.
  field('undo').click()
  kept.save([], undefined, [softer, { ...lead, level: 80 }])
  between = () => { kept.save([], undefined, [softer]); isAway = true }
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toBe(''))
  expect(trackNames(host)).toEqual(['Pads', 'Bass'])
  ;[...host.querySelectorAll<HTMLButtonElement>('.ms-track-row button')].find(row => row.textContent === 'Pads')!.click()
  expect(field('level').value).toBe('100')
})

it('says again that a save waits once the host answers again', async () => {
  const kept = savedPhrase(pads)
  let isAway = false
  const { field, announce } = await studio(kept.open(), 'Pads', request => {
    if (isAway) throw new Error('The host is away')
    return kept.reply(request)
  })
  const says = (text: string) => vi.waitFor(() => expect(field('message').textContent).toContain(text))
  field('addTrack').click()
  kept.save([], undefined, [pads, lead])
  for (const [away, text] of [[false, '합치지 못했습니다'], [true, '확인하지 못했습니다'], [false, '합치지 못했습니다']] as const) {
    isAway = away
    announce()
    await says(text)
  }
  // An edit does not take that away.
  field('level').value = '70'
  field('level').dispatchEvent(new Event('change'))
  expect(field('message').textContent).toContain('합치지 못했습니다')
})

it('brings no save in that another one has replaced, although the page cannot read that yet', async () => {
  const kept = savedPhrase(pads)
  let leaves = false, isAway = false
  const { host, field, announce } = await studio(kept.open(), 'Pads', request => {
    if (isAway) throw new Error('The host is away')
    isAway = leaves
    return kept.reply(request)
  })
  const says = (text: string) => vi.waitFor(() => expect(field('message').textContent).toContain(text))
  field('instrument').value = 'bass'
  field('addTrack').click()
  field('level').value = '70'
  field('level').dispatchEvent(new Event('change'))
  kept.save([], undefined, [pads, { ...lead, name: 'First try' }])
  announce()
  await says('합치지 못했습니다')
  // The host tells of the next one and is away then. The first try is as much in the way after an undo.
  leaves = true
  kept.save([], undefined, [pads, lead])
  announce()
  field('undo').click()
  await says('확인하지 못했습니다')
  field('undo').click()
  expect(trackNames(host)).toEqual(['Pads'])
  await says('확인하지 못했습니다')
  // Each step asks for it again.
  leaves = isAway = false
  field('redo').click()
  field('undo').click()
  await vi.waitFor(() => expect(trackNames(host)).toEqual(['Pads', 'Lead']))
})

it('reads a save again for an undo that came while the host did not answer', async () => {
  const kept = savedPhrase(pads)
  let late: Promise<unknown> | undefined, fail = () => {}
  const { host, field, announce, command } = await studio(kept.open(), 'Pads', request => request.op === 'open' && late || kept.reply(request))
  field('instrument').value = 'bass'
  field('addTrack').click()
  kept.save([], undefined, [pads, { ...lead, name: 'First try' }])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  const openings = () => command.mock.calls.filter(([{ op }]) => op === 'open').length, earlier = openings()
  late = new Promise((_, reject) => { fail = () => reject(new Error('The host is away')) })
  kept.save([], undefined, [pads, lead])
  announce()
  await vi.waitFor(() => expect(openings()).toBe(earlier + 1))
  // Whether the next one goes together with an edit is not known yet.
  field('level').value = '70'
  field('level').dispatchEvent(new Event('change'))
  expect(field('message').textContent).toBe('다른 곳에서 이 곡을 저장했는데 아직 불러오지 못했습니다.')
  field('undo').click()
  field('undo').click()
  late = undefined
  fail()
  await vi.waitFor(() => expect(trackNames(host)).toEqual(['Pads', 'Lead']))
  expect(field('message').textContent).toContain('불러왔습니다: Lead.')
})

it('says no more that a save is not read yet once that is taken back in the file', async () => {
  const kept = savedPhrase(pads)
  let isAway = false
  const { field, announce } = await studio(kept.open(), 'Pads', request => {
    if (isAway && request.op === 'open') throw new Error('The host is away')
    return kept.reply(request)
  })
  const says = (text: string) => vi.waitFor(() => expect(field('message').textContent).toContain(text))
  field('instrument').value = 'bass'
  field('addTrack').click()
  for (const [away, name, text] of [[false, 'First try', '합치지 못했습니다'], [true, 'Lead', '확인하지 못했습니다']] as const) {
    isAway = away
    kept.save([], undefined, [pads, { ...lead, name }])
    announce()
    await says(text)
  }
  field('level').value = '70'
  field('level').dispatchEvent(new Event('change'))
  expect(field('message').textContent).toContain('아직 불러오지 못했습니다')
  kept.save([], undefined, [pads])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toBe(''))
})

it('leaves the song alone when a save here met one that is taken back since', async () => {
  const kept = savedPhrase(pads)
  const { host, field } = await studio(kept.open(), 'Pads', request => {
    if (request.op === 'open') kept.save([], undefined, [pads])
    return kept.reply(request)
  })
  const saveSays = async (text: string) => {
    field('save').click()
    await vi.waitFor(() => expect(field('message').textContent).toContain(text))
  }
  field('instrument').value = 'bass'
  field('addTrack').click()
  kept.save([], undefined, [pads, { ...lead, channel: 2 }])
  await saveSays('하던 일을 마치지 못했습니다')
  expect(trackNames(host)).toEqual(['Pads', 'Bass'])
  await saveSays('저장했습니다.')
})

it('engraves only the restored part and profile, falling back when the saved track is gone', async () => {
  const drafts = new Map<string, unknown>()
  const tracks = [track(0, 'Bass', 60), track(1, 'Keys', 72)]
  const engraved: [number, string][] = []
  const open = async (selected: string) => {
    engraved.length = 0
    const midi = midiSourceFromTracks(tracks, { ppq: 480 })
    const song = { id: 'parts', title: 'Parts', kind: 'gp', source: { name: 'parts.gp', data: 'AA==' },
      revision: 'r' + tracks.length, parts: [], midi, ...describePerformance({ kind: 'gp' }, midi) }
    return studio(song, selected, undefined, drafts, {
      score: () => ({ tracks, stylesheet: {} }),
      drawScore(host, _score, index, profile) {
        engraved.push([index, profile])
        host.replaceChildren()
        return new Map()
      },
    })
  }
  const leave = (host: HTMLElement) => { close?.(); close = undefined; host.remove() }
  const first = await open('Bass')
  first.host.querySelectorAll<HTMLButtonElement>('.ms-track-info button[aria-current]')[1]!.click()
  expect(first.field('trackName').textContent).toBe('Keys')
  const slash = first.field('profile').querySelector<HTMLOptionElement>('option[value=slash]')!
  first.field('scoreView').click()
  expect(slash.disabled).toBe(false)
  first.field('profile').value = 'slash'
  first.field('profile').dispatchEvent(new Event('change'))
  first.field('sourceView').click()
  expect(slash.disabled).toBe(true)
  expect(first.field('profile').value).toBe('score-tab')
  expect(first.field('scoreView').getAttribute('aria-pressed')).toBe('false')
  expect(first.field('sourceView').getAttribute('aria-pressed')).toBe('true')
  expect(first.field('trackName').textContent).toBe('Keys')
  first.field('profile').value = 'tab'
  first.field('profile').dispatchEvent(new Event('change'))
  leave(first.host)

  const second = await open('Keys')
  expect(engraved).toEqual([[1, 'tab']])
  second.field('rollView').click()
  expect(second.field('rollView').getAttribute('aria-pressed')).toBe('true')
  expect(second.field('score').hidden).toBe(true)
  expect(second.field('profile').hidden).toBe(true)
  leave(second.host)

  const roll = await open('Keys')
  expect(roll.field('roll').hidden).toBe(false)
  expect(engraved).toEqual([])
  const { pointer } = notesOf(roll.field)
  roll.field('loop').click()
  pointer('pointermove', 450, 105)
  expect(roll.field('pitch').readOnly).toBe(true)
  expect(roll.host.querySelector('.ms-roll-mode')?.textContent).toBe('읽기 전용')
  expect(roll.host.querySelector('.ms-roll-hint')?.textContent).toContain('새 파트')
  pointer('pointerleave', 450, -1)
  expect(roll.host.querySelector('.ms-roll-time')?.textContent).toBe('B 2마디 1박')
  roll.field('loop').click()
  roll.field('sourceView').click()
  expect(engraved).toEqual([[1, 'tab']])
  leave(roll.host)

  tracks.pop()
  await open('Bass')
  expect(engraved).toEqual([[0, 'tab']])
})

it('opens the roll where the original score was paused, and the next song at its own beginning', async () => {
  const project = (id: string) => {
    const midi = midiSourceFromTracks([[...track(0, id, 60).slice(0, -1),
      { tick: 19 * 1920, kind: 'channel', bytes: [0x90, 60, 90] },
      { tick: 20 * 1920, kind: 'channel', bytes: [0x80, 60, 0] },
      { tick: 20 * 1920, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
    return { id, title: id, kind: 'gp', revision: 'r1', parts: [], midi, ...describePerformance({ kind: 'gp' }, midi),
      source: { name: id + '.gp', data: 'AA==' } }
  }
  const songs = [project('Bass'), project('Keys')]
  const { field, moveTo, listener } = await studio(songs[0]!, 'Bass', request => {
    if (request.op === 'list') return { projects: songs }
    return request.op === 'open' && 'id' in request ? songs.find(song => song.id === request.id) : undefined
  }, undefined, { score: () => ({ tracks: [{}], stylesheet: {} }), drawScore: () => new Map() })
  const { pointer } = notesOf(field)
  field('snap').value = '16'
  field('feel').value = 'straight'
  field('snap').dispatchEvent(new Event('change'))
  // A loop that is pulled from the left edge of the ruler begins where the page does.
  const firstOnRoll = () => {
    field('rollView').click()
    pointer('pointerdown', 64, 12)
    pointer('pointermove', 464, 12)
    pointer('pointerup', 464, 12)
    return field('loopA').valueAsNumber
  }
  expect(field('sourceView').getAttribute('aria-pressed')).toBe('true')
  field('play').click()
  listener.began()
  moveTo(12 * 1920)
  field('play').click()
  expect(firstOnRoll()).toBe(48)
  field('library').value = 'Keys'
  field('library').dispatchEvent(new Event('change'))
  await vi.waitFor(() => expect(field('trackName').textContent).toBe('Keys'))
  expect(field('sourceView').getAttribute('aria-pressed')).toBe('true')
  expect(firstOnRoll()).toBe(0)
  // Opened from a later page, the original score goes back to its beginning when it is stopped.
  field('next').click()
  field('sourceView').click()
  field('play').click()
  listener.began()
  moveTo(12 * 1920)
  field('stop').click()
  expect(firstOnRoll()).toBe(0)
})

it('returns to the previous GP without a second read and rejects an outdated or unreadable copy', async () => {
  const project = (id: string, data: string, revision = 'r1') => {
    const midi = midiSourceFromTracks([track(0, id, 60)], { ppq: 480 })
    return { id, title: id, kind: 'gp', revision, parts: [], midi, ...describePerformance({ kind: 'gp' }, midi),
      source: { name: id + '.ptb', data: 'AA==' }, gpSource: { name: id + '.gp', data } }
  }
  const bass = project('Bass', 'AQ=='), keys = project('Keys', 'Ag=='), lead = project('Lead', 'Aw==')
  const library = new Map<string, typeof bass>([bass, keys, lead].map(song => [song.id, song]))
  const read = vi.fn((bytes: Uint8Array) => {
    if (!bytes[0]) throw new Error('Invalid GP')
    return { tracks: [{}], stylesheet: {}, note: bytes[0], backingTrack: bytes[0] === 3 ? {} : null }
  })
  let shown: unknown
  const { field } = await studio(bass, 'Bass', request => {
    if (request.op === 'list') return { projects: [...library.values()] }
    if (request.op === 'open' && 'id' in request && typeof request.id === 'string') return library.get(request.id)
    return undefined
  }, undefined, {
    score: read,
    drawScore(host, original) {
      shown = original
      host.replaceChildren(document.createElementNS('http://www.w3.org/2000/svg', 'svg'))
      return new Map()
    },
  })
  const choose = async (id: string, note: number | null) => {
    shown = undefined
    field('library').value = id
    field('library').dispatchEvent(new Event('change'))
    await vi.waitFor(() => expect(field('trackName').textContent).toBe(id))
    if (note === null) expect(shown).toBeUndefined()
    else expect(shown).toMatchObject({ note })
    return shown
  }
  const first = shown
  expect(first).toMatchObject({ note: 1 })
  const second = await choose('Keys', 2)
  expect(await choose('Bass', 1)).toBe(first)
  expect(await choose('Keys', 2)).toBe(second)
  expect(read).toHaveBeenCalledTimes(2)
  // Same PowerTab source, same revision, different GP copy.
  library.set('Bass', project('Bass', 'BA=='))
  const changed = await choose('Bass', 4)
  await choose('Keys', 2)
  library.set('Bass', project('Bass', 'BA==', 'r2'))
  expect(await choose('Bass', 4)).not.toBe(changed)
  // The third project displaces Keys. Its embedded backing is not kept.
  const withAudio = await choose('Lead', 3)
  expect(await choose('Keys', 2)).not.toBe(second)
  expect(await choose('Lead', 3)).not.toBe(withAudio)
  library.set('Keys', project('Keys', 'AA=='))
  await choose('Keys', null)
  expect(field('score').hasChildNodes()).toBe(false)
  expect(field('sourceView').hidden).toBe(true)
})

it('goes on waiting for a save after an export was refused and the page was closed', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60), track(1, 'Keys', 72)], { ppq: 480 })), drafts = new Map<string, unknown>()
  const reply: typeof kept.reply = request => {
    if (request.op === 'export' && request.revision !== kept.open().revision) throw conflict()
    return kept.reply(request)
  }
  const before = await studio(kept.open(), 'Bass', reply, drafts)
  before.field('tick').value = '2'
  before.field('insert').click()
  kept.save([{ kind: 'change', id: kept.open().tracks[1]!.notes[0]!.id, pitch: 76 }])
  before.announce()
  await vi.waitFor(() => expect(before.field('message').textContent).toContain(': Keys.'))
  kept.save([{ kind: 'insert', id: 'new:keeper', track: 0, channel: 0, tick: 960, duration: 240, pitch: 60, velocity: 90 }])
  before.announce()
  await vi.waitFor(() => expect(before.field('message').textContent).toContain('합치지 못했습니다'))
  // The way back to the note that is in the way leads past the change of the keys.
  before.field('undo').click()
  const openings = () => before.command.mock.calls.filter(([{ op }]) => op === 'open').length, earlier = openings()
  before.field('export').click()
  await vi.waitFor(() => expect(openings()).toBe(earlier + 1))
  close?.()
  before.host.remove()

  const { field, heard } = await studio(kept.open(), 'Bass', reply, drafts)
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  field('undo').click()
  expect(field('saved').textContent).toBe('저장됨')
  field('play').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 76, 60]))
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

  // Without the one on its key the save comes in, under the first.
  field('undo').click()
  expect(field('message').textContent).toContain('합치지 못했습니다')
  field('undo').click()
  await vi.waitFor(() => expect(heard.at(-1)).toEqual([60, 67, 60, 60]))
  expect(field('message').textContent).toContain('불러왔습니다: Bass.')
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
  // The next one comes in, and does not take that back.
  kept.save([{ kind: 'insert', id: 'new:other', track: 0, channel: 0, tick: 0, duration: 240, pitch: 67, velocity: 90 }])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('불러왔습니다: Bass.'))
  expect(field('message').textContent).toContain('다른 곳에서 저장한 변경을 뺐습니다')
  // One that could not come in is told of for as long as it waits.
  for (const beat of ['6', '8']) {
    field('tick').value = beat
    field('insert').click()
  }
  kept.save([{ kind: 'insert', id: 'new:keeper2880', track: 0, channel: 0, tick: 2880, duration: 240, pitch: 60, velocity: 90 }])
  announce()
  await vi.waitFor(() => expect(field('message').textContent).toContain('합치지 못했습니다'))
  field('undo').click()
  expect(field('message').textContent).toContain('합치지 못했습니다')
  expect(field('message').textContent).toContain('다른 곳에서 저장한 변경을 뺐습니다')
})

const recording = (revision: string, gainDb: number) => ({ id: 'take', title: 'Take', kind: 'audio', revision, source: { name: 'take.wav' },
  audio: { sampleRate: 8000, channels: 1, frames: 2, peaks: [[0, 0]], edit: { startFrame: 0, endFrame: 2, gainDb, fadeInFrames: 0, fadeOutFrames: 0 } } })

it('releases the original and its cursor when switching from a score to a recording', async () => {
  const tracks = [track(0, 'Bass', 60), track(1, 'Keys', 72)]
  const midi = midiSourceFromTracks(tracks, { ppq: 480 })
  const song = { id: 'parts', title: 'Parts', kind: 'gp', source: { name: 'parts.gp', data: 'AA==' },
    revision: 'r1', parts: [], midi, ...describePerformance({ kind: 'gp' }, midi) }
  const audio = recording('r1', 0)
  const { host, field } = await studio(song, 'Bass', request => {
    if (request.op === 'list') return { projects: [song, audio] }
    if (request.op === 'open' && 'id' in request && request.id === audio.id) return audio
    return undefined
  }, undefined, {
    score: () => ({ tracks, stylesheet: {} }),
    drawScore(host, _score, index) {
      host.replaceChildren(document.createTextNode(String(index)))
      return new Map()
    },
  })
  host.querySelectorAll<HTMLButtonElement>('.ms-track-info button[aria-current]')[1]!.click()
  expect(field('score').textContent).toBe('1')
  expect(field('score').querySelector('.ms-bar-highlight')).not.toBeNull()
  field('library').value = audio.id
  field('library').dispatchEvent(new Event('change'))
  await vi.waitFor(() => expect(field('audio').hidden).toBe(false))
  expect(field('score').hasChildNodes()).toBe(false)
})

it('leaves the comparison of a song behind when a recording is opened', async () => {
  const kept = savedSong(midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 })), audio = recording('r1', 0)
  const drafts = new Map<string, unknown>()
  const { host, field } = await studio(kept.open(), 'Bass', request => {
    if (request.op === 'list') return { projects: [kept.open(), audio] }
    return request.op === 'open' && 'id' in request && request.id === audio.id ? audio : kept.reply(request)
  }, drafts), { pointer } = notesOf(field)
  pointer('pointerdown', 68, 150)
  pointer('pointerup', 68, 150)
  host.querySelector<HTMLButtonElement>('[data-edit=toBars]')!.click()
  host.querySelector<HTMLButtonElement>('[data-edit=compare]')!.click()
  const show = async (id: string) => {
    field('library').value = id
    field('library').dispatchEvent(new Event('change'))
    await vi.waitFor(() => expect(field('audio').hidden).toBe(id !== audio.id))
  }
  await show(audio.id)
  // B belongs to the page again.
  const key = new KeyboardEvent('keydown', { key: 'b', code: 'KeyB', bubbles: true, cancelable: true })
  document.body.dispatchEvent(key)
  expect(key.defaultPrevented).toBe(false)
  await show('song')
  expect(drafts.get(audio.id)).not.toHaveProperty('takes')
  expect(host.querySelector('[data-take=A]')!.getAttribute('aria-pressed')).toBe('true')
  expect(field('takes').hidden).toBe(false)
})

it('takes in a recording that was changed elsewhere once the edit here is undone, and brings that back', async () => {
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

it('starts where the page stands, and over again where nothing is left to play', async () => {
  const midi = midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 })
  const { field, asked } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  const goTo = (tick: string) => {
    field('seek').value = tick
    field('seek').dispatchEvent(new Event('input'))
  }
  goTo('1920')
  field('play').click()
  await vi.waitFor(() => expect(field('play').textContent).toBe('일시정지'))
  const last = () => asked.at(-1)
  expect(last()).toMatchObject({ how: 'play', tick: 0 })
  goTo('1920')
  expect(last()).toMatchObject({ how: 'move', tick: 1919 })

  field('play').click()
  expect(field('play').textContent).toBe('재생')
  field('loopA').value = '1'
  field('loopB').value = '2'
  field('loop').click()
  goTo('1200')
  field('play').click()
  await vi.waitFor(() => expect(field('play').textContent).toBe('일시정지'))
  expect(last()).toMatchObject({ how: 'play', tick: 480 })
  // Before the range that repeats.
  goTo('0')
  expect(last()).toMatchObject({ how: 'move', tick: 480 })

  // After the range in the pause, which is then taken off.
  field('play').click()
  goTo('1200')
  field('loop').click()
  field('play').click()
  expect(last()).toMatchObject({ how: 'play', tick: 1200 })

  field('stop').click()
  field('play').click()
  expect(last()).toMatchObject({ how: 'play', tick: 0 })
  goTo('1920')
  expect(last()).toMatchObject({ how: 'move', tick: 1919 })
})

it('leaves the seek bar alone for less than a pixel, and shows the exact place once paused', async () => {
  const midi = midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 })
  const { field, heard, moveTo } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  field('play').click()
  await vi.waitFor(() => expect(heard).toEqual([[60]]))
  moveTo(480)
  moveTo(481)
  expect(field('seek').value).toBe('480')
  field('play').click()
  expect(field('seek').value).toBe('481')
})

it('lets a key move the seek bar on from the place that sounds, not from the last pixel', async () => {
  const midi = midiSourceFromTracks([track(0, 'Bass', 60)], { ppq: 480 })
  const { field, heard, moveTo } = await studio({ id: 'song', title: 'Song', revision: 'r1', kind: 'midi', source: null, parts: [], midi,
    ...describePerformance({ kind: 'midi' }, midi) }, 'Bass')
  field('play').click()
  await vi.waitFor(() => expect(heard).toEqual([[60]]))
  moveTo(480)
  moveTo(482)
  expect(field('seek').value).toBe('480')
  // The browser adds its step to the value once the page has seen the key.
  field('seek').dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true }))
  expect(field('seek').value).toBe('482')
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
