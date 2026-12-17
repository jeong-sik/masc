import { act, cleanup, fireEvent, waitFor, within } from '@testing-library/react'
import type { ReactNode } from 'react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests } from '../../core/auth'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { makeSignedInSession } from '../../test-support/auth-session'
import { parseGateGraphqlRequest } from '../../test-support/gate-graphql'
import { renderInShell } from '../../test-support/relay-shell'
import {
  gqlTaskHistoryFirstRead,
  gqlTaskHistoryNextRead,
  gqlTaskHistoryPage,
  gqlTaskHistoryProblem,
  shownTaskHistory,
  taskHistoryDisclosure,
  toggleTaskHistory,
} from '../../test-support/task-history'
import { TaskHistorySection } from './task-history-section'

// The way through the tab (open, next page, changed ledger, another Task) is
// in work.test.ts. Here are the answers that stop a read, and reads that fail.

const TASK = 'task-7'
const REREAD = '처음부터 다시 읽기'
const MORE = '이전 이력 더 불러오기'
const NO_HISTORY = '기록된 이력이 없습니다.'

const step = (n: number) => ({ offset: n * 100, event: { kind: `step-${n}` } })
const firstPage = (history: object) => Response.json(gqlTaskHistoryFirstRead(TASK, history))
const nextPage = (history: object) => Response.json(gqlTaskHistoryNextRead(TASK, history))
const unavailable = () => Response.json({ error: 'ledger store offline' }, { status: 503 })
const invalidEvent = () => gqlTaskHistoryProblem({ __typename: 'TaskHistoryInvalidEvent', file: 'events/2026-12/15.jsonl', offset: 4096 })
/** An answer held back until the test gives it. */
function heldAnswer() {
  let give!: (response: Response) => void
  const answer = new Promise<Response>((resolve) => { give = resolve })
  return { answer, give }
}
/** Gives a held answer and waits a few turns of the event loop: long enough for an answer that is still asked for to reach the screen. */
async function giveLate(held: { readonly give: (response: Response) => void }, response: Response): Promise<void> {
  await act(async () => {
    held.give(response)
    for (let turn = 0; turn < 6; turn++) await new Promise((resolve) => setTimeout(resolve, 0))
  })
}

/** Draws the section; each read takes the next of `answers`, and a read past the last one fails the test. */
function drawSection(answers: readonly (Response | Promise<Response>)[]) {
  const left = [...answers]
  const reads: string[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    reads.push(parseGateGraphqlRequest(input, init)?.op ?? String(input))
    const answer = left.shift()
    if (answer === undefined) throw new Error(`no answer left for read ${reads.length}`)
    return answer
  }))
  let draws = 0
  const section = (): ReactNode => html`<${TaskHistorySection} key=${draws++} taskId=${TASK} />`
  const { container } = renderInShell(section())
  const disclosure = () => taskHistoryDisclosure(container)
  return {
    container,
    reads,
    /** Draws the section again under a new key, as a Task change does: the drawn one is left. */
    redraw: () => { renderInShell(section(), { container }) },
    summary: () => disclosure().querySelector('summary')!.textContent ?? '',
    alerts: () => within(disclosure()).queryAllByRole('alert').map((alert) => alert.textContent ?? ''),
    says: (text: string) => within(disclosure()).queryByText(text) !== null,
    /** The first button of that name: the one above the events, when a notice repeats it. */
    button: (name: string) => within(disclosure()).getAllByRole<HTMLButtonElement>('button', { name })[0]!,
  }
}
type DrawnSection = ReturnType<typeof drawSection>

describe('Task history section', () => {
  beforeEach(() => {
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    authSession.value = makeSignedInSession()
  })

  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    resetAuthStateForTests()
  })

  it.each([
    [{ __typename: 'TaskHistoryInvalidEvent', file: 'events/2026-12/15.jsonl', offset: 4096 }, ['events/2026-12/15.jsonl', '4096']],
    [{ __typename: 'TaskHistoryInvalidLayout', entry: 'activity-events/notes' }, ['activity-events/notes']],
    [{ __typename: 'TaskHistoryUnavailable' }, []],
    // A problem a newer server names is shown under that name.
    [{ __typename: 'TaskHistoryFromANewerServer' }, ['TaskHistoryFromANewerServer']],
  ])('tells ledgers it cannot read apart from an empty history: %o', async (problem, named) => {
    const section = drawSection([firstPage(gqlTaskHistoryProblem(problem))])
    toggleTaskHistory(section.container)
    await waitFor(() => expect(section.alerts()).toHaveLength(1))
    for (const part of named) expect(section.alerts()[0]).toContain(part)
    expect(section.says(NO_HISTORY)).toBe(false)
    expect(section.summary()).not.toMatch(/\d/)
  })

  it('counts an empty history as none', async () => {
    const section = drawSection([firstPage(gqlTaskHistoryPage([]))])
    toggleTaskHistory(section.container)
    await waitFor(() => expect(section.says(NO_HISTORY)).toBe(true))
    expect(section.summary()).toMatch(/\b0/)
    expect(section.alerts()).toEqual([])
  })

  it.each([
    [{ __typename: 'TaskInspectionNotObserved' }, '이 Task'],
    [{ __typename: 'TaskInspectionInvalidRequest', detail: 'task_id is required' }, 'task_id is required'],
  ])('says why the server has no Task instead of showing it without a history: %o', async (taskInspection, said) => {
    const section = drawSection([Response.json({ data: { taskInspection } })])
    toggleTaskHistory(section.container)
    await waitFor(() => expect(within(taskHistoryDisclosure(section.container)).getByRole('status').textContent).toContain(said))
    expect(section.says(NO_HISTORY)).toBe(false)
    expect(section.summary()).not.toMatch(/\d/)
  })

  it('reads again when it is reopened after a first read that failed, and not after one that answered', async () => {
    const section = drawSection([unavailable(), firstPage(gqlTaskHistoryPage([step(1)]))])
    toggleTaskHistory(section.container)
    await waitFor(() => expect(section.alerts()).toHaveLength(1))

    toggleTaskHistory(section.container)
    toggleTaskHistory(section.container)
    await waitFor(() => expect(shownTaskHistory(section.container)).toEqual(['step-1']))
    expect(section.alerts()).toEqual([])

    toggleTaskHistory(section.container)
    toggleTaskHistory(section.container)
    expect(section.reads).toHaveLength(2)
  })

  it('keeps the loaded events when a further page or a reread fails', async () => {
    const section = drawSection([
      firstPage(gqlTaskHistoryPage([step(3), step(2)], { hasNextPage: true })),
      unavailable(),
      nextPage(gqlTaskHistoryPage([step(1)])),
      unavailable(),
    ])
    toggleTaskHistory(section.container)
    await waitFor(() => expect(shownTaskHistory(section.container)).toEqual(['step-3', 'step-2']))

    fireEvent.click(section.button(MORE))
    await waitFor(() => expect(section.alerts()).toHaveLength(1))
    expect(shownTaskHistory(section.container)).toEqual(['step-3', 'step-2'])

    fireEvent.click(section.button(MORE))
    await waitFor(() => expect(shownTaskHistory(section.container)).toEqual(['step-3', 'step-2', 'step-1']))
    expect(section.alerts()).toEqual([])

    fireEvent.click(section.button(REREAD))
    await waitFor(() => expect(section.alerts()).toHaveLength(1))
    expect(shownTaskHistory(section.container)).toEqual(['step-3', 'step-2', 'step-1'])
  })

  // One read is out at a time: "더 불러오기" waits while a read is out, and a
  // reread cancels the read it replaces. A further page that answered after
  // a reread would put its problem on the new list, though Relay leaves its
  // events out: they do not follow the new list's last cursor.
  it('starts over while a further page is out, and the page it cancelled does not land', async () => {
    const more = heldAnswer()
    const reread = heldAnswer()
    const section = drawSection([
      firstPage(gqlTaskHistoryPage([step(3)], { hasNextPage: true })),
      more.answer,
      reread.answer,
    ])
    toggleTaskHistory(section.container)
    await waitFor(() => expect(shownTaskHistory(section.container)).toEqual(['step-3']))

    fireEvent.click(section.button(MORE))
    await waitFor(() => expect(section.reads).toHaveLength(2))
    fireEvent.click(section.button(REREAD))
    await waitFor(() => expect(section.reads).toHaveLength(3))
    expect(section.button(MORE).disabled).toBe(true)
    expect(shownTaskHistory(section.container)).toEqual(['step-3'])

    await act(async () => { reread.give(firstPage(gqlTaskHistoryPage([step(4)], { hasNextPage: true }))) })
    await waitFor(() => expect(shownTaskHistory(section.container)).toEqual(['step-4']))
    await giveLate(more, nextPage(invalidEvent()))
    expect(shownTaskHistory(section.container)).toEqual(['step-4'])
    expect(section.alerts()).toEqual([])
    expect(section.button(MORE).disabled).toBe(false)
  })

  // Relay shares a request that is out with a new one that asks the same. A
  // first read that is not cancelled when the section starts over, or when it
  // is left, would keep the new read waiting on a request that does not answer.
  it.each<[string, (section: DrawnSection) => void]>([
    ['read again from the start', (section) => fireEvent.click(section.button(REREAD))],
    ['left and opened again', (section) => {
      section.redraw()
      toggleTaskHistory(section.container)
    }],
  ])('asks the server again when a first read that does not answer is %s', async (_, startOver) => {
    const section = drawSection([new Promise<Response>(() => {}), firstPage(gqlTaskHistoryPage([step(1)]))])
    toggleTaskHistory(section.container)
    await waitFor(() => expect(section.reads).toHaveLength(1))

    startOver(section)
    await waitFor(() => expect(shownTaskHistory(section.container)).toEqual(['step-1']))
    expect(section.reads).toEqual(['TaskHistorySectionQuery', 'TaskHistorySectionQuery'])
  })

  // A Task change leaves the section through its key, and leaving cancels
  // the read that is out. The page asked for before would otherwise answer
  // into the list the section read after it came back.
  it('drops a page asked for before the section was left', async () => {
    const left = heldAnswer()
    const section = drawSection([
      firstPage(gqlTaskHistoryPage([step(9)], { hasNextPage: true })),
      nextPage(gqlTaskHistoryPage([step(8)], { hasNextPage: true })),
      left.answer,
      firstPage(gqlTaskHistoryPage([step(10), step(9)], { hasNextPage: true })),
    ])
    toggleTaskHistory(section.container)
    await waitFor(() => expect(shownTaskHistory(section.container)).toEqual(['step-9']))
    fireEvent.click(section.button(MORE))
    await waitFor(() => expect(shownTaskHistory(section.container)).toEqual(['step-9', 'step-8']))
    fireEvent.click(section.button(MORE))
    await waitFor(() => expect(section.reads).toHaveLength(3))

    section.redraw()
    toggleTaskHistory(section.container)
    await waitFor(() => expect(shownTaskHistory(section.container)).toEqual(['step-10', 'step-9']))
    await giveLate(left, nextPage(invalidEvent()))
    expect(shownTaskHistory(section.container)).toEqual(['step-10', 'step-9'])
    expect(section.alerts()).toEqual([])
  })
})
