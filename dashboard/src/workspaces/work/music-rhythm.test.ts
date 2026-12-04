import { afterEach, beforeEach, expect, it, vi } from 'vitest'
// @ts-expect-error The Music Studio add-on ships as browser ES modules.
import { mountStudio } from '../../../../tools/alphatex/studio-web/studio.mjs'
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

async function editor(song: Song = source, recordDiagnostic?: (event: string, outcome: string, reason: string) => Promise<void>) {
  const host = document.createElement('main')
  document.body.append(host)
  const command = vi.fn(async (req: { op: string }) => req.op === 'list' ? { projects: [song] } : song)
  close = mountStudio(host, { command, recordDiagnostic, signal: new AbortController().signal, project: song.id,
    remember() {}, recall() {} })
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
  const key = (value: string) => roll.dispatchEvent(new KeyboardEvent('keydown', { key: value, bubbles: true }))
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
  const { clickNote, field, select, key, command } = await editor(song)
  select('snap', '8')
  select('feel', 'triplet')
  clickNote(68)
  field('tick').value = String(320 / 480)
  field('apply').click()
  expect(field('tie').disabled).toBe(false)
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

it('refuses a dotted length, inspector change or nudge into an adjacent note on an authored part', async () => {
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
  expect(field('message').textContent).toContain('겹칩니다')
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
  expect(field('tie').disabled).toBe(true)
  key('t')
  expect(field('message').textContent).toContain('겹치지')
  expect(Number(field('duration').value) * 480).toBe(160)
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
})

function pointer(target: EventTarget, type: string, x: number, y: number) {
  target.dispatchEvent(new PointerEvent(type, { bubbles: true, button: 0, pointerId: 1, clientX: x, clientY: y }))
}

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

it('records read-only and unsupported gestures while leaving the browser context menu available', async () => {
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
  expect(row.dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true }))).toBe(true)
  await vi.waitFor(() => expect(diagnostics()).toHaveLength(3))
  expect(diagnostics()).toEqual([
    { op: 'record-diagnostic', event: 'note_drag', outcome: 'ignored', reason: 'read_only' },
    { op: 'record-diagnostic', event: 'track_drag', outcome: 'unsupported', reason: 'not_implemented' },
    { op: 'record-diagnostic', event: 'context_menu', outcome: 'unsupported', reason: 'not_implemented' },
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
  await vi.waitFor(() => expect(field('message').textContent).toContain('다른 편집기에서 저장'))
  expect(field('save').disabled).toBe(false)
  const input = field('file')
  Object.defineProperty(input, 'files', { configurable: true, value: [new File(['NOT-CPR!'], 'secret.cpr')] })
  input.dispatchEvent(new Event('change'))
  await vi.waitFor(() => expect(field('message').textContent).toBe('Not a Cubase CPR container'))
  expect(command.mock.calls.map(([r]) => r).filter(r => r.op === 'record-diagnostic')).toEqual([
    { op: 'record-diagnostic', event: 'project_save', outcome: 'error', reason: 'conflict' },
    { op: 'record-diagnostic', event: 'cpr_open', outcome: 'error', reason: 'invalid_container' },
  ])
})

it('lays out a Cubase arrangement with its tracks, tempo and signature', async () => {
  const { command, field } = await editor()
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
