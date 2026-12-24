import { cleanup, fireEvent, render, screen, within } from '@testing-library/react'
import { useState } from 'react'
import { afterEach, expect, it } from 'vitest'
import { html } from '../../lib/html'
import { buildModelIdentityIndex } from './addon-role-plan'
import { decodeEvidence, type Review, type Vote } from './addon-workshop-evidence'
import { ModelVotes } from './addon-workshop-votes'
import type { RuntimeReviewModelFamily } from './types'

afterEach(cleanup)

const catalogFamilies: readonly RuntimeReviewModelFamily[] = [
  { model_identity: 'gemini-4-neon', variant_model_ids: ['gemini-4-neon-low', 'gemini-4-neon-medium', 'gemini-4-neon-high', 'gemini-4-neon-xhigh'] },
  { model_identity: 'gemini-4-carbon', variant_model_ids: ['gemini-4-carbon-low', 'gemini-4-carbon-medium', 'gemini-4-carbon-high', 'gemini-4-carbon-xhigh'] },
  { model_identity: 'gemini-4-hydrogen', variant_model_ids: ['gemini-4-hydrogen-low', 'gemini-4-hydrogen-medium', 'gemini-4-hydrogen-high', 'gemini-4-hydrogen-xhigh'] },
  { model_identity: 'gemini-4-argon', variant_model_ids: ['gemini-4-argon-low', 'gemini-4-argon-medium', 'gemini-4-argon-high'] },
]
const catalogIdentities = buildModelIdentityIndex(catalogFamilies)

// Each reviewer checks both widths. A fallback connection for the second
// width is still the same reviewer, while another role is a separate vote.
const seats = [['reader', 'one'], ['reader', 'two'], ['editor', 'one']] as const
const votes = [390, 1280].flatMap(width => seats.map(([role, model]): Vote => ({
  role, width, plate: 'main', model, slot: model + (width === 390 ? '.first' : '.fallback'), verdict: 'accept', note: null,
})))

function round(id: string, keeper: Review['keeper'], overrides: Partial<Review> = {}): Review {
  const rows = overrides.votes ?? votes
  return { revision: id.repeat(64), stage: 'page', decision: 'accept', keeper, retries: 0, archived: false,
    votes: rows, required: rows.map(({ role, model, plate, width }) => ({ role, model, plate, width })), ...overrides }
}

function readPanels(panels: Review[]) {
  const pointer = { schema: 'masc.lane.workshop-checks.v1', revision: '0'.repeat(64), draft: false, models: true } as const
  return decodeEvidence({ ...pointer, run: 'one', phase: 'history', scan: null, panels,
    panels_unavailable: false, omitted: 0 }, 'one', pointer, catalogIdentities)
}

function History({ panels }: { panels: Review[] }) {
  const [revision, select] = useState<string | null>(null)
  const result = readPanels(panels)
  if (!result) throw new Error('Invalid workshop fixture')
  return html`<${ModelVotes} result=${result} selected=${revision} select=${select} identities=${catalogIdentities} />`
}

it.each(['design', 'storyboard'] as const)('keeps %s readings visible without inferring consensus from an absent order', stage => {
  const vote: Vote = { role: 'direction', model: 'first', slot: 'first.slot', plate: null, width: null, verdict: 'accept', note: 'Check A' }
  const plan = round('a', null, { stage, votes: [vote], required: undefined })
  render(html`<${History} panels=${[round('b', null), plan]} />`)
  const summary = screen.getByRole('group', { name: '검수 결과' })
  expect(summary.dataset.tone).toBe('muted')
  expect(summary.textContent).toContain('합의 미확인')
  expect(summary.textContent).not.toMatch(/전원 동의|모든 검사 항목에 동의|대기 0/)
  expect(screen.getByRole('option', { selected: true }).textContent).toContain('합의 미확인')
  expect(screen.getByText('Check A')).toBeTruthy()
})

it('leaves a missing vote unconfirmed while preserving pending and negative decisions', () => {
  const expected = round('a', null).required
  const partial = (decision: Review['decision']) => round('a', null, {
    decision, required: expected, votes: [{ ...votes[0]!, verdict: 'revise', note: 'Check B' }],
  })
  const view = render(html`<${History} panels=${[partial('pending')]} />`)
  const summary = () => screen.getByRole('group', { name: '검수 결과' }).textContent
  expect(summary()).toContain('판정 수집 중')
  expect(summary()).not.toMatch(/대기 0|검토 항목 1건/)
  expect(screen.getByText('Check B')).toBeTruthy()
  view.rerender(html`<${History} panels=${[partial('revise')]} />`)
  expect(summary()).toContain('수정 필요')
  expect(summary()).not.toContain('대기 0')
})

it.each([
  ['gemini-4-neon-high', 'gemini-4-neon-medium'],
  ['gemini-4-neon', 'GEMINI-4-NEON-XHIGH'],
  ['gemini-4-carbon', 'gemini-4-carbon-low'],
  ['gemini-4-carbon-high', 'gemini-4-carbon-xhigh'],
  ['gemini-4-hydrogen-high', 'gemini-4-hydrogen-xhigh'],
  ['gemini-4-argon', 'gemini-4-argon-high'],
])('counts %s and %s once per target while preserving exact roster IDs', (model, alias) => {
  const distinct = votes.filter(v => v.model === 'one').map(v => ({ ...v, model }))
  const duplicates = distinct.filter(v => v.role === 'reader').map(v => ({ ...v, model: alias, slot: 'another' }))
  const original = round('a', 'accept', { votes: distinct })
  expect(readPanels([original])).toBeTruthy()
  expect(readPanels([round('a', 'accept', { votes: [...distinct, ...duplicates] })])).toBeNull()
  const changed = distinct.map(v => v.role === 'reader' ? { ...v, model: alias } : v)
  expect(readPanels([{ ...original, votes: changed }])).toBeNull()
})

it.each([
  ['accept', '승인', 'ok'], [null, '최종 판정 미확인', 'muted'], ['revise', '수정 요청', 'warn'],
] as const)('keeps the independent verdict (%s) authoritative after unanimous model votes', (keeper, verdict, accent) => {
  render(html`<${History} panels=${[round('a', 'revise'), round('b', keeper)]} />`)
  const picker = screen.getByRole('combobox')
  function checkSelected(label: string, color: string) {
    const current = screen.getByRole('group', { name: '검수 결과' })
    expect(current.dataset.tone).toBe(color)
    expect(within(current).getByText(label)).toBeTruthy()
    expect(within(current).getByText('모델 전원 동의')).toBeTruthy()
    const option = within(picker).getByRole('option', { selected: true })
    expect(option.textContent).toContain(label)
    expect(option.textContent).toContain('모델 전원 동의')
  }
  checkSelected(verdict, accent)
  fireEvent.change(picker, { target: { value: '1' } })
  checkSelected('수정 요청', 'warn')
})

it('does not count a connection as two distinct reviewers in the same role', () => {
  const claimed = votes.map(v => v.role === 'reader' && v.model === 'two' && v.width === 1280
    ? { ...v, slot: 'one.first' } : v)
  expect(readPanels([round('a', 'accept', { votes: claimed })])).toBeNull()
  const nameless = votes.map(v => v.role === 'reader' && v.model === 'two'
    ? { ...v, model: null, slot: v.width === 390 ? 'one.first' : 'one.fallback' } : v)
  expect(readPanels([round('a', 'accept', { votes: nameless })])).toBeNull()
  const withoutName = votes.map(v => v.role === 'reader' && v.model === 'two' ? { ...v, model: null } : v)
  expect(readPanels([round('a', 'accept', { votes: withoutName })])).toBeNull()
  const separate = votes.map(v => v.role === 'editor' ? { ...v, model: 'other' } : v)
  expect(readPanels([round('a', 'accept', { votes: separate })])).toBeTruthy()
})

it('groups both screen widths and fallback slots by role and model, keeping the two roles independent', () => {
  render(html`<${History} panels=${[round('a', 'accept')]} />`)
  const list = screen.getByRole('list', { name: '역할별 모델 응답' })
  for (const name of ['그림 판독 · one', '그림 판독 · two', '사실 대조 · one']) {
    const group = within(list).getByRole('listitem', { name })
    const ballots = within(within(group).getByRole('list'))
    expect(ballots.getByText(/390px/)).toBeTruthy()
    expect(ballots.getByText(/1280px/)).toBeTruthy()
  }
})

it('distinguishes team dissent from a unanimous model round that needs an independent verdict', () => {
  const dissent = round('a', null, { decision: 'revise',
    votes: votes.map(v => v.model === 'two' && v.width === 390 ? { ...v, verdict: 'partial' } : v) })
  render(html`<${History} panels=${[dissent]} />`)
  const current = screen.getByRole('group', { name: '검수 결과' })
  expect(current.dataset.tone).toBe('warn')
  expect(within(current).getByText('수정 필요')).toBeTruthy()
  expect(current.textContent).not.toMatch(/독립 검수자|최종 판정|전원 동의/)
})

it('distinguishes a missing scene from agreement and never requests a final Keeper verdict for a design round', () => {
  const plan = round('a', null, { stage: 'design', votes: [
    { role: 'direction', model: 'first', slot: 'first.slot', plate: null, width: null, verdict: 'accept', note: null },
  ] })
  const review = round('b', 'missing', { decision: 'cross_check',
    votes: votes.filter(v => v.model === 'one').map(v =>
      v.role === 'reader' && v.width === 390 ? { ...v, verdict: 'partial' } : v) })
  render(html`<${History} panels=${[plan, review]} />`)
  const summary = () => screen.getByRole('group', { name: '검수 결과' })
  expect(summary().dataset.tone).toBe('warn')
  expect(within(summary()).getByText('추가 장면 필요')).toBeTruthy()
  expect(within(summary()).queryByText('모델 전원 동의')).toBeNull()
  fireEvent.change(screen.getByRole('combobox'), { target: { value: '1' } })
  expect(summary().textContent).toContain('자료와 근거')
  expect(summary().textContent).not.toMatch(/독립 검수자|최종 판정|추가 장면 필요/)
})
