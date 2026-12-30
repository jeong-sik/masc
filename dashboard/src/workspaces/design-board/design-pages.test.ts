// The studio answers in pages. When a later one cannot be read, the screen says so, and reads again when asked.

import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, onTestFinished, vi } from 'vitest'
import { authSession, resetAuthStateForTests, resourceCache } from '../../core'
import { html } from '../../lib/html'
import { designAskLink, designBoardPath, designDraftLink, designQuestionLink, designStoryLink } from '../../routes/paths'
import { navigate, resetRouterForTests } from '../../routes/router'
import { makeSignedInSession } from '../../test-support/auth-session'
import { aDraft, aRound, designStudio, sha256, type Between, type KeptDesign, type KeptFile } from '../../test-support/design-worker'
import { isLaneAddonsRelayUrl } from '../../test-support/lane-addons-graphql'
import { RoutedScreen } from '../../test-support/routed-screen'
import type { Shot } from './design-answers'
import { DesignBoard } from './design-board'
import { FLOW_FORMAT, type FlowFile } from './design-flow'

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

it('opens the handbook from the table and comes back to it', async () => {
  const follow = (link: HTMLElement) => { act(() => { navigate(link.getAttribute('href')!.slice(1)) }) }
  openAt(designBoardPath(board))
  follow(await screen.findByRole('link', { name: '쓰는 법' }))
  const back = await screen.findByRole('link', { name: '볼 것으로 돌아가기' })
  // As plain text: DOMPurify fails its smoke test under happy-dom. A walk through the real board looks at the page.
  expect(document.querySelector('.db-guide')?.textContent).toBeTruthy()
  expect(screen.queryByText(asked.question)).toBeNull()
  follow(back)
  await screen.findByText(asked.question)
})

it('loads only the visible round and drops hidden requests when a search replaces the cards', async () => {
  const cards = new Set<Element>()
  let notify: (entries: readonly { target: Element; isIntersecting: boolean }[]) => void
  vi.stubGlobal('IntersectionObserver', class {
    constructor(tell: typeof notify) { notify = tell }
    observe(card: Element) { cards.add(card) }
    unobserve(card: Element) { cards.delete(card) }
    disconnect() { cards.clear() }
  })
  onTestFinished(() => { vi.unstubAllGlobals() })
  const reads: string[][] = []
  let respond: (answer: Response) => void
  between = (_, body) => {
    const action = (body.arguments as { action?: { kind: string; of: readonly { sha: string }[] } } | undefined)?.action
    if (action?.kind !== 'pictures') return undefined
    reads.push(action.of.map(({ sha }) => sha))
    return new Promise<Response>(resolve => { respond = resolve })
  }
  const drafts = [1, 2, 3, 4, 5]
  const crowded: KeptDesign = {
    ...bread, drafts: [6, 5, 4, 3, 2, 1].map(n => aDraft(n, shot(n))),
    rounds: [aRound('slow-bread', 1, Object.fromEntries(drafts.map(n => [n, shot(n)])), drafts)],
  }
  openAt(designBoardPath(board), crowded)
  // The question has five pictures, and the card of the design has that of the newest draft.
  await waitFor(() => expect(cards.size).toBe(6))
  expect(reads).toEqual([])
  act(() => notify([...cards].map(target => ({ target, isIntersecting: true }))))
  await waitFor(() => expect(reads).not.toEqual([]))
  fireEvent.change(screen.getByRole('searchbox'), { target: { value: '없는 디자인' } })
  await waitFor(() => expect(cards.size).toBe(0))
  const sent = [...reads]
  // The answer has room for one of those that it was asked for.
  const pictures = [{ sha: sent.at(-1)?.[0], say: '그런 그림이 없습니다.' }]
  await act(async () => respond(Response.json({ status: 'confirmed', result: { pictures } })))
  // The cards are back, and say what became of it. Nobody has come near to them yet.
  fireEvent.change(screen.getByRole('searchbox'), { target: { value: '' } })
  await screen.findAllByText('그런 그림이 없습니다.')
  expect(reads).toEqual(sent)
})

it('fetches the selected draft first and leaves other screen sizes until chosen', async () => {
  const frames = (phone: number, desktop: number) => [
    ...shot(phone), { ...shot(desktop)[0]!, width: 1440, frame: '1440' },
  ]
  const design: KeptDesign = { ...bread, frames: ['390', '1440'], rounds: [],
    drafts: [
      aDraft(2, frames(2, 4), { from: 1, page: 'b'.repeat(64) }),
      aDraft(1, frames(1, 3), { page: 'a'.repeat(64) }),
    ],
  }
  const reads: unknown[] = []
  between = (_, body) => {
    const action = (body.arguments as { action?: { kind: string; of?: readonly { sha: string }[]; draft?: number } } | undefined)?.action
    if (action?.kind === 'pictures') reads.push(...action.of!.map(({ sha }) => sha))
    if (action?.kind === 'page') reads.push(action.draft)
    return undefined
  }
  openAt(designDraftLink(board, bread.design, 2, { frame: '390' }), design)
  const phone = ['2'.repeat(64), '1'.repeat(64), 2, 1]
  await waitFor(() => expect(reads).toEqual(phone))
  fireEvent.click(screen.getByRole('button', { name: '넓은 화면 1440' }))
  await waitFor(() => expect(reads).toEqual([...phone, '4'.repeat(64), '3'.repeat(64)]))
})

it('retries a partial draft list before opening a flow that links to a later page', async () => {
  // Happy DOM creates a new document for each srcdoc without a FontFaceSet.
  // The fixture has no web fonts. Resolve it before the frame's load handler.
  const loaded = (event: Event) => {
    const doc = event.target instanceof HTMLIFrameElement && event.target.contentDocument
    if (doc && !('fonts' in doc)) Object.defineProperty(doc, 'fonts', { value: { ready: Promise.resolve() } })
  }
  document.addEventListener('load', loaded, true)
  onTestFinished(() => document.removeEventListener('load', loaded, true))
  const bytes = new TextEncoder().encode('<button id="loaf">식빵</button>')
  const page = await sha256(bytes)
  bread.drafts = [aDraft(2, shot(2), { page }), aDraft(1, shot(1), { page })]
  loseAllBut('design', lastDraft())
  openAt(designDraftLink(board, bread.design, 2), bread, new Map([[page, { type: 'text/html', bytes }]]))
  fireEvent.click(await screen.findByRole('button', { name: '동작 보기' }))
  expect(screen.queryByRole('region', { name: '시안 동작' })).toBeNull()
  fireEvent.click(await screen.findByRole('button', { name: '시안으로' }))
  fireEvent.click(await screen.findByRole('button', { name: '동작 보기' }))
  await readAgain()

  const data: FlowFile = {
    revision: 0,
    flow: {
      format: FLOW_FORMAT, design: bread.design, draft: 2, frame: '390', name: '식빵 고르기',
      steps: [{ kind: 'go', target: { kind: 'id', id: 'loaf' }, label: '식빵', to: 1, motion: 'cut' }],
    },
  }
  const file = new File([JSON.stringify(data)], 'bread.json', { type: 'application/json' })
  fireEvent.change(await screen.findByLabelText('동작 JSON 파일'), { target: { files: [file] } })
  await screen.findByDisplayValue(data.flow.name)
  await waitFor(() => expect(screen.getByRole('button', { name: '다음 단계' }).hasAttribute('disabled')).toBe(false))
  expect(screen.queryByRole('alert')).toBeNull()
  expect(screen.getByRole('list', { name: '동작 순서' }).children).toHaveLength(1)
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
    const result = state === 'hover' ? { kind: 'measured', lines: ['포인터를 올렸습니다.'], picture }
      : state === 'focus' ? { kind: 'missing', lines: ['초점을 받을 요소가 없습니다.'] }
      : { kind: 'failed', lines: ['이 검사를 완료하지 못했습니다.'] }
    return Promise.resolve(Response.json({ status: 'confirmed', result }))
  }
  openAt(designDraftLink(board, 'slow-bread', 2), design, new Map([[picture, { type: 'image/png', bytes }]]))
  fireEvent.click(await screen.findByRole('button', { name: '자세히' }))
  fireEvent.click(screen.getByRole('button', { name: '포인터 올림' }))
  await screen.findByText('검사 완료')
  await screen.findByRole('img', { name: '포인터 올림' })
  fireEvent.click(screen.getByRole('button', { name: '초점' }))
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
      status: 'confirmed', result: { kind: 'missing', lines: ['현재 화면에는 초점을 받을 요소가 없습니다.'] },
    }))
  }
  openAt(designDraftLink(board, 'slow-bread', 2), design)
  fireEvent.click(await screen.findByRole('button', { name: '자세히' }))
  fireEvent.click(screen.getByRole('button', { name: '초점' }))
  await waitFor(() => expect(finishOld).toBeDefined())
  fireEvent.click(screen.getByRole('button', { name: '넓은 화면 1440' }))
  fireEvent.click(screen.getByRole('button', { name: '초점' }))
  await act(async () => finishOld?.(Response.json({
    status: 'confirmed', result: { kind: 'measured', lines: ['이전 화면의 검사 결과'], picture },
  })))
  await screen.findByText('현재 화면에는 초점을 받을 요소가 없습니다.')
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
