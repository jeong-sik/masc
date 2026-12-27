// The studio answers in pages. When a later one cannot be read, the screen says so, and reads again when asked.

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designAskLink, designDraftLink, designQuestionLink, designStoryLink } from '../../routes/paths'
import { resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, sha256, type Between, type KeptDesign, type KeptFile } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import type { Shot } from './design-answers'
import { DesignBoard } from './design-board'

const originalFetch = globalThis.fetch
const shot = (n: number): readonly Shot[] =>
  [{ frame: '390', width: 390, height: 900, picture: String(n).repeat(64), glance: String(n).repeat(64) }]
const asked = aRound('slow-bread', 1, { 1: shot(1), 2: shot(2) }, [2, 1])

let board: string
let count = 0
let bread: KeptDesign
let between: Between

beforeEach(() => {
  // The board stays open while the page is. Each test has a studio of its own.
  board = `pages-${count += 1}`
  between = () => undefined
  bread = {
    design: 'slow-bread', brief: '동네 빵집', owner: 'bakery', frames: ['390'],
    drafts: [aDraft(2, shot(2), { from: 1 }), aDraft(1, shot(1))], rounds: [asked],
  }
})

afterEach(() => {
  cleanup()
  localStorage.clear()
  vi.restoreAllMocks()
  resourceCache.clearAll()
  resetRouterForTests()
  resetAuthStateForTests()
  globalThis.fetch = originalFetch
})

/** Of these answers only the first page arrives, and it has nothing but this. */
function loseAllBut(kind: 'board' | 'design', page: object): void {
  between = (_, body) => {
    const action = (body.arguments as { readonly action?: { readonly kind: string; readonly offset?: number } } | undefined)?.action
    if (action?.kind !== kind) return undefined
    return action.offset === undefined
      ? Promise.resolve(Response.json({ status: 'confirmed', result: { ...page, next_offset: 1 } }))
      : Promise.reject(new TypeError('Failed to fetch'))
  }
}
const lastDraft = () => ({ ...bread, lang: 'ko', readers: [], drafts: bread.drafts.slice(0, 1), rounds: [], pins: [], releases: [] })

function openAt(link: string, design: KeptDesign = bread, files = new Map<string, KeptFile>()) {
  const studio = designStudio({ designs: [design], files, installation: board, between: (path, body) => between(path, body) })
  globalThis.fetch = vi.fn(async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input)
    return isLaneAddonsRelayUrl(url) ? Response.json(studio.addons()) : await studio.fetch(url, init) ?? Response.json({})
  }) as typeof fetch
  authSession.value = makeSignedInSession()
  resetRouterForTests(link)
  return render(html`<${RoutedScreen} screen=${DesignBoard} installationId=${board} />`)
}
/** Says why, and offers another try. That one gets everything. */
async function readAgain(): Promise<void> {
  expect((await screen.findByRole('alert')).textContent).toContain('이어지지 않았습니다')
  between = () => undefined
  fireEvent.click(screen.getByRole('button', { name: '다시 읽기' }))
}

it('shows the drafts that were read beside the reason why the others are missing', async () => {
  loseAllBut('design', lastDraft())
  openAt(designStoryLink(board, 'slow-bread'))
  await screen.findByRole('heading', { name: '시안 2' })
  await readAgain()

  await screen.findByRole('heading', { name: '시안 1' })
  expect(screen.queryByRole('alert')).toBeNull()
})

it('keeps a late difference out of a different pair of drafts', async () => {
  const rendered = (n: number) => shot(n).map(frame => ({ ...frame, render: String(n + 3).repeat(64) }))
  const design: KeptDesign = {
    ...bread,
    drafts: [aDraft(3, rendered(3)), aDraft(2, rendered(2), { from: 1 }), aDraft(1, rendered(1))],
  }
  let finishOld: ((response: Response) => void) | undefined
  let selected: unknown
  between = (_, body) => {
    const action = (body.arguments as { action?: { kind: string; before?: { draft: number } } } | undefined)?.action
    if (action?.kind !== 'compare') return undefined
    if (action.before?.draft === 1) return new Promise<Response>(resolve => { finishOld = resolve })
    selected = action
    return Promise.resolve(Response.json({ status: 'confirmed', result: { changes: ['현재 비교 결과'], same: [] } }))
  }
  openAt(designDraftLink(board, 'slow-bread', 2), design)
  fireEvent.click(await screen.findByRole('button', { name: '자세히' }))
  await waitFor(() => expect(finishOld).toBeDefined())
  fireEvent.change(screen.getByRole('combobox', { name: '비교할 버전' }), { target: { value: '3' } })
  fireEvent.click(await screen.findByRole('button', { name: '자세히' }))
  await act(async () => finishOld?.(Response.json({
    status: 'confirmed', result: { asked: ['이전 비교 결과'], followed: [], unasked: [], same: [] },
  })))
  await screen.findByText('현재 비교 결과')
  expect(screen.queryByText('이전 비교 결과')).toBeNull()
  expect(selected).toMatchObject({
    frame: '390', before: { draft: 3, render: '6'.repeat(64) }, after: { draft: 2, render: '5'.repeat(64) },
  })
})

it('distinguishes case outcomes for the selected frame', async () => {
  const bytes = new Uint8Array([0x89, 0x50, 0x4e, 0x47])
  const picture = await sha256(bytes)
  const design: KeptDesign = {
    ...bread,
    drafts: [aDraft(2, [{ frame: '390', width: 390, height: 900, picture, glance: picture, render: '5'.repeat(64) }])],
    rounds: [],
  }
  const received: unknown[] = []
  between = (_, body) => {
    const action = (body.arguments as { action?: { kind: string; case?: { state: string } } } | undefined)?.action
    if (action?.kind !== 'check_case') return undefined
    received.push(action)
    const state = action.case?.state
    const result = state === 'hover' ? { kind: 'measured', lines: ['마우스를 올렸습니다.'], picture }
      : state === 'focus' ? { kind: 'missing', lines: ['포커스를 받을 요소가 없습니다.'] }
      : { kind: 'failed', lines: ['이 검사를 완료하지 못했습니다.'] }
    return Promise.resolve(Response.json({ status: 'confirmed', result }))
  }
  openAt(designDraftLink(board, 'slow-bread', 2), design, new Map([[picture, { type: 'image/png', bytes }]]))
  fireEvent.click(await screen.findByRole('button', { name: '자세히' }))
  fireEvent.click(screen.getByRole('button', { name: '마우스 올림' }))
  await screen.findByText('검사 완료')
  await screen.findByRole('img', { name: '마우스 올림' })
  fireEvent.click(screen.getByRole('button', { name: '포커스' }))
  await screen.findByText('검사 결과 없음')
  fireEvent.click(screen.getByRole('button', { name: '누름' }))
  await screen.findByText('검사 실패')
  expect(received).toHaveLength(3)
  expect(received[0]).toMatchObject({ design: 'slow-bread', frame: '390', side: { draft: 2, render: '5'.repeat(64) } })
})

it('keeps a late case result out of a different frame', async () => {
  const picture = '2'.repeat(64)
  const design: KeptDesign = {
    ...bread,
    drafts: [aDraft(2, [
      { frame: '390', width: 390, height: 900, picture, glance: picture, render: '5'.repeat(64) },
      { frame: '1440', width: 1440, height: 900, picture, glance: picture, render: '6'.repeat(64) },
    ])], rounds: [],
  }
  let finishOld: ((response: Response) => void) | undefined
  between = (_, body) => {
    const action = (body.arguments as { action?: { kind: string; frame?: string } } | undefined)?.action
    if (action?.kind !== 'check_case') return undefined
    if (action.frame === '390') return new Promise<Response>(resolve => { finishOld = resolve })
    return Promise.resolve(Response.json({
      status: 'confirmed', result: { kind: 'missing', lines: ['현재 화면에는 포커스를 받을 요소가 없습니다.'] },
    }))
  }
  openAt(designDraftLink(board, 'slow-bread', 2), design)
  fireEvent.click(await screen.findByRole('button', { name: '자세히' }))
  fireEvent.click(screen.getByRole('button', { name: '포커스' }))
  await waitFor(() => expect(finishOld).toBeDefined())
  fireEvent.click(screen.getByRole('button', { name: '넓은 화면 1440' }))
  fireEvent.click(screen.getByRole('button', { name: '포커스' }))
  await act(async () => finishOld?.(Response.json({
    status: 'confirmed', result: { kind: 'measured', lines: ['이전 화면의 검사 결과'], picture },
  })))
  await screen.findByText('현재 화면에는 포커스를 받을 요소가 없습니다.')
  expect(screen.queryByText('이전 화면의 검사 결과')).toBeNull()
})

it('finds a question on a later page of the design', async () => {
  bread.rounds = [{ ...asked, withdrawn: '둘 다 다시 그리겠습니다' }]
  loseAllBut('design', lastDraft())
  openAt(designQuestionLink(board, asked))
  await readAgain()

  await screen.findByText('둘 다 다시 그리겠습니다')
})

it('finds a question that a link names by its id on a later page of what waits', async () => {
  loseAllBut('board', { waiting: [], cards: {}, designs: [] })
  openAt(designAskLink(board, asked.ask))
  await readAgain()

  await screen.findByRole('button', { name: '1번, 이것' })
})
