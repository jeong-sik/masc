// @vitest-environment jsdom
import { expect, it, onTestFinished, vi } from 'vitest'
import * as engine from '@coderline/alphatab'
import * as zip from 'fflate'
import { importMidiSource } from '../../../../tools/alphatex/midi-source.mjs'
import { ticksPerQuarter } from '../../../../tools/alphatex/score-performance.mjs'
import { describePerformance } from '../../../../tools/alphatex/studio-performance.mjs'
import { openGpArchive } from '../../../../tools/alphatex/studio-web/gp-archive.mjs'
import { writtenCoach } from '../../../../tools/alphatex/studio-web/gp-coach.mjs'
import { setMeasure } from '../../../../tools/alphatex/studio-web/gp-measures.mjs'
import { checkRecipient } from '../../../../tools/alphatex/studio-web/score-chat.mjs'

const pos = { track: 1, staff: 0, voice: 0, bar: 0, beat: 0, note: 0 }
const current = { score: { tracks: [{ index: 0 }, { index: 1 }], masterBars: [{}, {}, {}] } }
const bars = [0, 1, 2].map(index => ({ index, tick: index * 100, end: (index + 1) * 100 }))
const original = {
  id: 'original', kind: 'gp', revision: 'r1', title: 'Study', bars,
  tracks: [{ id: 'bass', index: 1, name: 'Bass' }, { id: 'guitar', index: 0, name: 'Guitar' }],
}
// The two empty Studio edit documents can have the same revision.
const copy = { ...original, id: 'copy', title: 'Study (GP 사본 1)' }

function setup() {
  const host = document.createElement('div')
  document.body.append(host)
  const grants = new Map([[original.id, ['teacher']]])
  const list = vi.fn(async id => ({ items: grants.get(id) ?? [], next_offset: null }))
  const set = vi.fn(async (id, name, enable) => { grants.set(id, enable ? [name] : []) })
  const command = vi.fn(async () => ({ revision: original.revision }))
  const receive = vi.fn(async request => request.text + ' 답변')
  // Stop at the dispatch boundary. Read the actual grant list and revision
  // through the callbacks passed down by the GP panel.
  const question = vi.fn(async (request, options) => {
    await checkRecipient(request, options, options.signal)
    return receive(request)
  })
  const coach = writtenCoach(host, { active: () => true, arrangements: { question }, keeperAccess: { list, set }, command })
  onTestFinished(() => { coach.destroy(); host.remove() })
  const field = key => host.querySelector('[data-coach=' + key + ']')
  const panel = host.querySelector('[data-gp=coach]')
  const access = host.querySelector('[data-gp=coachAccess]')
  const update = values => coach.update({ current, pos, project: original, busy: false, dirty: false, ...values })
  const submit = () => panel.querySelector('form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  const ready = () => vi.waitFor(() => expect(field('send').disabled).toBe(false))
  return { coach, panel, field, ready, submit, update, receive, question, grants, list, set, command, access }
}

it('reads the first complete performance passage on a repeated GP track after selecting written bars backwards', async () => {
  const editor = openGpArchive(String.raw`\track "Test" \instrument 25 :4 0.1 r r r | 0.1 r r r | 0.1 r r r
    \track "Low" \instrument 33 :4 0.4 r r r | 0.4 r r r | 0.4 r r r`, { engine, zip })
  editor.edit(setMeasure(pos, { start: true }))
  editor.edit(setMeasure({ ...pos, bar: 1 }, { times: 2 }))
  editor.saved(editor.current.id)
  const performance = editor.performance()
  const { tracks } = describePerformance({ kind: 'gp' }, importMidiSource(performance.bytes))
  const bass = tracks.find(track => track.index === 1)
  const guitar = tracks.find(track => track.index === 0)
  const project = { ...original, bars: performance.bars, tracks: [bass, guitar] }
  const { coach, field, ready, submit, update, receive, question, command } = setup()
  const select = (bar, anchor) => update({ project, current: editor.current, dirty: editor.dirty, pos: { ...pos, bar, anchor } })
  select(1, 2)
  const first = '어떤 리듬이 어울릴까요?'
  coach.ask(first)
  await ready()
  expect(question).not.toHaveBeenCalled()
  select(1)
  expect(field('input').value).toBe('')
  coach.ask('둘째 마디')
  await ready()
  submit()
  const length = 4 * ticksPerQuarter
  await vi.waitFor(() => expect(receive).toHaveBeenCalledWith(expect.objectContaining({
    keeper: 'teacher', text: '둘째 마디',
    target: { project_id: project.id, revision: project.revision, part_id: bass.id, start_tick: length, end_tick: 2 * length },
  })))
  expect(command).toHaveBeenCalledWith({ op: 'revision', id: project.id }, expect.anything())
  select(1, 2)
  expect(field('input').value).toBe(first)
  await ready()
  submit()
  await vi.waitFor(() => expect(receive).toHaveBeenLastCalledWith(expect.objectContaining({
    text: first, target: { project_id: project.id, revision: project.revision, part_id: bass.id,
      start_tick: 3 * length, end_tick: 5 * length },
  })))
})

it('keeps a draft through edit and undo but refuses missing, skipped, discontinuous or ambiguous selections', async () => {
  const { coach, field, ready, update, submit, question } = setup()
  update()
  coach.ask('작성 중')
  await ready()
  const span = { ...pos, anchor: 2 }
  for (const change of [
    { dirty: true }, { busy: true },
    { pos: span, project: { ...original, bars: [bars[0], { index: 2, tick: 100, end: 200 }] } },
    { pos: span, project: { ...original, bars: [bars[0], { ...bars[1], tick: 110 }, bars[2]] } },
    { pos: { ...pos, bar: 2 }, project: { ...original, bars: bars.slice(0, 2) } },
    { project: { ...original, tracks: [original.tracks[1]] } },
    { project: { ...original, tracks: [...original.tracks, { index: 1, id: 'duplicate' }] } },
  ]) {
    update(change)
    expect(field('send').disabled).toBe(true)
    submit()
    update()
    expect(field('input').value).toBe('작성 중')
  }
  update({ project: null })
  submit()
  expect(question).not.toHaveBeenCalled()
})

it('does not reuse the original grant or a late permission read when saving a GP copy', async () => {
  const { coach, field, update, submit, question, list, access, set, receive, ready } = setup()
  const pending = Promise.withResolvers()
  list.mockReturnValueOnce(pending.promise)
  update()
  coach.ask('원본')
  await vi.waitFor(() => expect(list).toHaveBeenCalledWith(original.id, 0, expect.anything()))
  const signal = list.mock.calls[0][2]
  update({ project: copy })
  expect(signal.aborted).toBe(true)
  expect(field('input').value).toBe('')
  coach.ask('사본')
  await vi.waitFor(() => expect(list).toHaveBeenCalledWith(copy.id, 0, expect.anything()))
  pending.resolve({ items: ['teacher'], next_offset: null })
  await pending.promise
  expect(field('keeper').value).toBe('')
  submit()
  expect(question).not.toHaveBeenCalled()
  expect(set).not.toHaveBeenCalled()

  access.open = true
  await vi.waitFor(() => expect(access.querySelector('input').disabled).toBe(false))
  access.querySelector('input').value = 'coach'
  access.querySelector('form').dispatchEvent(new Event('submit', { bubbles: true, cancelable: true }))
  await vi.waitFor(() => expect(set).toHaveBeenCalledWith(copy.id, 'coach', true))
  field('refresh').click()
  await ready()
  submit()
  await vi.waitFor(() => expect(receive).toHaveBeenCalledWith(expect.objectContaining({
    keeper: 'coach', text: '사본', target: expect.objectContaining({ project_id: copy.id }),
  })))
})

it('hides late replies on a revision change and checks the current grant and save before dispatch', async () => {
  const { coach, field, update, submit, question, grants, command, receive, ready } = setup()
  const pending = Promise.withResolvers()
  receive.mockReturnValueOnce(pending.promise)
  update()
  coach.ask('이전 버전의 질문')
  await ready()
  submit()
  await vi.waitFor(() => expect(receive).toHaveBeenCalledOnce())
  const { signal } = question.mock.calls[0][1]
  update({ project: { ...original, revision: 'r2' } })
  expect(signal.aborted).toBe(true)
  pending.resolve('이전 버전의 답')
  await pending.promise
  coach.ask('바뀐 버전의 질문')
  await ready()
  expect(field('log').querySelector('[data-follow]')).toBeNull()
  submit()
  await vi.waitFor(() => expect(field('retry')).toBeTruthy())
  expect(receive).toHaveBeenCalledOnce()
  command.mockResolvedValue({ revision: 'r2' })
  grants.clear()
  field('retry').click()
  await vi.waitFor(() => expect(field('retry')?.disabled).toBe(false))
  expect(question).toHaveBeenCalledTimes(3)
  expect(receive).toHaveBeenCalledOnce()
})
