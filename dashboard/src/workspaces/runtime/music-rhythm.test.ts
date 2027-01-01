import { afterEach, beforeEach, expect, it, vi } from 'vitest'
// @ts-expect-error The Music Studio add-on ships as browser ES modules.
import { mountStudio } from '../../../../tools/alphatex/studio-web/studio.mjs'
// @ts-expect-error The panel is shipped in the same browser add-on.
import { arrangementPanel } from '../../../../tools/alphatex/studio-web/arrangement-panel.mjs'
// @ts-expect-error The synthetic Cubase project writer is a plain ES module.
import { cubaseProject, uint, wave } from '../../../../tools/alphatex/test/cubase-fixture.mjs'

const source = {
  id: 'riff', title: 'Riff', revision: 'r1', kind: 'midi', ppq: 480, ticks: 1920,
  tempos: [{ tick: 0, bpm: 120 }], meters: [{ tick: 0, numerator: 4, denominator: 4 }],
  parts: [],
  tracks: [{ id: 'track', index: 0, name: 'Bass', channel: 2, muted: true, ports: [{ tick: 0, port: 3 }], notes: [
    { id: 'a', channel: 2, port: 3, pitch: 60, tick: 0, duration: 160, velocity: 85 },
    { id: 'b', channel: 2, port: 3, pitch: 60, tick: 320, duration: 160, velocity: 63 },
  ] }],
}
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

type Song = Omit<typeof source, 'parts'> & { parts: { id: string; name: string; channel: number; notes: typeof source.tracks[number]['notes'] }[] }

async function editor(song: Song = source, recordDiagnostic?: (event: string, outcome: string, reason: string) => Promise<void>, arrangements?: object,
  reply?: (req: { op: string }) => unknown, keeperAccess?: { list(): Promise<{ items: string[]; next_offset: null }> }) {
  const host = document.createElement('main')
  document.body.append(host)
  const command = vi.fn(async (req: { op: string }) => reply?.(req) ?? (req.op === 'list' ? { projects: [song] } : song))
  close = mountStudio(host, { command, recordDiagnostic, arrangements, keeperAccess, signal: new AbortController().signal, project: song.id,
    remember() {}, recall() {}, createPlayer: () => ({ play() {}, change() {}, move() {}, stop() {}, close() {} }) })
  const field = (id: string) => host.querySelector<HTMLInputElement>('[data-el=' + id + ']')!
  await vi.waitFor(() => expect(field('trackName').textContent).toBe('Bass'))
  const select = (id: string, value: string) => {
    field(id).value = value
    field(id).dispatchEvent(new Event('change'))
  }
  select('zoom', '4')
  const roll = field('roll').querySelector('canvas')!
  // Four 200px beats after the keys; C4 sits twelve rows below the top.
  vi.spyOn(roll, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 862, 333))
  vi.spyOn(roll, 'getContext').mockReturnValue(null)
  Object.defineProperty(roll, 'setPointerCapture', { value() {} })
  const clickNote = (x: number) =>
    roll.dispatchEvent(new PointerEvent('pointerdown', { button: 0, pointerId: 1, clientX: x, clientY: 150 }))
  const key = (value: string, init: KeyboardEventInit = {}) => roll.dispatchEvent(new KeyboardEvent('keydown', { key: value, bubbles: true, ...init }))
  return { command, select, field, clickNote, key, roll }
}

it('ties through an unsaved triplet note, supports undo, and keeps the insertion cursor across rests', async () => {
  const { command, select, field, clickNote, key } = await editor()
  select('snap', '8')
  select('feel', 'triplet')
  clickNote(68)
  key('Enter')
  expect(Number(field('tick').value) * 480).toBe(160)
  key('Enter')
  expect(Number(field('tick').value) * 480).toBe(320)
  clickNote(68)
  key('t')
  expect(Number(field('duration').value) * 480).toBe(320)
  key('t')
  expect(Number(field('duration').value) * 480).toBe(480)
  field('undo').click()
  clickNote(68)
  expect(Number(field('duration').value) * 480).toBe(320)
  field('redo').click()
  clickNote(68)
  key('Enter')
  key('Enter')
  clickNote(273)
  key('r')
  expect(Number(field('tick').value) * 480).toBe(640)
  key('r')
  key('ArrowUp')
  key('Enter')
  expect(Number(field('tick').value) * 480).toBe(960)
  expect(field('pitch').value).toBe('61')
  field('save').click()
  const saved = command.mock.calls.map(([r]) => r).find(r => r.op === 'save')
  const newId = expect.stringMatching(/^new:/)
  expect(saved).toMatchObject({ edits: [
    { kind: 'insert', id: newId, tick: 160, duration: 160, pitch: 60 },
    { kind: 'tie', id: 'a', nextId: newId }, { kind: 'tie', id: 'a', nextId: 'b' },
    { kind: 'insert', tick: 800, duration: 160, pitch: 61, velocity: 85 },
  ] })
})

it('applies both dot modifiers to a selected note and respects the source PPQ and score editing boundary', async () => {
  const track = source.tracks[0]!
  const { clickNote, field, select } = await editor({ ...source, tracks: [{ ...track, notes: [track.notes[0]!] }] })
  select('snap', '8')
  clickNote(68)
  select('feel', 'dotted')
  field('setLength').click()
  expect(Number(field('duration').value) * 480).toBe(360)
  select('feel', 'double-dotted')
  field('setLength').click()
  expect(Number(field('duration').value) * 480).toBe(420)
  close?.()
  const gp = await editor({ ...source, kind: 'gp', ppq: 97 })
  gp.select('snap', '4')
  const feel = gp.field('feel') as unknown as HTMLSelectElement
  expect(feel.querySelector<HTMLOptionElement>('[value=triplet]')?.disabled).toBe(true)
  expect(gp.field('rest').disabled).toBe(true)
  gp.clickNote(68)
  gp.key('r')
  gp.key('Enter')
  expect(gp.field('save').disabled).toBe(true)
})

it('uses the final insertion port when a draft note is moved across a port change before tying', async () => {
  const song = { ...source, tracks: [{ ...source.tracks[0]!,
    ports: [{ tick: 0, port: 0 }, { tick: 320, port: 3 }],
    notes: [{ ...source.tracks[0]!.notes[1]!, tick: 480 }],
  }] }
  const { clickNote, field, select, key, command, roll } = await editor(song)
  select('snap', '8')
  select('feel', 'triplet')
  clickNote(68)
  pointer(roll, 'pointerup', 68, 150)
  field('tick').value = String(320 / 480)
  field('apply').click()
  expect(document.querySelector<HTMLButtonElement>('[data-edit=hold]')!.disabled).toBe(false)
  key('t')
  field('save').click()
  expect(command.mock.calls.map(([r]) => r).find(r => r.op === 'save')).toMatchObject({
    edits: [{ kind: 'insert', tick: 320, duration: 160 }, { kind: 'tie', nextId: 'b' }],
  })
})

it('decimates subpixel meter divisions while painting the transport and entry grid', async () => {
  const { roll, select } = await editor({ ...source, meters: [{ tick: 0, numerator: 1, denominator: 2 ** 127 }] })
  let lines = 0
  const ctx = {
    setTransform() {}, clearRect() {}, fillText() {}, save() {}, beginPath() {}, rect() {}, clip() {}, restore() {},
    fillRect(_x: number, y: number, width: number) {
      if (y === 25 && width === 1 && ++lines > 300) throw new Error('painted more lines than the viewport can resolve')
    },
  }
  vi.mocked(roll.getContext).mockReturnValue(ctx as unknown as CanvasRenderingContext2D)
  select('feel', 'dotted')
  expect(lines).toBeGreaterThan(0)
  expect(lines).toBeLessThan(300)
})

it.each(['keyboard', 'button'])('%s entry advances through contiguous or already sounding notes without changing the draft', async method => {
  const track = source.tracks[0]!
  const { clickNote, field, select, key } = await editor({ ...source, tracks: [{ ...track,
    notes: [track.notes[0]!, { ...track.notes[1]!, tick: 160, duration: 320 }],
  }] })
  select('snap', '8')
  select('feel', 'triplet')
  const enter = () => method === 'keyboard' ? key('Enter') : field('insert').click()
  clickNote(68)
  enter()
  expect(Number(field('tick').value) * 480).toBe(160)
  enter()
  expect(Number(field('tick').value) * 480).toBe(480)
  key('ArrowLeft')
  enter()
  expect(Number(field('tick').value) * 480).toBe(480)
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
})

it('refuses a step reaching into another part on the same MIDI destination and permits numeric chord entry', async () => {
  const sourceTrack = { ...source.tracks[0]!, ports: [], notes: [ { ...source.tracks[0]!.notes[0]!, port: 0, duration: 80 } ] }
  const part = { id: 'overlay', name: 'Overlay', channel: sourceTrack.channel,
    notes: [{ ...sourceTrack.notes[0]!, tick: 240, duration: 120 }] }
  const { field, key, command, select } = await editor({ ...source, tracks: [sourceTrack], parts: [part] })
  select('snap', '8')
  select('feel', 'triplet')
  field('tick').value = '0.25'
  key('Enter')
  expect(field('message').textContent).toContain('겹칩니다')
  expect(field('tick').value).toBe('0.25')
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
  field('tick').value = '0.5'
  field('insert').click()
  expect(Number(field('tick').value) * 480).toBe(360)
  expect(field('save').disabled).toBe(true)
  field('tick').value = '0.25'
  field('pitch').value = '64'
  field('insert').click()
  field('save').click()
  expect(command.mock.calls.map(([r]) => r).find(r => r.op === 'save')).toMatchObject({
    edits: [{ kind: 'insert', tick: 120, duration: 160, pitch: 64 }],
  })
})

it('enters the same pitch at the same tick on different MIDI ports', async () => {
  const track = source.tracks[0]!
  const { field, key, command } = await editor({ ...source, tracks: [{ ...track, notes: [] }],
    parts: [{ id: 'overlay', name: 'Overlay', channel: track.channel, notes: [{ ...track.notes[0]!, port: 0 }] }] })
  key('Enter')
  field('save').click()
  expect(command.mock.calls.map(([r]) => r).find(r => r.op === 'save')).toMatchObject({
    edits: [{ kind: 'insert', tick: 0, pitch: 60 }],
  })
})

it('enters a note on the key of a part that has an instrument, and so a channel, of its own', async () => {
  const track = { ...source.tracks[0]!, notes: [], ports: [] }
  const part = { id: 'overlay', name: 'Overlay', channel: track.channel, program: 33, notes: [{ ...source.tracks[0]!.notes[0]!, port: 0 }] }
  const { field, key, command } = await editor({ ...source, tracks: [track], parts: [part] })
  key('Enter')
  expect(field('message').textContent).toBe('')
  field('save').click()
  expect(savedBy(command)).toMatchObject({ edits: [{ kind: 'insert', tick: 0, pitch: 60 }] })
})

it('pushes an adjacent note for a dotted length and refuses an inspector change or nudge into it', async () => {
  const track = source.tracks[0]!
  const part = { ...track, notes: [
    { ...track.notes[0]!, port: 0, tick: 0, duration: 240 },
    { ...track.notes[1]!, port: 0, tick: 240, duration: 240 },
  ] }
  const { clickNote, field, select, key } = await editor({ ...source, tracks: [], parts: [part] })
  select('snap', '8')
  select('feel', 'dotted')
  clickNote(68)
  field('setLength').click()
  expect(field('duration').value).toBe('0.75')
  key('t')
  expect(field('duration').value).toBe('1.25')
  field('undo').click()
  field('undo').click()
  clickNote(68)
  expect(field('duration').value).toBe('0.5')
  key('ArrowRight')
  expect(field('tick').value).toBe('0')
  field('duration').value = '0.75'
  field('apply').click()
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
  clickNote(68)
  expect(field('duration').value).toBe('0.5')
  field('duration').value = '0.25'
  field('apply').click()
  expect(field('save').disabled).toBe(false)
})

it('preserves an existing imported overlap while editing velocity and shortening its duration', async () => {
  const track = source.tracks[0]!
  const { clickNote, field, command } = await editor({ ...source, tracks: [{ ...track,
    notes: [track.notes[0]!, { ...track.notes[1]!, tick: 80 }],
  }] })
  clickNote(68)
  field('velocity').value = '71'
  field('apply').click()
  field('duration').value = '0.25'
  field('apply').click()
  field('save').click()
  expect(command.mock.calls.map(([r]) => r).find(r => r.op === 'save')).toMatchObject({
    edits: [{ kind: 'change', id: 'a', tick: 0, duration: 120, velocity: 71 }],
  })
})

it('keeps both source attacks when another track shares the tied key and port', async () => {
  const track = source.tracks[0]!
  const { clickNote, field, key } = await editor({ ...source, tracks: [
    { ...track, notes: [track.notes[0]!, { ...track.notes[1]!, tick: 160 }] },
    { ...track, id: 'sibling', index: 1, notes: [{ ...track.notes[0]!, id: 'c', tick: 80 }] },
  ] })
  clickNote(68)
  expect(document.querySelector<HTMLButtonElement>('[data-edit=hold]')!.disabled).toBe(true)
  key('t')
  expect(field('message').textContent).toContain('겹치지')
  expect(Number(field('duration').value) * 480).toBe(160)
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
})

function pointer(target: EventTarget, type: string, x: number, y: number) {
  target.dispatchEvent(new PointerEvent(type, { bubbles: true, button: 0, pointerId: 1, clientX: x, clientY: y }))
}

it('cancels the selection with Escape while leaving the transport loop and text fields alone', async () => {
  const { clickNote, roll, field, key } = await editor()
  field('loop').click()
  clickNote(68)
  pointer(roll, 'pointerup', 68, 150)
  const escape = () => new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true })
  field('velocity').dispatchEvent(escape())
  expect(field('delete').disabled).toBe(false)
  field('rollView').dispatchEvent(escape())
  expect(field('delete').disabled).toBe(true)
  expect(field('loop').getAttribute('aria-pressed')).toBe('true')
  expect(document.querySelector<HTMLElement>('.ms-lane-selection')!.hidden).toBe(true)
  key('Delete')
  expect(field('undo').disabled).toBe(true)
  clickNote(68)
  key('Escape')
  pointer(roll, 'pointerup', 68, 150)
  expect(field('delete').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
})

it('updates the current bar in place and restores editable fields after clearing a mixed selection', async () => {
  const [track] = source.tracks
  if (!track) throw new Error('Missing track')
  const notes = track.notes.map((note, index) => index === 0 ? note : { ...note, duration: 240 })
  const { field, clickNote, roll, key } = await editor({ ...source, tracks: [{ ...track, notes }], ticks: 3840 })
  const tool = (id: string) => field('scoreTools').querySelector<HTMLButtonElement>('[data-tool=' + id + ']')!
  const scope = field('scoreTools').querySelector('[data-tool=scope]')!
  const bar = scope.firstChild
  const harmony = field('composition').querySelector('[data-compose=scope]')!.firstChild
  const first = bar?.textContent
  tool('next').click()
  expect(scope.firstChild).toBe(bar)
  expect(bar?.textContent).not.toBe(first)
  expect(harmony?.textContent).toBe(bar?.textContent)
  expect(tool('next').disabled).toBe(true)
  tool('prev').click()
  expect(bar?.textContent).toBe(first)
  expect(tool('next').disabled).toBe(false)
  tool('pick').click()
  expect([field('duration').value, field('velocity').value]).toEqual(['', ''])
  expect(field('copyNotes').disabled).toBe(false)
  expect(field('apply').disabled).toBe(false)
  key('Escape')
  expect(tool('pick').disabled).toBe(true)
  expect(tool('clear').disabled).toBe(true)
  expect(field('copyNotes').disabled).toBe(true)
  expect(field('apply').disabled).toBe(true)
  clickNote(68)
  pointer(roll, 'pointerup', 68, 150)
  expect(field('velocity').valueAsNumber).toBe(85)
  expect(field('duration').valueAsNumber * source.ppq).toBe(160)
  expect(field('apply').disabled).toBe(false)
  expect(field('undo').disabled).toBe(true)
})

it('moves a group by the displayed note across a meter change and keeps the old location until Apply', async () => {
  const track = source.tracks[0]!
  const notes = [{ ...track.notes[0]!, tick: 600 }, { ...track.notes[1]!, tick: 2520 }]
  const { field, clickNote, roll, key, select, command } = await editor({
    ...source, ticks: 3360, tracks: [{ ...track, notes }],
    meters: [...source.meters, { tick: 1920, numerator: 6, denominator: 8 }],
  })
  // Start on the roll, 120 ticks into the second quarter note.
  clickNote(320)
  pointer(roll, 'pointerup', 320, 150)
  field('scoreView').click()
  const at = () => field('pickedTime').textContent
  expect(at()).toBe('1마디 2박 +120틱')
  field('rollView').click()
  key('a', { ctrlKey: true })
  field('scoreView').click()
  // The last note is 120 ticks into the third eighth note of bar two.
  field('pickedTime').click()
  select('timeUnit', 'tick')
  expect([at(), field('tick').valueAsNumber]).toEqual(['기준 2마디 3박 +120틱', 2520])
  field('tick').value = '2760'
  field('tick').dispatchEvent(new Event('input', { bubbles: true }))
  expect(at()).toBe('기준 2마디 3박 +120틱')
  expect(field('notePosition').textContent).toContain('2마디 4박 +120틱')
  field('apply').click()
  expect(at()).toBe('기준 2마디 4박 +120틱')
  field('save').click()
  expect(savedBy(command)).toMatchObject({ edits: [{ id: 'a', tick: 840 }, { id: 'b', tick: 2760 }] })
})

it('keeps earlier measures readable while an inexact MIDI bar remains editable in the roll', async () => {
  const { field } = await editor({
    ...source, ppq: 100, ticks: 4925,
    meters: [...source.meters, { tick: 4800, numerator: 5, denominator: 32 }],
  })
  field('scoreView').click()
  expect(field('paper').hidden).toBe(false)
  expect(field('paper').querySelector('[data-bar="1"]')).not.toBeNull()
  expect(field('unavailable').hidden).toBe(false)
  field('seek').value = '4825'
  field('seek').dispatchEvent(new Event('input'))
  field('insert').click()
  expect(field('undo').disabled).toBe(true)
  expect(field('message').textContent).toContain('피아노 롤')
  field('rollView').click()
  expect(field('unavailable').hidden).toBe(true)
  expect(Number(field('tick').value)).toBe(48.25)
  field('insert').click()
  expect(field('undo').disabled).toBe(false)
  field('undo').click()
  expect(field('undo').disabled).toBe(true)
})

it('lets a cancelled vertical touch scroll past another track without moving the playhead', async () => {
  const [first] = source.tracks
  if (!first) throw new Error('Expected a source track')
  const { field } = await editor({ ...source, tracks: [...source.tracks, {
    ...first, id: 'second', index: 1, name: 'Second', notes: [],
  }] })
  const lane = field('tracks').querySelectorAll('canvas')[1]
  if (!lane) throw new Error('Expected a second track canvas')
  vi.spyOn(lane, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 400, 35))
  Object.defineProperty(lane, 'setPointerCapture', { value() {} })
  const touch = (type: string, y: number) => {
    const event = new PointerEvent(type, { bubbles: true, button: 0, pointerId: 1, clientX: 40, clientY: y })
    Object.defineProperty(event, 'pointerType', { value: 'touch' })
    lane.dispatchEvent(event)
  }
  const start = field('seek').value
  touch('pointerdown', 20)
  touch('pointermove', 2)
  touch('pointercancel', 2)
  expect(field('trackName').textContent).toBe('Bass')
  expect(field('seek').value).toBe(start)
  touch('pointerdown', 20)
  touch('pointerup', 20)
  expect(field('trackName').textContent).toBe('Second')
  expect(Number(field('seek').value)).toBeGreaterThan(Number(start))
})

it('reports completed note drags once, preserving keyboard input and refusing overlapping moves', async () => {
  const { clickNote, command, roll, field, key, select } = await editor()
  select('snap', '16')
  const diagnostics = () => command.mock.calls.map(([r]) => r).filter(r => r.op === 'record-diagnostic')
  clickNote(68)
  pointer(roll, 'pointerup', 68, 150)
  key('ArrowUp')
  key('ArrowDown')
  expect(diagnostics()).toEqual([])
  clickNote(68)
  pointer(roll, 'pointermove', 78, 150)
  pointer(roll, 'pointerup', 78, 150)
  clickNote(68)
  pointer(roll, 'pointerup', 211, 150)
  expect(field('message').textContent).toContain('겹칩니다')
  clickNote(68)
  pointer(roll, 'pointerup', 68, 140)
  expect(field('pitch').value).toBe('61')
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toBe('저장했습니다.'))
  expect(diagnostics()).toEqual([
    { op: 'record-diagnostic', event: 'note_drag', outcome: 'ignored', reason: 'unchanged' },
    { op: 'record-diagnostic', event: 'note_drag', outcome: 'error', reason: 'invalid_edit' },
    { op: 'record-diagnostic', event: 'note_drag', outcome: 'ok', reason: 'draft_changed' },
    { op: 'record-diagnostic', event: 'project_save', outcome: 'ok', reason: 'saved' },
  ])
})

function drag(target: EventTarget, from: [number, number], to: [number, number]) {
  pointer(target, 'pointerdown', ...from)
  pointer(target, 'pointermove', ...to)
  pointer(target, 'pointerup', ...to)
}
const savedBy = (command: ReturnType<typeof vi.fn>) => command.mock.calls.map(([r]) => r).filter(r => r.op === 'save').at(-1)

it('paints the latest drag position in a frame and commits the drop even before the next frame', async () => {
  const { roll, field, clickNote, command } = await editor()
  const frames = new Map<number, FrameRequestCallback>()
  let id = 0
  vi.stubGlobal('requestAnimationFrame', (fn: FrameRequestCallback) => { frames.set(++id, fn); return id })
  vi.stubGlobal('cancelAnimationFrame', (key: number) => frames.delete(key))
  const strokes: number[] = []
  const ctx = {
    setTransform() {}, clearRect() { strokes.length = 0 }, fillText() {}, save() {}, beginPath() {},
    rect() {}, clip() {}, restore() {}, fillRect() {},
    strokeRect(_x: number, y: number) { strokes.push(y) },
  }
  vi.mocked(roll.getContext).mockReturnValue(ctx as unknown as CanvasRenderingContext2D)
  clickNote(68)
  const before = strokes[0]!
  pointer(roll, 'pointermove', 68, 140)
  pointer(roll, 'pointermove', 68, 130)
  expect(frames.size).toBe(1)
  const [preview] = frames.values()
  frames.clear()
  preview!(0)
  expect(strokes[0]).toBe(before - 20)
  pointer(roll, 'pointermove', 68, 131)
  expect(frames.size).toBe(0)
  pointer(roll, 'pointermove', 68, 120)
  pointer(roll, 'pointercancel', 68, 120)
  expect(frames.size).toBe(0)
  expect(strokes[0]).toBe(before)
  expect(field('save').disabled).toBe(true)
  clickNote(68)
  pointer(roll, 'pointermove', 68, 130)
  const [returned] = frames.values()
  frames.clear()
  returned!(0)
  expect(strokes[0]).toBe(before - 20)
  pointer(roll, 'pointerup', 68, 150)
  expect(strokes[0]).toBe(before)
  expect(field('save').disabled).toBe(true)
  clickNote(68)
  pointer(roll, 'pointermove', 68, 140)
  pointer(roll, 'pointerup', 68, 120)
  expect(frames.size).toBe(0)
  expect(strokes[0]).toBe(before - 30)
  field('save').click()
  expect(savedBy(command)).toMatchObject({ edits: [{ id: 'a', pitch: 63 }] })
})

it('cancels the outstanding roll drag when undo changes the notes before release', async () => {
  const { roll, clickNote, field, key } = await editor()
  clickNote(68)
  pointer(roll, 'pointerup', 68, 150)
  key('ArrowUp')
  expect(Number(field('pitch').value)).toBe(61)
  pointer(roll, 'pointerdown', 68, 140)
  pointer(roll, 'pointermove', 68, 110)
  field('undo').click()
  pointer(roll, 'pointerup', 68, 100)
  expect(field('message').textContent).toContain('끌기를 취소')
  expect(Number(field('pitch').value)).toBe(60)
  expect(field('save').disabled).toBe(true)
  field('redo').click()
  expect(Number(field('pitch').value)).toBe(61)
})

it('hits a sustained note on the next roll page and refreshes its position after undo', async () => {
  const track = source.tracks[0]!
  const held = { ...track.notes[0]!, duration: 5 * source.ppq }
  const { roll, field, clickNote, key } = await editor({
    ...source, ticks: 8 * source.ppq, tracks: [{ ...track, notes: [held] }],
  })
  field('seek').value = String(4 * source.ppq)
  field('seek').dispatchEvent(new Event('input'))
  clickNote(68)
  pointer(roll, 'pointerup', 68, 150)
  expect(Number(field('tick').value)).toBe(0)
  expect(Number(field('duration').value)).toBe(5)
  key('ArrowUp')
  expect(Number(field('pitch').value)).toBe(61)
  field('undo').click()
  expect(Number(field('pitch').value)).toBe(60)
  expect(field('save').disabled).toBe(true)
})

it('moves, stretches and strengthens the notes inside a drawn frame as one edit', async () => {
  const { roll, field, key, command, select } = await editor()
  select('snap', '16')
  drag(roll, [66, 130], [300, 170])
  expect(field('noteName').textContent).toBe('2개 음')
  key('ArrowUp')
  // The end of the second note, then its velocity handle.
  drag(roll, [260, 140], [210, 140])
  expect(field('message').textContent).toBe('')
  drag(roll, [197, 301], [197, 291])
  field('save').click()
  expect(savedBy(command)).toMatchObject({ edits: [
    { id: 'a', tick: 0, pitch: 61, duration: 120, velocity: 127 }, { id: 'b', tick: 320, pitch: 61, duration: 120, velocity: 107 },
  ] })
})

const chord = [50, 100, 80].map((velocity, index) => ({ ...source.tracks[0]!.notes[0]!, id: 'chord-' + index, pitch: 60 + index * 4, velocity }))
const velocities = (command: ReturnType<typeof vi.fn>) =>
  Object.fromEntries(savedBy(command).edits.map(({ id, velocity }: { id: string; velocity: number }) => [id, velocity]))
// The height of a bar of the velocity lane.
const barAt = (velocity: number) => 328 - velocity / 127 * 44

it('changes a chord by as much as the bar that is dragged, and one note where a bar is clicked', async () => {
  const { roll, field, key, command } = await editor({ ...source, tracks: [{ ...source.tracks[0]!, notes: chord }] })
  key('a', { metaKey: true })
  drag(roll, [64, barAt(80)], [64, barAt(80)])
  expect([field('noteName').textContent, field('velocity').value]).toEqual(['G♯4', '80'])
  expect(field('save').disabled).toBe(true)
  key('a', { metaKey: true })
  drag(roll, [64, barAt(100)], [64, barAt(120)])
  field('save').click()
  expect(velocities(command)).toEqual({ 'chord-0': 70, 'chord-1': 120, 'chord-2': 100 })
})

it('takes the velocity handle of a chord that is pointed at, and beside the handles sets the picked note', async () => {
  const { roll, field, command } = await editor({ ...source, tracks: [{ ...source.tracks[0]!, notes: chord }] })
  drag(roll, [64, barAt(50)], [64, barAt(60)])
  drag(roll, [64, barAt(80)], [64, barAt(90)])
  drag(roll, [64, barAt(20)], [64, barAt(20)])
  field('save').click()
  expect(velocities(command)).toEqual({ 'chord-0': 60, 'chord-2': 20 })
})

const shiftClickOn = (roll: Element) => (x: number, y: number) =>
  roll.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, button: 0, pointerId: 1, clientX: x, clientY: y, shiftKey: true }))

it('lets go of a chord note by note where all its handles are in one place', async () => {
  const { roll, field, key } = await editor({ ...source, tracks: [{ ...source.tracks[0]!, notes: chord.map(note => ({ ...note, velocity: 80 })) }] })
  key('a', { metaKey: true })
  for (const left of ['2개 음', 'G♯4', '고른 음 없음']) {
    shiftClickOn(roll)(65, barAt(80))
    expect(field('noteName').textContent).toBe(left)
  }
})

it('takes a picked note where the handles of a played chord lie over each other', async () => {
  // Four fingers a few ticks apart, three of them about as strong as each other.
  const played = [64, 70, 67, 83].map((velocity, index) => ({ ...chord[0]!, id: 'chord-' + index, tick: index * 3, pitch: 60 + index * 4, velocity }))
  const { roll, clickNote, field, command } = await editor({ ...source, tracks: [{ ...source.tracks[0]!, notes: played }] })
  const shiftClick = shiftClickOn(roll)
  clickNote(90)
  pointer(roll, 'pointerup', 90, 150)
  // The second note's key is four rows of 10px higher.
  shiftClick(90, 110)
  // The third note's handle, under the second's, adds that note and lets go of it.
  shiftClick(67, barAt(67))
  expect(field('noteName').textContent).toBe('3개 음')
  shiftClick(67, barAt(67))
  expect(field('noteName').textContent).toBe('2개 음')
  drag(roll, [65, barAt(64)], [65, barAt(80)])
  // Where the fourth note has its handle, the second's now lies over it.
  drag(roll, [69, barAt(83)], [69, barAt(103)])
  field('save').click()
  expect(velocities(command)).toEqual({ 'chord-0': 97, 'chord-1': 103 })
})

it('leaves a note alone whose velocity bar is on the page before', async () => {
  const notes = [1914, 1920].map((tick, index) => ({ ...chord[0]!, id: 'note-' + index, tick, pitch: 60 + index * 4, velocity: 66 - index * 2 }))
  const { roll, field, command } = await editor({ ...source, ticks: 3840, tracks: [{ ...source.tracks[0]!, notes }] })
  field('next').click()
  drag(roll, [63, barAt(64)], [63, barAt(84)])
  field('save').click()
  expect(velocities(command)).toEqual({ 'note-1': 84 })
})

it('switches tracks without rewriting other controls and keeps solo separate from explicit mute', async () => {
  const { field } = await editor({ ...source, parts: [
    { id: 'lead', name: 'Lead', channel: 3, notes: [] },
    { id: 'keys', name: 'Keys', channel: 4, notes: [] },
  ] })
  const rows = field('tracks').querySelectorAll<HTMLElement>('.ms-track-row')
  const buttons = (i: number) => rows[i]!.querySelectorAll('button')
  const other = new MutationObserver(() => {})
  other.observe(rows[2]!, { subtree: true, attributes: true, childList: true, characterData: true })
  try {
    buttons(1)[0]!.click()
    expect(field('trackName').textContent).toBe('Lead')
    expect(buttons(1)[0]!.getAttribute('aria-current')).toBe('true')
    expect(buttons(0)[0]!.getAttribute('aria-current')).toBe('false')
    expect(other.takeRecords()).toEqual([])
  } finally {
    other.disconnect()
  }
  const solo = buttons(1)[2]!
  solo.click()
  expect(solo.getAttribute('aria-pressed')).toBe('true')
  expect(rows[2]!.classList.contains('is-muted')).toBe(true)
  expect(buttons(2)[1]!.getAttribute('aria-pressed')).toBe('false')
  solo.click()
  expect(rows[2]!.classList.contains('is-muted')).toBe(false)
  expect(rows[0]!.classList.contains('is-muted')).toBe(true)
  buttons(0)[1]!.click()
  expect(rows[0]!.classList.contains('is-muted')).toBe(false)
})

it('keeps the kit of a drum part whose notes would fall on those of the file', async () => {
  const kick = { ...source.tracks[0]!.notes[0]!, channel: 9, port: 0, pitch: 36 }
  const kit = { id: 'kit', name: 'Kit', channel: 9, program: 8, notes: [{ ...kick, id: 'own' }] }
  const { field, select } = await editor({ ...source, tracks: [{ ...source.tracks[0]!, channel: 9, ports: [], notes: [kick] }], parts: [kit] })
  const rows = [...document.querySelectorAll<HTMLButtonElement>('.ms-track-info button')]
  rows.find(({ textContent }) => textContent === 'Kit')!.click()
  select('program', '')
  expect(field('message').textContent).toContain('악기를 바꾸지 않았습니다')
  expect([field('program').value, field('save').disabled]).toEqual(['8', true])
})

it('takes a velocity typed for notes that differ in it, and leaves their lengths', async () => {
  const { field, key, command } = await editor({ ...source, tracks: [{ ...source.tracks[0]!, notes: chord }] })
  key('a', { metaKey: true })
  expect([field('velocity').value, field('duration').value]).toEqual(['', String(160 / 480)])
  field('velocity').value = '80'
  field('apply').click()
  field('save').click()
  expect(velocities(command)).toEqual({ 'chord-0': 80, 'chord-1': 80 })
  expect(field('velocity').value).toBe('80')
})

it('leaves picked notes alone when a click on one wavers across the edge of its key', async () => {
  const { roll, field, key } = await editor()
  key('a', { metaKey: true })
  drag(roll, [68, 146], [68, 144])
  expect(field('noteName').textContent).toBe('C4')
  expect(field('save').disabled).toBe(true)
})

it('lets go of several notes with a click beside them, and one undo takes back their move', async () => {
  const { roll, field, key, select } = await editor()
  select('snap', '16')
  key('a', { metaKey: true })
  key('ArrowRight')
  expect(field('tick').value).toBe(String((320 + 120) / 480))
  field('undo').click()
  expect(field('save').disabled).toBe(true)
  expect(field('noteName').textContent).toBe('2개 음')
  drag(roll, [400, 60], [400, 60])
  expect(field('noteName').textContent).toBe('고른 음 없음')
  expect(field('save').disabled).toBe(true)
  drag(roll, [400, 60], [400, 60])
  expect(field('save').disabled).toBe(false)
})

it('leaves notes outside the shown frame alone when the pointer ends beyond the notes', async () => {
  const track = source.tracks[0]!
  // The keys on view are 48 to 72, over 16 beats.
  const { roll, field } = await editor({ ...source, tracks: [{ ...track,
    notes: [track.notes[0]!, { ...track.notes[1]!, tick: 480, pitch: 48 }, { ...track.notes[1]!, id: 'low', tick: 960, pitch: 46 }, { ...track.notes[1]!, id: 'late', tick: 16 * 480 }],
  }] })
  drag(roll, [66, 130], [900, 320])
  expect(field('noteName').textContent).toBe('2개 음')
})

it('says why a note of a read-only score stays', async () => {
  const { field, key } = await editor({ ...source, kind: 'gp' })
  key('a', { metaKey: true })
  key('Delete')
  expect(field('message').textContent).toContain('원본 악보 트랙')
  expect(field('noteName').textContent).toBe('2개 음')
})

it('copies a phrase of a read-only score into a part, from beat to beat, and repeats it', async () => {
  const track = source.tracks[0]!
  const { select, field, key, command } = await editor({ ...source, kind: 'gp', tracks: [{ ...track,
    notes: [{ ...track.notes[0]!, tick: 60 }, { ...track.notes[1]!, tick: 500, duration: 200 }],
  }] })
  key('a', { ctrlKey: true })
  key('c', { ctrlKey: true })
  select('instrument', 'bass')
  field('addTrack').click()
  field('seek').value = '900'
  field('seek').dispatchEvent(new Event('input'))
  key('v', { ctrlKey: true })
  key('d', { ctrlKey: true })
  expect(field('message').textContent).toBe('')
  key('v', { ctrlKey: true })
  expect(field('message').textContent).toContain('이미 있습니다')
  field('save').click()
  expect(savedBy(command).parts[0].notes).toMatchObject([
    { tick: 1020, duration: 160, pitch: 60, velocity: 85 }, { tick: 1460, duration: 200, pitch: 60, velocity: 63 },
    { tick: 1980, duration: 160 }, { tick: 2420, duration: 200 },
  ])
})

it('puts played notes on the grid without joining two strikes of one key', async () => {
  const track = source.tracks[0]!, at = (id: string, tick: number, duration: number, pitch = 60) => ({ ...track.notes[0]!, id, tick, duration, pitch })
  // On key 65 nothing moves, and its first note, of another track, rings into the third.
  const { key, field, command, select } = await editor({ ...source, tracks: [{ ...track,
    notes: [at('early', 110, 140), at('late', 245, 100), at('flam', 262, 60, 62), at('hit', 270, 60, 62),
      at('double', 480, 125, 64), at('again', 480, 130, 64), at('next', 605, 60, 64), at('second', 1080, 400, 65), at('third', 1440, 120, 65)],
  }, { ...track, id: 'other', index: 1, name: 'Other', notes: [at('first', 960, 500, 65)] }] })
  select('snap', '16')
  key('a', { metaKey: true })
  // The physical key, with a Korean input source on.
  key('ㅂ', { code: 'KeyQ' })
  expect(field('message').textContent).toContain('1개 음')
  field('save').click()
  expect(savedBy(command).edits).toEqual([
    expect.objectContaining({ id: 'early', tick: 120, duration: 120 }), expect.objectContaining({ id: 'late', tick: 240, duration: 100 }),
    expect.objectContaining({ id: 'flam', tick: 240, duration: 30 }),
    expect.objectContaining({ id: 'double', tick: 480, duration: 120 }), expect.objectContaining({ id: 'again', tick: 480, duration: 120 }),
    expect.objectContaining({ id: 'next', tick: 600, duration: 60 }),
  ])
})

it('records read-only and unsupported gestures, and offers what a track that is read only can do', async () => {
  const { clickNote, command, roll, field } = await editor({ ...source, kind: 'gp' })
  clickNote(68)
  pointer(roll, 'pointerup', 218, 150)
  expect(field('save').disabled).toBe(true)
  const row = field('tracks').querySelector('.ms-track-row')!
  const diagnostics = () => command.mock.calls.map(([r]) => r).filter(r => r.op === 'record-diagnostic')
  pointer(row, 'pointerdown', 30, 100)
  pointer(window, 'pointerup', 31, 101)
  pointer(row, 'pointerdown', 30, 100)
  pointer(window, 'pointercancel', 60, 100)
  pointer(window, 'pointerup', 65, 100)
  await vi.waitFor(() => expect(diagnostics()).toHaveLength(1))
  pointer(row, 'pointerdown', 30, 100)
  pointer(window, 'pointerup', 45, 140)
  await vi.waitFor(() => expect(diagnostics()).toHaveLength(2))
  // The list of a song with one track opens folded.
  field('toggleTracks').click()
  expect(row.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, button: 2 }))).toBe(false)
  document.querySelector<HTMLButtonElement>('.ms-context-menu button')!.click()
  expect(row.querySelector('[data-mix=mute]')!.getAttribute('aria-pressed')).toBe('true')
  expect(diagnostics()).toEqual([
    { op: 'record-diagnostic', event: 'note_drag', outcome: 'ignored', reason: 'read_only' },
    { op: 'record-diagnostic', event: 'track_drag', outcome: 'unsupported', reason: 'not_implemented' },
  ])
})

it('reports velocity handle drags and keeps a click-to-set distinct from a drag', async () => {
  const record = vi.fn(async (_event: string, _outcome: string, _reason: string) => {})
  const { roll, field } = await editor(source, record)
  pointer(roll, 'pointerdown', 64, 301)
  pointer(roll, 'pointerup', 64, 301)
  expect(field('velocity').value).toBe('78')
  pointer(roll, 'pointerdown', 64, 301)
  pointer(roll, 'pointerup', 80, 301)
  pointer(roll, 'pointerdown', 64, 301)
  pointer(roll, 'pointerup', 64, 291)
  expect(field('velocity').value).toBe('107')
  await vi.waitFor(() => expect(record.mock.calls).toEqual([
    ['note_drag', 'ignored', 'unchanged'], ['note_drag', 'ok', 'draft_changed'],
  ]))
  close?.()
  const gp = await editor({ ...source, kind: 'gp' }, record)
  pointer(gp.roll, 'pointerdown', 64, 301)
  pointer(gp.roll, 'pointerup', 64, 291)
  await vi.waitFor(() => expect(record.mock.calls.at(-1)).toEqual(['note_drag', 'ignored', 'read_only']))
  expect(gp.field('velocity').value).toBe('85')
  expect(gp.field('save').disabled).toBe(true)
})

it('preserves the CPR error and save conflict when Lane diagnostics cannot be written', async () => {
  const { clickNote, command, key, field } = await editor()
  command.mockImplementation(async request => {
    if (request.op === 'save') throw Object.assign(new Error('Conflict on a private song'), { code: 'conflict' })
    throw new Error('Diagnostic delivery failed')
  })
  clickNote(68)
  key('ArrowUp')
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toContain('다른 곳에서 이 곡을 먼저 저장해서'))
  expect(field('save').disabled).toBe(false)
  const input = field('file')
  Object.defineProperty(input, 'files', { configurable: true, value: [new File(['NOT-CPR!'], 'secret.cpr')] })
  input.dispatchEvent(new Event('change'))
  // The first Cubase project also loads the module that reads it.
  await vi.waitFor(() => expect(field('message').textContent).toBe('Not a Cubase CPR container'), { timeout: 10_000 })
  expect(command.mock.calls.map(([r]) => r).filter(r => r.op === 'record-diagnostic')).toEqual([
    { op: 'record-diagnostic', event: 'project_save', outcome: 'error', reason: 'conflict' },
    { op: 'record-diagnostic', event: 'cpr_open', outcome: 'error', reason: 'invalid_container' },
  ])
})

async function inspectCubaseFile(field: (name: string) => HTMLInputElement) {
  type Writer = { a: { put(b: unknown): void }; track(type: string, name: string, events: (() => void)[]): void;
    marker(type: string, name: string, id: number, start: number, length: number): void
    audio(start: number, length: number, offset: number, clip: () => void): void; clip(name: string, file: string): void }
  const bytes = cubaseProject(4, { signatures: [[0, 4, 4], [7680, 3, 4]] }, (w: Writer) => {
    w.a.put(uint(2))
    w.track('MMarkerTrackEvent', 'Markers', [() => w.marker('MMarkerEvent', 'Intro', 1, 0, 0)])
    w.track('MAudioTrackEvent', 'Vocal', [() => w.audio(0, 48000, 0, () => w.clip('Take', 'take.wav'))])
  })
  const input = field('file')
  Object.defineProperty(input, 'files', { configurable: true, value: [new File([bytes], 'song.cpr')] })
  input.dispatchEvent(new Event('change'))
  await vi.waitFor(() => expect(field('inspect').hidden).toBe(false))
}

it('lays out a Cubase arrangement with its tracks, tempo and signature', async () => {
  const { command, field } = await editor()
  await inspectCubaseFile(field)
  const view = field('cprArrange')
  await vi.waitFor(() => expect(view.querySelector('[data-a=facts]')!.textContent).toBe('템포120.000 BPM박자4/4 → 3/4길이1마디이벤트2'))
  expect([...view.querySelectorAll('.ms-cpr-heads li')].map(li => li.textContent)).toEqual(['MarkersMarker', 'VocalAudio'])
  expect(field('cprCoverage').hidden).toBe(true)
  // The folder the user picks supplies the clip's file by name; another file is left alone.
  const folder = view.querySelector<HTMLInputElement>('[data-a=folder]')!
  const take = wave(Array.from({ length: 512 }, (_, i) => (i % 2 ? 0.5 : -0.25)), { channels: 1, bits: 16 })
  Object.defineProperty(folder, 'files', { configurable: true, value: [take, new File(['x'], 'notes.txt')] })
  folder.dispatchEvent(new Event('change'))
  await vi.waitFor(() => expect(view.querySelector('[data-a=waves]')!.textContent).toBe('파형 1/1'))
  Object.defineProperty(folder, 'files', { configurable: true, value: [new File(['x'], 'other.wav')] })
  folder.dispatchEvent(new Event('change'))
  await vi.waitFor(() => expect(view.querySelector('[data-a=waves]')!.textContent).toBe('파형 0/1 · 파일 없음 1'))
  expect(command.mock.calls.map(([r]) => r).filter(r => r.op === 'record-diagnostic').at(-1))
    .toEqual({ op: 'record-diagnostic', event: 'cpr_open', outcome: 'ok', reason: 'inspected' })
})

it('keeps private Lane reports in gesture order even if a write fails and editing continues', async () => {
  let rejectFirst!: (error: Error) => void
  const first = new Promise<void>((_resolve, reject) => { rejectFirst = reject })
  const record = vi.fn(async (_event: string, _outcome: string, _reason: string) => {})
  record.mockReturnValueOnce(first)
  const { clickNote, roll, field, command } = await editor(source, record)
  clickNote(68)
  pointer(roll, 'pointerup', 68, 140)
  field('save').click()
  await vi.waitFor(() => expect(field('message').textContent).toBe('저장했습니다.'))
  expect(record.mock.calls).toEqual([['note_drag', 'ok', 'draft_changed']])
  rejectFirst(new Error('Connection lost'))
  await vi.waitFor(() => expect(record.mock.calls).toEqual([
    ['note_drag', 'ok', 'draft_changed'], ['project_save', 'ok', 'saved'],
  ]))
  expect(command.mock.calls.map(([r]) => r.op)).not.toContain('record-diagnostic')
})

it('records an unconfirmed save when the writer reply is lost', async () => {
  const record = vi.fn(async (_event: string, _outcome: string, _reason: string) => {})
  const { command, clickNote, key, field } = await editor(source, record)
  command.mockImplementationOnce(async () => { throw new TypeError('Connection closed') })
  clickNote(68)
  key('ArrowUp')
  field('save').click()
  await vi.waitFor(() => expect(record).toHaveBeenCalledWith('project_save', 'outcome_unknown', 'receipt_unconfirmed'))
  expect(field('save').disabled).toBe(false)
})

it('uses the writer’s pre-publication refusal when logging a rejected save', async () => {
  const record = vi.fn(async (_event: string, _outcome: string, _reason: string) => {})
  const { command, clickNote, key, field } = await editor(source, record)
  command.mockRejectedValueOnce(Object.assign(new Error('Invalid part'), { code: 'invalid', studioSaveDisposition: 'rejected' }))
  clickNote(68)
  key('ArrowUp')
  field('save').click()
  await vi.waitFor(() => expect(record).toHaveBeenCalledWith('project_save', 'error', 'save_rejected'))
  expect(field('save').disabled).toBe(false)
})


it('keeps an unfinished question when a prompt is declined and separates drafts by bar and Keeper', async () => {
  const access = { list: async () => ({ items: ['keys', 'bass'], next_offset: null }) }
  const question = vi.fn()
  const { field } = await editor({ ...source, ticks: 3840 }, undefined, { question }, undefined, access)
  const chat = field('document').querySelector<HTMLDetailsElement>('[data-el=coach]')!
  chat.open = true
  const picker = chat.querySelector('select')!
  const input = chat.querySelector('textarea')!
  const choose = (keeper: string) => {
    picker.value = keeper
    picker.dispatchEvent(new Event('change'))
  }
  await vi.waitFor(() => expect(picker.options).toHaveLength(3))
  choose('keys')
  input.value = '첫 마디 반주를 어떻게 할까요?'
  const decline = vi.fn(() => false)
  vi.stubGlobal('confirm', decline)
  chat.querySelector<HTMLButtonElement>('[data-coach=prompts] button')!.click()
  expect(decline).toHaveBeenCalledTimes(1)
  expect(input.value).toBe('첫 마디 반주를 어떻게 할까요?')
  const tools = field('scoreTools')
  tools.querySelector<HTMLButtonElement>('[data-tool=next]')!.click()
  expect(input.value).toBe('')
  choose('bass')
  tools.querySelector<HTMLButtonElement>('[data-tool=prev]')!.click()
  expect(input.value).toBe('')
  choose('keys')
  expect(input.value).toBe('첫 마디 반주를 어떻게 할까요?')
  await inspectCubaseFile(field)
  field('cprReturn').click()
  await vi.waitFor(() => expect(field('document').hidden).toBe(false))
  expect(picker.value).toBe('keys')
  expect(input.value).toBe('첫 마디 반주를 어떻게 할까요?')
  expect(question).not.toHaveBeenCalled()
})

it('parks the question and replies on Escape without sending or quoting again on return', async () => {
  const access = { list: async () => ({ items: ['keys'], next_offset: null }) }
  const question = vi.fn(async (request: { text: string }) => request.text + ' 답변')
  const { field, key, roll } = await editor({ ...source, ticks: 3840 }, undefined, { question }, undefined, access)
  const chat = field('document').querySelector<HTMLDetailsElement>('[data-el=coach]')!
  const input = chat.querySelector('textarea')!
  const tools = field('scoreTools')
  const send = chat.querySelector<HTMLButtonElement>('[data-coach=send]')!
  const choose = (bar: number) => {
    tools.querySelector<HTMLInputElement>('[data-tool=from]')!.value = String(bar)
    tools.querySelector<HTMLInputElement>('[data-tool=until]')!.value = String(bar)
    tools.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  }
  key('k', { cancelable: true })
  expect(document.activeElement).toBe(input)
  await vi.waitFor(() => expect(chat.querySelector('select')!.value).toBe('keys'))
  input.value = '첫 마디'
  input.dispatchEvent(new Event('input', { bubbles: true }))
  chat.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  await vi.waitFor(() => expect(chat.querySelector('li p + p')?.textContent).toBe('첫 마디 답변'))
  chat.querySelector<HTMLButtonElement>('[data-follow]')!.click()
  input.value = '다음 구간은?'
  input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
  expect(document.activeElement).toBe(roll)
  expect(input.value).toBe('다음 구간은?')
  key('Escape')
  expect(input.value).toBe('')
  expect(send.disabled).toBe(true)
  expect(chat.querySelector('li')).toBeNull()
  chat.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  choose(2)
  expect(input.value).toBe('')
  expect(chat.querySelector('li')).toBeNull()
  choose(1)
  expect(input.value).toBe('다음 구간은?')
  expect(send.disabled).toBe(false)
  expect(chat.querySelector('li p + p')?.textContent).toBe('첫 마디 답변')
  expect(chat.querySelector<HTMLElement>('[data-coach=quote]')!.hidden).toBe(true)
  expect(question).toHaveBeenCalledOnce()
})

it('reconnects the earlier interrupted question without overwriting the latest answer or the unsent draft', async () => {
  const access = { list: async () => ({ items: ['music-sensei'], next_offset: null }) }
  const question = vi.fn(async (request: { text: string }) => request.text + ' 답변')
  question.mockRejectedValueOnce(new Error('disconnected'))
  const { field } = await editor(source, undefined, { question }, undefined, access)
  field('scoreView').click()
  const chat = field('document').querySelector<HTMLDetailsElement>('[data-el=coach]')!
  chat.open = true
  await vi.waitFor(() => expect(chat.querySelector('select')!.value).toBe('music-sensei'))
  const input = chat.querySelector('textarea')!
  const send = (text: string) => {
    input.value = text
    input.dispatchEvent(new Event('input', { bubbles: true }))
    chat.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  }
  const retry = () => chat.querySelector<HTMLButtonElement>('li:first-child [data-coach=retry]')
  send('첫 질문')
  await vi.waitFor(() => expect(retry()?.disabled).toBe(false))
  send('둘째 질문')
  await vi.waitFor(() => expect(chat.querySelector('li:last-child p + p')?.textContent).toBe('둘째 질문 답변'))
  chat.querySelector<HTMLButtonElement>('[data-follow]')!.click()
  input.value = '작성 중인 질문'
  retry()!.click()
  const replies = () => [...chat.querySelectorAll('li p + p')].map(row => row.textContent)
  await vi.waitFor(() => expect(replies()).toEqual(['첫 질문 답변', '둘째 질문 답변']))
  expect(question.mock.calls[2]![0]).toBe(question.mock.calls[0]![0])
  expect(input.value).toBe('작성 중인 질문')
  expect(chat.querySelector('[data-coach=excerpt]')?.textContent).toContain('둘째 질문 답변')
  expect(retry()).toBeNull()
})

it('keeps reference choices after Escape, without reopening a song until another comparison', async () => {
  const other = { id: 'other', title: 'Reference', kind: 'midi' }
  const { field, key, command } = await editor({ ...source, ticks: 3840 }, undefined, undefined,
    req => req.op === 'list' ? { projects: [source, other] } : undefined)
  const host = field('composition')
  const panel = host.querySelector('details')!
  const control = (id: string) => host.querySelector<HTMLButtonElement>('[data-compare=' + id + ']')!
  const choices = host.querySelector<HTMLSelectElement>('select[data-compare=reference]')!
  panel.open = true
  await vi.waitFor(() => expect(control('list').disabled).toBe(false))
  control('list').click()
  await vi.waitFor(() => expect(choices.options).toHaveLength(2))
  choices.value = other.id
  choices.dispatchEvent(new Event('change'))
  control('add').click()
  const reads = () => command.mock.calls.filter(([req]) => req.op === 'open').length
  const before = reads()
  key('Escape')
  expect(panel.hidden).toBe(true)
  expect(control('start').disabled).toBe(true)
  const tools = field('scoreTools')
  tools.querySelector<HTMLInputElement>('[data-tool=from]')!.value = '2'
  tools.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  expect(panel.hidden).toBe(false)
  expect(control('remove').dataset.project).toBe(other.id)
  expect(control('start').disabled).toBe(false)
  expect(reads()).toBe(before)
  control('clear').click()
  expect(control('start').disabled).toBe(true)
})

it('asks about the selected measures and transfers the answer to a separate, unsent arrangement request', async () => {
  const song = { ...source, ticks: 7680 }
  const answer = '마지막 박의 반주를 비워 후렴으로 연결해 보세요.'
  const access = { list: vi.fn(async () => ({ items: ['music-sensei'], next_offset: null })) }
  const question = vi.fn(async () => answer)
  const action = vi.fn(async (kind: string) => {
    if (kind !== 'list_arrangements') throw new Error('Unexpected arrangement action')
    return { items: [], next_offset: null }
  })
  const { field, command } = await editor(song, undefined, { action, question }, undefined, access)
  field('scoreView').click()
  const tools = field('scoreTools')
  const jump = tools.querySelector<HTMLDetailsElement>('[data-tool=jump]')!
  jump.open = true
  tools.querySelector<HTMLInputElement>('[data-tool=from]')!.value = '2'
  tools.querySelector<HTMLInputElement>('[data-tool=until]')!.value = '3'
  tools.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))

  const chat = field('document').querySelector<HTMLDetailsElement>('[data-el=coach]')!
  chat.open = true
  const recipient = chat.querySelector('select')!
  const status = () => chat.querySelector('[data-coach=status]')!.textContent ?? ''
  await vi.waitFor(() => {
    expect(access.list).toHaveBeenCalledWith(song.id, 0, expect.anything())
    expect(recipient.value, status()).toBe('music-sensei')
    expect(recipient.disabled).toBe(false)
  })
  const input = chat.querySelector('textarea')!
  const send = chat.querySelector<HTMLButtonElement>('[data-coach=send]')!
  input.value = '이 두 마디를 어떻게 마무리할까요?'
  input.dispatchEvent(new Event('input', { bubbles: true }))
  expect(send.disabled, status()).toBe(false)
  const submit = () => chat.querySelector('form')!.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  submit()
  await vi.waitFor(() => expect(question).toHaveBeenCalledWith(expect.objectContaining({
    keeper: 'music-sensei', text: '이 두 마디를 어떻게 마무리할까요?',
    target: { project_id: song.id, revision: song.revision, part_id: 'track', start_tick: 1920, end_tick: 5760 },
  }), expect.anything()))
  const handoff = () => chat.querySelector<HTMLButtonElement>('[data-coach=log] button')
  await vi.waitFor(() => expect(handoff()).toBeTruthy())
  handoff()!.click()
  const proposal = field('arrangePanel')
  expect(proposal.querySelector<HTMLInputElement>('[name=keeper]')!.value).toBe('music-sensei')
  expect(proposal.querySelector<HTMLTextAreaElement>('[name=instruction]')!.value).toBe(answer)
  expect(action.mock.calls.every(([kind]) => kind === 'list_arrangements')).toBe(true)
  expect(command.mock.calls.some(([req]) => req.op === 'save')).toBe(false)

  const quote = chat.querySelector<HTMLElement>('[data-coach=quote]')!
  const follow = chat.querySelector<HTMLButtonElement>('[data-follow]')!
  follow.click()
  expect(quote.hidden).toBe(false)
  chat.querySelector<HTMLButtonElement>('[data-coach=detach]')!.click()
  expect(quote.hidden).toBe(true)
  expect(question).toHaveBeenCalledTimes(1)
  follow.click()
  input.value = '반주만 얼마나 비울까요?'
  input.dispatchEvent(new Event('input'))
  submit()
  await vi.waitFor(() => expect(question).toHaveBeenLastCalledWith(expect.objectContaining({
    keeper: 'music-sensei', text: '반주만 얼마나 비울까요?',
    previous: { question: '이 두 마디를 어떻게 마무리할까요?', answer },
  }), expect.anything()))
  await vi.waitFor(() => expect(chat.querySelectorAll('[data-follow]')).toHaveLength(2))
  expect(quote.hidden).toBe(true)

  field('level').value = '70'
  field('level').dispatchEvent(new Event('change'))
  input.value = '저장 전'
  input.dispatchEvent(new Event('input'))
  expect(send.disabled).toBe(true)
  submit()
  expect(question).toHaveBeenCalledTimes(2)
})

it('sends the selected bars and reopens the approved take while protecting pending local edits', async () => {
  const song = { ...source, ticks: 7680 }
  type Row = { request_id: string; project_id: string; part_id: string; keeper: string; instruction: string; state: string;
    expected_revision: string; start_tick: number; end_tick: number }
  let current: Row | undefined
  const action = vi.fn(async (kind: string, args: Row) => {
    if (kind === 'request_arrangement') current = { ...args, state: 'requested' }
    if (kind === 'list_arrangements') return { items: current ? [current] : [], next_offset: null }
    if (kind === 'apply_arrangement') current = { ...current!, state: 'applied' }
    return current
  })
  const notify = vi.fn(async () => {})
  const diagnostic = vi.fn(async () => {})
  const { field, command, clickNote, key } = await editor(song, diagnostic, { action, notify })
  const lane = field('tracks').querySelector('canvas')!
  vi.spyOn(lane, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 400, 35))
  vi.spyOn(lane, 'getContext').mockReturnValue(null)
  Object.defineProperty(lane, 'setPointerCapture', { value() {} })
  pointer(lane, 'pointerdown', 112, 12)
  pointer(lane, 'pointerup', 388, 12)
  lane.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, button: 2, clientX: 280 }))
  Array.from(document.querySelectorAll<HTMLButtonElement>('.ms-context-menu button')).find(({ textContent }) => textContent!.startsWith('Keeper'))!.click()
  const panel = field('arrangePanel') as unknown as HTMLDetailsElement
  const k = (name: string) => panel.querySelector<HTMLButtonElement>('[data-k=' + name + ']')!
  // happy-dom does not dispatch the asynchronous details toggle in every version.
  panel.dispatchEvent(new Event('toggle'))
  await vi.waitFor(() => expect(action).toHaveBeenCalledWith('list_arrangements', { project_id: 'riff', offset: 0 }, expect.anything()))
  expect(k('range').textContent).toContain('2–4마디')
  const form = panel.querySelector('form')!
  form.querySelector<HTMLInputElement>('[name=keeper]')!.value = 'music-sensei'
  form.querySelector<HTMLInputElement>('[name=instruction]')!.value = '마지막 박에 셋잇단'
  form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  await vi.waitFor(() => expect(notify).toHaveBeenCalledWith(expect.objectContaining({
    project_id: song.id, expected_revision: 'r1', request_id: expect.any(String), keeper: 'music-sensei',
    part_id: source.tracks[0]!.id, instruction: '마지막 박에 셋잇단', start_tick: 1920, end_tick: 7680,
  })))
  expect(diagnostic.mock.calls).toEqual([['context_menu', 'ok', 'arrangement_selection']])
  current = { ...current!, state: 'proposed' }
  const approvedRequest = current.request_id
  k('refresh').click()
  await vi.waitFor(() => expect(k('apply').hidden).toBe(false))
  field('seek').value = '0'
  field('seek').dispatchEvent(new Event('input'))
  clickNote(68)
  key('ArrowUp')
  expect(k('apply').disabled).toBe(true)
  k('apply').click()
  expect(action.mock.calls.some(([kind]) => kind === 'apply_arrangement')).toBe(false)
  field('undo').click()
  expect(k('apply').disabled).toBe(false)
  // Selecting the note moved the editor to bar 1. Extend that selection
  // so restoring the default or the original request would both be wrong.
  lane.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', shiftKey: true, bubbles: true, cancelable: true }))
  expect(k('range').textContent).toContain('1–2마디')
  command.mockImplementation(async req => req.op === 'list' ? { projects: [song] } : {
    ...song, revision: 'r2', parts: [{ id: 'take', name: 'Keeper Bass', channel: 1, notes: [] }],
  })
  k('apply').click()
  await vi.waitFor(() => expect(field('count').textContent).toBe('2'))
  expect(action.mock.calls.filter(([kind]) => kind === 'apply_arrangement')).toEqual([
    ['apply_arrangement', { project_id: song.id, request_id: approvedRequest }],
  ])
  expect(command.mock.calls.filter(([req]) => req.op === 'save')).toHaveLength(0)
  expect(k('detail').textContent).toContain('적용됨')
  form.querySelector<HTMLTextAreaElement>('[name=instruction]')!.value = '다음 구간'
  form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  await vi.waitFor(() => expect(notify).toHaveBeenLastCalledWith(expect.objectContaining({
    project_id: song.id, expected_revision: 'r2', part_id: source.tracks[0]!.id, start_tick: 0, end_tick: 3840,
  })))
})

it('sends a Cubase audio track as the source of the selected bars', async () => {
  const song = { ...source, kind: 'cubase', ticks: 7680 }
  const arrangement = { tracks: [
    { index: 0, name: 'Bass', kind: 'Instrument', events: [{}] },
    { index: 1, name: 'Vox', kind: 'Audio', events: [{}] },
    { index: 2, name: 'Empty', kind: 'Audio', events: [] },
  ] }
  let current: Record<string, unknown> | undefined
  const action = vi.fn(async (kind: string, args: Record<string, unknown>) => {
    if (kind === 'request_arrangement') current = { ...args, state: 'requested' }
    if (kind === 'list_arrangements') return { items: current ? [current] : [], next_offset: null }
    return current
  })
  const notify = vi.fn(async () => {})
  const { field } = await editor(song, undefined, { action, notify }, req => req.op === 'arrangement' ? arrangement : undefined)
  const lane = field('tracks').querySelector('canvas')!
  vi.spyOn(lane, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 400, 35))
  vi.spyOn(lane, 'getContext').mockReturnValue(null)
  Object.defineProperty(lane, 'setPointerCapture', { value() {} })
  pointer(lane, 'pointerdown', 112, 12)
  pointer(lane, 'pointerup', 388, 12)
  const panel = field('arrangePanel') as unknown as HTMLDetailsElement
  panel.open = true
  panel.dispatchEvent(new Event('toggle'))
  const sourceSelect = panel.querySelector<HTMLSelectElement>('[data-k=source]')!
  // Only audio tracks with events are offered, after the selected MIDI track.
  await vi.waitFor(() => expect([...sourceSelect.options].map(o => o.textContent)).toEqual(['선택한 MIDI 트랙', '오디오 · Vox']))
  sourceSelect.value = '1'
  sourceSelect.dispatchEvent(new Event('change'))
  expect(panel.querySelector('[data-k=range]')!.textContent).toBe('오디오 · Vox · 2–4마디')
  const form = panel.querySelector('form')!
  form.querySelector<HTMLInputElement>('[name=keeper]')!.value = 'music-sensei'
  form.querySelector<HTMLInputElement>('[name=instruction]')!.value = '보컬 아래 드럼'
  form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  await vi.waitFor(() => expect(notify).toHaveBeenCalledWith(expect.objectContaining({ track_index: 1, start_tick: 1920, end_tick: 7680 })))
  expect(action.mock.calls.find(([kind]) => kind === 'request_arrangement')![1]).not.toHaveProperty('part_id')
  await vi.waitFor(() => expect(panel.querySelector('[data-k=detail]')!.textContent).toContain('오디오 · Vox'))
})

it('sends bars by number from a Cubase song with only audio tracks, and keeps the chosen track across a save', async () => {
  const panel = document.createElement('details')
  document.body.append(panel)
  const song = { ...source, kind: 'cubase', tracks: [], parts: [] }
  let reads = 0
  const action = vi.fn(async (kind: string, args: Record<string, unknown>) =>
    kind === 'list_arrangements' ? { items: [], next_offset: null } : { ...args, state: 'requested' })
  const notify = vi.fn(async () => {})
  const audioTracks = vi.fn(async () => { reads++; return [{ index: 0, name: 'Vox' }, { index: 1, name: 'Click' }] })
  const barsRange = (first: number, last: number) => first >= 1 && last >= first ? { startTick: (first - 1) * 1920, endTick: last * 1920, firstBar: first, lastBar: last } : null
  const view = arrangementPanel(panel, { action, notify }, { active: () => true, stopAudition() {}, rangeLabel: () => '', audition: async () => true, audioTracks, barsRange })
  close = () => view.close()
  view.update(song, undefined, undefined, false, false)
  panel.open = true
  panel.dispatchEvent(new Event('toggle'))
  const k = <T extends HTMLElement>(name: string) => panel.querySelector<T>('[data-k=' + name + ']')!
  await vi.waitFor(() => expect(k<HTMLSelectElement>('source').options.length).toBe(3))
  expect(k<HTMLButtonElement>('barsRow').hidden).toBe(true)
  k<HTMLSelectElement>('source').value = '1'
  k<HTMLSelectElement>('source').dispatchEvent(new Event('change'))
  expect(k<HTMLElement>('barsRow').hidden).toBe(false)
  k<HTMLInputElement>('fromBar').value = '2'
  k<HTMLInputElement>('toBar').value = '3'
  k<HTMLInputElement>('toBar').dispatchEvent(new Event('input'))
  expect(k('range').textContent).toBe('오디오 · Click · 2–3마디')
  // Saving makes a new revision: the list is read again and Click stays chosen.
  view.update({ ...song, revision: 'r2' }, undefined, undefined, false, false)
  await vi.waitFor(() => expect(reads).toBe(2))
  await vi.waitFor(() => expect(k<HTMLSelectElement>('source').value).toBe('1'))
  const form = panel.querySelector('form')!
  form.querySelector<HTMLInputElement>('[name=keeper]')!.value = 'music-sensei'
  form.querySelector<HTMLInputElement>('[name=instruction]')!.value = '클릭에 맞춘 드럼'
  form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  await vi.waitFor(() => expect(notify).toHaveBeenCalledWith(expect.objectContaining({ track_index: 1, start_tick: 1920, end_tick: 5760, expected_revision: 'r2' })))
})

it.each(['audio', 'score', 'removed'])('keeps a newer source choice across a delayed Cubase revision read (%s)', async choice => {
  const panel = document.createElement('details')
  document.body.append(panel)
  const song = { ...source, kind: 'cubase' }
  const answers: Array<(tracks: Array<{ index: number, name: string }>) => void> = []
  const audioTracks = () => new Promise<Array<{ index: number, name: string }>>(resolve => { answers.push(resolve) })
  const action = vi.fn(async (kind: string, args: Record<string, unknown>) =>
    kind === 'list_arrangements' ? { items: [], next_offset: null } : { ...args, state: 'requested' })
  const notify = vi.fn(async () => {})
  const range = { startTick: 0, endTick: 1920, firstBar: 1, lastBar: 1 }
  const view = arrangementPanel(panel, { action, notify }, { active: () => true, stopAudition() {},
    rangeLabel: () => '', audioTracks, barsRange: () => range })
  close = () => view.close()
  const picker = panel.querySelector<HTMLSelectElement>('[data-k=source]')!
  const form = panel.querySelector('form')!
  const submit = () => form.dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  const choose = (value: string) => { picker.value = value; picker.dispatchEvent(new Event('change')) }
  view.update(song, song.tracks[0], range, false, false)
  panel.open = true
  answers[0]!([{ index: 0, name: 'Vox' }, { index: 1, name: 'Click' }])
  await vi.waitFor(() => expect(picker.options.length).toBe(3))
  choose('1')
  view.update({ ...song, revision: 'r2' }, song.tracks[0], range, false, false)
  if (choice === 'score') view.open('이 답으로 편곡', 'music-sensei')
  else {
    form.querySelector<HTMLInputElement>('[name=keeper]')!.value = 'music-sensei'
    form.querySelector<HTMLTextAreaElement>('[name=instruction]')!.value = '목소리에 맞춰 줘'
    choose('0')
    submit()
    expect(action.mock.calls.some(([kind]) => kind === 'request_arrangement')).toBe(false)
  }
  const click = { index: 1, name: 'New click' }
  answers[1]!(choice === 'removed' ? [click] : [{ index: 0, name: 'New vox' }, click])
  await vi.waitFor(() => expect([...picker.options].some(o => o.textContent?.includes('New click'))).toBe(true))
  submit()
  if (choice === 'removed') {
    expect(form.querySelector('button')!.disabled).toBe(true)
    expect(action.mock.calls.some(([kind]) => kind === 'request_arrangement')).toBe(false)
    choose('1')
    submit()
  }
  const target = choice === 'score' ? { part_id: song.tracks[0]!.id } : { track_index: choice === 'removed' ? 1 : 0 }
  await vi.waitFor(() => expect(notify).toHaveBeenCalledWith(expect.objectContaining({ ...target, expected_revision: 'r2' })))
})

it('shows one list of audio tracks when an earlier read of it answers last', async () => {
  const panel = document.createElement('details')
  document.body.append(panel)
  const song = { ...source, kind: 'cubase' }
  const answers: Array<(tracks: Array<{ index: number, name: string }>) => void> = []
  const audioTracks = () => new Promise<Array<{ index: number, name: string }>>(resolve => { answers.push(resolve) })
  const view = arrangementPanel(panel, { action: vi.fn(async () => ({ items: [], next_offset: null })) },
    { active: () => true, stopAudition() {}, rangeLabel: () => '', audition: async () => true, audioTracks })
  close = () => view.close()
  view.update(song, source.tracks[0], undefined, false, false)
  view.update({ ...song, revision: 'r2' }, source.tracks[0], undefined, false, false)
  // The newer revision's list answers first; the older one, which still had
  // another track, answers last and is not shown.
  answers[1]!([{ index: 1, name: 'Vox' }])
  answers[0]!([{ index: 0, name: 'Old take' }, { index: 1, name: 'Vox' }])
  const options = () => [...panel.querySelector<HTMLSelectElement>('[data-k=source]')!.options].map(o => o.textContent)
  await vi.waitFor(() => expect(options()).toEqual(['선택한 MIDI 트랙', '오디오 · Vox']))
  await new Promise(resolve => setTimeout(resolve, 20))
  expect(options()).toEqual(['선택한 MIDI 트랙', '오디오 · Vox'])
})

it('offers no source choice for a song that is not a Cubase project', async () => {
  const reply = vi.fn((_req: { op: string }) => undefined)
  const { field } = await editor(source, undefined, { action: vi.fn(async () => ({ items: [], next_offset: null })) }, reply)
  const panel = field('arrangePanel') as unknown as HTMLDetailsElement
  expect(panel.querySelector<HTMLElement>('[data-k=sourceRow]')!.hidden).toBe(true)
  expect(reply.mock.calls.some(([req]) => req.op === 'arrangement')).toBe(false)
})

it.each(['requested', 'proposed'])('rereads the take when the Keeper turn ends during a %s request', async state => {
  const row = { state: 'requested', keeper: 'music-sensei', project_id: 'riff', request_id: 'id',
    expected_revision: 'r1', part_id: 'track', instruction: '베이스 추가', start_tick: 0, end_tick: 1920 }
  let deliveryFinished = false
  const action = vi.fn(async (kind: string) => kind === 'list_arrangements'
    ? { items: [row], next_offset: null } : { ...row, state: deliveryFinished ? state : 'requested' })
  const delivery = vi.fn(async () => { deliveryFinished = true; return 'ended' })
  const { field } = await editor(source, undefined, { action, delivery })
  const panel = field('arrangePanel') as unknown as HTMLDetailsElement
  panel.open = true
  panel.dispatchEvent(new Event('toggle'))
  const detail = panel.querySelector('[data-k=detail]')!
  const apply = panel.querySelector<HTMLButtonElement>('[data-k=apply]')!
  if (state === 'requested') {
    await vi.waitFor(() => expect(detail.textContent).toContain('Keeper 작업이 제안 없이 끝났습니다.'))
    expect(panel.querySelector<HTMLButtonElement>('button[type=submit]')!.disabled).toBe(false)
    expect(apply.hidden).toBe(true)
  } else {
    await vi.waitFor(() => expect(detail.textContent).toContain('제안 도착'))
    expect(apply.hidden).toBe(false)
    expect(detail.textContent).not.toContain('제안 없이')
  }
  expect(delivery).toHaveBeenCalled()
})

it('keeps an auditioned later-page request selected across refresh and stops audio on settlement or a failed exact read', async () => {
  const panel = document.createElement('details')
  document.body.append(panel)
  const select = () => panel.querySelector<HTMLSelectElement>('[data-k=history]')!
  const button = (key: string) => panel.querySelector<HTMLButtonElement>('[data-k=' + key + ']')!
  let state = 'proposed', failRead = false
  const row = (id: string) => ({ project_id: source.id, expected_revision: source.revision, request_id: id,
    part_id: 'track', keeper: 'music-sensei', start_tick: 0, end_tick: 1920, instruction: id, state })
  const action = vi.fn(async (kind: string, args: { offset?: number, request_id?: string }) => {
    if (kind === 'list_arrangements') return { items: [row(args.offset ? 'older' : 'recent')], next_offset: args.offset ? null : 1 }
    if (failRead) throw new Error('읽기 실패')
    return row(args.request_id!)
  })
  let finish!: (playing: boolean) => void
  const audition = () => new Promise<boolean>(resolve => { finish = resolve })
  const stopAudition = vi.fn(() => view.listening(null))
  const view = arrangementPanel(panel, { action }, { active: () => true, stopAudition, rangeLabel: () => '1마디', audition })
  close = () => view.close()
  view.update(source, source.tracks[0], { firstBar: 1, lastBar: 1 }, false, false)
  panel.open = true
  panel.dispatchEvent(new Event('toggle'))
  await vi.waitFor(() => expect(select().value).toBe('recent'))
  button('more').click()
  await vi.waitFor(() => expect(select().options.length).toBe(2))
  select().value = 'older'
  select().dispatchEvent(new Event('change'))
  await vi.waitFor(() => expect(button('detail').textContent).toContain('older'))
  button('take').click()
  stopAudition.mockClear()
  action.mockClear()
  button('refresh').click()
  await vi.waitFor(() => expect(action).toHaveBeenCalledWith('get_arrangement', { project_id: source.id, request_id: 'older' }, expect.anything()))
  expect(select().value).toBe('older')
  expect(button('take').getAttribute('aria-pressed')).toBe('true')
  expect(stopAudition).not.toHaveBeenCalled()

  state = 'discarded'
  button('refresh').click()
  await vi.waitFor(() => expect(button('detail').textContent).toContain('버림'))
  expect(stopAudition).toHaveBeenCalledOnce()
  finish(true)
  await Promise.resolve()
  expect(button('take').getAttribute('aria-pressed')).toBe('false')

  state = 'proposed'
  button('refresh').click()
  await vi.waitFor(() => expect(button('detail').textContent).toContain('제안 도착'))
  button('original').click()
  failRead = true
  button('refresh').click()
  await vi.waitFor(() => expect(button('status').textContent).toBe('읽기 실패'))
  expect(stopAudition).toHaveBeenCalledTimes(2)
  expect(button('review').hidden).toBe(true)
  expect(select().value).toBe('older')
})
