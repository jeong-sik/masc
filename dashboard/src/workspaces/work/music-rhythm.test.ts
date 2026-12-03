import { afterEach, beforeEach, expect, it, vi } from 'vitest'
// @ts-expect-error The Music Studio add-on ships as browser ES modules.
import { mountStudio } from '../../../../tools/alphatex/studio-web/studio.mjs'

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

async function editor(song: Song = source) {
  const host = document.createElement('main')
  document.body.append(host)
  const command = vi.fn(async (req: { op: string }) => req.op === 'list' ? { projects: [song] } : song)
  close = mountStudio(host, { command, signal: new AbortController().signal, project: song.id,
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
