// @vitest-environment jsdom
import { afterEach, expect, it, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { voiceExchange } from '../../../../tools/alphatex/studio-web/gp-voice-panel.mjs'
import { editPitch } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { setAutomation, setBeatText, setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { readPassage, writePassage } from '../../../../tools/alphatex/studio-web/gp-voice-exchange.mjs'

const deps = { engine, zip }
const at = { track: 0, staff: 0, voice: 0, bar: 0, anchor: 0, beat: 0, note: 0 }
const guitar = body => openGpArchive('\\track "Private" \\instrument 25 ' + body, deps)
const original = Object.getOwnPropertyDescriptor(navigator, 'clipboard')
afterEach(() => {
  document.body.replaceChildren()
  if (original) Object.defineProperty(navigator, 'clipboard', original)
  else delete navigator.clipboard
})

function mount(archive, writeText = vi.fn().mockResolvedValue(undefined)) {
  const readText = vi.fn()
  Object.defineProperty(navigator, 'clipboard', { configurable: true, value: { readText, writeText } })
  let pos = at
  const commit = vi.fn(write => write())
  const box = document.createElement('fieldset')
  document.body.appendChild(box)
  const draw = voiceExchange({ ...deps, archive, position: () => pos, commit })
  draw(box)
  const action = name => box.querySelector('[data-gp-action=' + name + 'Voice]')
  const field = name => box.querySelector('[data-gp-field=' + name + 'Voice]')
  const paste = text => {
    field('incoming').value = text
    field('incoming').dispatchEvent(new Event('input'))
  }
  return { box, action, field, paste, writeText, readText, commit, output: () => box.querySelector('output'),
    select(next) { pos = next; draw(box) } }
}

it('sends and accepts the section and tempo separately, then applies two copies in one edit', async () => {
  const source = guitar(':1 0.1')
  source.edit(setMeasure(at, { section: 'Refrain', label: 'A' }))
  source.edit(setAutomation(at, 'Tempo', 0, 75, false, '2'))
  const sender = mount(source)
  const send = key => sender.box.querySelector('[data-copy-' + key + ']')
  send('all').click()
  await sender.action('parts').onclick()
  const first = sender.writeText.mock.calls[0][0]
  expect(JSON.parse(first)).toMatchObject({ sections: null, tempo: null })
  expect(first).not.toContain('Refrain')
  send('tempo').click()
  await sender.action('parts').onclick()
  const tempo = JSON.parse(sender.writeText.mock.calls[1][0])
  expect(tempo.sections).toBeNull()
  expect(tempo.tempo[0].points[0].bpm).toBe(75)
  send('sections').click()
  await sender.action('parts').onclick()
  const text = sender.writeText.mock.calls[2][0]
  const target = guitar(':1 r | r | r')
  const before = target.current
  const receiver = mount(target)
  const receive = name => receiver.box.querySelector('[data-receive-' + name + ']')
  const review = () => receiver.action('review').click()
  const apply = receiver.action('apply')
  receiver.paste(text)
  review()
  expect(apply.disabled, receiver.output().textContent).toBe(false)
  expect(receive('sections').checked).toBe(false)
  expect(receive('tempo').checked).toBe(false)
  expect(receive('times').valueAsNumber).toBe(1)
  receive('sections').click()
  expect(apply.disabled).toBe(true)
  receive('tempo').click()
  receive('times').value = '2'
  receive('times').dispatchEvent(new Event('input'))
  review()
  expect(receiver.output().textContent).toMatch(/1–2마디.*2회/)
  expect(receiver.output().textContent).toContain('3마디에서 원래 빠르기 복원')
  expect(target.current).toBe(before)
  receive('tempo').checked = false
  apply.click()
  expect(target.current).toBe(before)
  expect(apply.disabled).toBe(true)
  receive('tempo').click()
  review()
  receive('times').value = '3'
  apply.click()
  expect(target.current).toBe(before)
  receive('times').value = '2'
  review()
  expect(apply.disabled, receiver.output().textContent).toBe(false)
  apply.click()
  expect(receiver.commit).toHaveBeenCalledOnce()
  const copy = openGpArchive(target.current.bytes, deps)
  const printed = copy.current.score.masterBars
  expect(printed.map(bar => bar.section?.text)).toEqual(['Refrain', 'Refrain', undefined])
  expect(printed.map(bar => bar.tempoAutomations[0].value)).toEqual([75, 75, before.score.tempo])
  expect(copy.current.score.tracks[0].staves[0].bars.map(bar => bar.voices[0].beats[0].notes.length))
    .toEqual([1, 1, 0])
  target.undo()
  expect(target.canUndo).toBe(false)
  expect(target.current.bytes).toEqual(before.bytes)
  receiver.paste(first)
  review()
  expect(receive('sections')).toBeNull()
  expect(receive('tempo')).toBeNull()
})

it('allows an explicit track assignment, invalidates a stale mapping and applies both voices only once', async () => {
  const pair = (a, b) => openGpArchive('\\track "Local A" \\instrument 25 :1 ' + a +
    ' \\track "Local B" \\instrument 25 :1 ' + b, deps)
  const source = pair('0.1', '0.6'), target = pair('0.3', '0.2')
  const before = target.current
  const { box, action, writeText, readText } = mount(source)
  expect(action('parts').disabled).toBe(true)
  box.querySelector('[data-copy-track="0"]').click()
  expect(box.querySelector('[data-copy-all]').indeterminate).toBe(true)
  await action('parts').onclick()
  expect(JSON.parse(writeText.mock.calls[0][0]).tracks.map(row => row.number)).toEqual([1])
  box.querySelector('[data-copy-track="1"]').click()
  expect(box.querySelector('[data-copy-all]').checked).toBe(true)
  await action('parts').onclick()
  const text = writeText.mock.calls[1][0]
  expect(text).not.toContain('Local')
  expect(readText).not.toHaveBeenCalled()
  const receiver = mount(target)
  receiver.paste(text)
  receiver.action('review').click()
  const apply = receiver.action('apply')
  expect(apply.disabled, receiver.output().textContent).toBe(false)
  const sendTo = (source, index, notify = true) => {
    const menu = receiver.box.querySelector('[data-receive-track="' + source + '"]')
    menu.value = String(index)
    if (notify) menu.dispatchEvent(new Event('change'))
  }
  sendTo(1, 1, false)
  apply.click()
  expect(target.current).toBe(before)
  expect(apply.disabled).toBe(true)
  receiver.action('review').click()
  expect(receiver.output().classList.contains('is-error')).toBe(true)
  sendTo(2, 0)
  receiver.action('review').click()
  expect(apply.disabled, receiver.output().textContent).toBe(false)
  expect(receiver.output().textContent).toMatch(/1 → 2번 트랙/)
  sendTo(1, 0)
  expect(apply.disabled).toBe(true)
  sendTo(1, 1)
  receiver.action('review').click()
  apply.click()
  expect(receiver.commit).toHaveBeenCalledOnce()
  expect(receiver.box.querySelector('[data-receive-track]')).toBeNull()
  expect(target.current.score.tracks.map(t => t.staves[0].bars[0].voices[0].beats[0].notes[0].realValue))
    .toEqual([40, 64])
  target.undo()
  expect(target.current.bytes).toEqual(before.bytes)
  expect(target.canUndo).toBe(false)
  expect(source.canUndo).toBe(false)
})

it('writes only on request, never reads the system clipboard, and allows manual copying after refusal', async () => {
  const source = guitar(':1 0.1')
  const { action, writeText, readText, field } = mount(source)
  expect(writeText).not.toHaveBeenCalled()
  await action('send').onclick()
  expect(writeText).toHaveBeenCalledOnce()
  expect(writeText).toHaveBeenCalledWith(writePassage(source.current, at, deps))
  expect(field('outgoing').hidden).toBe(true)
  writeText.mockRejectedValueOnce(new Error('permission denied'))
  await action('send').onclick()
  const outgoing = field('outgoing')
  expect(outgoing.hidden).toBe(false)
  expect(outgoing.readOnly).toBe(true)
  expect(outgoing.value).toEqual(writeText.mock.calls[0][0])
  expect([outgoing.selectionStart, outgoing.selectionEnd]).toEqual([0, outgoing.value.length])
  action('cancel').click()
  expect(outgoing.value).toBe('')
  expect(readText).not.toHaveBeenCalled()
  expect(source.canUndo).toBe(false)
})

it('ignores a late refusal after another selection and never replaces a newer review', async () => {
  let reject
  const pending = new Promise((_resolve, deny) => { reject = deny })
  const source = guitar(':1 0.1 | r')
  const { action, field, select } = mount(source, () => pending)
  const waiting = action('send').onclick()
  select({ ...at, bar: 1, anchor: 1 })
  reject(new Error('declined'))
  await waiting
  expect(field('outgoing').hidden).toBe(true)
  expect(field('outgoing').value).toBe('')
})

it('prepares once, requires a fresh selection, applies once, and lets undo restore the exact bytes', () => {
  const source = guitar(':4 0.1 r 0.1 r')
  const target = guitar(':1 r | r')
  const original = target.current.bytes.slice()
  const { action, field, output, paste, select, commit } = mount(target)
  const payload = writePassage(source.current, at, deps)
  const prepare = vi.spyOn(target, 'prepare')
  paste(payload)
  action('review').click()
  expect(action('apply').disabled, output().textContent).toBe(false)
  expect(target.canUndo).toBe(false)
  const stale = action('apply')
  select({ ...at, bar: 1, anchor: 1 })
  expect(field('incoming').value).toBe(payload)
  stale.click()
  expect(commit).not.toHaveBeenCalled()
  expect(action('apply').disabled).toBe(true)
  action('review').click()
  paste(payload.slice(0, -1))
  expect(action('apply').disabled).toBe(true)
  action('review').click()
  expect(output().classList.contains('is-error')).toBe(true)
  expect(action('apply').disabled).toBe(true)
  paste(payload)
  action('review').click()
  expect(output().textContent).toMatch(/1성부.*2마디/)
  expect(target.current.bytes).toEqual(original)
  expect(prepare).toHaveBeenCalledTimes(3)
  action('apply').click()
  action('apply').click()
  expect(commit).toHaveBeenCalledOnce()
  expect(prepare).toHaveBeenCalledTimes(3)
  const bars = target.current.score.tracks[0].staves[0].bars
  expect(bars[0].voices[0].beats).toHaveLength(1)
  expect(bars[1].voices[0].beats).toHaveLength(4)
  expect(field('incoming').value).toBe('')
  target.undo()
  expect(target.current.bytes).toEqual(original)
  expect(target.canUndo).toBe(false)
})

it('refuses a prepared change after an edit or an undo back to the same contents', () => {
  const target = guitar(':1 r')
  const plan = readPassage(writePassage(guitar(':1 0.1').current, at, deps), target.current, at, deps)
  const accept = target.prepare(plan.change)
  target.edit(editPitch(at, 'add', { string: 2, fret: 1 }))
  expect(accept).toThrow()
  target.undo()
  expect(accept).toThrow()
  expect(target.canRedo).toBe(true)
  expect(target.canUndo).toBe(false)
})

it('warns before removing words and keeps the pasted values off the confirmation screen', () => {
  const target = guitar(':1 0.5')
  target.edit(setBeatText(at, 'memo', '가'))
  const { action, output, field, paste } = mount(target)
  const original = target.current
  paste(writePassage(guitar(':1 r').current, at, deps))
  action('review').click()
  expect(output().textContent).toMatch(/음표 1개 → 0개.*가사와 지시문/)
  expect(field('incoming').parentElement.hidden).toBe(true)
  action('cancel').click()
  expect(field('incoming').parentElement.hidden).toBe(false)
  expect(field('incoming').value).toBe('')
  expect(target.current).toBe(original)
})

it('keeps the text when the destination has a different meter, then discards it on request', () => {
  const source = guitar(':1 0.1')
  const target = guitar('\\ts 3 4 :1 r')
  const { action, output, field, paste } = mount(target)
  const payload = writePassage(source.current, at, deps)
  paste(payload)
  action('review').click()
  expect(output().textContent).toMatch(/박자표/)
  expect(action('apply').disabled).toBe(true)
  expect(field('incoming').value).toBe(payload)
  action('cancel').click()
  expect(field('incoming').value).toBe('')
  expect(target.canUndo).toBe(false)
})
