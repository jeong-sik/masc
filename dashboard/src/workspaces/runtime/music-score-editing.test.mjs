import { afterEach, beforeEach, expect, it, onTestFinished, vi } from 'vitest'
import { midiSourceFromTracks } from '../../../../tools/alphatex/midi-source.mjs'
import { describePerformance } from '../../../../tools/alphatex/studio-performance.mjs'
import { isSameIn } from '../../../../tools/alphatex/studio-web/bar-takes.mjs'
import { fingering } from '../../../../tools/alphatex/studio-web/score-draft.mjs'
import { scalePractice } from '../../../../tools/alphatex/studio-web/scale-practice.mjs'
import { scoreFretboard } from '../../../../tools/alphatex/studio-web/score-fingering.mjs'
import { scorePage, staffY, xAt } from '../../../../tools/alphatex/studio-web/score-layout.mjs'
import { scoreLesson } from '../../../../tools/alphatex/studio-web/score-lesson.mjs'
import { scoreSurface } from '../../../../tools/alphatex/studio-web/score-surface.mjs'
import { mountStudio } from '../../../../tools/alphatex/studio-web/studio.mjs'

const note = (id, tick, pitch, duration = 480) => ({ id, tick, pitch, duration, velocity: 90 })

beforeEach(() => {
  vi.stubGlobal('Option', function (text, value) {
    const option = document.createElement('option')
    option.text = text
    option.value = value
    return option
  })
})
afterEach(() => { document.body.replaceChildren(); vi.unstubAllGlobals() })

/** One staff on its own, with what it asks the editor to do. */
function staff(notes, picked = []) {
  const track = { id: 'part', notes, channel: 0, program: 0 }
  const fretboard = scoreFretboard(undefined, track)
  const bars = [{ bar: 1, startTick: 0, endTick: 1920 }, { bar: 2, startTick: 1920, endTick: 3840 }]
  const state = { song: { id: 'piece', ppq: 480, meters: [{ tick: 0, numerator: 4, denominator: 4 }] }, track, fretboard,
    instrument: fretboard.instrument, bars, sections: [], profile: 'score', tick: 0, step: 240, scale: 1,
    picked: new Set(picked), writable: true }
  const actions = Object.fromEntries(['move', 'resize', 'lengthen', 'select', 'selectRange', 'seek', 'place', 'pickAt',
    'clearSelection', 'insert', 'preview', 'message', 'command', 'copy', 'cut', 'paste', 'repeat'].map(name => [name, vi.fn()]))
  const host = document.createElement('div')
  Object.defineProperties(host, {
    clientWidth: { value: 900 }, clientHeight: { value: 500 }, setPointerCapture: { value() {} },
  })
  document.body.append(host)
  const surface = scoreSurface(host, actions)
  onTestFinished(() => surface.destroy())
  surface.draw(state)
  const row = scorePage(state, 900).rows[0]
  const place = (tick, degree = 0) => [xAt(row.bars.find(bar => tick < bar.endTick), tick), staffY(row, degree)]
  const drag = (target, from, to) => {
    // The pointer is captured, so the staff gets everything after the press.
    for (const [node, type, [clientX, clientY]] of [[target, 'pointerdown', from], [host, 'pointermove', to], [host, 'pointerup', to]])
      node.dispatchEvent(new PointerEvent(type, { bubbles: true, button: 0, pointerId: 1, clientX, clientY }))
  }
  return { host, actions, place, drag }
}

it('pulls the end of the picked note to a longer length on the grid, also into the next bar', () => {
  const { host, actions, place, drag } = staff([note('a', 960, 64), note('b', 0, 60)], ['a'])
  drag(host.querySelector('[data-grip]'), place(1440), place(1700))
  expect(actions.resize).toHaveBeenLastCalledWith(['a'], 240)
  drag(host.querySelector('[data-grip]'), place(1440), place(2400))
  expect(actions.resize).toHaveBeenLastCalledWith(['a'], 960)
  // Pulled back past its start, the note keeps one step of the grid.
  drag(host.querySelector('[data-grip]'), place(1440), place(0))
  expect(actions.resize).toHaveBeenLastCalledWith(['a'], -240)
  expect(actions.move).not.toHaveBeenCalled()
})

it('picks the notes that a drag passes within one bar, and whole bars once it leaves the bar', () => {
  const { host, actions, place, drag } = staff([note('a', 0, 64), note('b', 480, 65), note('c', 960, 67), note('d', 2400, 67)])
  drag(host, place(240, -3), place(1200, -3))
  expect(actions.pickAt).toHaveBeenCalledWith({ ids: ['b', 'c'], startTick: 0, tick: 480 })
  expect(actions.selectRange).not.toHaveBeenCalled()
  drag(host, place(240, -3), place(2400, -3))
  expect(actions.selectRange).toHaveBeenCalledWith(0, 1920)
})

const press = (host, id) => {
  host.querySelector('[data-el=paper] [data-note-id="' + id + '"] rect').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, button: 0, pointerId: 1 }))
  host.querySelector('[data-el=paper]').dispatchEvent(new PointerEvent('pointerup', { bubbles: true, button: 0, pointerId: 1 }))
}

/** The whole Studio with two guitar parts of two bars. */
async function studio(parts, bridge = {}) {
  const midi = midiSourceFromTracks([[{ tick: 0, kind: 'meta', type: 0x2f, data: [] }]], { ppq: 480 })
  const sheet = { clock: null, endTick: 3840, sections: [], staves: [] }
  const song = { id: 'duo', title: 'Duo', revision: 'r1', kind: 'phrase', midi, ...describePerformance({ kind: 'phrase', sheet }, midi),
    tracks: [], parts, sheet }
  let current = song, revision = 1
  const command = vi.fn(async request => {
    if (request.op === 'list') return { projects: [current] }
    if (request.op === 'revision') return { revision: current.revision }
    if (request.op === 'save') current = { ...current, ...request, revision: 'r' + ++revision }
    return current
  })
  const host = document.createElement('main')
  document.body.append(host)
  onTestFinished(mountStudio(host, { command, recordDiagnostic: async () => {}, signal: new AbortController().signal, project: song.id,
    remember() {}, recall() {}, createPlayer: () => ({ play() {}, change() {}, move() {}, stop() {}, close() {} }), ...bridge }))
  const field = id => host.querySelector('[data-el=' + id + ']')
  await vi.waitFor(() => expect(field('trackName').textContent).toBe(parts[0].name))
  Object.defineProperty(field('paper'), 'setPointerCapture', { value() {} })
  field('scoreView').click()
  const edit = name => host.querySelector('[data-edit=' + name + ']')
  const bar = number => {
    host.querySelector('[data-tool=jump]').open = true
    host.querySelector('[data-tool=from]').value = String(number)
    host.querySelector('[data-tool=until]').value = ''
    host.querySelector('[data-tool=chooseBars]').requestSubmit()
  }
  const choose = name => [...field('tracks').querySelectorAll('button')].find(button => button.textContent === name).click()
  const saved = async () => {
    field('save').click()
    await vi.waitFor(() => expect(command.mock.calls.some(([request]) => request.op === 'save')).toBe(true))
    const { parts, sheet } = command.mock.calls.findLast(([request]) => request.op === 'save')[0]
    return { sheet, notes: Object.fromEntries(parts.map(part => [part.name,
      part.notes.toSorted((a, b) => a.tick - b.tick).map(n => [n.tick, n.pitch, n.duration])])) }
  }
  return { host, field, edit, bar, choose, saved, command }
}
const lead = notes => ({ id: 'lead', name: 'Lead', channel: 0, program: 27, notes })
const second = notes => ({ id: 'second', name: 'Second', channel: 1, program: 27, notes })

async function chooseVariationKeeper(edit) {
  edit('varyMenu').open = true
  const picker = edit('keeper')
  await vi.waitFor(() => expect([...picker.options].some(option => option.value === 'music-sensei')).toBe(true))
  expect(picker.disabled).toBe(false)
  expect(picker.value).toBe('')
  expect(edit('varySend').disabled).toBe(true)
  picker.value = 'music-sensei'
  picker.dispatchEvent(new Event('change'))
  expect(edit('varySend').disabled).toBe(false)
}

it('asks for the instruments of a song when it opens, also for a part that has no note yet', async () => {
  const bringInstruments = vi.fn(), play = vi.fn()
  await studio([lead([]), { id: 'kit', name: 'Kit', channel: 9, program: 8, notes: [note('a', 0, 36)] }],
    { bringInstruments, createPlayer: () => ({ play, change() {}, move() {}, stop() {}, close() {} }) })
  expect(bringInstruments.mock.calls.flat(2)).toEqual(expect.arrayContaining([{ bank: 0, program: 27 }, { bank: 128, program: 8 }]))
  expect(play).not.toHaveBeenCalled()
})

it('can submit bar and meter edits when the browser would focus main on mouse down', async () => {
  const { host, field, edit } = await studio([lead([note('a', 0, 64), note('b', 1920, 67)])])
  host.tabIndex = -1
  const tool = name => host.querySelector('[data-tool=' + name + ']')
  const submit = (menu, input, button) => {
    input.focus()
    expect(document.activeElement).toBe(input)
    // WebKit's default focus destination for these mouse presses is outside
    // the toolbar. A hidden menu can no longer receive the rest of the click.
    if (button.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, cancelable: true }))) host.focus()
    expect(menu.open).toBe(true)
    button.click()
  }
  const jump = tool('jump'), from = tool('from'), go = tool('chooseBars').querySelector('button')
  jump.open = true
  from.value = '2'
  tool('until').value = '1'
  submit(jump, from, go)
  expect(jump.open).toBe(true)
  expect(field('loopA').valueAsNumber).toBe(0)
  tool('until').value = ''
  submit(jump, tool('until'), go)
  expect(jump.open).toBe(false)
  expect([field('loopA').valueAsNumber, field('loopB').valueAsNumber]).toEqual([4, 8])
  expect(field('save').disabled).toBe(true)
  const meter = edit('meterMenu')
  meter.open = true
  edit('beats').value = '3'
  edit('unit').value = '4'
  submit(meter, edit('beats'), edit('meterOn'))
  expect(meter.open).toBe(false)
  expect(field('save').disabled).toBe(false)
  field('undo').click()
  expect(field('save').disabled).toBe(true)
  jump.open = true
  from.focus()
  // A press between the fields takes focus to the closest focusable ancestor.
  tool('chooseBars').closest('[tabindex]').focus()
  expect(jump.open).toBe(true)
  host.focus()
  expect(jump.open).toBe(false)
})

it('copies a bar of one track over a bar of another track, and undoes that in one step', async () => {
  const { field, bar, choose, saved } = await studio([
    lead([note('a', 0, 64), note('b', 960, 67)]), second([note('x', 1920, 50, 1920), note('y', 0, 52)]),
  ])
  bar(1)
  field('copyNotes').click()
  choose('Second')
  bar(2)
  field('pasteNotes').click()
  field('undo').click()
  expect(field('save').disabled).toBe(true)
  field('redo').click()
  expect((await saved()).notes).toEqual({
    Lead: [[0, 64, 480], [960, 67, 480]], Second: [[0, 52, 480], [1920, 64, 480], [2880, 67, 480]],
  })
})

it('rejoins held notes when returning to A and keeps both fragments with B across saves', async () => {
  const { host, field, bar, choose, saved, command, edit } = await studio([
    lead([note('long', 960, 64, 3840), note('short', 1440, 62, 1440), note('adjacent', 4080, 69)]),
    second([note('borrowed', 2400, 60)]),
  ])
  choose('Second')
  bar(2)
  type(field, 'Control+c')
  choose('Lead')
  bar(2)
  type(field, 'b', 'Control+v')
  press(host, 'adjacent')
  edit('up').click()
  const write = async () => {
    command.mockClear()
    const result = await saved()
    await vi.waitFor(() => expect(host.querySelector('[data-take=A]').disabled).toBe(false))
    expect(result.notes.Second).toEqual([[2400, 60, 480]])
    return result.notes.Lead
  }
  const split = [[960, 64, 960], [1440, 62, 480], [2400, 60, 480], [3840, 64, 960], [4080, 70, 480]]
  const original = [[960, 64, 3840], [1440, 62, 1440], [4080, 70, 480]]
  expect(await write()).toEqual(split)
  type(field, 'a')
  expect(await write()).toEqual(original)
  type(field, 'b')
  expect(await write()).toEqual(split)
  type(field, 'a')
  expect(await write()).toEqual(original)
})

it('refuses to overwrite a split tail, then lets the original ring across it after undo and redo', async () => {
  const { field, bar, choose, saved } = await studio([
    lead([note('through', 0, 64, 4800)]),
    second([note('same', 1920, 64), note('end', 5760, 52)]),
  ])
  choose('Second')
  bar(2)
  type(field, 'Control+c')
  choose('Lead')
  bar(2)
  type(field, 'b', 'Control+v')
  bar(3)
  type(field, 'Control+v')
  expect(field('notice').classList.contains('is-error')).toBe(true)
  field('undo').click()
  expect(field('save').disabled).toBe(true)
  field('redo').click()
  // The same clip still works just past the note. That change is shared.
  bar(4)
  type(field, 'Control+v', 'a')
  expect(field('takes').querySelector('[data-take=A]').getAttribute('aria-pressed')).toBe('true')
  expect((await saved()).notes.Lead).toEqual([[0, 64, 4800], [5760, 64, 480]])
})

it('checks a typed fret and its properties against the inactive sustain after moving the split tail', async () => {
  const { host, field, bar, saved } = await studio([lead([note('through', 0, 64, 4800)])])
  const frets = () => [...field('paper').querySelectorAll('[data-part=tab]')].map(node => node.dataset.noteId)
  bar(2)
  type(field, 'b', 'Control+x')
  const tail = frets().find(id => id !== 'through')
  press(host, tail)
  type(field, 'ArrowUp')
  bar(3)
  field('snap').value = '4'
  field('snap').dispatchEvent(new Event('change'))
  // B freed the open E string here. A still holds E into the third bar.
  type(field, '0', 'Enter')
  expect(field('notice').classList.contains('is-error')).toBe(true)
  expect(new Set(frets())).toEqual(new Set(['through', tail]))
  type(field, '2', 'Enter')
  const added = frets().find(id => id !== 'through' && id !== tail)
  press(host, added)
  expect(field('pitch').value).toBe('66')
  type(field, 'i')
  field('pitch').value = '64'
  field('pitch').dispatchEvent(new Event('input', { bubbles: true }))
  field('apply').click()
  expect(field('notice').classList.contains('is-error')).toBe(true)
  field('cancelProperties').click()
  expect(field('pitch').value).toBe('66')
  type(field, 'a')
  expect(field('takes').querySelector('[data-take=A]').getAttribute('aria-pressed')).toBe('true')
  expect((await saved()).notes.Lead).toEqual([[0, 64, 4800], [3840, 66, 480]])
})

it('keeps a key free for an inactive longer take and allows other pitches at that beat', async () => {
  const { host, field, bar, choose, saved } = await studio([
    lead([note('held', 1920, 64, 2880)]),
    second([note('same', 0, 64), note('other', 480, 67), note('end', 4800, 52)]),
  ])
  bar(2)
  type(field, 'b')
  press(host, 'held')
  host.querySelector('[data-tool=palette] button[title="4분음표"]').click()
  expect(Number(field('duration').value)).toBe(1)
  for (const id of ['same', 'other']) {
    choose('Second')
    press(host, id)
    type(field, 'Control+c')
    choose('Lead')
    bar(3)
    type(field, 'Control+v')
    expect(field('notice').classList.contains('is-error')).toBe(id === 'same')
  }
  type(field, 'a')
  expect((await saved()).notes.Lead).toEqual([[1920, 64, 2880], [3840, 67, 480]])
})

it('keeps a two-bar clip intact if pasting would also overwrite a shared bar', async () => {
  const { host, field, bar, saved } = await studio([lead([note('x', 0, 64), note('y', 1920, 67), note('z', 3840, 69)])])
  bar(1)
  type(field, 'Control+Shift+ArrowRight', 'Meta+c')
  bar(2)
  type(field, 'b', 'Meta+v')
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
  expect(field('paper').querySelector('[data-note-id=z]')).toBeTruthy()
  host.querySelector('[data-t=end]').click()
  type(field, 'Meta+v')
  expect((await saved()).notes.Lead).toEqual([[0, 64, 480], [1920, 64, 480], [3840, 67, 480]])
})

it('rejects a note paste or bar cut across a take boundary without losing the clipboard', async () => {
  const { host, field, bar, choose, saved } = await studio([
    lead([note('a', 0, 64), note('b', 2400, 67)]), second([note('c', 2880, 50)]),
  ])
  type(field, 'Meta+a', 'Meta+c')
  choose('Second')
  bar(1)
  type(field, 'b', 'Meta+v')
  expect(field('save').disabled).toBe(true)
  type(field, 'Control+Shift+ArrowRight', 'Control+x')
  expect(field('undo').disabled).toBe(true)
  host.querySelector('[data-t=end]').click()
  bar(1)
  type(field, 'Meta+v')
  expect((await saved()).notes.Second).toEqual([[0, 64, 480], [2400, 67, 480], [2880, 50, 480]])
})

it('copies what sounds in a bar, and leaves what sounds past the bar that it goes over', async () => {
  const { field, bar, choose, saved } = await studio([lead([note('a', 960, 64, 1920)]), second([note('x', 960, 50, 1920)])])
  bar(2)
  field('copyNotes').click()
  choose('Second')
  bar(1)
  field('pasteNotes').click()
  expect((await saved()).notes).toEqual({ Lead: [[960, 64, 1920]], Second: [[0, 64, 960], [1920, 50, 960]] })
})

it('pastes every copied track or none of them', async () => {
  const { host, field, bar, choose, saved } = await studio([lead([note('a', 0, 64), note('b', 1920, 67)]), second([note('x', 0, 50)])])
  bar(1)
  field('copyTracks').value = 'every'
  field('copyNotes').click()
  choose('Second')
  host.querySelector('[data-tool=drop]').click()
  bar(2)
  field('pasteNotes').click()
  expect(field('message').textContent).toContain('Second')
  expect((await saved()).notes).toEqual({ Lead: [[0, 64, 480], [1920, 67, 480]] })
})

it('cuts bars to rests and pastes them between other bars of every track', async () => {
  const { field, edit, bar, saved } = await studio([lead([note('a', 0, 64), note('b', 1920, 67)]), second([note('x', 0, 50), note('y', 1920, 52)])])
  bar(2)
  field('copyTracks').value = 'every'
  field('cutNotes').click()
  bar(1)
  edit('pasteBetween').click()
  expect((await saved()).notes).toEqual({ Lead: [[0, 67, 480], [1920, 64, 480]], Second: [[0, 52, 480], [1920, 50, 480]] })
})

it('cuts only the picked note when the button is pressed twice, and pastes it at the place that it came from', async () => {
  const { host, field, saved } = await studio([lead([note('a', 0, 64), note('b', 960, 67)])])
  press(host, 'a')
  field('cutNotes').click()
  field('cutNotes').click()
  expect([...field('paper').querySelectorAll('[data-note-id]')].every(({ dataset }) => dataset.noteId === 'b')).toBe(true)
  expect(field('paper').querySelector('[data-note-id=b]')).toBeTruthy()
  field('pasteNotes').click()
  expect((await saved()).notes).toEqual({ Lead: [[0, 64, 480], [960, 67, 480]] })
})

it('marks the note value of the picked note, and a rhythm changes that note from the value that it has', async () => {
  const { host, field, saved } = await studio([lead([note('a', 0, 64, 480), note('b', 1920, 67)])])
  const value = () => [...host.querySelectorAll('[data-tool=palette] button')].findIndex(button => button.getAttribute('aria-pressed') === 'true')
  const next = value()
  press(host, 'a')
  expect([1, 2, 4, 8][value()]).toBe(4)
  expect(value()).not.toBe(next)
  expect(host.querySelector('[data-tool=palette]').contains(field('feel'))).toBe(true)
  field('rollView').click()
  expect(field('rollTools').contains(field('feel'))).toBe(true)
  field('scoreView').click()
  press(host, 'a')
  field('feel').value = 'dotted'
  field('feel').dispatchEvent(new Event('change'))
  expect((await saved()).notes).toEqual({ Lead: [[0, 64, 720], [1920, 67, 480]] })
})

it('opens the bars on view when V goes from the score to the piano roll and back', async () => {
  const { field } = await studio([lead(Array.from({ length: 40 }, (_, bar) => note('n' + bar, bar * 1920, 64)))])
  const paper = field('paper'), roll = field('roll').querySelector('canvas')
  Object.defineProperties(paper, {
    clientWidth: { value: 900 }, clientHeight: { value: 400 }, scrollTop: { writable: true, value: 0 }, scrollLeft: { writable: true, value: 0 },
  })
  vi.spyOn(roll, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 862, 333))
  Object.defineProperty(roll, 'setPointerCapture', { value() {} })
  field('scoreView').click()
  const v = target => target.dispatchEvent(new KeyboardEvent('keydown', { key: 'v', bubbles: true, cancelable: true }))
  const onView = () => [...paper.querySelectorAll('[data-part=staff][data-note-id]')].filter(head => {
    const y = Number(head.querySelector('rect').getAttribute('y')) - paper.scrollTop
    return y >= 0 && y < 400
  }).map(head => Number(head.dataset.noteId.slice(1)))
  // A click at the left edge of the roll puts a note where its page begins.
  const pageStart = () => {
    for (const type of ['pointerdown', 'pointerup'])
      roll.dispatchEvent(new PointerEvent(type, { button: 0, pointerId: 1, clientX: 64, clientY: 150 }))
    const beat = field('tick').valueAsNumber
    field('undo').click()
    return beat / 4
  }
  while (!onView().includes(29)) {
    paper.scrollTop += 200
    paper.dispatchEvent(new Event('scroll'))
  }
  const seen = onView()
  v(paper)
  expect(field('rollView').getAttribute('aria-pressed')).toBe('true')
  const page = pageStart()
  expect(seen.some(bar => bar >= page && bar < page + 4)).toBe(true)
  for (let i = 0; i < 4; i++) field('prev').click()
  const earlier = pageStart()
  expect(earlier).toBeLessThan(seen[0])
  v(roll)
  expect(field('scoreView').getAttribute('aria-pressed')).toBe('true')
  expect(onView()).toContain(earlier)
  // A field keeps the letter.
  v(field('pitch'))
  expect(field('scoreView').getAttribute('aria-pressed')).toBe('true')
})

it('repeats the bars that are selected, and opens the meter of the selected note from the transport', async () => {
  const change = vi.fn()
  const { host, field, edit, bar } = await studio([lead([note('a', 0, 64), note('b', 1920, 67)])], {
    createPlayer: () => ({ play() {}, change, move() {}, stop() {}, close() {} }),
  })
  bar(2)
  field('loop').click()
  expect(change.mock.lastCall[1].repeat).toEqual({ startTick: 1920, endTick: 3840 })
  // Another selection does not change what repeats.
  bar(1)
  expect([field('loopA').value, field('loopB').value]).toEqual(['4', '8'])
  field('loop').click()
  expect(change.mock.lastCall[1].repeat).toBeNull()
  // The bar was selected while another one repeated. Selecting it again takes it over.
  bar(1)
  expect([field('loopA').value, field('loopB').value]).toEqual(['0', '4'])
  press(host, 'b')
  field('meter').click()
  expect([edit('meterMenu').open, edit('notes').hidden]).toEqual([true, true])
})

it('makes the picked note longer from the row of buttons, pushing the next note of the same pitch and then tying it', async () => {
  const { host, field, edit, bar, saved } = await studio([lead([note('a', 0, 64), note('b', 480, 64), note('c', 1920, 60)])])
  bar(1)
  expect(edit('notes').hidden).toBe(true)
  press(host, 'a')
  expect(edit('notes').hidden).toBe(false)
  expect(edit('scope').textContent).toBe('음 1개')
  edit('longer').click()
  expect(field('message').textContent).toContain('1개를 함께 밀었습니다')
  edit('hold').click()
  expect((await saved()).notes).toEqual({ Lead: [[0, 64, 1440], [1920, 60, 480]] })
})

it('saves, asks a Keeper for a variation of the selected bars, and puts the answer in their place as one edit', async () => {
  let record
  const action = vi.fn(async (kind, fields) => {
    if (kind === 'list_arrangements') return { items: record ? [record] : [], next_offset: null }
    if (kind === 'request_arrangement') record = { ...fields, state: 'requested' }
    return record
  })
  const notify = vi.fn(async () => {})
  const { host, field, edit, bar, saved } = await studio([lead([note('a', 0, 64), note('b', 960, 67), note('c', 1920, 60), note('d', 2880, 62)])], {
    arrangements: { action, notify }, keeperAccess: { list: async () => ({ items: ['music-sensei'], next_offset: null }) },
  })
  bar(2)
  field('cutNotes').click()
  bar(1)
  await chooseVariationKeeper(edit)
  edit('wish').value = '셋잇단을 넣어 줘'
  edit('varyForm').requestSubmit()
  await vi.waitFor(() => expect(notify).toHaveBeenCalledOnce())
  const request = notify.mock.calls[0][0]
  expect(request).toMatchObject({ project_id: 'duo', expected_revision: 'r2', part_id: 'lead', start_tick: 0, end_tick: 1920,
    replace: true, keeper: 'music-sensei', instruction: '셋잇단을 넣어 줘' })
  expect(edit('varyMenu').open).toBe(false)

  record = { ...record, state: 'proposed', channel: 3, new_part: { name: 'Variation', program: 0 },
    notes: [{ tick: 0, duration: 960, pitch: 72, velocity: 80 }, { tick: 960, duration: 960, pitch: 71, velocity: 80 }] }
  const panel = name => host.querySelector('[data-el=arrangePanel] [data-k=' + name + ']')
  panel('refresh').click()
  await vi.waitFor(() => expect(panel('put').closest('[hidden]')).toBeNull())
  panel('put').click()
  field('undo').click()
  expect(field('save').disabled).toBe(true)
  field('redo').click()
  expect((await saved()).notes).toEqual({ Lead: [[0, 72, 960], [960, 71, 960]] })
  expect(action.mock.calls.some(([kind]) => kind === 'apply_arrangement')).toBe(false)
})

it('ends the comparison where its bars become other ones, by an undo from before it or by a new bar', async () => {
  const { host, field, edit, bar, saved } = await studio([lead([note('a', 0, 64), note('b', 1920, 67)])])
  const take = name => host.querySelector('[data-take=' + name + ']')
  const higher = () => { press(host, 'a'); edit('up').click() }
  bar(1)
  edit('after').click()
  bar(1)
  edit('compare').click()
  take('B').click()
  higher()
  take('A').click()
  for (const [name, hidden] of [['B', false], ['B', false], [null, true]]) {
    field('undo').click()
    expect(field('takes').hidden).toBe(hidden)
    if (name) expect(take(name).getAttribute('aria-pressed')).toBe('true')
  }
  expect(field('save').disabled).toBe(true)
  bar(1)
  edit('compare').click()
  take('B').click()
  higher()
  bar(1)
  edit('after').click()
  expect(field('takes').hidden).toBe(true)
  // What was heard last is what stays.
  expect((await saved()).notes).toEqual({ Lead: [[0, 65, 480], [3840, 67, 480]] })
})

const rightClick = (target, at) => target.dispatchEvent(
  new PointerEvent('contextmenu', { bubbles: true, cancelable: true, button: 2, pointerType: 'mouse', ...at }))
const entry = (host, name) => [...host.querySelectorAll('.ms-context-menu button')].find(button => button.firstChild.textContent === name)

it('changes the note under a right click, or all picked notes when it is one of them', async () => {
  const { host, saved } = await studio([lead([note('a', 0, 64), note('b', 480, 67), note('c', 960, 71)])])
  const at = id => host.querySelector('[data-el=paper] [data-note-id=' + id + '] rect')
  press(host, 'a')
  // The browser does not open its own menu.
  expect(rightClick(at('b'))).toBe(false)
  entry(host, '반음 올리기').click()
  expect(host.querySelector('.ms-context-menu').hidden).toBe(true)
  host.querySelector('[data-el=paper]').dispatchEvent(new KeyboardEvent('keydown', { key: 'a', code: 'KeyA', ctrlKey: true, bubbles: true }))
  rightClick(at('c'))
  entry(host, '길게').click()
  expect((await saved()).notes).toEqual({ Lead: [[0, 64, 960], [480, 68, 960], [960, 71, 960]] })
})

it('cuts the picked note once, however long the keys are held', async () => {
  const { host, field, saved } = await studio([lead([note('a', 0, 64), note('b', 480, 67), note('c', 960, 71)])])
  press(host, 'a')
  for (const repeat of [false, true, true, true])
    field('paper').dispatchEvent(new KeyboardEvent('keydown', { key: 'x', code: 'KeyX', ctrlKey: true, repeat, bubbles: true, cancelable: true }))
  expect((await saved()).notes).toEqual({ Lead: [[480, 67, 480], [960, 71, 480]] })
})

it('takes the second digit of a fret after a visit to another window', async () => {
  const { host, field, saved } = await studio([lead([note('a', 0, 67)])])
  const paper = field('paper'), ask = key => paper.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  press(host, 'a')
  ask('1')
  // The window lost the focus, and in the page it is where it was.
  expect(document.activeElement).toBe(paper)
  paper.dispatchEvent(new FocusEvent('blur'))
  ask('2')
  ask('Enter')
  expect((await saved()).notes).toEqual({ Lead: [[0, 76, 480]] })
})

it('tells versions apart in which only the string of a note differs', () => {
  const part = lead([note('a', 0, 64)]), draft = { tracks: [], parts: [part] }, bars = { startTick: 0, endTick: 1920 }
  const onString = string => fingering(draft, part, [{ id: 'a', string }])
  expect([isSameIn(bars, onString(2), onString(3)), isSameIn(bars, onString(2), onString(2))]).toEqual([false, true])
})

it('leaves a fret that is being typed alone until something is chosen from the menu', async () => {
  const { host, field, saved } = await studio([lead([note('a', 0, 67)])])
  const paper = field('paper'), ask = (key, target = paper) =>
    target.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  const head = () => host.querySelector('[data-el=paper] [data-note-id=a] rect')
  press(host, 'a')
  ask('5')
  rightClick(head())
  ask('Escape', document.activeElement)
  expect([document.activeElement, field('undo').disabled]).toEqual([paper, true])
  rightClick(head())
  entry(host, '길게').click()
  expect((await saved()).notes).toEqual({ Lead: [[0, 69, 960]] })
})

it.each(['wheel', 'resize'])('does not apply a pending fret when %s dismisses the menu', async type => {
  const { host, field } = await studio([lead([note('a', 0, 67)])])
  const paper = field('paper')
  press(host, 'a')
  paper.dispatchEvent(new KeyboardEvent('keydown', { key: '5', bubbles: true, cancelable: true }))
  rightClick(paper.querySelector('[data-note-id=a] rect'))
  const menu = host.querySelector('.ms-context-menu')
  expect(menu.hidden).toBe(false)
  if (type === 'wheel') paper.dispatchEvent(new WheelEvent(type, { bubbles: true }))
  else window.dispatchEvent(new Event(type))
  expect(menu.hidden).toBe(true)
  expect(field('undo').disabled).toBe(true)
  expect(field('save').disabled).toBe(true)
  // It is still being typed, and goes in as the focus leaves the score.
  field('play').focus()
  expect(field('undo').disabled).toBe(false)
})

it('does not apply a pending fret when opening a menu on another note', async () => {
  const { host, field } = await studio([lead([note('a', 0, 67), note('b', 480, 71)])])
  const paper = field('paper')
  press(host, 'a')
  paper.dispatchEvent(new KeyboardEvent('keydown', { key: '5', bubbles: true, cancelable: true }))
  expect(rightClick(paper.querySelector('[data-note-id=b] rect'))).toBe(false)
  const menu = host.querySelector('.ms-context-menu')
  expect(menu.hidden).toBe(false)
  document.activeElement.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
  expect(menu.hidden).toBe(true)
  expect(field('undo').disabled).toBe(true)
  expect(field('save').disabled).toBe(true)
})

it('deletes the bar in which a fret was being typed, not the one that the cursor goes on to', async () => {
  const { host, field, bar, saved } = await studio([lead([note('b', 1920, 67)])])
  bar(1)
  // A whole note takes the cursor to the next bar.
  host.querySelector('[data-tool=palette] button').click()
  field('paper').dispatchEvent(new KeyboardEvent('keydown', { key: '5', bubbles: true, cancelable: true }))
  // The key for a menu.
  field('paper').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true }))
  entry(host, '마디 삭제').click()
  expect((await saved()).notes).toEqual({ Lead: [[0, 67, 480]] })
})

it('shows the same span in both score controls throughout a lane drag on either track', async () => {
  const { host, field, edit } = await studio([lead([note('a', 0, 64)]), second([])])
  press(host, 'a')
  const labels = () => [edit('scope').textContent, field('noteName').textContent]
  for (const [i, lane] of [...field('tracks').querySelectorAll('canvas[data-range]')].entries()) {
    vi.spyOn(lane, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 400, 35))
    Object.defineProperty(lane, 'setPointerCapture', { value() {} })
    const drag = (type, clientX) => lane.dispatchEvent(new PointerEvent(type, {
      bubbles: true, button: 0, clientX, clientY: 15, pointerId: 1,
    }))
    const [from, to] = i ? [150, 50] : [50, 150]
    drag('pointerdown', from)
    const initial = i ? '2마디' : '1마디'
    expect(labels()).toEqual([initial, initial])
    const position = field('seek').value
    drag('pointermove', to)
    expect(labels()).toEqual(['1–2마디', '1–2마디'])
    drag('pointermove', from + 12)
    expect(labels()).toEqual([initial, initial])
    drag('pointerup', to)
    expect(labels()).toEqual(['1–2마디', '1–2마디'])
    expect(field('seek').value).toBe(position)
    expect(field('trackChoice').value).toBe(i ? 'second' : 'lead')
  }
})

it('pastes into the bar and the track under a right click while the song stays where it is', async () => {
  const move = vi.fn()
  const { host, field, bar, saved } = await studio([lead([note('a', 0, 64)]), second([])], {
    createPlayer: () => ({ play() {}, change() {}, move, stop() {}, close() {} }),
  })
  bar(1)
  field('copyNotes').click()
  const lane = field('tracks').querySelectorAll('canvas[data-range]')[1]
  vi.spyOn(lane, 'getBoundingClientRect').mockReturnValue(new DOMRect(0, 0, 400, 35))
  const before = field('seek').value
  rightClick(lane, { clientX: 300 })
  expect(field('seek').value).toBe(before)
  entry(host, '붙여넣기').click()
  expect((await saved()).notes).toEqual({ Lead: [[0, 64, 480]], Second: [[1920, 64, 480]] })
})

it('mutes the track under a right click, and lets the keyboard walk and leave the menu', async () => {
  const { host, field } = await studio([lead([note('a', 0, 64)]), second([note('x', 0, 50)])])
  const rows = field('tracks').querySelectorAll('.ms-track-row')
  rightClick(rows[1])
  entry(host, '음소거').click()
  expect([...rows].map(row => row.querySelector('[data-mix=mute]').getAttribute('aria-pressed'))).toEqual(['false', 'true'])
  rightClick(rows[1])
  expect(entry(host, '음소거').getAttribute('aria-checked')).toBe('true')
  const menu = host.querySelector('.ms-context-menu')
  const key = name => document.activeElement.dispatchEvent(new KeyboardEvent('keydown', { key: name, bubbles: true, cancelable: true }))
  key('ArrowDown')
  key('ArrowDown')
  expect(document.activeElement).toBe(entry(host, '솔로'))
  key('Escape')
  expect(menu.hidden).toBe(true)
})

it('visits the transport from a picked note in either editor and comes back without clearing it', async () => {
  const { host, field } = await studio([lead([note('a', 0, 67)]), second([])])
  press(host, 'a')
  const menu = field('toolChoice'), trigger = menu.querySelector('summary')
  const key = (key, extra = {}) => document.activeElement.dispatchEvent(new KeyboardEvent('keydown', {
    key, bubbles: true, cancelable: true, ...extra,
  }))
  for (const view of ['score', 'roll']) {
    if (view === 'roll') field('rollView').click()
    const editor = view === 'score' ? field('paper') : field('roll').querySelector('canvas')
    editor.focus()
    expect(key('F10', { altKey: true })).toBe(false)
    expect(document.activeElement).toBe(trigger)
    expect(menu.open).toBe(false)
    // The browser opens a details element on Enter. Escape inside the
    // shelf closes just this menu, even if focus was on a checkbox.
    menu.open = true
    menu.querySelector('input[value=metronome]').focus()
    key('Escape')
    expect(menu.open).toBe(false)
    expect(document.activeElement).toBe(trigger)
    field(view === 'score' ? 'play' : 'seek').focus()
    key('Escape')
    expect(document.activeElement).toBe(editor)
    expect(field('pitch').valueAsNumber).toBe(67)
    expect(field('apply').disabled).toBe(false)
    expect(field('undo').disabled).toBe(true)
  }
})

it('keeps the note if the original score has hidden the editor during the visit', async () => {
  const { host, field } = await studio([lead([note('a', 0, 67)])])
  press(host, 'a')
  const paper = field('paper')
  paper.dispatchEvent(new KeyboardEvent('keydown', { key: 'F10', altKey: true, bubbles: true, cancelable: true }))
  const button = field('toolChoice').querySelector('summary')
  expect(document.activeElement).toBe(button)
  paper.hidden = true
  expect(button.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))).toBe(false)
  expect(document.activeElement).toBe(button)
  expect(field('pitch').valueAsNumber).toBe(67)
  expect(field('apply').disabled).toBe(false)
})

it('leaves an input, a drag and an ordinary button visit alone', async () => {
  const { host, field } = await studio([lead([note('a', 0, 67)])])
  press(host, 'a')
  const paper = field('paper'), button = field('toolChoice').querySelector('summary')
  const key = (key, init) => document.activeElement.dispatchEvent(new KeyboardEvent('keydown', {
    key, bubbles: true, cancelable: true, ...init,
  }))
  paper.focus()
  for (const extra of [{}, { shiftKey: true }, { altKey: true, ctrlKey: true }, { altKey: true, isComposing: true }]) {
    expect(key('F10', extra)).toBe(true)
    expect(document.activeElement).toBe(paper)
  }
  key('i')
  expect(document.activeElement).toBe(field('pitch'))
  expect(key('F10', { altKey: true })).toBe(true)
  expect(document.activeElement).toBe(field('pitch'))
  key('Escape')
  expect(document.activeElement).toBe(paper)
  const hit = paper.querySelector('[data-note-id=a] rect')
  hit.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, button: 0, pointerId: 7 }))
  key('F10', { altKey: true })
  expect(document.activeElement).toBe(paper)
  paper.dispatchEvent(new PointerEvent('pointerup', { bubbles: true, button: 0, pointerId: 7 }))
  key('F10', { altKey: true })
  expect(document.activeElement).toBe(button)
  paper.focus()
  button.focus()
  key('Escape')
  expect(document.activeElement).toBe(button)
  const menu = field('toolChoice'), choice = menu.querySelector('input[value=metronome]')
  const down = buttonNumber => button.dispatchEvent(new MouseEvent('mousedown', {
    button: buttonNumber, bubbles: true, cancelable: true,
  }))
  expect(down(0)).toBe(true)
  menu.open = true
  choice.focus()
  expect(down(2)).toBe(true)
  expect(document.activeElement).toBe(choice)
  expect(down(0)).toBe(false)
  expect(document.activeElement).toBe(button)
  expect(menu.open).toBe(true)
  button.click()
  expect(menu.open).toBe(false)
})

it('lets Space reopen the menu after Escape and play again after a click without moving focus', async () => {
  const play = vi.fn()
  const { field } = await studio([lead([note('a', 0, 67)])],
    { createPlayer: () => ({ play, change() {}, move() {}, stop() {}, close() {} }) })
  const menu = field('toolChoice'), trigger = menu.querySelector('summary')
  // Simulate WebKit/Chromium pointer focus with no native focus ring.
  const matches = trigger.matches.bind(trigger)
  vi.spyOn(trigger, 'matches').mockImplementation(selector => selector === ':focus-visible' ? false : matches(selector))
  trigger.focus()
  trigger.click()
  expect(menu.open).toBe(true)
  trigger.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
  expect(document.activeElement).toBe(trigger)
  expect(menu.open).toBe(false)
  const space = () => trigger.dispatchEvent(new KeyboardEvent('keydown', { key: ' ', code: 'Space', bubbles: true, cancelable: true }))
  const down = (button, ctrlKey = false) => trigger.dispatchEvent(new MouseEvent('mousedown', { button, ctrlKey, bubbles: true, cancelable: true }))
  expect(space()).toBe(true)
  down(2)
  down(0, true)
  expect(space()).toBe(true)
  expect(play).not.toHaveBeenCalled()
  down(0)
  trigger.click()
  expect(menu.open).toBe(true)
  down(0)
  trigger.click()
  expect(menu.open).toBe(false)
  expect(document.activeElement).toBe(trigger)
  expect(space()).toBe(false)
  await vi.waitFor(() => expect(play).toHaveBeenCalledTimes(1))
})

it('shows a button that somebody took out, also when the Studio is opened again', async () => {
  let kept = {}
  const buttons = { read: () => kept, write: chosen => { kept = chosen } }
  const away = ({ field }) => ['metronome', 'gpEditor'].map(name => field(name).classList.contains('is-away'))
  const choose = ({ field }, id) => field('toolChoice').querySelector('input[value=' + id + ']').click()
  const first = await studio([lead([])], { buttons })
  expect(away(first)).toEqual([true, false])
  choose(first, 'metronome')
  choose(first, 'gp')
  expect(away(first)).toEqual([false, true])
  const again = await studio([lead([])], { buttons })
  expect(away(again)).toEqual([false, true])
  again.host.querySelector('[data-shelf=first]').click()
  expect(away(again)).toEqual([true, false])
})

it('goes on comparing at another tempo, and hears B before the page around the Studio does', async () => {
  const around = vi.fn(event => event.defaultPrevented)
  document.addEventListener('keydown', around)
  onTestFinished(() => document.removeEventListener('keydown', around))
  const { host, field, edit, bar, saved } = await studio([lead([note('a', 0, 64)])])
  const take = name => host.querySelector('[data-take=' + name + ']')
  bar(1)
  edit('compare').focus()
  edit('compare').click()
  expect(document.activeElement).toBe(take('A'))
  document.activeElement.blur()
  document.body.dispatchEvent(new KeyboardEvent('keydown', { key: 'b', code: 'KeyB', bubbles: true, cancelable: true }))
  expect(around).toHaveLastReturnedWith(true)
  expect(take('B').getAttribute('aria-pressed')).toBe('true')
  press(host, 'a')
  edit('up').click()
  bar(1)
  edit('bpm').value = '90'
  edit('tempoForm').requestSubmit()
  expect(field('takes').hidden).toBe(false)
  take('A').click()
  const { sheet, notes } = await saved()
  expect(sheet.clock.tempos[0].bpm).toBeCloseTo(90, 2)
  expect(notes).toEqual({ Lead: [[0, 64, 480]] })
})

it('has a Keeper vary bars of drums, and offers the answer only in their place', async () => {
  let record
  const action = vi.fn(async (kind, fields) => {
    if (kind === 'list_arrangements') return { items: record ? [record] : [], next_offset: null }
    if (kind === 'request_arrangement') record = { ...fields, state: 'proposed', channel: 9, new_part: { name: 'Beat', percussion: true },
      notes: [{ tick: 0, duration: 240, pitch: 38, velocity: 80 }, { tick: 480, duration: 240, pitch: 42, velocity: 80 }] }
    return record
  })
  const kit = { id: 'kit', name: 'Kit', channel: 9, notes: [note('a', 0, 38), note('b', 960, 36), note('c', 1920, 38)] }
  const { host, field, edit, bar, saved } = await studio([kit], {
    arrangements: { action, notify: vi.fn() }, keeperAccess: { list: async () => ({ items: ['music-sensei'], next_offset: null }) },
  })
  bar(1)
  expect(edit('varyMenu').hidden).toBe(false)
  await chooseVariationKeeper(edit)
  edit('wish').value = '마지막 박에 필인'
  edit('varyForm').requestSubmit()
  const panel = name => host.querySelector('[data-el=arrangePanel] [data-k=' + name + ']')
  await vi.waitFor(() => expect(panel('put').closest('[hidden]')).toBeNull())
  // A second set of drums would clash with the one that stays.
  expect([panel('swap').hidden, panel('take').hidden, panel('apply').hidden]).toEqual([false, true, true])
  panel('put').click()
  // The beat from before is one button away.
  const take = name => host.querySelector('[data-take=' + name + ']')
  expect(take('B').getAttribute('aria-pressed')).toBe('true')
  take('A').click()
  // As it was saved, so there is nothing to save.
  expect(field('save').disabled).toBe(true)
  take('B').click()
  expect((await saved()).notes).toEqual({ Kit: [[0, 38, 240], [480, 42, 240], [1920, 38, 480]] })
})

it('does not send the bars when the song could not be saved first', async () => {
  const action = vi.fn(async () => ({ items: [], next_offset: null }))
  const { field, edit, bar, command } = await studio([lead([note('a', 0, 64), note('b', 1920, 67)])], {
    arrangements: { action, notify: vi.fn() }, keeperAccess: { list: async () => ({ items: ['music-sensei'], next_offset: null }) },
  })
  bar(2)
  field('cutNotes').click()
  bar(1)
  await chooseVariationKeeper(edit)
  command.mockRejectedValueOnce(new Error('디스크가 가득 찼습니다.'))
  edit('wish').value = '더 단순하게'
  edit('varyForm').requestSubmit()
  await vi.waitFor(() => expect(edit('varyHint').textContent).toContain('저장을 마치지 못해'))
  expect(action.mock.calls.some(([kind]) => kind === 'request_arrangement')).toBe(false)
  expect(edit('wish').value).toBe('더 단순하게')
  expect(field('save').disabled).toBe(false)
})

it('keeps the wish and the menu until the request is there, and sends the same one again', async () => {
  const asked = []
  const action = vi.fn(async (kind, fields) => {
    if (kind === 'list_arrangements') return { items: [], next_offset: null }
    if (kind === 'request_arrangement') asked.push(fields)
    if (asked.length === 1) throw new Error('서버에 닿지 못했습니다.')
    return { ...fields, state: 'requested' }
  })
  const { edit, bar } = await studio([lead([note('a', 0, 64), note('b', 1920, 67)])], {
    arrangements: { action, notify: vi.fn(async () => {}) }, keeperAccess: { list: async () => ({ items: ['music-sensei'], next_offset: null }) },
  })
  bar(1)
  await chooseVariationKeeper(edit)
  edit('wish').value = '더 단순하게'
  edit('varyForm').requestSubmit()
  await vi.waitFor(() => expect(edit('varyHint').textContent).toBe('서버에 닿지 못했습니다.'))
  expect([edit('wish').value, edit('varyMenu').open]).toEqual(['더 단순하게', true])
  edit('varyForm').requestSubmit()
  await vi.waitFor(() => expect(edit('varyMenu').open).toBe(false))
  expect(edit('wish').value).toBe('')
  expect(asked[1]).toEqual(asked[0])
})

it('sets a key by name from a bar to the end, and keeps it for bars that are added there', async () => {
  const { host, edit, bar, saved } = await studio([lead([note('a', 0, 64), note('b', 1920, 66)])])
  bar(2)
  edit('signMenu').open = true
  expect(edit('sign').value).toBe('C major')
  edit('sign').value = 'G major'
  edit('signForm').requestSubmit(edit('signOn'))
  expect(edit('signNow').textContent).toBe('G장조')
  expect(host.querySelectorAll('[data-el=paper] [data-key-sign]').length).toBe(1)
  bar(2)
  edit('after').click()
  const { sheet, notes } = await saved()
  expect(sheet.sections).toEqual([{ startTick: 1920, endTick: 5760, tonic: 'G', scale: 'major', chord: null }])
  expect(notes).toEqual({ Lead: [[0, 64, 480], [1920, 66, 480]] })
})

it('plays a scale over and over in time, lights the fret that sounds, and stops for an edit of the song', async () => {
  const players = []
  const createPlayer = listener => {
    const player = { listener, play: vi.fn(), change: vi.fn(), move() {}, stop: vi.fn(), close() {} }
    players.push(player)
    return player
  }
  const { host, field, bar } = await studio([lead([note('a', 0, 64), note('b', 1920, 67)])], { createPlayer })
  const before = players.length
  const drill = name => host.querySelector('[data-el=scalePractice] [data-scale=' + name + ']')
  field('scales').click()
  drill('tonic').value = 'A'
  drill('scale').value = 'minor pentatonic'
  drill('scale').dispatchEvent(new Event('change'))
  expect(drill('tones').textContent).toBe('A C D E G')
  expect(drill('place').selectedOptions[0].textContent).toContain('5–8프렛')
  drill('run').click()
  const player = players[before]
  // A new speed while the bar is counted counts a whole bar again.
  drill('faster').click()
  expect(player.play).toHaveBeenCalledTimes(2)
  expect(player.change).not.toHaveBeenCalled()
  const [, wish, from] = player.play.mock.lastCall
  expect([wish.metronome, wish.countIn, wish.repeat, from]).toEqual([true, true, { startTick: 0, endTick: 3840 }, 0])
  const lit = () => [...host.querySelectorAll('[data-el=scalePractice] .is-sounding')].map(cell => [cell.dataset.string, cell.dataset.fret])
  player.listener.place(250)
  expect(lit()).toEqual([['6', '8']])
  // A new speed goes on from the same note.
  drill('faster').click()
  expect(player.change).toHaveBeenCalledOnce()
  expect(player.play).toHaveBeenCalledTimes(2)
  // The player goes on after a change that failed. The exercise that it plays has to stop with the form.
  player.stop.mockClear()
  player.listener.failed(new Error('악기를 받지 못했습니다.'), true)
  expect(player.stop).toHaveBeenCalled()
  expect(drill('run').textContent).toBe('따라 치기')
  drill('run').click()
  player.stop.mockClear()
  bar(2)
  field('cutNotes').click()
  expect(player.stop).toHaveBeenCalled()
  expect(lit()).toEqual([])
  expect(drill('run').textContent).toBe('따라 치기')
})

it('practises a scale that the song put together by hand, and then the named one of the next song', () => {
  const panel = document.createElement('details')
  document.body.append(panel)
  const practice = scalePractice(panel, Object.fromEntries(['createPlayer', 'sound', 'quiet', 'began', 'preview', 'fail'].map(name => [name, vi.fn()])))
  onTestFinished(() => practice.close())
  const track = { id: 'lead', notes: [], channel: 0, program: 27 }
  const tonesOf = key => {
    practice.update({ track, fretboard: scoreFretboard(undefined, track), key })
    return panel.querySelector('[data-scale=tones]').textContent
  }
  panel.open = true
  expect(tonesOf({ tonic: 'A', scale: '1 2 b3 5 6' })).toBe('A B C E F♯')
  expect(tonesOf({ tonic: 'G', scale: 'major' })).toBe('G A B C D E F♯')
})

it('teaches one edit at a time on the practice score, and goes on only when it has been done', async () => {
  onTestFinished(() => window.localStorage.clear())
  const listeners = []
  const createPlayer = listener => {
    listeners.push(listener)
    return { play() { listener.began() }, change() {}, move() {}, stop() {}, close() {} }
  }
  const { host, field, edit, bar, choose, command } = await studio([lead([]), second([])], { createPlayer })
  const lesson = name => host.querySelector('[data-lesson=' + name + ']')
  const at = () => Number(lesson('title').textContent.match(/(\d+)\/\d+/)?.[1])
  const marked = () => [...host.querySelectorAll('.is-lesson-target')]
  field('learn').click()
  await vi.waitFor(() => expect(field('lesson').hidden).toBe(false))
  expect(command.mock.calls.some(([request]) => request.op === 'new' && request.instrument === 'guitar')).toBe(true)
  field('insert').click()
  expect(at()).toBe(1)
  field('insert').click()
  expect(at()).toBe(2)
  // A change that was not asked for does not count.
  const first = () => host.querySelector('[data-el=paper] [data-note-id] rect')
  const pick = () => {
    first().dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, button: 0, pointerId: 1 }))
    field('paper').dispatchEvent(new PointerEvent('pointerup', { bubbles: true, button: 0, pointerId: 1 }))
  }
  pick()
  expect(marked()).toEqual([edit('longer')])
  edit('up').click()
  expect(at()).toBe(2)
  edit('longer').click()
  expect(at()).toBe(3)
  field('undo').click()
  expect(at()).toBe(4)
  pick()
  for (let presses = 0; presses < 8 && at() === 4; presses++) edit('hold').click()
  expect(at()).toBe(5)
  // Bars go in only once bars are selected. A picked note has to be let go of first.
  expect(marked()).toEqual([edit('toBars')])
  // The note over the bar line is cut in two by the bar that goes between.
  bar(1)
  edit('after').click()
  expect(at()).toBe(6)
  bar(1)
  expect(marked()).toEqual([field('copyNotes')])
  field('copyNotes').click()
  expect(marked()).toEqual([field('pasteNotes')])
  choose('Second')
  bar(2)
  expect(at()).toBe(6)
  field('pasteNotes').click()
  expect(at()).toBe(7)
  edit('beats').value = '3'
  edit('unit').value = '4'
  edit('meterForm').requestSubmit()
  expect(at()).toBe(8)
  edit('sign').value = 'G major'
  edit('signForm').requestSubmit()
  expect(at()).toBe(9)
  field('play').click()
  expect(at()).toBe(10)
  field('scales').click()
  host.querySelector('[data-scale=run]').click()
  expect(lesson('skip').hidden).toBe(true)
  expect(marked()).toEqual([])
  lesson('close').click()
  expect(field('lesson').hidden).toBe(true)
  expect(host.querySelector('[data-scale=run]').textContent).toBe('따라 치기')
  // The same practice score opens the next time.
  command.mockClear()
  field('learn').click()
  await vi.waitFor(() => expect(field('lesson').hidden).toBe(false))
  const operations = command.mock.calls.map(([request]) => request.op)
  expect([operations.includes('open'), operations.includes('new')]).toEqual([true, false])
  expect(at()).toBe(1)
})

it('opens the manual beside the score, and tries one task from it on a practice score with notes', async () => {
  onTestFinished(() => window.localStorage.clear())
  const { host, field, edit } = await studio([lead([]), second([])])
  const at = () => Number(host.querySelector('[data-lesson=title]').textContent.match(/(\d+)\/\d+/)?.[1])
  const ask = (target, more) => target.dispatchEvent(new KeyboardEvent('keydown', { key: '?', bubbles: true, cancelable: true, ...more }))
  ask(field('paper'))
  expect(field('manualMenu').open).toBe(true)
  ask(field('paper'), { repeat: true })
  expect(field('manualMenu').open).toBe(true)
  // The score has a use for Escape as well, and gets it once the manual is closed.
  ask(field('paper'), { key: 'Escape' })
  expect(field('manualMenu').open).toBe(false)
  // After a click beside the controls the page holds the focus.
  ask(document.body)
  expect(field('manualMenu').open).toBe(true)
  ask(document.body, { key: 'Escape' })
  expect(field('manualMenu').open).toBe(false)
  ask(field('paper'))
  const name = field('manualMenu').querySelector('summary')
  field('learn').focus()
  ask(field('learn'), { key: 'Escape' })
  expect(field('manualMenu').open).toBe(false)
  expect(document.activeElement).toBe(name)
  ask(name)
  // A question mark in a title is only a letter.
  ask(field('title'))
  expect(field('manualMenu').open).toBe(true)
  host.querySelector('[data-step=hold]').click()
  await vi.waitFor(() => expect(field('lesson').hidden).toBe(false))
  expect(field('manualMenu').open).toBe(false)
  expect(at()).toBe(4)
  host.querySelector('[data-el=paper] [data-note-id] rect')
    .dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, button: 0, pointerId: 1 }))
  field('paper').dispatchEvent(new PointerEvent('pointerup', { bubbles: true, button: 0, pointerId: 1 }))
  for (let presses = 0; presses < 8 && at() === 4; presses++) edit('hold').click()
  expect(at()).toBe(5)
})

it('takes back one thing for each press of Escape, however long it is held', async () => {
  const { host, field, edit, bar } = await studio([lead([note('a', 0, 67)]), second([])])
  const ask = (key, target = document.body, more) =>
    target.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...more }))
  press(host, 'a')
  ask('?')
  ask('Escape')
  ask('Escape', document.body, { repeat: true })
  ask('Escape', field('paper'), { repeat: true })
  expect([field('manualMenu').open, edit('scope').textContent]).toEqual([false, '음 1개'])
  ask('Escape')
  expect(edit('scope').textContent).toBe('')
  // A menu that has the focus goes before the manual does.
  bar(1)
  ask('?')
  edit('meterMenu').open = true
  ask('Escape', edit('beats'))
  expect([edit('meterMenu').open, field('manualMenu').open]).toEqual([false, true])
  ask('Escape')
  expect([field('manualMenu').open, edit('scope').textContent]).toEqual([false, '1마디'])
})

it('opens the numbers of a picked note in the score for one edit, and folds them again', async () => {
  const { host, field, saved } = await studio([lead([note('a', 0, 67)])])
  const ask = (key, target) => target.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  press(host, 'a')
  expect(field('noteValues').hidden).toBe(true)
  ask('i', field('paper'))
  expect([field('noteValues').hidden, document.activeElement]).toEqual([false, field('pitch')])
  // Nothing has been typed yet. It can still be put away without a keyboard.
  field('cancelProperties').click()
  expect([field('noteValues').hidden, field('undo').disabled]).toEqual([true, true])
  host.querySelector('[data-tool=properties]').click()
  field('pitch').value = '69'
  field('pitch').dispatchEvent(new Event('input', { bubbles: true }))
  ask('Enter', field('pitch'))
  expect([field('noteValues').hidden, document.activeElement]).toEqual([true, field('paper')])
  expect((await saved()).notes).toEqual({ Lead: [[0, 69, 480]] })
})

it('edits the selected note from its score label, cancels drafts and leaves bar selection alone', async () => {
  const { host, field, saved, bar } = await studio([lead([note('a', 0, 67), note('b', 600, 69)])])
  const focus = () => document.activeElement
  const enter = (name, value) => {
    field(name).value = String(value)
    field(name).dispatchEvent(new Event('input', { bubbles: true }))
  }
  const details = field('noteDetails')
  expect(details.hidden).toBe(true)
  press(host, 'b')
  field('noteName').click()
  expect([details.hidden, field('noteValues').hidden, focus()]).toEqual([false, false, field('pitch')])
  expect(field('tick').valueAsNumber).toBe(1.25)
  enter('velocity', 45)
  field('cancelProperties').click()
  expect([field('velocity').valueAsNumber, focus(), field('undo').disabled]).toEqual([90, field('paper'), true])
  press(host, 'a')
  field('pickedTime').click()
  expect([field('tick').valueAsNumber, field('pitch').valueAsNumber]).toEqual([0, 67])
  enter('pitch', 65)
  field('apply').click()
  expect([field('noteValues').hidden, focus()]).toEqual([true, field('paper')])
  field('rollView').click()
  expect(details.hidden).toBe(true)
  field('scoreView').click()
  field('noteName').click()
  expect([focus(), field('pitch').valueAsNumber]).toEqual([field('pitch'), 65])
  field('cancelProperties').click()
  bar(1)
  expect(details.hidden).toBe(true)
  field('noteName').click()
  expect(field('noteValues').hidden).toBe(true)
  expect((await saved()).notes).toEqual({ Lead: [[0, 65, 480], [600, 69, 480]] })
})

it('saves the fret that is being typed, without another key to put it in', async () => {
  const { host, field, command } = await studio([lead([note('a', 0, 67)])])
  const saves = () => command.mock.calls.filter(([request]) => request.op === 'save')
  const ask = (key, more) => field('paper').dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...more }))
  press(host, 'a')
  ask('5')
  ask('s', { metaKey: true })
  await vi.waitFor(() => expect(saves()).toHaveLength(1))
  expect(saves()[0][0].parts[0].notes).toMatchObject([{ tick: 0, pitch: 69 }])
})

it('goes on with the practice score as it was left when another task is tried', async () => {
  onTestFinished(() => window.localStorage.clear())
  const kept = new Map()
  const { host, field, edit, saved } = await studio([lead([]), second([])],
    { remember: (id, state) => kept.set(id, state), recall: id => kept.get(id) })
  const attempt = async (step, number) => {
    host.querySelector('[data-step=' + step + ']').click()
    await vi.waitFor(() => expect(host.querySelector('[data-lesson=title]').textContent).toMatch(new RegExp('^' + number + '/')))
  }
  await attempt('hold', 4)
  host.querySelector('[data-el=paper] [data-note-id] rect')
    .dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, button: 0, pointerId: 1 }))
  field('paper').dispatchEvent(new PointerEvent('pointerup', { bubbles: true, button: 0, pointerId: 1 }))
  edit('up').click()
  await attempt('insert', 5)
  expect(field('undo').disabled).toBe(false)
  expect((await saved()).notes.Lead).toEqual([[0, 68, 480], [960, 69, 480]])
})

it('has something to change in a practice score that is in 3/4 and G already, and marks nothing in another song', () => {
  const bar = document.createElement('section'), root = document.createElement('div')
  root.innerHTML = '<button data-el="play"></button>'
  document.body.append(root, bar)
  const lesson = scoreLesson(bar, root, { closed() {} })
  const state = { numerator: 3, tonic: 'G', id: 'practice', playing: false }
  const show = next => {
    const { numerator, tonic, id, playing } = Object.assign(state, next)
    lesson.update({ song: { id, ppq: 480, meters: [{ tick: 0, numerator, denominator: 4 }],
      sheet: { sections: [{ startTick: 0, endTick: 3840, tonic, scale: 'major', chord: null }] } },
      track: { id: 'solo', notes: [] }, songEnd: 3840, undone: 0, playing })
  }
  const at = () => Number(bar.querySelector('[data-lesson=title]').textContent.match(/(\d+)\/\d+/)?.[1])
  show()
  lesson.start('practice')
  for (let step = 1; step < 7; step++) bar.querySelector('[data-lesson=skip]').click()
  show()
  expect(at()).toBe(7)
  show({ numerator: 4 })
  expect(at()).toBe(8)
  show({ tonic: 'D' })
  expect(at()).toBe(9)
  expect(root.querySelectorAll('.is-lesson-target').length).toBe(1)
  show({ id: 'other', playing: true })
  expect([bar.hidden, root.querySelectorAll('.is-lesson-target').length]).toEqual([true, 0])
  show({ id: 'practice' })
  expect(at()).toBe(10)
})

const type = (field, ...keys) => {
  for (const key of keys) {
    const name = key.replace(/^(?:(?:Shift|Meta|Control)\+)+/, '')
    field('paper').dispatchEvent(new KeyboardEvent('keydown', { key: name, shiftKey: key.includes('Shift+'),
      metaKey: key.includes('Meta+'), ctrlKey: key.includes('Control+'), bubbles: true, cancelable: true }))
  }
}

it('extends by whole TAB attacks from a pending fret and shrinks back without moving any notes', async () => {
  const { field, bar, saved } = await studio([lead([])])
  bar(1)
  field('snap').value = '4'
  field('snap').dispatchEvent(new Event('change'))
  type(field, '0', 'ArrowDown', '3', 'Shift+ArrowUp')
  const picked = () => field('paper').querySelectorAll('[data-part=tab].is-picked').length
  expect(picked()).toBe(2)
  type(field, 'm', 'r', 'r', '1', '2', 'Shift+ArrowLeft')
  expect(picked()).toBe(3)
  type(field, 'Shift+ArrowRight')
  expect(picked()).toBe(1)
  type(field, 'Shift+ArrowLeft', 'Control+c', 'Control+ArrowRight', 'Control+v')
  const { notes, sheet } = await saved()
  expect(notes.Lead).toEqual([0, 1920].flatMap(at => [[at, 64, 480], [at, 62, 480], [at + 960, 71, 480]]))
  expect(sheet.staves[0].positions.map(p => p.string).sort()).toEqual([1, 1, 2, 2, 2, 2])
})

it('keeps a chosen low string across bar navigation, including the unwritten bar', async () => {
  const { field, bar, saved } = await studio([lead([])])
  bar(1)
  field('snap').value = '4'
  field('snap').dispatchEvent(new Event('change'))
  type(field, 'ArrowDown', 'ArrowDown', '0', 'm', 'ArrowRight', '7', 'Meta+ArrowRight', '1', '2', 'Enter')
  const { notes, sheet } = await saved()
  expect(notes.Lead).toEqual([[0, 55, 480], [1920, 62, 480], [3840, 67, 480]])
  expect(sheet.staves[0].positions.map(p => p.string)).toEqual([3, 3, 3])
})

it('does not paint the last fret over a pasted bar and continues on the same string', async () => {
  const { field, bar, saved } = await studio([lead([])])
  bar(1)
  field('snap').value = '4'
  field('snap').dispatchEvent(new Event('change'))
  type(field, 'ArrowDown', 'ArrowDown', '0', 'ArrowRight', '5', 'm')
  const caret = () => field('paper').querySelector('.ms-sheet-cell')
  expect(caret()).toBeNull()
  type(field, 'Control+c', 'ArrowRight', 'Control+v')
  expect(caret()).toBeNull()
  type(field, 'ArrowRight')
  expect(caret()).toBeTruthy()
  type(field, '2', 'Enter')
  const { sheet, notes } = await saved()
  expect(notes.Lead).toEqual([[0, 55, 480], [480, 60, 480], [1920, 55, 480], [2400, 60, 480], [3840, 57, 480]])
  expect(sheet.staves[0].positions.map(p => p.string)).toEqual([3, 3, 3, 3, 3])
})

it('keeps the cell and the saved fingering after a rejected step, and reveals properties on the next selection', async () => {
  const { field, bar, saved } = await studio([lead([note('here', 0, 64)])])
  bar(1)
  const strip = field('properties')
  strip.scrollLeft = 80
  strip.dispatchEvent(new Event('scroll'))
  type(field, '0', 'ArrowRight')
  expect(field('undo').disabled).toBe(true)
  type(field, 'ArrowDown', '0', 'ArrowRight')
  expect(field('noteDetails').hidden).toBe(true)
  type(field, 'Shift+ArrowDown')
  expect(field('noteDetails').hidden).toBe(false)
  expect(strip.scrollLeft).toBe(0)
  const { sheet, notes } = await saved()
  expect(notes.Lead.map(([tick, pitch]) => [tick, pitch])).toEqual([[0, 64], [0, 59]])
  expect(sheet.staves[0].positions).toContainEqual(expect.objectContaining({ string: 2 }))
})

it('copies the just-finished bar, pastes after the song and reverses that paste in a single step', async () => {
  const { host, field, bar, saved } = await studio([lead([])])
  bar(2)
  host.querySelector('[data-tool=palette] button').click()
  type(field, '1', '2', 'Meta+c', 'Meta+ArrowRight', 'Meta+v')
  expect(field('seek').max).toBe('5760')
  field('undo').click()
  expect(field('seek').max).toBe('3840')
  field('redo').click()
  expect((await saved()).notes.Lead).toEqual([[1920, 76, 1920], [3840, 76, 1920]])
})

it('goes back to a reversed two-bar selection and returns to the empty end for a single paste', async () => {
  const { field, edit, bar, saved } = await studio([lead([note('first', 480, 67), note('later', 2400, 64)])])
  bar(2)
  const selected = () => [...field('paper').querySelectorAll('[data-bar].is-selected')].map(n => n.dataset.bar)
  type(field, 'Shift+ArrowLeft', 'Control+c', 'ArrowRight')
  expect(selected()).toEqual(['3'])
  expect(edit('jumpCopy').hidden).toBe(false)
  edit('jumpCopy').click()
  expect(document.activeElement).toBe(field('paper'))
  expect(selected()).toEqual(['1', '2'])
  type(field, 'Shift+ArrowRight')
  expect(selected()).toEqual(['2'])
  type(field, 'Shift+ArrowLeft')
  expect(selected()).toEqual(['1', '2'])
  type(field, 'j')
  expect(selected()).toEqual(['3'])
  expect(field('seek').max).toBe('3840')
  expect(field('undo').disabled).toBe(true)
  expect(field('save').disabled).toBe(true)
  type(field, 'Meta+v', 'j')
  expect(selected()).toEqual(['1', '2'])
  type(field, 'j')
  expect(selected()).toEqual(['3', '4'])
  field('undo').click()
  expect(field('seek').max).toBe('3840')
  expect(field('undo').disabled).toBe(true)
  field('redo').click()
  expect((await saved()).notes.Lead).toEqual([[480, 67, 480], [2400, 64, 480], [4320, 67, 480], [6240, 64, 480]])
})

it('forgets the address of a bar copied after a structural change when that change is undone', async () => {
  const { field, bar, saved, edit } = await studio([lead([note('a', 0, 64), note('b', 1920, 67), note('c', 3840, 69)])])
  bar(1)
  edit('before').click()
  bar(3)
  type(field, 'Meta+c', 'ArrowLeft')
  expect(edit('jumpCopy').hidden).toBe(false)
  field('undo').click()
  bar(1)
  expect(edit('jumpCopy').hidden).toBe(true)
  // The third bar is still in the song, but now contains a different note.
  type(field, 'j', 'Control+v')
  expect((await saved()).notes.Lead).toEqual([[0, 67, 480], [1920, 67, 480], [3840, 69, 480]])
})

it('preserves structural history through save and invalidates both locations on redo of a paste between bars', async () => {
  const { field, bar, saved, edit, command } = await studio([lead([note('a', 0, 64), note('b', 1920, 67)])])
  bar(1)
  type(field, 'Meta+c')
  edit('pasteBetween').click()
  expect((await saved()).notes.Lead).toEqual([[0, 64, 480], [1920, 64, 480], [3840, 67, 480]])
  await vi.waitFor(() => expect(field('undo').disabled).toBe(false))
  field('undo').click()
  bar(2)
  type(field, 'Control+c', 'ArrowLeft', 'j')
  expect(edit('jumpCopy').hidden).toBe(false)
  field('redo').click()
  bar(1)
  expect(edit('jumpCopy').hidden).toBe(true)
  type(field, 'j', 'Meta+v')
  command.mockClear()
  expect((await saved()).notes.Lead).toEqual([[0, 67, 480], [1920, 64, 480], [3840, 67, 480]])
})

it('jumps to copied frets in another track and back to the exact pasted notes after copying again', async () => {
  const { field, bar, saved, choose } = await studio([lead([note('first', 0, 64), note('later', 480, 67)]), second([])])
  const selected = () => [...field('paper').querySelectorAll('[data-part=tab].is-picked')].map(n => n.dataset.noteId)
  type(field, 'Meta+a', 'Meta+c')
  const before = selected()
  expect(before).toHaveLength(2)
  choose('Second')
  bar(2)
  type(field, 'Meta+v')
  const pasted = selected()
  expect(pasted).toHaveLength(2)
  expect(pasted).not.toEqual(before)
  type(field, 'j')
  expect(field('trackName').textContent).toBe('Lead')
  expect(selected()).toEqual(before)
  type(field, 'Control+c', 'j')
  expect(field('trackName').textContent).toBe('Second')
  expect(selected()).toEqual(pasted)
  type(field, 'ArrowUp')
  expect((await saved()).notes).toEqual({
    Lead: [[0, 64, 480], [480, 67, 480]], Second: [[1920, 65, 480], [2400, 68, 480]],
  })
})

it('leaves the current selection and clipboard alone if a fret at the copy source disappeared', async () => {
  const { host, field, bar, saved } = await studio([lead([note('gone', 0, 64), note('kept', 1920, 67)])])
  press(host, 'gone')
  type(field, 'Control+c', 'Delete')
  press(host, 'kept')
  type(field, 'j')
  expect(field('paper').querySelector('[data-part=tab].is-picked').dataset.noteId).toBe('kept')
  bar(1)
  type(field, 'Meta+v')
  expect((await saved()).notes.Lead).toEqual([[0, 64, 480], [1920, 67, 480]])
})

it('does not jump on a rejected fret and forgets old locations on a structural edit', async () => {
  const { field, edit, bar, saved } = await studio([lead([note('first', 0, 64)])])
  bar(1)
  type(field, 'Meta+c', 'ArrowRight', '9', '9', 'j')
  expect(field('paper').querySelector('[data-bar].is-selected').dataset.bar).toBe('2')
  expect(field('undo').disabled).toBe(true)
  edit('after').click()
  expect(edit('jumpCopy').hidden).toBe(true)
  bar(3)
  type(field, 'j', 'Control+v')
  expect((await saved()).notes.Lead).toEqual([[0, 64, 480], [3840, 64, 480]])
})

it('keeps navigation clean and copies the selected bars with their leading rest and trailing silence', async () => {
  const { host, field, bar, saved } = await studio([lead([note('first', 480, 67), note('later', 2400, 64)])])
  bar(2)
  host.querySelector('[data-tool=next]').click()
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
  expect(field('seek').max).toBe('3840')
  type(field, 'ArrowLeft', 'Shift+ArrowLeft', 'Control+c', 'ArrowRight', 'Control+v')
  const { notes } = await saved()
  expect(notes.Lead).toEqual([[480, 67, 480], [2400, 64, 480], [4320, 67, 480], [6240, 64, 480]])
  expect(field('seek').max).toBe('7680')
})

it('leaves the current note and clipboard alone after a rejected fret', async () => {
  const { field, bar, saved } = await studio([lead([note('first', 0, 64)])])
  bar(1)
  type(field, 'Control+c', '9', '9', 'Control+x', '0', 'Control+v')
  expect(field('save').disabled).toBe(true)
  expect(field('undo').disabled).toBe(true)
  type(field, 'Control+Shift+ArrowRight', 'Shift+ArrowLeft', 'Meta+ArrowRight', 'Meta+v')
  expect((await saved()).notes.Lead).toEqual([[0, 64, 480], [1920, 64, 480]])
})

const questionTools = host => key => host.querySelector('[data-el=coach] [data-coach=' + key + ']')
const writeQuestion = (input, text) => {
  input.value = text
  input.dispatchEvent(new Event('input', { bubbles: true }))
}

it('returns from a different bar to paste into B, then asks about the saved version of that bar', async () => {
  const question = vi.fn(async () => '답변')
  const { host, field, bar, saved } = await studio([lead([note('first', 480, 67), note('later', 1920, 64)])], {
    keeperAccess: { list: async () => ({ items: ['lead-coach'], next_offset: null }) },
    arrangements: { question },
  })
  const coach = questionTools(host), input = coach('input')
  const close = () => input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
  const ask = async () => {
    type(field, 'k')
    await vi.waitFor(() => expect(coach('keeper').value).toBe('lead-coach'))
    expect(document.activeElement).toBe(input)
    return input.value
  }
  const original = () => field('paper').querySelector('[data-note-id=later]')
  bar(2)
  await ask()
  writeQuestion(input, '원래 운지')
  close()
  type(field, 'b')
  expect(document.activeElement).toBe(field('paper'))
  expect(host.querySelector('[data-take=B]').getAttribute('aria-pressed')).toBe('true')
  expect(field('undo').disabled).toBe(true)
  expect(field('save').disabled).toBe(true)
  expect(await ask()).toBe('')
  writeQuestion(input, '쉬고 나오는 음')
  close()
  type(field, 'ArrowLeft', 'Meta+c', 'b', 'Meta+v')
  expect(original()).toBeNull()
  expect(field('paper').querySelector('[data-note-id=first]')).toBeTruthy()
  type(field, 'a')
  expect(original()).toBeTruthy()
  expect(await ask()).toBe('원래 운지')
  close()
  type(field, 'b')
  expect(original()).toBeNull()
  expect(await ask()).toBe('쉬고 나오는 음')
  expect(coach('send').disabled).toBe(true)
  close()
  host.querySelector('[data-t=end]').click()
  expect(await ask()).toBe('쉬고 나오는 음')
  expect((await saved()).notes.Lead).toEqual([[480, 67, 480], [2400, 67, 480]])
  await vi.waitFor(() => expect(coach('send').disabled).toBe(false))
  expect(question).not.toHaveBeenCalled()
  coach('send').click()
  expect(question.mock.calls[0][0]).toMatchObject({ keeper: 'lead-coach', text: '쉬고 나오는 음',
    target: { project_id: 'duo', revision: 'r2', part_id: 'lead', start_tick: 1920, end_tick: 3840 } })
})

it('restores each take’s Keeper and quote even when a roster read finishes after the switch', async () => {
  const roster = { items: ['left', 'right'], next_offset: null }
  const list = vi.fn(async () => roster)
  const question = vi.fn(async ({ keeper }) => keeper + '의 답')
  const { host, field, bar } = await studio([lead([note('first', 0, 67)])], {
    keeperAccess: { list }, arrangements: { question },
  })
  const coach = questionTools(host), picker = coach('keeper'), input = coach('input')
  const take = name => host.querySelector('[data-take=' + name + ']').click()
  const quote = async name => {
    await vi.waitFor(() => expect(picker.disabled).toBe(false))
    picker.value = name
    picker.dispatchEvent(new Event('change'))
    writeQuestion(input, name + '에게')
    coach('send').click()
    await vi.waitFor(() => expect(coach('log').querySelector('[data-follow]')?.disabled).toBe(false))
    coach('log').querySelector('[data-follow]').click()
    writeQuestion(input, name + '의 초안')
  }
  bar(1)
  type(field, 'k')
  await quote('left')
  coach('back').click()
  type(field, 'b', 'k')
  expect(coach('quote').hidden).toBe(true)
  expect(input.value).toBe('')
  await quote('right')
  take('C')
  expect(picker.value).toBe('')
  expect(coach('quote').hidden).toBe(true)
  writeQuestion(input, '아직 수신자 없음')
  expect(coach('send').disabled).toBe(true)
  coach('refresh').click()
  await vi.waitFor(() => expect(picker.disabled).toBe(false))
  expect(picker.value).toBe('')
  expect(coach('send').disabled).toBe(true)
  coach('send').click()
  expect(question).toHaveBeenCalledTimes(2)
  take('B')
  expect(picker.value).toBe('right')
  expect(input.value).toBe('right의 초안')
  const later = Promise.withResolvers()
  list.mockReturnValueOnce(later.promise)
  coach('refresh').click()
  expect(picker.disabled).toBe(true)
  take('A')
  later.resolve(roster)
  await vi.waitFor(() => expect(picker.disabled).toBe(false))
  expect(picker.value).toBe('left')
  expect(input.value).toBe('left의 초안')
  expect(coach('quote').hidden).toBe(false)
  coach('send').click()
  expect(question.mock.calls[2][0]).toMatchObject({ keeper: 'left', text: 'left의 초안',
    previous: { question: 'left에게', answer: 'left의 답' } })
  await vi.waitFor(() => expect(coach('stop').hidden).toBe(true))
  take('B')
  expect(picker.value).toBe('right')
  expect(input.value).toBe('right의 초안')
  expect(coach('quote').hidden).toBe(false)
  list.mockResolvedValueOnce({ ...roster, items: ['left'] })
  coach('refresh').click()
  await vi.waitFor(() => expect(picker.disabled).toBe(false))
  expect(picker.value).toBe('')
  expect(input.value).toBe('')
  expect(coach('quote').hidden).toBe(true)
  expect(coach('send').disabled).toBe(true)
  expect(question).toHaveBeenCalledTimes(3)
})

it('asks from selected frets about all of their bars and keeps that selection on return', async () => {
  const question = vi.fn(async () => '답변')
  const { host, field, bar, edit } = await studio([lead([note('one', 1440, 67), note('two', 1920, 64)])], {
    keeperAccess: { list: async () => ({ items: ['lead-coach'], next_offset: null }) },
    arrangements: { question },
  })
  bar(1)
  type(field, 'Meta+a')
  expect(edit('ask').hidden).toBe(false)
  rightClick(host.querySelector('[data-part=tab][data-note-id=two] rect'))
  entry(host, 'Keeper에게 묻기…').click()
  const coach = questionTools(host)
  writeQuestion(coach('input'), '두 프렛')
  await vi.waitFor(() => expect(coach('send').disabled).toBe(false))
  coach('send').click()
  expect(question.mock.calls[0][0].target).toMatchObject({ start_tick: 0, end_tick: 3840, part_id: 'lead' })
  coach('back').click()
  expect(document.activeElement).toBe(field('paper'))
  expect(field('paper').querySelectorAll('[data-part=tab].is-picked')).toHaveLength(2)
})

it('keeps a rejected fret or an unwritten bar out of a comparison and commits the last valid fret to A', async () => {
  const { field, bar, host, saved } = await studio([lead([])])
  bar(2)
  field('snap').value = '4'
  field('snap').dispatchEvent(new Event('change'))
  type(field, 'Control+ArrowRight', 'b')
  expect(field('takes').hidden).toBe(true)
  type(field, 'ArrowLeft', '9', '9', 'b')
  expect(field('takes').hidden).toBe(true)
  expect(field('undo').disabled).toBe(true)
  type(field, '1', '2', 'b', '9', '9', 'a')
  expect(host.querySelector('[data-take=B]').getAttribute('aria-pressed')).toBe('true')
  type(field, 'a')
  expect(host.querySelector('[data-take=A]').getAttribute('aria-pressed')).toBe('true')
  expect((await saved()).notes.Lead).toEqual([[1920, 76, 480]])
})

it('opens the picked bars from the menu, parks the draft with Escape and sends only to the selected recipient', async () => {
  const question = vi.fn(async () => '답변')
  const { host, field, bar, edit } = await studio([lead([])], {
    keeperAccess: { list: async () => ({ items: ['lead-coach', 'keys'], next_offset: null }) },
    arrangements: { question },
  })
  const coach = questionTools(host)
  bar(1)
  type(field, 'Shift+ArrowRight')
  field('paper').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true }))
  entry(host, 'Keeper에게 묻기…').click()
  const input = coach('input'), picker = coach('keeper')
  await vi.waitFor(() => expect(picker.disabled).toBe(false))
  expect(document.activeElement).toBe(input)
  writeQuestion(input, '두 마디의 운지')
  expect(coach('send').disabled).toBe(true)
  picker.value = 'keys'
  picker.dispatchEvent(new Event('change'))
  input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
  expect(document.activeElement).toBe(field('paper'))
  expect(field('coach').open).toBe(false)
  expect(edit('ask').hidden).toBe(false)
  type(field, 'k')
  await vi.waitFor(() => expect(coach('send').disabled).toBe(false))
  expect(input.value).toBe('두 마디의 운지')
  expect(question).not.toHaveBeenCalled()
  coach('send').click()
  expect(question).toHaveBeenCalledTimes(1)
  expect(question.mock.calls[0][0]).toMatchObject({ keeper: 'keys', text: '두 마디의 운지',
    target: { project_id: 'duo', revision: 'r1', part_id: 'lead', start_tick: 0, end_tick: 3840 } })
})

it('finishes the pending fret before asking, then keeps a failed save separate from sending the question', async () => {
  const question = vi.fn(async () => '답변')
  const { host, field, bar, command } = await studio([lead([])], {
    keeperAccess: { list: async () => ({ items: ['lead-coach'], next_offset: null }) },
    arrangements: { question },
  })
  const coach = questionTools(host)
  bar(2)
  type(field, '1', '2', 'k')
  const input = coach('input')
  await vi.waitFor(() => expect(coach('keeper').value).toBe('lead-coach'))
  writeQuestion(input, '이 마디의 프렛')
  expect(coach('send').disabled).toBe(true)
  expect(coach('save').hidden).toBe(false)
  command.mockRejectedValueOnce(new Error('쓰기 실패'))
  coach('save').click()
  await vi.waitFor(() => expect(coach('save').disabled).toBe(false))
  expect(input.value).toBe('이 마디의 프렛')
  expect(coach('send').disabled).toBe(true)
  input.dispatchEvent(new KeyboardEvent('keydown', { key: 's', ctrlKey: true, bubbles: true, cancelable: true }))
  await vi.waitFor(() => expect(coach('send').disabled).toBe(false))
  const saves = command.mock.calls.filter(([request]) => request.op === 'save')
  expect(saves).toHaveLength(2)
  expect(saves[1][0].parts[0].notes).toMatchObject([{ tick: 1920, pitch: 76 }])
  expect(coach('save').hidden).toBe(true)
  expect(question).not.toHaveBeenCalled()
  coach('send').click()
  expect(question.mock.calls[0][0]).toMatchObject({ text: '이 마디의 프렛', keeper: 'lead-coach',
    target: { project_id: 'duo', revision: 'r2', part_id: 'lead', start_tick: 1920, end_tick: 3840 } })
})

it('cannot ask without a connection, an invited Keeper or a written bar', async () => {
  const disconnected = await studio([lead([])])
  disconnected.bar(1)
  expect(disconnected.edit('ask').hidden).toBe(true)
  type(disconnected.field, 'k')
  expect(disconnected.field('coach').open).toBe(false)
  const question = vi.fn(), grant = vi.fn()
  const { host, field, edit, bar } = await studio([lead([])], {
    keeperAccess: { list: async () => ({ items: [], next_offset: null }), set: grant },
    arrangements: { question },
  })
  const coach = questionTools(host)
  bar(2)
  type(field, 'Control+ArrowRight', 'k')
  expect(field('coach').open).toBe(false)
  expect(edit('ask').hidden).toBe(true)
  type(field, 'Control+ArrowLeft')
  edit('ask').click()
  writeQuestion(coach('input'), '확인')
  expect(coach('send').disabled).toBe(true)
  coach('manage').click()
  expect(field('keeperMenu').open).toBe(true)
  const name = field('keeperMenu').querySelector('input')
  await vi.waitFor(() => expect(document.activeElement).toBe(name))
  expect(name.disabled).toBe(false)
  expect(grant).not.toHaveBeenCalled()
  expect(question).not.toHaveBeenCalled()
})

it('leaves focus on the draft when the invitation list arrives after the musician went back', async () => {
  const roster = { items: ['coach'], next_offset: null }
  const list = vi.fn(async () => roster)
  const { host, field, bar } = await studio([lead([])], {
    keeperAccess: { list, set: vi.fn() }, arrangements: { question: vi.fn() },
  })
  const coach = questionTools(host)
  bar(1)
  type(field, 'k')
  await vi.waitFor(() => expect(coach('keeper').value).toBe('coach'))
  let finish
  list.mockImplementationOnce(() => new Promise(resolve => { finish = resolve }))
  coach('manage').click()
  await vi.waitFor(() => expect(finish).toBeDefined())
  const name = field('keeperMenu').querySelector('input')
  expect(name.disabled).toBe(true)
  coach('input').focus()
  finish(roster)
  await vi.waitFor(() => expect(name.disabled).toBe(false))
  expect(document.activeElement).toBe(coach('input'))
  coach('refresh').focus()
  coach('refresh').dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
  expect(field('coach').open).toBe(false)
  expect(document.activeElement).toBe(field('paper'))
})

it('strikes the picked note again with C, on its string, over what is there, one undo for each', async () => {
  const { host, field, saved } = await studio([lead([note('a', 0, 64), note('b', 960, 71)])])
  press(host, 'a')
  // The same pitch on the next string.
  field('paper').dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowDown', altKey: true, bubbles: true, cancelable: true }))
  type(field, 'c', 'c', 'c')
  field('undo').click()
  const { notes, sheet } = await saved()
  expect(notes).toEqual({ Lead: [[0, 64, 480], [480, 64, 480], [960, 64, 480]] })
  const strings = sheet.staves.find(staff => staff.id === 'lead').positions.map(place => place.string)
  expect(strings).toHaveLength(3)
  expect(new Set(strings).size).toBe(1)
})

it('puts a beat in, repeats the last one there, and ties it on in the length chosen for the next note', async () => {
  const { host, field, saved } = await studio([lead([note('a', 0, 64), note('b', 480, 67), note('c', 1920, 71)])])
  field('snap').value = '4'
  field('snap').dispatchEvent(new Event('change'))
  press(host, 'b')
  // A rest as long as b goes before it, and the cursor on the rest. What was struck last is a.
  type(field, 'Insert', 'c')
  press(host, 'b')
  // The copy of b fills the bar. A rest before it pushes it into the next bar, and c with it.
  type(field, 'c', 'Insert')
  // Two eighths hold b on up to the bar line. One quarter more would have joined its copy.
  type(field, '+', 'l', 'l')
  expect((await saved()).notes).toEqual({ Lead: [[0, 64, 480], [480, 64, 480], [960, 67, 960], [1920, 67, 480], [2400, 71, 480]] })
})

it('takes out a beat and closes up its bar with Shift, and leaves a rest without', async () => {
  const { host, field, saved } = await studio([lead([note('a', 0, 64), note('b', 480, 64), note('c', 960, 71), note('d', 1920, 72)])])
  field('snap').value = '4'
  field('snap').dispatchEvent(new Event('change'))
  press(host, 'a')
  // The cursor stays where a was. b has come there, and leaves a rest.
  type(field, 'Shift+Delete', 'Delete')
  press(host, 'd')
  // With a note picked it is that beat that goes. The next press takes the rest before the bar line.
  type(field, 'Shift+Backspace', 'Backspace', 'c')
  expect((await saved()).notes).toEqual({ Lead: [[480, 71, 480], [1440, 71, 480]] })
})

it('strikes a note just written again with C, also when another one waits right behind it', async () => {
  const { host, field, saved } = await studio([lead([note('a', 0, 64), note('b', 480, 71)])])
  field('snap').value = '4'
  field('snap').dispatchEvent(new Event('change'))
  press(host, 'a')
  type(field, 'Delete', '5', 'c')
  const { notes: { Lead } } = await saved(), [[, pitch]] = Lead
  expect(Lead).toEqual([[0, pitch, 480], [480, pitch, 480]])
})

it('slides from the note just typed into the one behind it, on one string, until the key says otherwise', async () => {
  const { host, field, saved } = await studio([lead([note('a', 0, 64), note('b', 480, 71)])])
  field('snap').value = '4'
  field('snap').dispatchEvent(new Event('change'))
  press(host, 'a')
  type(field, 'Delete', '5', 's')
  expect(host.querySelector('[data-el=paper] [data-join=slide]')).toBeTruthy()
  type(field, 's')
  expect(host.querySelector('[data-el=paper] [data-join]')).toBeNull()
  type(field, 's', 'h')
  const { positions } = (await saved()).sheet.staves.find(staff => staff.id === 'lead')
  expect(positions.map(({ id, join }) => [id === 'b', join]).sort()).toEqual([[false, 'hammer'], [true, undefined]])
  expect(new Set(positions.map(({ string }) => string)).size).toBe(1)
})
