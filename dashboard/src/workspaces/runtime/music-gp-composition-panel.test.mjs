// @vitest-environment jsdom
import { expect, it, vi, onTestFinished } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource, midiSourcePattern } from '../../../../tools/alphatex/midi-source.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { compositionTools } from '../../../../tools/alphatex/studio-web/gp-compose-panel.mjs'
import { writtenMusic } from '../../../../tools/alphatex/studio-web/gp-composition.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { setChord } from '../../../../tools/alphatex/studio-web/gp-chord.mjs'
import { editPitch, tieForward } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { field, gpPlace } from '../../../../tools/alphatex/studio-web/gp-tree.mjs'

const at = { bar: 0, beat: 0, staff: 0, track: 0, voice: 0, note: 0 }
const pair = { ...at, beat: 0, anchor: 0, anchorBeat: 1 }
const open = input => openGpArchive(input, { engine, zip })
const mark = (bar, name) => (tree, score) => {
  field(gpPlace(tree, score, { ...at, bar }, 'bar').measure, 'SimileMark', name)
}

function mount(archive, ref) {
  const host = document.createElement('div')
  const command = vi.fn(async ({ op }) => op === 'list' ? { projects: [ref] } : ref)
  const player = { stop: vi.fn(), close: vi.fn(), play: vi.fn() }
  const bridge = { notationEngine: engine, signal: new AbortController().signal, command, createPlayer: () => player }
  const apply = vi.fn((edit) => archive.edit(edit))
  const setHarmony = vi.fn(), select = vi.fn(), fail = vi.fn()
  const panel = compositionTools(host, { bridge, archive, zip, active: () => true,
    apply, select, setHarmony, pause() {}, report() {}, fail })
  const update = position => panel.update({ position, visible: true, busy: false })
  const field = key => host.querySelector('[data-compose="' + key + '"]')
  const compare = key => host.querySelector('[data-compare="' + key + '"]')
  onTestFinished(() => panel.destroy())
  return { host, command, player, update, field, compare, setHarmony, select, apply, fail }
}

it('pages through an open selection, protects a section draft and drops old buttons on a move', async () => {
  const archive = open(String.raw`\track "Line" :1 0.1 | r | r | r | r | r`)
  const { field, select, command, apply, player, setHarmony, update } = mount(archive)
  const before = archive.current
  update({ ...at, anchor: 4 })
  const panel = field('measures')
  const rows = () => [...panel.querySelectorAll('[data-measure-tick]')]
  panel.open = true
  await vi.waitFor(() => expect(rows()).toHaveLength(4))
  const old = rows()[0]
  const [back, forward] = panel.querySelectorAll('footer button')
  expect(back.disabled).toBe(true)
  forward.click()
  expect(forward.disabled).toBe(true)
  expect(rows().map(row => Number(row.dataset.measureTick))).toEqual([15360, 19200])
  expect(field('scope').textContent).toBe('1–5마디')
  old.click()
  expect(select).not.toHaveBeenCalled()
  const confirm = vi.spyOn(window, 'confirm').mockReturnValue(false)
  onTestFinished(() => confirm.mockRestore())
  field('label').value = '후렴'
  field('label').dispatchEvent(new Event('input', { bubbles: true }))
  const last = rows()[1]
  last.click()
  expect(confirm).toHaveBeenCalledOnce()
  expect(select).not.toHaveBeenCalled()
  expect(field('label').value).toBe('후렴')
  expect(panel.open).toBe(true)
  confirm.mockReturnValue(true)
  last.click()
  expect(select).toHaveBeenCalledWith({ unit: 'bars', bar: 5, anchor: 5, beat: 0, note: 0 })
  update({ ...at, bar: 5 })
  panel.open = true
  await vi.waitFor(() => expect(rows()).toHaveLength(1))
  const final = rows()[0]
  update(at)
  expect(panel.open).toBe(false)
  final.click()
  expect(select).toHaveBeenCalledOnce()
  expect(archive.current).toBe(before)
  for (const action of [apply, setHarmony, player.play, command]) expect(action).not.toHaveBeenCalled()
})

it('selects the heard beats for a swing comparison but edits the full written measure and its successor', async () => {
  vi.useFakeTimers({ toFake: ['Date'] })
  onTestFinished(() => vi.useRealTimers())
  vi.setSystemTime(new Date(2026, 0, 3, 12))
  const archive = open(String.raw`\track "Line" :8 0.1 1.1 3.1 1.1 r r r r | :1 r`)
  archive.edit(setMeasure(at, { feel: 'Triplet8th', key: -1 }))
  archive.edit(setChord(at, { name: 'F/A' }))
  const { notes } = midiSourcePattern(importMidiSource(archive.performance().bytes))
  expect(notes.map(n => n.start)).toEqual([0, 640, 960, 1600])
  const ref = { id: 'separate', title: 'My sketch', kind: 'midi', ppq: 960, parts: [], meters: [],
    tracks: [{ id: 'part', name: 'Test', channel: 0,
      notes: notes.slice(0, 3).map(n => ({ ...n, tick: n.start, pitch: n.pitch + 2 })) }] }
  const { host, field, compare, update, player, command, apply, fail } = mount(archive, ref)
  const before = archive.current
  update(pair)
  expect(field('scope').textContent).toMatch(/1번째 박.*2번째 박/)
  expect(field('passage').textContent).toContain('1마디 전체')
  expect(field('detected').textContent).toContain('F/A (GP 코드)')
  expect(field('detected').textContent).toContain('F major (GP 조표)')
  field('topic').value = 'rhythm'
  field('topic').dispatchEvent(new Event('change'))
  const prompt = field('draft').textContent
  expect(prompt).toMatch(/1번째 박.*2번째 박.*F major.*F\/A/)
  expect(prompt).toContain('쉼')
  expect(field('advice').textContent).toContain('0.5박')
  expect(field('ask').hidden).toBe(true)
  expect(command).not.toHaveBeenCalled()
  await compare('list').onclick()
  compare('reference').value = ref.id
  compare('reference').dispatchEvent(new Event('change'))
  await compare('start').onclick()
  expect(compare('result').textContent).toContain('리듬 100% (3/3)')
  expect(compare('result').textContent).toContain('+2반음')
  const stats = () => [...host.querySelectorAll('[data-continuation]')]
  expect(stats().length).toBeGreaterThan(0)
  for (const el of stats()) {
    const pitch = Number(el.parentNode.parentNode.querySelector('[data-idea]').dataset.pitch)
    expect(Number(el.dataset.continuation)).toBe(pitch - 65)
    expect(el.textContent).toContain(pitch === 67 ? '1/1곡' : '0/1곡')
  }
  expect(field('draft').textContent).toBe(prompt)
  field('genre').value = 'blues'
  field('genre').dispatchEvent(new Event('change'))
  expect(field('draft').textContent).toContain('블루스')
  expect(field('draft').textContent).not.toContain(ref.title)
  expect(stats().length).toBeGreaterThan(0)
  expect(apply).not.toHaveBeenCalled()
  compare('here').click()
  const take = midiSourcePattern(importMidiSource(await player.play.mock.lastCall[0]()))
  expect(take.notes.map(n => n.start)).toEqual([0, 640])
  expect(archive.current).toBe(before)
  update({ ...pair, beat: 1, anchorBeat: 0 })
  expect(compare('here').hidden).toBe(false)
  expect(stats().length).toBeGreaterThan(0)
  update({ ...pair, beat: 2, anchorBeat: 3 })
  expect(compare('here').hidden).toBe(true)
  expect(stats()).toHaveLength(0)
  expect(field('evidence').textContent).toBe('')
  expect(field('draft').textContent).toMatch(/3번째 박.*4번째 박/)
  expect(compare('result').textContent).toBe('')
  expect(player.stop).toHaveBeenCalled()
  update(pair)
  const suggestion = host.querySelector('[data-insert-idea]')
  expect(suggestion.disabled).toBe(false)
  vi.setSystemTime(new Date(2026, 0, 4, 12))
  suggestion.click()
  expect(fail).not.toHaveBeenCalled()
  expect(apply).toHaveBeenCalledOnce()
  const written = writtenMusic(archive.current).state(at).track.notes
  expect(written.map(n => n.tick)).toEqual([0, 480, 960, 1440, 3840])
  const accepted = archive.current.bytes.slice()
  vi.setSystemTime(new Date(2026, 0, 5, 12))
  archive.undo()
  expect(Array.from(archive.current.bytes)).toEqual(Array.from(before.bytes))
  archive.redo()
  expect(Array.from(archive.current.bytes)).toEqual(Array.from(accepted))
})

it('compares the selected beats, hears a custom octave, then stages a choice for the full bar', async () => {
  const archive = open(String.raw`\track "Lead" \instrument 25 :4 0.1 2.1 3.1 r | :1 r
    \track "Other" \instrument 25 :1 0.6 | :1 r`)
  const original = archive.current
  const { host, field, update, command, player, setHarmony, apply, fail } = mount(archive)
  const find = name => host.querySelector('[data-find="' + name + '"]')
  const choose = (name, value) => {
    find(name).value = value
    find(name).dispatchEvent(new Event('change'))
  }
  update(pair)
  const before = field('draft').textContent
  for (const [key, text] of [['chord', 'Cmaj7'], ['label', 'A']]) {
    field(key).value = text
    field(key).dispatchEvent(new Event('input', { bubbles: true }))
  }
  field('find').open = true
  await vi.waitFor(() => expect(find('matches').options.length).toBeGreaterThan(0))
  const next = field('ideas').querySelector('[data-insert-idea]')
  expect(next.disabled).toBe(true)
  next.click()
  const search = value => {
    find('search').value = value
    find('search').dispatchEvent(new Event('input'))
  }
  search('없는 음계')
  expect(find('listen').disabled).toBe(true)
  expect(find('use').disabled).toBe(true)
  expect(find('intervals').hidden).toBe(true)
  search('장음계')
  choose('tonic', 'C')
  const major = [...find('matches').options].find(row => row.textContent.endsWith(' · C major'))
  choose('matches', major.value)
  expect(find('summary').textContent).toContain('2/3')
  expect(find('outside').textContent).toContain('F# 1회')
  expect(field('write').disabled).toBe(true)
  expect(field('apply').disabled).toBe(true)
  const degree = name => host.querySelector('[data-degree="' + name + '"]')
  for (const name of ['2', '3', '4', '5', '6', '7']) degree(name).click()
  expect(find('use').disabled).toBe(true)
  expect(find('listen').disabled).toBe(true)
  degree('5').click()
  expect(find('use').disabled).toBe(false)
  expect(find('summary').textContent).toContain('C 1 5 ·')
  expect(field('ideas').querySelector('[data-insert-idea]')).toBe(next)
  choose('part', 'track')
  choose('matches', [...find('matches').options].find(row => row.textContent.endsWith(' · C major')).value)
  expect(find('summary').textContent).toContain('1/2')
  host.querySelector('[data-degree="#4"]').click()
  expect(find('summary').textContent).toContain('2/2')
  expect(field('detected').textContent).toContain('1 2 3 4 #4 5 6 7')
  expect(field('draft').textContent).toBe(before)
  find('listen').click()
  const audition = player.play.mock.lastCall[0]
  const result = midiSourcePattern(importMidiSource(await audition()))
  expect(result.notes.map(n => n.pitch)).toEqual([60, 62, 64, 65, 66, 67, 69, 71, 72])
  expect(result.notes.every((n, i) => n.start === i * 480 && n.duration === 480)).toBe(true)
  expect(command).not.toHaveBeenCalled()
  expect(apply).not.toHaveBeenCalled()
  expect(setHarmony).not.toHaveBeenCalled()
  find('use').click()
  expect(field('find').open).toBe(false)
  expect(field('apply').disabled).toBe(false)
  expect(field('ideas').querySelector('[data-insert-idea]').disabled).toBe(false)
  expect(setHarmony).not.toHaveBeenCalled()
  field('apply').form.dispatchEvent(new Event('submit', { cancelable: true }))
  expect(setHarmony).toHaveBeenCalledWith({ first: 0, last: 0 },
    { tonic: 'C', scale: '1 2 3 4 #4 5 6 7', chord: 'Cmaj7', label: 'A' })
  update({ ...at, bar: 1 })
  await expect(audition()).rejects.toThrow(/악보가 바뀌/)
  expect(field('scale').querySelector('[data-formula]')).toBeNull()
  expect(archive.current).toBe(original)
  expect(fail).not.toHaveBeenCalled()
})

it('keeps the written tonic and recounts against the hand-built scale after a note changes', async () => {
  const archive = open(':4 0.1 2.1 r r')
  archive.setHarmony({ first: 0, last: 0 }, { tonic: 'C#', scale: 'minor', chord: null })
  const { host, field, update, fail, setHarmony } = mount(archive)
  update(pair)
  field('find').open = true
  const find = name => host.querySelector('[data-find="' + name + '"]')
  const label = () => find('summary').textContent
  await vi.waitFor(() => expect(label()).toContain('C# minor · 2/2'))
  const search = find('search')
  search.value = 'minor'
  search.dispatchEvent(new Event('input'))
  const minor = [...find('matches').options].find(row => row.textContent.endsWith(' · C# minor'))
  find('matches').value = minor.value
  find('matches').dispatchEvent(new Event('change'))
  host.querySelector('[data-degree="#4"]').click()
  expect(search.value).toBe('')
  expect(label()).toContain('C# 1 2 b3 4 #4 5 b6 b7 · 2/2')
  archive.edit(editPitch(at, 'move', { string: 1, fret: 1 }))
  update(pair)
  expect(label()).toContain('C# 1 2 b3 4 #4 5 b6 b7 · 1/2')
  expect(find('outside').textContent).toContain('F 1회')
  find('close').click()
  await vi.waitFor(() => expect(field('apply').disabled).toBe(false))
  expect(field('tonic').value).toBe('C#')
  expect(field('scale').value).toBe('minor')
  expect(setHarmony).not.toHaveBeenCalled()
  expect(fail).not.toHaveBeenCalled()
})

it('keeps focus on a suggestion but writes the new pitch and fingering at the current destination', () => {
  const archive = open(String.raw`\track "Lead" \instrument 25 :4 0.1 r r r | :4 0.6 r r r | :1 r`)
  archive.edit(setChord({ ...at, bar: 1 }, { name: 'C' }))
  archive.edit(setChord({ ...at, bar: 2 }, { name: 'D' }))
  const { host, update, field, apply, fail } = mount(archive)
  document.body.append(host)
  onTestFinished(() => host.remove())
  update(at)
  const hear = host.querySelector('[data-idea=land]')
  const insert = host.querySelector('[data-insert-idea=land]')
  const first = Number(hear.dataset.pitch)
  insert.focus()
  expect(document.activeElement).toBe(insert)
  update({ ...at, bar: 1 })
  expect(document.activeElement).toBe(insert)
  expect(host.querySelector('[data-idea=land]')).toBe(hear)
  const pitch = Number(hear.dataset.pitch)
  expect(pitch).not.toBe(first)
  expect(field('next').textContent).toBe('3마디 첫 음')
  const [, string, fret] = insert.title.match(/(\d+)번 줄 (\d+)프렛/)
  field('genre').value = 'funk'
  field('genre').dispatchEvent(new Event('change'))
  expect(host.querySelector('[data-insert-idea=land]')).toBe(insert)
  expect(field('draft').textContent).toContain('펑크')
  expect(apply).not.toHaveBeenCalled()
  insert.click()
  expect(fail).not.toHaveBeenCalled()
  expect(apply).toHaveBeenCalledOnce()
  const copy = open(archive.current.bytes)
  const played = midiSourcePattern(importMidiSource(copy.performance().bytes)).notes
  expect(played.map(n => [n.start, n.pitch])).toEqual([[0, 64], [3840, 40], [7680, pitch]])
  const staff = copy.current.score.tracks[0].staves[0]
  const note = staff.bars[2].voices[0].beats[0].notes[0]
  expect(note.fret).toBe(Number(fret))
  expect(staff.tuning.length + 1 - note.string).toBe(Number(string))
  archive.undo()
  expect(archive.current.score.tracks[0].staves[0].bars[2].voices[0].beats[0].notes).toHaveLength(0)
})

it('changes the picked fret independently of its octave and repaints both when the chord changes', () => {
  const archive = open(String.raw`\track "Line" \instrument 25 :4 0.1 3.1 r r | :4 0.1 3.1 r r`)
  archive.setHarmony({ first: 0, last: 0 }, { tonic: 'C', scale: 'major', chord: 'C' })
  archive.setHarmony({ first: 1, last: 1 }, { tonic: 'D', scale: 'minor', chord: 'Dm' })
  const { host, update } = mount(archive)
  update(at)
  const fret = pitch => host.querySelector('.ms-fretboard [data-pitch="' + pitch + '"]')
  const lower = fret(52), upper = fret(64)
  expect(lower.dataset.tone).toBe('chord')
  expect(upper.classList.contains('ms-picked-pitch')).toBe(true)
  expect(lower.classList.contains('ms-picked-pitch')).toBe(false)
  const changes = new MutationObserver(() => {})
  changes.observe(lower, { subtree: true, attributes: true, childList: true, characterData: true })
  try {
    update({ ...at, beat: 1 })
    expect(upper.classList.contains('ms-picked-pitch')).toBe(false)
    expect(fret(67).classList.contains('ms-picked-pitch')).toBe(true)
    expect(changes.takeRecords()).toEqual([])
  } finally {
    changes.disconnect()
  }
  update({ ...at, bar: 1 })
  expect(fret(52)).toBe(lower)
  expect(lower.dataset.tone).toBe('scale')
  expect(upper.dataset.tone).toBe('scale')
  expect(upper.classList.contains('ms-picked-pitch')).toBe(true)
})

it('retains the staged scale and its control until the musician changes the tonic or passage', () => {
  const archive = open(String.raw`\track "Line" \instrument 25 :4 0.1 3.1 r r | :4 0.1 3.1 r r`)
  const { update, field, apply } = mount(archive)
  update(at)
  const select = field('candidates')
  expect(select.hidden).toBe(false)
  const option = select.options[2]
  select.value = option.value
  select.dispatchEvent(new Event('change'))
  const scale = field('scale').value
  update({ ...at, beat: 1 })
  expect(select.options[2]).toBe(option)
  expect(select.value).toBe(option.value)
  expect(field('scale').value).toBe(scale)
  field('tonic').value = 'C'
  field('tonic').dispatchEvent(new Event('input', { bubbles: true }))
  expect(select.value).toBe('')
  select.value = option.value
  select.dispatchEvent(new Event('change'))
  update({ ...at, bar: 1 })
  expect(select.options[2]).toBe(option)
  expect(select.value).toBe('')
  expect(apply).not.toHaveBeenCalled()
})

it('keeps an idea out of the next beat of this measure, even for a single beat at the end of a project', () => {
  const archive = open(':4 0.1 r r r')
  const pos = { ...pair, anchorBeat: 0 }
  const print = writtenMusic(archive.current)
  const state = print.state(pos)
  expect(state.range.endTick).toBe(960)
  expect(state.nextTick).toBe(3840)
  expect(() => print.insert(pos, { pitch: 67, tick: 960 })).toThrow()
  archive.edit(print.insert(pos, { pitch: 67, tick: 3840 }).change)
  expect(archive.current.score.masterBars).toHaveLength(2)
  expect(writtenMusic(archive.current).state(at).track.notes.map(n => n.tick)).toEqual([0, 3840])
})

it('shows a repeated line without replacing a sign or the source of its tied notes', () => {
  const archive = open(':4 r r r 0.1 | :4 0.1 r r r | :1 r | :1 r')
  archive.edit(tieForward({ ...at, beat: 3 }))
  archive.edit((tree, score) => {
    mark(2, 'FirstOfDouble')(tree, score)
    mark(3, 'SecondOfDouble')(tree, score)
  })
  const print = writtenMusic(archive.current)
  const first = print.state({ ...at, beat: 3 })
  const other = print.state({ ...at, bar: 2 })
  expect(first.track.notes.map(n => [n.tick, n.duration])).toEqual([[2880, 1920], [10560, 1920]])
  expect(first.picked).toEqual(new Set([first.track.notes[0].id]))
  expect(other.repeatedHere).toBe(true)
  expect(other.repeatedNext).toBe(true)
  const { field, update, host } = mount(archive)
  update({ ...at, bar: 2 })
  expect(field('source').textContent).toContain('앞 마디 반복')
  expect(field('write').disabled).toBe(true)
  expect(field('leadIn').parentElement.hidden).toBe(true)
  expect([...host.querySelectorAll('[data-insert-idea]')].every(b => b.disabled)).toBe(true)
  for (const tick of [other.tick, other.nextTick])
    expect(() => print.insert({ ...at, bar: 2 }, { pitch: 67, tick })).toThrow(/앞 마디 반복/)
})
