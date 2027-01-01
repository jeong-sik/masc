// @vitest-environment jsdom
import { cleanup, fireEvent, render, within } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { resetAppearancePrefs, updateUserPrefs } from '../../lib/user-prefs'
import { html } from '../../lib/html'
import { useDisplayedPicture, WorkspacePictureScope } from '../../lib/workspace-picture'
import { isRecord } from '../../lib/type-guards'
import { resolveRoute } from '../../routes/router'
import { readWorldMemoryLocation } from '../knowledge/world-memory-location'
import { StudyFeedback } from './study-feedback'
import { readStudyRows } from './study-results'
import { address, rows } from './study.test-fixture'

afterEach(() => {
  cleanup()
  resetAppearancePrefs()
})

it('reads the package score, recovery and open topics only from the named worker', () => {
  const other = rows.map(row => ({ ...row, lane_id: row.lane_id.replace('live-7/', 'other/') }))
  const results = readStudyRows([...other, ...rows], address)
  expect(results.measures).toEqual({ score: { n: 2, d: 5 }, participation: { n: 5, d: 8 }, recovery: { n: 0, d: 0 } })
  expect(results.answers.filter(entry => entry.askId === 's01-ask')).toHaveLength(3)
  expect(results.topics[0]).toMatchObject({ name: 'asks', open: 2 })
  // This session discarded an extra draft, yet posed every question it requested.
  expect(results.rounds.get('s01')).toEqual({ score: { n: 1, d: 2 }, pending: 0, skipped: 1, voided: 1, shortfall: null })
  expect(results.review).toHaveLength(3)
  expect(results.answers.find(item => item.askId === 's02-ask')).toMatchObject({
    verdict: 'correct', expected: null, rationale: 'both are in the post',
  })
  expect(results.answers.find(item => item.askId === 's03-ask')).toMatchObject({
    verdict: 'incorrect', expected: null, rationale: 'facts only',
  })
  expect(results.review.find(item => item.item === 'twice-judged')).toMatchObject({
    verdict: 'incorrect', response: 'Facts', expected: null, explanation: null, rationale: 'facts only',
  })
  expect(results.review.find(item => item.item === 'twice')).toMatchObject({
    verdict: 'incorrect', response: 'Plans', expected: ['Facts'], studyNote: null,
  })
  const notes = readStudyRows(rows.map(row =>
    'fields' in row && isRecord(row.fields)
      ? { ...row, fields: { ...row.fields, study_note: { topic: 'initial', summary: 'earlier advice' } } }
      : row), address)
  const hidden = [...notes.answers, ...notes.review].filter(row => row.expected === null)
  expect(hidden.some(row => row.verdict === 'void')).toBe(true)
  expect(hidden.some(row => row.verdict === 'incorrect')).toBe(true)
  expect(hidden.every(row => row.studyNote === null)).toBe(true)
  const amended = rows.map((row) => {
    if (!('fields' in row) || !isRecord(row.fields) || row.fields.item_id !== 'twice-judged') return row
    return { ...row, fields: { ...row.fields, response: { kind: 'chose', choice_ids: ['a'] }, explanation: 'outdated' } }
  })
  expect(readStudyRows(amended, address).review.find(item => item.item === 'twice-judged')).toMatchObject({
    verdict: 'incorrect', expected: null, explanation: null, rationale: 'facts only',
  })
  expect(() => readStudyRows([...rows, ...rows], address)).toThrow()
})

it('waits for a published round and keeps partial results distinct from a perfect round', () => {
  updateUserPrefs({ theme: 'cult' })
  const data = readStudyRows(rows, address)
  const settled = data.answers.map(entry => entry.askId === 's02-ask' ? { ...entry, grading: null } : entry)
  const panel = (ask: string, rounds = data.rounds, answers: typeof data.answers = settled) =>
    html`<${StudyFeedback} data=${{ ...data, rounds, answers }} askId=${ask} onLeave=${vi.fn()} />`
  const awaiting = new Map(data.rounds)
  awaiting.delete('s02')
  const view = render(panel('s02-ask', awaiting))
  expect(view.queryByRole('status', { name: '이번 회차' })).toBeNull()
  const result = () => view.getByRole('status', { name: '이번 회차' })
  const pose = () => result().querySelector('.study-guide')?.getAttribute('data-pose')
  // The package fixture has one correct answer, a skip and a void in s01.
  view.rerender(panel('s01-ask'))
  expect(pose()).toBe('review')
  expect(result().textContent).toContain('1 / 2')
  view.rerender(panel('s03-ask'))
  expect(pose()).toBe('review')
  const perfect = data.rounds.get('s02')
  if (!perfect) throw new Error('missing graded round')
  const withCounts = (change: Partial<typeof perfect>) =>
    panel('s02-ask', new Map(data.rounds).set('s02', { ...perfect, ...change }))
  view.rerender(withCounts({ pending: 1 }))
  expect(pose()).toBe('waiting')
  view.rerender(withCounts({ voided: 1 }))
  expect(pose()).toBe('review')
  view.rerender(withCounts({ score: { n: 0, d: 0 } }))
  expect(pose()).toBe('review')
  // The recorded s02 verdict is correct, with a second dispute still open.
  view.rerender(panel('s02-ask', data.rounds, data.answers))
  expect(pose()).toBe('waiting')
  expect(result().textContent).toContain('재채점 대기 1')
  expect(result().textContent).toContain('1 / 1')
  view.rerender(panel('s02-ask'))
  expect(pose()).toBe('done')
  expect(result().textContent).not.toContain('재채점 대기')
  expect(result().textContent).toContain('1 / 1')
})

it('shows a short round only for its own published questions without changing the grade', () => {
  const session = (patch: Record<string, unknown>) => readStudyRows(rows.map(row => {
    if (row.lane_id !== `${address.instance_id}/${address.sessions_lane}`
      || !('fields' in row) || !isRecord(row.fields) || row.fields.session_id !== 's01') return row
    return { ...row, fields: { ...row.fields, ...patch } }
  }), address)
  const short = session({ questions_requested: 5, repository_file_versions: 'last_read',
    rejected_drafts: [{ index: 0, reason: 'private reference' }] })
  expect(short.rounds.get('s01')?.shortfall).toEqual({ requested: 5, posed: 3, rejected: 1 })
  const panel = (data: typeof short, ask = 's01-ask') =>
    html`<${StudyFeedback} data=${data} askId=${ask} onLeave=${vi.fn()} />`
  const view = render(panel(short))
  expect(view.getByText('이번 회차의 저장소 파일 · 마지막으로 읽은 버전만')).toBeTruthy()
  const notice = () => view.queryByRole('note', { name: '출제 내역' })
  expect(notice()?.textContent?.match(/\d+/g)).toEqual(['5', '3', '1'])
  expect(view.container.textContent).not.toContain('private reference')
  expect(within(view.getByRole('status', { name: '이번 회차' })).getByRole('heading').textContent).toContain('1 / 2')
  view.rerender(panel(short, 's02-ask'))
  expect(view.queryByText(/이번 회차의 저장소 파일/)).toBeNull()
  expect(notice()).toBeNull()
  view.rerender(panel(session({ questions_requested: 5, rejected_drafts: undefined })))
  expect(notice()?.textContent?.match(/\d+/g)).toEqual(['5', '3'])
  for (const values of [{}, { questions_requested: '5' }, { questions_requested: 5, posed: 2 }]) {
    view.rerender(panel(session(values)))
    expect(notice()).toBeNull()
  }
  const answers = short.answers.filter(a => a.askId === 's01-ask')
  view.rerender(panel({ ...short, answers: [answers[0]!, answers[1]!, { ...answers[2]!, sessionId: 's02' }] }))
  expect(notice()).toBeNull()
})

it('repeats missed cards, finishes one practice pass and leaves the graded record intact', () => {
  updateUserPrefs({ theme: 'glass' })
  const data = readStudyRows(rows, address)
  const originalScores = data.measures && { ...data.measures }
  function Chat() {
    useDisplayedPicture('ink')
    return null
  }
  const feedback = html`<${StudyFeedback} data=${data} askId=${null} onLeave=${vi.fn()} />`
  const shell = (inChat: boolean) => html`
    <${WorkspacePictureScope}>${feedback}${inChat && html`<${Chat} />`}<//>`
  const view = render(shell(false))
  const press = (name: string | RegExp) => fireEvent.click(view.getByRole('button', { name }))
  press(/오답 복습/)
  const progress = within(view.container).getByRole<HTMLProgressElement>('progressbar', { name: '이번 복습' })
  expect(progress.max).toBe(data.review.length)
  const guide = () => view.getByRole('heading', { level: 3 }).querySelector('.study-guide')
  const pose = () => guide()?.getAttribute('data-pose')
  expect(pose()).toBe('ask')
  expect(view.getAllByRole('listitem').map(item => within(item).getByRole('button').textContent)).toEqual(['Facts', 'Plans'])
  press('Facts')
  expect(pose()).toBe('answer')
  press('Plans')
  const chosen = view.getByRole('button', { name: 'Plans', pressed: true })
  chosen.focus()
  view.rerender(shell(true))
  expect(guide()?.getAttribute('data-picture')).toBe('ink')
  expect(document.activeElement).toBe(chosen)
  expect(pose()).toBe('answer')
  expect(view.getByRole('button', { name: 'Facts', pressed: false })).toBeTruthy()
  expect(view.getByRole('button', { name: 'Plans', pressed: true })).toBeTruthy()
  expect(view.queryByRole('button', { name: '기억했습니다' })).toBeNull()
  expect(view.container.querySelector('blockquote')).toBeNull()
  press('답과 근거 보기')
  expect(document.activeElement).toBe(view.getByRole('heading', { level: 4 }))
  view.rerender(shell(false))
  expect(guide()?.getAttribute('data-picture')).toBe('glass')
  expect(document.activeElement).toBe(view.getByRole('heading', { level: 4 }))
  expect(pose()).toBe('review')
  expect(view.getByText('연습 답').nextElementSibling?.textContent).toBe('Plans')
  expect(view.getByText('지난 답').nextElementSibling?.textContent).toBe('건너뜀')
  expect(view.getByText('채점 기준').nextElementSibling?.textContent).toBe('Facts')
  expect(view.container.querySelector('blockquote')).toBeTruthy()
  press('한 번 더')
  expect(progress.value).toBe(0)
  expect(document.activeElement).toBe(view.getByRole('heading', { level: 3 }))
  for (let i = 0; i < data.review.length; i++) {
    expect(view.container.querySelector('blockquote')).toBeNull()
    press('답과 근거 보기')
    press('기억했습니다')
    expect(progress.value).toBe(i + 1)
  }
  expect(view.queryByRole('button', { name: '답과 근거 보기' })).toBeNull()
  expect(pose()).toBe('done')
  press('다시 연습하기')
  expect(pose()).toBe('ask')
  expect(progress.value).toBe(0)
  expect(data.measures).toEqual(originalScores)
  expect(data.review).toHaveLength(3)
})

it('starts practice at the selected miss and keeps a draft when other cards arrive', () => {
  const data = readStudyRows(rows, address)
  const one = data.review.find(entry => entry.item === 'twice')
  if (!one || data.review[0] === one) throw new Error('need a later missed question')
  const panel = (review: typeof data.review) => html`<${StudyFeedback} data=${{ ...data, review }} askId="s04-ask" onLeave=${vi.fn()} />`
  const view = render(panel(data.review))
  const press = (name: string) => fireEvent.click(view.getByRole('button', { name }))
  press('이 문제부터 복습')
  expect(view.queryByText('지난 답')).toBeNull()
  expect(view.container.querySelector('blockquote')).toBeNull()
  press('Facts')
  view.rerender(panel([one, ...data.review.filter(card => card !== one)]))
  expect(view.getByRole('button', { name: 'Facts', pressed: true })).toBeTruthy()
  press('답과 근거 보기')
  expect(view.getByText('지난 답').nextElementSibling?.textContent).toBe('Plans')
  expect(view.getByText('연습 답').nextElementSibling?.textContent).toBe('Facts')
  press('기억했습니다')
  expect(view.queryByText('지난 답')).toBeNull()
  expect(within(view.container).getByRole<HTMLProgressElement>('progressbar', { name: '이번 복습' }).value).toBe(1)
  press('이번 풀이')
  view.rerender(panel([{ ...one, at: one.at + 1 }]))
  expect(view.queryByRole('button', { name: '이 문제부터 복습' })).toBeNull()
})

it('compares practice with a rubric or multiple selections locally and clears it on the next pass', () => {
  const data = readStudyRows(rows, address)
  const missed = data.review[0]
  if (!missed) throw new Error('missing practice card')
  const rubric = ['사실을 기록한다', '계획과 구분한다']
  const essay = { ...missed, item: 'essay', mode: 'written' as const, choices: [], expected: rubric }
  const multiple = data.answers.find(entry => entry.item === 'multi')
  if (!multiple) throw new Error('missing multiple-choice question')
  expect(multiple).toMatchObject({ mode: 'multi', expected: ['Facts', 'Plans'] })
  const request = vi.spyOn(globalThis, 'fetch')
  try {
    const deck = { ...data, review: [multiple, essay] }
    const view = render(html`<${StudyFeedback} data=${deck} askId=${null} onLeave=${vi.fn()} />`)
    const press = (name: string | RegExp) => fireEvent.click(view.getByRole('button', { name }))
    press(/오답 복습/)
    press('Plans')
    press('Facts')
    expect(view.getAllByRole('button', { pressed: true, name: /Plans|Facts/ })).toHaveLength(2)
    press('답과 근거 보기')
    expect(view.getByText('연습 답').nextElementSibling?.textContent).toBe('Facts · Plans')
    press('기억했습니다')
    const scratch = () => within(view.container).getByRole<HTMLTextAreaElement>('textbox', { name: '연습 답' })
    fireEvent.input(scratch(), { target: { value: '기억나는 근거' } })
    expect(view.queryByText('채점 기준')).toBeNull()
    press('답과 근거 보기')
    expect(view.getByText('연습 답').nextElementSibling?.textContent).toBe('기억나는 근거')
    expect(view.getByText('채점 기준').nextElementSibling?.textContent).toBe(rubric.join(' · '))
    press('한 번 더')
    expect(scratch().value).toBe('')
    expect(request).not.toHaveBeenCalled()
  } finally {
    request.mockRestore()
  }
})

it('restricts practice to the chosen topic and reopens an amended result with its solution hidden', () => {
  const data = readStudyRows(rows, address)
  const leave = vi.fn()
  const view = render(html`<${StudyFeedback} data=${data} askId=${null} onLeave=${leave} />`)
  const press = (name: string) => fireEvent.click(view.getByRole('button', { name }))
  press('asks 2개 복습')
  const progress = within(view.container).getByRole<HTMLProgressElement>('progressbar', { name: '이번 복습' })
  expect(progress.max).toBe(2)
  press('답과 근거 보기')
  expect(view.getByText(/facts only/)).toBeTruthy()
  press('기억했습니다')
  expect(progress.value).toBe(1)
  fireEvent.click(view.getByRole('button', { name: '오답 복습 2', pressed: true }))
  expect(progress.value).toBe(1)
  expect(progress.max).toBe(2)
  press('답과 근거 보기')
  expect(view.getByText('Plans', { selector: 'dd' })).toBeTruthy()
  expect(view.getByText('Facts', { selector: 'dd' })).toBeTruthy()
  const updated = { ...data, review: data.review.map(card => ({ ...card, judgmentId: 'amended' })) }
  view.rerender(html`<${StudyFeedback} data=${updated} askId=${null} onLeave=${leave} />`)
  expect(progress.value).toBe(0)
  expect(view.container.querySelector('blockquote')).toBeNull()
  expect(view.getByRole('button', { name: '답과 근거 보기' })).toBeTruthy()
  press('모든 주제 복습')
  const all = within(view.container).getByRole<HTMLProgressElement>('progressbar', { name: '이번 복습' })
  expect(all.max).toBe(data.review.length)
  expect(view.queryByRole('button', { name: '모든 주제 복습' })).toBeNull()
})

it('opens the shared memory, task and exact artifact from the same explanation and retains their original quotes', () => {
  const snapshot = readStudyRows(rows, address)
  const original = snapshot.answers.find(a => a.askId === 's01-ask')
  if (!original) throw new Error('missing graded attempt')
  const fact = 'wf-design/@detail & rationale'
  const report = 'artifact-' + 'a'.repeat(32)
  const data = { ...snapshot, answers: [{ ...original, sources: [
    { kind: 'world_fact', source: '학습 규칙', pin: fact + '@' + 'a'.repeat(64), quote: '검토가 끝나야 채점한다.' },
    { kind: 'task', source: '최근 작업', pin: 'task-38@' + 'c'.repeat(64), quote: '검토 전까지 채점을 미뤘다.' },
    { kind: 'artifact', source: '구현 보고서', pin: report + '@7', quote: '목록을 다시 확인한다.' },
    { kind: 'repo_file', source: 'https://example.test', pin: 'b'.repeat(40) + ':docs/example.md', quote: '완료 기록' },
  ] }] }
  const leave = vi.fn()
  const view = render(html`<${StudyFeedback} data=${data} askId="s01-ask" onLeave=${leave} />`)
  const links = within(view.container).getAllByRole<HTMLAnchorElement>('link')
  expect(links).toHaveLength(3)
  const [memory, task, document] = links
  if (!memory || !task || !document) throw new Error('no source links')
  expect(readWorldMemoryLocation(resolveRoute(memory.hash))).toEqual({ kind: 'claim', id: fact })
  expect(resolveRoute(task.hash)).toMatchObject({ workspace: 'work', subroute: 'tasks', entityId: 'task-38' })
  expect(task.closest('figure')?.querySelector('blockquote')?.textContent).toBe('검토 전까지 채점을 미뤘다.')
  expect(resolveRoute(document.hash)).toMatchObject({
    workspace: 'knowledge', subroute: 'artifacts', entityId: report, query: { revision: '7' },
  })
  expect(view.getByText('검토가 끝나야 채점한다.')).toBeTruthy()
  memory.addEventListener('click', event => event.preventDefault())
  fireEvent.click(memory)
  expect(leave).toHaveBeenCalledTimes(1)
  fireEvent.click(view.getByRole('button', { name: '전체 기록' }))
  const search = view.getByRole('searchbox', { name: '풀이 검색' })
  fireEvent.input(search, { target: { value: '공유 기억' } })
  expect(view.getByText(original.prompt)).toBeTruthy()
  fireEvent.input(search, { target: { value: '목표' } })
  expect(view.queryByText(original.prompt)).toBeNull()
})
