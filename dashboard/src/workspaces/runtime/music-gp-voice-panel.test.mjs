// @vitest-environment jsdom
import { afterEach, expect, it, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { voiceExchange } from '../../../../tools/alphatex/studio-web/gp-voice-panel.mjs'
import { editPitch } from '../../../../tools/alphatex/studio-web/gp-pitches.mjs'
import { setBeatText } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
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
  return { action, field, paste, writeText, readText, commit, output: () => box.querySelector('output'),
    select(next) { pos = next; draw(box) } }
}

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
