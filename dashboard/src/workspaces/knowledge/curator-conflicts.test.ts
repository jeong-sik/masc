// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { graphqlOperation } from '../../test-support/graphql-request'
import { CuratorConflicts } from './curator-conflicts'

const present = (currentClaim: string) => ({ sourceState: 'PRESENT', currentClaim })
const entry = { id: 'c-1', text: 'The two branches give different opening times.',
  members: [present('Open at dawn'), present('Open at dusk')] }
function respond(status: string, conflicts: readonly unknown[] = []) {
  return Response.json({ data: { workspaceMemoryLedger: { status, conflicts } } })
}

let answer: () => Response | Promise<Response>
const calls: string[] = []
beforeEach(() => {
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  authSession.value = makeSignedInSession({ role: 'worker' })
  calls.length = 0
  answer = () => respond('AVAILABLE', [entry])
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
    const op = graphqlOperation(input, init)
    if (op !== 'CuratorConflictsQuery') return new Response('', { status: 404 })
    calls.push(op)
    return answer()
  }))
})

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
})

it('reads only on demand, distinguishes an absent ledger from an empty one, and replaces the last result', async () => {
  render(html`<${CuratorConflicts} />`)
  expect(calls).toEqual([])
  const button = screen.getByRole('button')
  fireEvent.click(button)
  await screen.findByText(entry.text)
  expect(calls).toHaveLength(1)
  expect(screen.getByRole('article').textContent).toContain(entry.id)
  answer = () => respond('MISSING')
  fireEvent.click(button)
  await screen.findByText('저장된 분류 기록이 없습니다.')
  expect(screen.queryByRole('article')).toBeNull()
  expect(screen.queryByText(/충돌 0건/)).toBeNull()
  answer = () => respond('AVAILABLE')
  fireEvent.click(button)
  await screen.findByText(/충돌 0건/)
  expect(screen.queryByText('저장된 분류 기록이 없습니다.')).toBeNull()
  expect(calls).toHaveLength(3)
})

it('refuses an unknown or unavailable result and lets the reader try again', async () => {
  render(html`<${CuratorConflicts} />`)
  const button = screen.getByRole('button')
  for (const failed of [
    () => Response.json({ errors: [{ message: 'ledger unavailable' }] }),
    () => respond('UNKNOWN'),
    () => respond('AVAILABLE', [entry, entry]),
    () => respond('AVAILABLE', [{ ...entry, members: [] }]),
    () => respond('AVAILABLE', [{ ...entry, members: [{ sourceState: 'ABSENT', currentClaim: 'stale' }] }]),
    () => respond('AVAILABLE', [{ ...entry, members: [{ sourceState: 'PRESENT', currentClaim: null }] }]),
  ]) {
    answer = failed
    fireEvent.click(button)
    await screen.findByRole('alert')
    expect(screen.queryByRole('article')).toBeNull()
    expect(screen.queryByText(/충돌 0건/)).toBeNull()
    answer = () => respond('AVAILABLE', [entry])
    fireEvent.click(button)
    await screen.findByText(entry.text)
    expect(screen.queryByRole('alert')).toBeNull()
  }
})

it('separates original classifications from the texts that can still be compared', async () => {
  answer = () => respond('AVAILABLE', [
    entry,
    { id: 'c-2', text: 'The same topic', members: [present('Open at dawn')] },
    { id: 'c-3', text: 'Some sources are missing', members: [
      { sourceState: 'ABSENT', currentClaim: null }, { sourceState: 'UNAVAILABLE', currentClaim: null },
    ] },
  ])
  render(html`<${CuratorConflicts} />`)
  fireEvent.click(screen.getByRole('button'))
  const filter = await screen.findByRole('combobox', { name: '확인 가능한 원문' })
  fireEvent.change(filter, { target: { value: 'compare' } })
  expect(screen.getAllByRole('article')).toHaveLength(1)
  fireEvent.click(screen.getByText('확인된 원문 2건 보기'))
  expect(screen.getAllByRole('listitem').map(el => el.textContent)).toEqual(['Open at dawn', 'Open at dusk'])
  fireEvent.change(filter, { target: { value: 'incomplete' } })
  expect(screen.queryByText(entry.text)).toBeNull()
  expect(screen.getAllByRole('article')).toHaveLength(2)
  expect(screen.getByText('저장소에 없는 원문 1건')).toBeTruthy()
  expect(screen.getByText('저장소를 읽지 못한 원문 1건')).toBeTruthy()
  expect(calls).toHaveLength(1)
})

it('withholds a previous session response and offers no read to a player', async () => {
  let finish!: (value: Response) => void
  answer = () => new Promise(resolve => { finish = resolve })
  const view = render(html`<${CuratorConflicts} />`)
  fireEvent.click(screen.getByRole('button'))
  await waitFor(() => expect(calls).toHaveLength(1))
  act(() => {
    authSession.value = makePlayerSession()
    bumpSessionEpoch()
  })
  view.rerender(html`<${CuratorConflicts} />`)
  await act(async () => finish(respond('AVAILABLE', [entry])))
  expect(screen.queryByRole('button')).toBeNull()
  act(() => { authSession.value = makeSignedInSession({ accountId: 'different' }); bumpSessionEpoch() })
  view.rerender(html`<${CuratorConflicts} />`)
  expect(screen.getByRole('button')).toBeTruthy()
  expect(screen.queryByText(entry.text)).toBeNull()
  expect(calls).toHaveLength(1)
})

it('keeps comparison choices across a reread and hides the old sources until access is confirmed', async () => {
  render(html`<${CuratorConflicts} />`)
  fireEvent.click(screen.getByRole('button'))
  const filter = await screen.findByRole('combobox', { name: '확인 가능한 원문' })
  fireEvent.change(filter, { target: { value: 'compare' } })
  const summary = screen.getByText('확인된 원문 2건 보기')
  fireEvent.click(summary)
  fireEvent(summary.closest('details')!, new Event('toggle'))
  let finish!: (value: Response) => void
  answer = () => new Promise(resolve => { finish = resolve })
  fireEvent.click(screen.getByRole('button', { name: '분류 다시 읽기' }))
  await screen.findByText('분류를 읽고 있습니다.')
  expect(screen.queryByText('Open at dawn')).toBeNull()
  await act(async () => finish(respond('AVAILABLE', [
    { ...entry, members: [present('Open at noon'), present('Open at dusk')] },
    { id: 'c-2', text: 'Another entry', members: [present('Open at noon')] },
  ])))
  expect((await screen.findByRole<HTMLSelectElement>('combobox')).value).toBe('compare')
  expect(screen.getAllByRole('article')).toHaveLength(1)
  expect(screen.getByText('Open at noon').closest('details')?.open).toBe(true)
  expect(screen.queryByText('Open at dawn')).toBeNull()
})

it('offers a 1-click filter reset on zero matches that restores rows and focus, and applies kn-pre-wrap to claim items', async () => {
  render(html`<${CuratorConflicts} />`)
  fireEvent.click(screen.getByRole('button'))
  const filter = await screen.findByRole<HTMLSelectElement>('combobox', { name: '확인 가능한 원문' })

  // Selecting 'incomplete' when only comparable entries exist shows empty notice + reset button
  fireEvent.change(filter, { target: { value: 'incomplete' } })
  expect(screen.getByText('조건에 맞는 분류가 없습니다.')).toBeTruthy()
  const resetBtn = screen.getByRole('button', { name: '모든 분류 보기' })
  fireEvent.click(resetBtn)
  expect(filter.value).toBe('all')
  expect(screen.getAllByRole('article')).toHaveLength(1)
  expect(document.activeElement).toBe(filter)

  // Expanded claim list items carry kn-pre-wrap (word-break: keep-all + overflow-wrap: anywhere)
  fireEvent.click(screen.getByText('확인된 원문 2건 보기'))
  const items = screen.getAllByRole('listitem')
  expect(items.length).toBeGreaterThan(0)
  for (const item of items) {
    expect(item.className).toContain('kn-pre-wrap')
  }
})
