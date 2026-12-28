// @vitest-environment jsdom
import { cleanup, fireEvent, render, waitFor, within } from '@testing-library/react'
import { afterEach, expect, it, vi } from 'vitest'
import { html } from '../../lib/html'
import { StudyFeedback } from './study-feedback'
import { readStudyRows } from './study-results'
import { address, rows } from './study.test-fixture'

afterEach(cleanup)

it('searches the original citation and practices a current miss without another request', async () => {
  const data = readStudyRows(rows, address)
  const request = vi.spyOn(globalThis, 'fetch')
  try {
    const view = render(html`<${StudyFeedback} data=${data} askId=${null} onLeave=${vi.fn()} />`)
    const search = view.getByRole('searchbox', { name: '풀이 검색' })
    const answers = () => view.container.querySelectorAll('details[data-verdict]')
    const input = (text: string) => fireEvent.input(search, { target: { value: text } })
    const choose = (name: string) => fireEvent.click(view.getByRole('button', { name }))
    expect(answers()).toHaveLength(data.answers.length)
    expect(view.container.querySelector('blockquote')).toBeNull()
    input('P-2')
    await waitFor(() => expect(answers()).toHaveLength(1))
    expect(answers()[0]?.getAttribute('data-verdict')).toBe('correct')
    choose('복습할 문제')
    expect(answers()).toHaveLength(0)
    choose('조건 지우기')
    await waitFor(() => expect(answers()).toHaveLength(data.answers.length))
    choose('복습할 문제')
    input('KEEPERS')
    await waitFor(() => expect(answers()).toHaveLength(1))
    const entry = answers()[0]
    const summary = entry?.querySelector('summary')
    if (!(entry instanceof HTMLElement) || !summary) throw new Error('no matched answer')
    expect(entry.dataset.verdict).toBe('skipped')
    fireEvent.click(summary)
    fireEvent.click(await within(entry).findByRole('button', { name: '이 문제부터 복습' }))
    expect(view.container.querySelector('blockquote')).toBeNull()
    choose('답과 근거 보기')
    expect(view.getByText('지난 답').nextElementSibling?.textContent).toBe('건너뜀')
    expect(view.container.querySelector('blockquote')).toBeTruthy()
    expect(request).not.toHaveBeenCalled()
  } finally {
    request.mockRestore()
  }
})

it('keeps the verdict filter while a delayed grade settles and never changes stored totals', () => {
  const data = readStudyRows(rows, address)
  const answer = data.answers[0]
  if (!answer) throw new Error('no graded answer')
  const pending = { ...answer, verdict: 'awaiting_judgment' as const }
  const panel = (item: typeof answer) => html`<${StudyFeedback}
    data=${{ ...data, answers: [item, ...data.answers.slice(1)] }} askId=${null} onLeave=${vi.fn()} />`
  const view = render(panel(pending))
  const score = () => view.getByText('누적 정답').nextElementSibling?.textContent
  const before = score()
  fireEvent.click(view.getByRole('button', { name: '채점 대기' }))
  expect(view.container.querySelectorAll('details[data-verdict]')).toHaveLength(1)
  view.rerender(panel(answer))
  expect(view.getByRole('button', { name: '채점 대기', pressed: true })).toBeTruthy()
  expect(view.container.querySelector('details[data-verdict]')).toBeNull()
  expect(score()).toBe(before)
  fireEvent.click(view.getByRole('button', { name: '모두' }))
  expect(view.container.querySelectorAll('details[data-verdict]')).toHaveLength(data.answers.length)
})
