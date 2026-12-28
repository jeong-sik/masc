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
import { checkRecipient, questionBody } from '../../../../tools/alphatex/studio-web/score-chat.mjs'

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

const span = (bar, beat, anchor = bar, anchorBeat = beat) => ({ ...pos, track: 0, bar, beat, anchor, anchorBeat })

function passage(body, edit) {
  const archive = openGpArchive(String.raw`\track "Lead" \instrument 25 ` + body, { engine, zip })
  edit?.(archive)
  archive.saved(archive.current.id)
  const { bars, bytes } = archive.performance()
  const project = { ...original, parts: [], ...describePerformance({ kind: 'gp', bars }, importMidiSource(bytes)) }
  const played = archive.performance({ part: 0 })
  return { current: archive.current, project, pos: span(0, 0), performance: vi.fn(() => played) }
}

it('sends only the saved swung beat and detaches the previous beat before its answer arrives', async () => {
  const state = passage(':8 0.1 0.2 :4 0.3 r r', editor => editor.edit(setMeasure(span(0, 0), { feel: 'Triplet8th' })))
  const { project } = state, [part] = project.tracks
  expect(part.notes.map(note => note.tick)).toEqual([0, 640, 960])
  const { coach, panel, field, update, submit, ready, receive, question } = setup()
  const pending = Promise.withResolvers()
  receive.mockReturnValueOnce(pending.promise)
  update(state)
  coach.ask('첫 박')
  await ready()
  submit()
  await vi.waitFor(() => expect(receive).toHaveBeenCalledOnce())
  expect(receive.mock.calls[0][0].target).toMatchObject({ start_tick: 0, end_tick: 640 })
  const { signal, onAccepted } = question.mock.calls[0][1]

  update({ ...state, pos: { ...span(0, 1), anchor: undefined },
    reference: { id: 'other', title: '비교 곡', notes: part.notes } })
  expect(signal.aborted).toBe(true)
  onAccepted()
  pending.resolve('늦은 답변')
  await question.mock.results[0].value
  expect(field('log').children).toHaveLength(0)
  expect(field('scope').textContent).toContain('1마디 2번째 박')
  expect(panel.previousElementSibling.textContent).toContain('다른 보표와 성부')
  coach.ask('둘째 박')
  await ready()
  submit()
  await vi.waitFor(() => expect(field('log').querySelector('[data-follow]')).toBeTruthy())
  const target = { project_id: project.id, revision: project.revision, part_id: part.id, start_tick: 640, end_tick: 960 }
  const request = receive.mock.calls[1][0]
  expect(request).toEqual({ target, keeper: 'teacher', requestId: expect.any(String), text: '둘째 박' })
  const body = questionBody(request)
  expect(body.message).toBe('둘째 박')
  expect(body.surface_context.fields).toEqual({ music_read_notes: target })
  expect(field('log').children).toHaveLength(1)
})

it('uses the same pickup endpoints and draft in either drag direction', async () => {
  const state = passage(String.raw`\ac :8 0.1 0.2 | :8 0.2 r 0.3 r :2 r`)
  const { coach, field, update, submit, ready, receive } = setup()
  update({ ...state, pos: span(0, 1, 1, 1) })
  coach.ask('못갖춘마디에서 어떻게 이어 갈까요?')
  await ready()
  expect(field('scope').textContent).toContain('1마디 2번째 박 – 2마디 2번째 박')
  update({ ...state, pos: span(1, 1, 0, 1) })
  expect(field('send').disabled).toBe(false)
  submit()
  await vi.waitFor(() => expect(receive).toHaveBeenCalledOnce())
  expect(receive.mock.calls[0][0].target).toMatchObject({ start_tick: ticksPerQuarter / 2, end_tick: 2 * ticksPerQuarter })
})

it('keeps a leading grace and its main note in distinct performed intervals', async () => {
  const state = passage(':4 0.1{gr} 0.2 r r r')
  const attack = state.project.tracks[0].notes[1].tick
  expect(attack).toBeGreaterThan(0)
  const { coach, update, submit, ready, receive } = setup()
  for (const [beat, start_tick, end_tick] of [[0, 0, attack], [1, attack, attack + ticksPerQuarter]]) {
    update({ ...state, pos: span(0, beat) })
    coach.ask(beat ? '본음' : '꾸밈음')
    await ready()
    submit()
    await vi.waitFor(() => expect(receive).toHaveBeenCalledTimes(beat + 1))
    expect(receive.mock.calls[beat][0].target).toMatchObject({ start_tick, end_tick })
  }
})

it('separates a whole measure and both voices even when they have identical playback ticks', async () => {
  const state = passage(String.raw`\voice :1 0.1 \voice :1 0.2`)
  const whole = { ...state, pos: { ...pos, track: 0 } }
  const { coach, field, update, submit, ready, receive } = setup()
  update(whole)
  coach.ask('마디 질문')
  await ready()
  submit()
  await vi.waitFor(() => expect(field('log').querySelector('[data-follow]')).toBeTruthy())
  field('log').querySelector('[data-follow]').click()
  expect(field('quote').hidden).toBe(false)
  coach.ask('마디 초안')
  expect(state.performance).not.toHaveBeenCalled()
  update(state)
  expect(field('log').children).toHaveLength(0)
  expect(field('quote').hidden).toBe(true)
  expect(field('input').value).toBe('')
  coach.ask('박 질문')
  await ready()
  submit()
  await vi.waitFor(() => expect(receive).toHaveBeenCalledTimes(2))
  expect(receive.mock.calls[1][0]).not.toHaveProperty('previous')
  expect(receive.mock.calls[1][0].target).toEqual(receive.mock.calls[0][0].target)
  coach.ask('첫 성부 초안')
  update({ ...state, pos: { ...state.pos, voice: 1 } })
  expect(field('scope').textContent).toContain('성부 2')
  expect(field('input').value).toBe('')
  expect(field('log').children).toHaveLength(0)
  coach.ask('둘째 성부')
  await ready()
  submit()
  await vi.waitFor(() => expect(receive).toHaveBeenCalledTimes(3))
  expect(receive.mock.calls[2][0].target).toEqual(receive.mock.calls[0][0].target)
  update(state)
  expect(field('input').value).toBe('첫 성부 초안')
  update(whole)
  expect(field('input').value).toBe('마디 초안')
  expect(field('log').querySelector('[data-follow]').dataset.follow).toBe(receive.mock.calls[0][0].requestId)
})

it('aborts the preflight when hidden and restores drafts without rendering hidden positions', async () => {
  const state = passage(':4 0.1 0.2 0.3 r')
  const { coach, field, panel, list, command, update, submit, ready, question, receive } = setup()
  const roster = Promise.withResolvers()
  list.mockReturnValueOnce(roster.promise)
  update(state)
  coach.ask('첫 박 초안')
  await vi.waitFor(() => expect(list).toHaveBeenCalledOnce())
  update({ ...state, visible: false })
  expect(list.mock.calls[0][2].aborted).toBe(true)
  update(state)
  await ready()
  roster.resolve({ items: ['other'], next_offset: null })
  await roster.promise
  expect(field('keeper').value).toBe('teacher')
  update({ ...state, pos: span(0, 1) })
  coach.ask('둘째 박 검토')
  await ready()
  const pending = Promise.withResolvers()
  command.mockReturnValueOnce(pending.promise)
  submit()
  await vi.waitFor(() => expect(command).toHaveBeenCalledOnce())
  state.performance.mockClear()
  update({ ...state, pos: span(0, 1), visible: false })
  expect(question.mock.calls[0][1].signal.aborted).toBe(true)
  pending.resolve({ revision: state.project.revision })
  await expect(question.mock.results[0].value).rejects.toMatchObject({ name: 'AbortError' })
  update({ ...state, pos: span(0, 2), visible: false })
  expect(panel.hidden).toBe(true)
  expect(state.performance).not.toHaveBeenCalled()
  submit()
  expect(receive).not.toHaveBeenCalled()
  update(state)
  expect(field('input').value).toBe('첫 박 초안')
  await ready()
  submit()
  await vi.waitFor(() => expect(receive).toHaveBeenCalledOnce())
  expect(receive.mock.calls[0][0].target).toMatchObject({ start_tick: 0, end_tick: ticksPerQuarter })
})

it('does not expand a missing beat or a different saved clock into a readable measure', async () => {
  const state = passage(':4 0.1 r r r | :4 0.2 r r r')
  const { project } = state
  const { coach, panel, field, update, submit, ready, question } = setup()
  update(state)
  coach.ask('저장한 첫 박')
  await ready()
  const played = state.performance()
  const missing = { ...played, lookup: { ...played.lookup, table: {
    masterBars: played.lookup.table.masterBars,
    getRelativeBeatPlaybackRange: beat => beat.index === 0 && beat.voice.bar.index === 0
      ? played.lookup.table.getRelativeBeatPlaybackRange(beat) : undefined,
  } } }
  const different = passage(':8 0.1 0.2 :4 r r r | :4 0.2 r r r')
  for (const change of [
    { dirty: true }, { performance: undefined },
    { project: { ...project, ppq: ticksPerQuarter / 2 } },
    { project: { ...project, bars: [project.bars[0], { ...project.bars[1], index: 0 }] } },
    { pos: span(0, 1, 0, 8) }, { pos: span(1, 6, 0, 1) }, { pos: span(0, 0, 0, '1') },
    { pos: span(1, 0, 0, 0), performance: () => missing },
    { performance: different.performance },
    { project: { ...project, parts: [{ id: project.tracks[0].id, name: '추가 파트' }] } },
    { project: { ...project, tracks: [...project.tracks, { ...project.tracks[0], index: 1 }] } },
    { project: null },
  ]) {
    update({ ...state, ...change })
    expect(panel.hidden).toBe(true)
    expect(field('send').disabled).toBe(true)
    submit()
  }
  expect(question).not.toHaveBeenCalled()
})

it('reads the first complete performance passage on a repeated GP track after selecting written bars backwards', async () => {
  const editor = openGpArchive(String.raw`\track "Test" \instrument 25 :4 0.1 r r r | 0.1 r r r | 0.1 r r r
    \track "Low" \instrument 33 :4 0.4 r r r | 0.4 r r r | 0.4 r r r`, { engine, zip })
  editor.edit(setMeasure(pos, { start: true }))
  editor.edit(setMeasure({ ...pos, bar: 1 }, { times: 2 }))
  editor.saved(editor.current.id)
  const performance = editor.performance()
  const { tracks, ppq } = describePerformance({ kind: 'gp' }, importMidiSource(performance.bytes))
  const bass = tracks.find(track => track.index === 1)
  const guitar = tracks.find(track => track.index === 0)
  const project = { ...original, ppq, bars: performance.bars, tracks: [bass, guitar] }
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
  update({ project, current: editor.current, pos: { ...pos, bar: 1, beat: 1, anchor: 2, anchorBeat: 0 },
    performance: () => editor.performance({ part: 1 }) })
  coach.ask('두 번째 연주의 쉼표부터')
  await ready()
  submit()
  await vi.waitFor(() => expect(receive).toHaveBeenLastCalledWith(expect.objectContaining({
    target: { project_id: project.id, revision: project.revision, part_id: bass.id,
      start_tick: 3 * length + ppq, end_tick: 4 * length + ppq },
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

it('detaches a roster read on save and ignores its late result on the same project', async () => {
  const { coach, field, update, question, list } = setup()
  const pending = Promise.withResolvers()
  list.mockReturnValueOnce(pending.promise)
  update()
  coach.ask('직접 적은 질문')
  await vi.waitFor(() => expect(list).toHaveBeenCalledWith(original.id, 0, expect.anything()))
  const previous = list.mock.calls[0][2]
  list.mockResolvedValueOnce({ items: ['current'], next_offset: null })
  update({ project: { ...original, revision: 'r2' } })
  expect(previous.aborted).toBe(true)
  await vi.waitFor(() => expect(field('keeper').value).toBe('current'))
  pending.resolve({ items: ['obsolete'], next_offset: null })
  await pending.promise
  await Promise.resolve()
  expect([...field('keeper').options].map(option => option.value)).toEqual(['current'])
  expect(field('input').value).toBe('직접 적은 질문')
  expect(field('send').disabled).toBe(false)
  expect(question).not.toHaveBeenCalled()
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
