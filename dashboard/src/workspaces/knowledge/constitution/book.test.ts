// @vitest-environment jsdom
import { act, cleanup, fireEvent, screen, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../../core/auth'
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
  vi.unstubAllGlobals()
  resetRouterForTests()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
})

it('resolves the exact cited comment, links the prior edition and reads current Candle only for the selected seat', async () => {
  const { board, state } = fixture()
  read(`${ROUTE.knowledgeConstitution}?picture=metro`)
  const cited = await screen.findByRole('link', { name: /dew/ })
  const binding = screen.getByRole<HTMLSelectElement>('combobox', { name: '헌법 장정' })
  expect(binding.value).toBe('metro')
  expect(screen.getByRole('button', { name: /harbor-watch/ })).toBeTruthy()
  expect(cited.getAttribute('href')).toBe(`#/knowledge/board/${postId}?comment=${commentId}`)
  expect(board.faults).toEqual([])
  expect(board.variablesOf('WorldConstitutionDebateQuery').map(q => q.id)).toEqual([nodeId])
  fireEvent.click(screen.getByText(/이전 문안 · 1/))
  const earlier = screen.getByRole('link', { name: /062/ })
  expect(earlier.getAttribute('href')).toBe(`#${ROUTE.knowledgeConstitution}/${articleId}?record=3`)
  expect(state.seats).toEqual([])
  const seats = within(screen.getByRole('region', { name: '조항에 참여한 사람들' }))
  fireEvent.click(seats.getByRole('button', { name: /cloud/ }))
  const seat = screen.getByRole('region', { name: /cloud/ })
  const profile = await within(seat).findByRole('link', { name: /Candle/ })
  expect(profile.getAttribute('href')).toBe('#/keepers/cloud/portrait-candle')
  expect(seat.textContent).toContain('9,007,199,254,740,993.001')
  expect(state.seats).toEqual(['cloud'])
  fireEvent.change(binding, { target: { value: 'ink' } })
  expect(profile.isConnected).toBe(true)
  fireEvent.click(seats.getByRole('button', { name: /dew/ }))
  const notes = within(screen.getByRole('region', { name: /dew/ }))
  fireEvent.click(notes.getByText(/기록에 남은 반론 728/))
  expect(notes.getByRole('link').getAttribute('href')).toBe(cited.getAttribute('href'))
  fireEvent.click(screen.getByRole('button', { name: '다음 조항' }))
  expect(currentRoute.value.entityId).toBe(articleId)
  expect(currentRoute.value.query.record).toBe('5')
  expect(binding.value).toBe('ink')
  expect(cited.isConnected).toBe(false)
  expect(profile.isConnected).toBe(false)
  fireEvent.keyDown(screen.getByRole('article'), { key: 'ArrowLeft' })
  expect(currentRoute.value.entityId).toBe(nextId)
  expect(currentRoute.value.query.record).toBe('4')
  await screen.findByRole('link', { name: /dew/ })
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
  expect(screen.getByText('목차').closest('details')?.open).toBe(false)
  expect(within(screen.getByRole('region', { name: '조문' })).getByText(first.article.text)).toBeTruthy()
  expect(screen.getByText(repeal.reason)).toBeTruthy()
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
  expect(screen.getByText(outside.reference).closest('a')).toBeNull()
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

it('does not publish a broken current reference as an empty constitution', async () => {
  const { state } = fixture()
  state.book = () => Response.json({ data: { worldConstitution: { ...ledger, current: [1] } } })
  read()
  await screen.findByRole('alert')
  expect(screen.queryByRole('article')).toBeNull()
  state.book = () => Response.json({ data: { worldConstitution: ledger } })
  fireEvent.click(screen.getByRole('button', { name: '원장 다시 읽기' }))
  await screen.findByRole('link', { name: /dew/ })
})
