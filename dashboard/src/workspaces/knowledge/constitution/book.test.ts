// @vitest-environment jsdom
import { act, cleanup, fireEvent, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../../core/auth'
import * as observer from '../../../core/observer'
import { resetRelayEnvironmentForTest } from '../../../core/relay-environment'
import { html } from '../../../lib/html'
import { ROUTE } from '../../../routes/paths'
import { currentRoute, navigate, resetRouterForTests } from '../../../routes/router'
import { makeSignedInSession } from '../../../test-support/auth-session'
import { fakeBoard, fakeComment, fakePost } from '../../../test-support/board-graphql'
import { parseGraphqlRequest } from '../../../test-support/graphql-request'
import { renderInShell } from '../../../test-support/relay-shell'
import { RoutedScreen } from '../../../test-support/routed-screen'
import { ConstitutionBook } from './book'
import { chronicle } from './chronicle'

const postId = `p-${'a'.repeat(32)}`
const commentId = `c-${'b'.repeat(32)}`
const nodeId = btoa(`BoardComment:${commentId}`)
const articleId = `a-${'1'.repeat(32)}`
const nextId = `a-${'2'.repeat(32)}`
const citation = { reference: `board:${commentId}`, boardNodeId: nodeId }
const at = 1_797_000_000
const first = { sequence: 1, kind: 'ADDED', by: 'rain', at, previous: [], reason: null,
  article: { articleId, text: '초안 614', author: 'rain', writtenAt: at, evidence: [] } }
const repeal = { sequence: 2, kind: 'REMOVED', by: 'snow', at, previous: [1], reason: '사유 323', article: null }
const second = { ...first, sequence: 3, article: { ...first.article, text: '새 문안 062' } }
const amendment = { sequence: 4, kind: 'REPLACED', by: 'fog', at, previous: [3], reason: '개정 사유 612',
  article: { articleId: nextId, text: '공동 조문 659', author: 'cloud', writtenAt: at, evidence: [citation] } }
const reintroduced = { ...first, sequence: 5, article: { ...first.article, text: '다시 정한 조항 231' } }
const ledger = {
  current: [4, 5], restricted: false, isolatedLines: [], unreadableLines: [],
  records: [first, repeal, second, amendment, reintroduced],
}

function fixture() {
  const board = fakeBoard([fakePost(postId, {
    title: '논의 753', author: 'cloud',
    audience: { __typename: 'BoardAudienceTargets', targets: ['harbor-watch'] },
    comments: [fakeComment(commentId, { author: 'dew', content: '기록에 남은 반론 728' })],
  })])
  const state = {
    book: () => Response.json({ data: { worldConstitution: ledger } }),
    seats: [] as unknown[],
  }
  vi.stubGlobal('fetch', vi.fn<typeof fetch>(async (input, init) => {
    const request = parseGraphqlRequest(input, init)
    switch (request?.op) {
      case 'WorldConstitutionQuery': return state.book()
      case 'WorldConstitutionDebateQuery': return board.fetch(input, init)
      case 'WorldConstitutionSeatQuery':
        state.seats.push(request.vars.name)
        return Response.json({ data: { keepers: { members: [{
          id: btoa('Keeper:cloud'), name: 'cloud',
          observation: { __typename: 'KeeperRosterReady', group: 'harbor', candleBalanceMilli: '9007199254740993001' },
        }] } } })
      default: return new Response(null, { status: 404 })
    }
  }))
  return { board, state }
}

function read(path: string = ROUTE.knowledgeConstitution) {
  resetRouterForTests(path)
  renderInShell(html`<${RoutedScreen} screen=${ConstitutionBook} subroute="constitution" onNavigate=${navigate} />`)
}

beforeEach(() => {
  resetAuthStateForTests()
  resetRelayEnvironmentForTest()
  authSession.value = makeSignedInSession({ role: 'admin' })
})
afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resetRouterForTests()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
})

it('resolves the exact cited comment, links the prior edition and reads current Candle only for the selected seat', async () => {
  const { board, state } = fixture()
  read(`${ROUTE.knowledgeConstitution}?picture=metro`)
  const cited = await screen.findByRole('link', { name: /dew/ })
  const binding = screen.getByRole('button', { name: '헌법 장정 · 노선도' })
  expect(screen.getByRole('button', { name: /harbor-watch/ })).toBeTruthy()
  expect(cited.getAttribute('href')).toBe(`#/knowledge/board/${postId}?comment=${commentId}`)
  expect(board.faults).toEqual([])
  expect(board.variablesOf('WorldConstitutionDebateQuery').map(q => q.id)).toEqual([nodeId])
  fireEvent.click(screen.getByText(/이전 문안 · 1/))
  const earlier = screen.getByRole('link', { name: /062/ })
  expect(earlier.getAttribute('href')).toBe(`#${ROUTE.knowledgeConstitution}/${articleId}?record=3&picture=metro`)
  expect(state.seats).toEqual([])
  const seats = within(screen.getByRole('region', { name: '조항에 참여한 사람들' }))
  fireEvent.click(seats.getByRole('button', { name: /cloud/ }))
  const seat = screen.getByRole('region', { name: /cloud/ })
  const profile = await within(seat).findByRole('link', { name: /Candle/ })
  expect(profile.getAttribute('href')).toBe('#/keepers/cloud/portrait-candle')
  expect(seat.textContent).toContain('9,007,199,254,740,993.001')
  expect(state.seats).toEqual(['cloud'])
  fireEvent.click(binding)
  const picker = within(screen.getByRole('dialog', { name: '헌법 장정' }))
  expect(picker.getByRole('button', { name: '노선도', pressed: true })).toBe(document.activeElement)
  fireEvent.click(picker.getByRole('button', { name: '먹' }))
  expect(document.activeElement).toBe(binding)
  expect(currentRoute.value.query.picture).toBe('ink')
  expect(earlier.getAttribute('href')).toBe(`#${ROUTE.knowledgeConstitution}/${articleId}?record=3&picture=ink`)
  expect(profile.isConnected).toBe(true)
  expect(state.seats).toEqual(['cloud'])
  expect(board.variablesOf('WorldConstitutionDebateQuery').map(q => q.id)).toEqual([nodeId])
  fireEvent.click(seats.getByRole('button', { name: /dew/ }))
  const notes = within(screen.getByRole('region', { name: /dew/ }))
  fireEvent.click(notes.getByText(/기록에 남은 반론 728/))
  expect(notes.getByRole('link').getAttribute('href')).toBe(cited.getAttribute('href'))
  fireEvent.click(screen.getByRole('button', { name: '다음 조항' }))
  expect(currentRoute.value.entityId).toBe(articleId)
  expect(currentRoute.value.query.record).toBe('5')
  expect(currentRoute.value.query.picture).toBe('ink')
  expect(cited.isConnected).toBe(false)
  expect(profile.isConnected).toBe(false)
  fireEvent.keyDown(screen.getByRole('article'), { key: 'ArrowLeft' })
  expect(currentRoute.value.entityId).toBe(nextId)
  expect(currentRoute.value.query.record).toBe('4')
  await screen.findByRole('link', { name: /dew/ })
})

it('keeps a binding through shelf changes, follows history and restores the dashboard on the exact old page', async () => {
  fixture()
  const old = `${ROUTE.knowledgeConstitution}/${articleId}?record=1`
  read(`${old}&picture=ink`)
  await screen.findByText(first.article.text)
  fireEvent.click(screen.getByRole('button', { name: /현행 2/ }))
  expect(currentRoute.value.query).toEqual({ picture: 'ink' })
  fireEvent.click(screen.getByRole('button', { name: /지난 문안 2/ }))
  expect(currentRoute.value.query).toEqual({ shelf: 'past', picture: 'ink' })
  act(() => { navigate(`${old}&picture=glass`) })
  fireEvent.click(screen.getByRole('button', { name: '헌법 장정 · 유리' }))
  fireEvent.click(screen.getByRole('button', { name: '대시보드 테마 따르기' }))
  expect(currentRoute.value.query).toEqual({ record: '1' })
  expect(currentRoute.value.entityId).toBe(articleId)
  expect(screen.getByText(first.article.text)).toBeTruthy()
  expect(screen.getByRole('button', { name: '헌법 장정 · 대시보드 테마' })).toBeTruthy()
})

it('keeps removal and later adoption of the same article separate and refuses a mismatched link', async () => {
  fixture()
  read(`${ROUTE.knowledgeConstitution}/${articleId}?record=1`)
  await screen.findByText(repeal.reason)
  expect(within(screen.getByRole('region', { name: '조문' })).getByText(first.article.text)).toBeTruthy()
  act(() => { navigate(`${ROUTE.knowledgeConstitution}/${articleId}`) })
  expect(within(screen.getByRole('region', { name: '조문' })).getByText(reintroduced.article.text)).toBeTruthy()
  expect(screen.queryByText(repeal.reason)).toBeNull()
  act(() => { navigate(`${ROUTE.knowledgeConstitution}/${articleId}?record=4`) })
  expect(screen.queryByRole('article')).toBeNull()
  expect(screen.getByRole('status')).toBeTruthy()
})

it('finds a past text by the reason for its withdrawal without turning pages while editing', async () => {
  fixture()
  read()
  await screen.findByRole('link', { name: /dew/ })
  fireEvent.click(screen.getByRole('button', { name: /지난 문안/ }))
  const contents = screen.getByText('목차')
  fireEvent.click(contents)
  const box = screen.getByRole('searchbox')
  fireEvent.change(box, { target: { value: repeal.reason } })
  fireEvent.keyDown(box, { key: 'ArrowRight' })
  expect(currentRoute.value.query.record).toBeUndefined()
  expect(within(screen.getByRole('region', { name: '조문' })).getByText(second.article.text)).toBeTruthy()
  fireEvent.click(screen.getByRole('button', { name: /초안 614/ }))
  expect(currentRoute.value.query.record).toBe('1')
  expect(screen.queryByRole('searchbox')).toBeNull()
  expect(document.activeElement).toBe(contents)
  fireEvent.keyDown(contents, { key: 'ArrowLeft' })
  expect(currentRoute.value.query.record).toBe('3')
  fireEvent.keyDown(contents, { key: 'ArrowRight' })
  expect(within(screen.getByRole('region', { name: '조문' })).getByText(first.article.text)).toBeTruthy()
  expect(screen.getByText(repeal.reason)).toBeTruthy()
})

it('keeps an open discussion and witness through Board updates, clearing both when access is lost', async () => {
  const { board, state } = fixture()
  const frames = new Set<observer.ObserverListener>()
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation(listener => {
    frames.add(listener)
    return () => { frames.delete(listener) }
  })
  async function notify(...notices: Record<string, string>[]) {
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    try {
      await act(async () => {
        for (const params of notices) {
          for (const send of frames) {
            send({ event: 'message', id: null, raw: '', data: { method: 'notifications/board', params } })
          }
        }
        await vi.advanceTimersToNextTimerAsync()
      })
    } finally {
      vi.useRealTimers()
    }
  }
  const original = HTMLElement.prototype.scrollIntoView
  const scroll = vi.fn()
  HTMLElement.prototype.scrollIntoView = scroll
  try {
    read()
    await screen.findByRole('link', { name: /dew/ })
    const summary = screen.getByText('글과 댓글 읽기')
    const thread = summary.closest('details')!
    fireEvent.click(summary)
    scroll.mockClear()
    const witness = screen.getByRole('button', { name: /dew/ })
    fireEvent.click(witness)
    const seat = screen.getByRole('region', { name: /dew/ })
    await waitFor(() => expect(scroll).toHaveBeenCalled())
    scroll.mockClear()
    const op = 'WorldConstitutionDebateQuery'
    await notify({ event_type: 'vote.changed', comment_id: commentId },
      { event_type: 'post.changed', change: 'deleted', post_id: 'other' })
    expect(board.variablesOf(op)).toHaveLength(1)
    expect(thread.open).toBe(true)
    expect(seat.isConnected).toBe(true)
    let release!: () => void
    const held = new Promise<void>(resolve => { release = resolve })
    board.instead.set(op, async answer => {
      await held
      return answer()
    })
    board.posts[0]!.comments.push(fakeComment('later', { author: 'sun' }))
    await notify({ event_type: 'board.changed' })
    await waitFor(() => expect(board.variablesOf(op)).toHaveLength(2))
    expect(thread.isConnected && thread.open).toBe(true)
    expect(seat.isConnected).toBe(true)
    await act(async () => { release() })
    await within(thread).findByRole('link', { name: /sun/ })
    expect(state.seats).toEqual(['dew'])
    expect(witness.getAttribute('aria-expanded')).toBe('true')
    expect(scroll).not.toHaveBeenCalled()
    board.instead.set(op, () => Response.json({ errors: [{ message: 'no longer authorized' }] }))
    await notify({ event_type: 'comment.created', post_id: postId })
    await screen.findByRole('button', { name: '다시 읽기' })
    expect(thread.isConnected).toBe(false)
    expect(seat.isConnected).toBe(false)
    expect(screen.queryByRole('link', { name: /dew/ })).toBeNull()
    board.instead.delete(op)
    fireEvent.click(screen.getByRole('button', { name: '다시 읽기' }))
    await screen.findByRole('link', { name: /dew/ })
    await waitFor(() => expect(state.seats).toEqual(['dew', 'dew']))
    expect(scroll).not.toHaveBeenCalled()
    board.posts.length = 0
    await notify({ event_type: 'post.changed', change: 'deleted', post_id: postId })
    await screen.findByRole('button', { name: '다시 읽기' })
    expect(screen.queryByRole('region', { name: /dew/ })).toBeNull()
    expect(screen.queryByRole('link', { name: /dew/ })).toBeNull()
  } finally {
    HTMLElement.prototype.scrollIntoView = original
  }
})

it('rejects late Board evidence after a page turn and drops the old book when the next session cannot read it', async () => {
  const { board, state } = fixture()
  let release!: () => void
  const delayed = new Promise<void>(resolve => { release = resolve })
  board.instead.set('WorldConstitutionDebateQuery', async answer => {
    const original = answer()
    await delayed
    return original
  })
  read()
  await waitFor(() => expect(board.variablesOf('WorldConstitutionDebateQuery')[0]?.id).toBe(nodeId))
  fireEvent.click(screen.getByRole('button', { name: '다음 조항' }))
  await act(async () => { release() })
  expect(board.faults).toEqual([])
  expect(screen.queryByRole('link', { name: /dew/ })).toBeNull()
  expect(screen.queryByRole('button', { name: /dew/ })).toBeNull()
  state.book = () => Response.json({ errors: [{ message: 'unavailable' }] })
  act(() => { bumpSessionEpoch() })
  await screen.findByRole('alert')
  expect(screen.queryByRole('article')).toBeNull()
  expect(screen.queryByText(reintroduced.article.text)).toBeNull()
})

it('leaves an unavailable Board source unlinked and never follows a free-form evidence URI', async () => {
  const { state, board } = fixture()
  board.posts.length = 0
  const outside = { reference: 'https://example.org/untrusted', boardNodeId: null }
  state.book = () => Response.json({ data: { worldConstitution: { ...ledger, current: [4],
    records: [{ ...amendment, previous: [], article: { ...amendment.article, evidence: [citation, outside] } }],
  } } })
  read()
  await screen.findByRole('button', { name: '다시 읽기' })
  fireEvent.change(screen.getByRole('combobox', { name: '근거 선택' }), { target: { value: '1' } })
  const notes = screen.getByText('원장 정보')
  fireEvent.click(notes)
  expect(within(notes.closest('details')!).getByText(outside.reference).closest('a')).toBeNull()
  expect(screen.queryByRole('link')).toBeNull()
  expect(board.variablesOf('WorldConstitutionDebateQuery').map(q => q.id)).toEqual([nodeId])
})

it('separates full ID mentions after registration from the earlier discussion and unrelated replies', async () => {
  const { state, board } = fixture()
  const post = fakePost(postId, { comments: [
    fakeComment('before', { author: 'before', createdAtIso: new Date((at - 60) * 1000).toISOString() }),
    fakeComment('after', { author: 'after', content: `${articleId}ab`,
      createdAtIso: new Date((at + 60) * 1000).toISOString() }),
    fakeComment('registration', { author: 'scribe', content: `${articleId}을 등록했어요.`,
      createdAtIso: new Date((at + 120) * 1000).toISOString() }),
  ] })
  board.posts.splice(0, board.posts.length, post)
  const evidence = [{ reference: postId, boardNodeId: btoa(`BoardPost:${postId}`) }]
  state.book = () => Response.json({ data: { worldConstitution: { ...ledger,
    current: [1], records: [{ ...first, article: { ...first.article, evidence } }],
  } } })
  read()
  const link = await screen.findByRole('link', { name: /before/ })
  expect(link.getAttribute('href')).toBe(`#/knowledge/board/${postId}?comment=before`)
  expect(link.closest('details')).toBeNull()
  const mentions = screen.getByText(/기록 뒤 이 조항 ID를 언급한 댓글/)
  fireEvent.click(mentions)
  const notes = within(mentions.closest('details')!)
  expect(notes.getByRole('link').getAttribute('href')).toBe(`#/knowledge/board/${postId}?comment=registration`)
  const summary = screen.getByText('글과 나머지 댓글 읽기')
  const thread = summary.closest('details')!
  expect(thread.open).toBe(false)
  fireEvent.click(summary)
  expect(thread.open).toBe(true)
  const later = within(thread).getByRole('link', { name: /after/ })
  expect(later.getAttribute('href')).toBe(`#/knowledge/board/${postId}?comment=after`)
  expect(screen.getAllByRole('link', { name: /after/ })).toEqual([later])
  expect(within(thread).queryByRole('link', { name: /scribe/ })).toBeNull()
  expect(board.faults).toEqual([])
})

it('copies the full ledger coordinates on demand, finds a source by ID and expands a reference in the text', async () => {
  const { state } = fixture()
  const writeText = vi.fn().mockResolvedValue(undefined)
  vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })
  const ask = 'ask0123456789abcdef'
  const row = { ...amendment, reason: `승인 ${ask}을 받았습니다.`,
    article: { ...amendment.article, text: `${articleId}에서 온 조항과 #25를 함께 읽는다.` } }
  const following = { ...reintroduced, article: { ...reintroduced.article, text: `${articleId}을 다시 심의한다.` } }
  state.book = () => Response.json({ data: { worldConstitution: { ...ledger,
    records: [first, repeal, second, row, following] } } })
  read()
  await screen.findByRole('link', { name: /dew/ })
  const law = within(screen.getByRole('region', { name: '조문' }))
  const token = law.getByRole('button', { name: '조항 원문 표시' })
  expect(token.getAttribute('aria-expanded')).toBe('false')
  fireEvent.click(token)
  expect(token.textContent).toBe(articleId)
  expect(token.parentElement?.textContent).toBe(row.article.text)
  fireEvent.click(token)
  const decision = screen.getByRole('button', { name: '요청 원문 표시' })
  fireEvent.click(decision)
  expect(decision.parentElement?.textContent).toBe(row.reason)
  const notes = law.getByText('원장 정보')
  expect(notes.closest('details')?.open).toBe(false)
  fireEvent.click(notes)
  fireEvent.click(law.getByRole('button', { name: /조항 ID 복사/ }))
  await waitFor(() => expect(writeText).toHaveBeenCalledWith(nextId))
  fireEvent.click(law.getByRole('button', { name: /원장 근거 복사/ }))
  await waitFor(() => expect(writeText).toHaveBeenCalledWith(citation.reference))
  // Both pages cite the same ID. Keep the reading surface, but never
  // carry the previous page's open disclosures into the new article.
  fireEvent.click(token)
  fireEvent.click(screen.getByRole('button', { name: '다음 조항' }))
  const folded = law.getByRole('button', { name: '조항 원문 표시' })
  expect(folded.isConnected).toBe(true)
  expect(law.getByText('원장 정보').closest('details')?.open).toBe(false)
  fireEvent.click(folded)
  expect(folded.parentElement?.textContent).toBe(following.article.text)
  fireEvent.click(screen.getByRole('button', { name: '목차' }))
  const input = screen.getByRole('searchbox')
  fireEvent.change(input, { target: { value: commentId } })
  fireEvent.click(screen.getByRole('button', { name: /#25/ }))
  expect(currentRoute.value.query.record).toBe('4')
  expect(screen.getByText('원장 정보').closest('details')?.open).toBe(false)
  expect(screen.getByRole('button', { name: '조항 원문 표시' }).getAttribute('aria-expanded')).toBe('false')
})

it('counts days separately from actions and keeps the boundary at local midnight, even across a month change', () => {
  const when = (day: number, hour = 0) => new Date(2026, 11, day, hour).getTime() / 1000
  const edit = { ...amendment, kind: 'REPLACED' as const, previous: [1, 3] }
  const dates = [when(0), when(-1, 23), when(27, 11), when(27, 12), when(29, 23)]
  const summary = chronicle(dates.map((at, i) => ({ ...edit, sequence: i + 4, at })), when(29, 21))
  expect(summary.days).toBe(2)
  expect(summary.recent.map(row => row.sequence)).toEqual([7, 6, 4])
  expect(summary.buckets[0]).toBe(1)
  expect(summary.buckets.at(-3)).toBe(2)
  expect(summary.ahead).toBe(1)
  expect(Array.from(summary.months.values(), rows => rows.map(row => row.sequence))).toEqual([[8, 7, 6], [4, 5]])
})

it('lets a reader with a slow clock open an entry from its month outside the current count', async () => {
  const { state } = fixture()
  const at = Date.now() / 1000 + 86400
  state.book = () => Response.json({ data: { worldConstitution: { ...ledger, current: [5],
    records: [{ ...first, at }, { ...repeal, at }, { ...reintroduced, at }],
  } } })
  read()
  await screen.findByText(reintroduced.article.text)
  expect(screen.getByRole('status')).toBeTruthy()
  fireEvent.click(screen.getByText('변경 연표'))
  const period = screen.getByRole<HTMLSelectElement>('combobox', { name: '변경 기간' })
  const events = within(screen.getByRole('region', { name: '변경 연표' }))
  expect(events.queryByRole('button')).toBeNull()
  fireEvent.change(period, { target: { value: period.options[1]?.value } })
  fireEvent.click(events.getByRole('button', { name: /철회/ }))
  expect(currentRoute.value.query.record).toBe('1')
})

it('navigates from a withdrawal to its old text, never to a later adoption under the same ID', async () => {
  const { state } = fixture()
  const readAt = Date.now() / 1000 - 120
  const recent = [first, repeal, second, amendment, reintroduced].map(row => ({ ...row, at: readAt }))
  state.book = () => Response.json({ data: { worldConstitution: { ...ledger, records: recent } } })
  read()
  await screen.findByRole('link', { name: /dew/ })
  fireEvent.click(screen.getByText('변경 연표'))
  const history = within(screen.getByRole('region', { name: '변경 연표' }))
  const period = history.getByRole<HTMLSelectElement>('combobox', { name: '변경 기간' })
  fireEvent.change(period, { target: { value: period.options[1]?.value } })
  fireEvent.click(history.getByRole('button', { name: /철회.*초안 614/ }))
  expect(currentRoute.value.query.record).toBe('1')
  expect(screen.getByRole('button', { name: /변경 연표/ }).getAttribute('aria-expanded')).toBe('false')
  expect(within(screen.getByRole('region', { name: '조문' })).getByText(first.article.text)).toBeTruthy()
  expect(screen.getByText(repeal.reason)).toBeTruthy()
})

it('can read a withdrawal on its own when the previous text is unavailable', async () => {
  const { state } = fixture()
  const recent = Date.now() / 1000 - 120
  const removal = { ...repeal, at: recent, previous: [], reason: `사유 323 · ${articleId}` }
  state.book = () => Response.json({ data: { worldConstitution: { ...ledger, restricted: true,
    current: [5], records: [removal, { ...reintroduced, at: recent + 1 }],
  } } })
  read()
  await screen.findByText(reintroduced.article.text)
  fireEvent.click(screen.getByText('변경 연표'))
  const history = within(screen.getByRole('region', { name: '변경 연표' }))
  const summary = history.getByText(/철회 기록 보기/).closest('summary')!
  expect(history.queryByRole('button', { name: /철회/ })).toBeNull()
  fireEvent.click(summary)
  expect(summary.closest('details')!.open).toBe(true)
  expect(history.getByText(/snow/)).toBeTruthy()
  const reason = history.getByText(/사유 323/)
  expect(reason.textContent).not.toContain(articleId)
  fireEvent.click(within(reason).getByRole('button', { name: '조항 원문 표시' }))
  expect(reason.textContent).toBe(removal.reason)
  expect(currentRoute.value.entityId).toBeUndefined()
  expect(within(screen.getByRole('region', { name: '조문' })).getByText(reintroduced.article.text)).toBeTruthy()
})

it('connects distinct editions by the selected exact source and keeps unrelated texts out', async () => {
  const { state, board } = fixture()
  const post = { reference: postId, boardNodeId: btoa(`BoardPost:${postId}`) }
  state.book = () => Response.json({ data: { worldConstitution: { ...ledger,
    records: [
      { ...first, article: { ...first.article, evidence: [post] } }, repeal, second,
      { ...amendment, article: { ...amendment.article, evidence: [citation, post] } },
      { ...reintroduced, article: { ...reintroduced.article, evidence: [citation] } },
    ],
  } } })
  read()
  await screen.findByRole('link', { name: /dew/ })
  const siblings = () => {
    const summary = screen.getByText(/같은 근거를 인용한 다른 조항/)
    fireEvent.click(summary)
    return within(summary.closest('details')!).getAllByRole('link').map(node => node.getAttribute('href'))
  }
  expect(siblings()).toEqual([`#${ROUTE.knowledgeConstitution}/${articleId}?record=5`])
  fireEvent.change(screen.getByRole('combobox', { name: '근거 선택' }), { target: { value: '1' } })
  await screen.findByRole('link', { name: /논의 753/ })
  expect(siblings()).toEqual([`#${ROUTE.knowledgeConstitution}/${articleId}?record=1`])
  expect(board.faults).toEqual([])
})

it('keeps the server order and limits the status to visible evidence when history has gaps', async () => {
  const { state } = fixture()
  const visible = { ...ledger, restricted: true, current: [5, 4],
    records: [first, { ...amendment, previous: [] }, reintroduced] }
  state.book = () => Response.json({ data: { worldConstitution: visible } })
  read()
  const article = () => within(screen.getByRole('region', { name: '조문' }))
  const people = () => within(screen.getByRole('region', { name: '조항에 참여한 사람들' }))
  await screen.findByRole('region', { name: '조문' })
  expect(article().getByText(reintroduced.article.text)).toBeTruthy()
  expect(people().getByText(/Keeper별 열람 여부가 기록되지 않습니다/)).toBeTruthy()
  act(() => { navigate(`${ROUTE.knowledgeConstitution}/${articleId}?record=1`) })
  expect(article().getByText(first.article.text)).toBeTruthy()
  expect(people().getByText(/지난 문안입니다/)).toBeTruthy()
  expect(screen.getByText(/이 문안의 변경 경위를 알 수 없습니다/)).toBeTruthy()
  expect(state.seats).toEqual([])
})

it.each([
  { name: 'an ended edition', current: [1], records: ledger.records },
  { name: 'a repeated current position', current: [4, 4], records: ledger.records },
  { name: 'two active editions of the same article', current: [1, 5], records: [first, reintroduced] },
  { name: 'a repeal reusing another position', current: [5],
    records: [first, { ...repeal, sequence: 5 }, reintroduced] },
  { name: 'an out-of-order ledger', current: [4, 5], records: [reintroduced, { ...amendment, previous: [] }] },
  { name: 'a zero position', current: [0], records: [{ ...first, sequence: 0 }] },
])('rejects $name before opening a page and retries from the server', async ({ current, records }) => {
  const { state } = fixture()
  state.book = () => Response.json({ data: { worldConstitution: { ...ledger, current, records } } })
  read()
  await screen.findByRole('alert')
  expect(screen.queryByRole('article')).toBeNull()
  state.book = () => Response.json({ data: { worldConstitution: ledger } })
  fireEvent.click(screen.getByRole('button', { name: '원장 다시 읽기' }))
  await screen.findByRole('link', { name: /dew/ })
})

it('ignores IME Escape in the contents drawer and stops Escape propagation while restoring focus', async () => {
  fixture()
  read()
  await screen.findByRole('link', { name: /dew/ })
  const contents = screen.getByRole('button', { name: '목차' })
  fireEvent.click(contents)
  const search = screen.getByRole('searchbox', { name: '조항 찾기' })
  const windowKey = vi.fn()
  window.addEventListener('keydown', windowKey)
  try {
    fireEvent.keyDown(search, { key: 'Escape', isComposing: true })
    expect(screen.queryByRole('searchbox', { name: '조항 찾기' })).not.toBeNull()

    fireEvent.keyDown(search, { key: 'Escape', keyCode: 229 })
    expect(screen.queryByRole('searchbox', { name: '조항 찾기' })).not.toBeNull()

    windowKey.mockClear()
    fireEvent.keyDown(search, { key: 'Escape' })
    expect(screen.queryByRole('searchbox', { name: '조항 찾기' })).toBeNull()
    expect(document.activeElement).toBe(contents)
    expect(windowKey).not.toHaveBeenCalled()
  } finally {
    window.removeEventListener('keydown', windowKey)
  }
})
