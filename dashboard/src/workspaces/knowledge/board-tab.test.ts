// @vitest-environment jsdom

import { storedUpload } from '../../test-support/attachment-upload'
import { act, cleanup, fireEvent, screen, waitFor, within } from '@testing-library/react'
import { Profiler } from 'react'
import type { PreloadedQuery } from 'react-relay'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { BoardPostQuery } from '../../__generated__/BoardPostQuery.graphql'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { authSession, bumpSessionEpoch, resetAuthStateForTests } from '../../core/auth'
import { READ_LATE_AFTER_MS } from '../../core/late-read'
import { mutationOutbox } from '../../core/mutation-outbox'
import * as observer from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { err } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { resetRouterForTests, resolveRoute } from '../../routes/router'
import { resetShellStateForTests, shellToasts } from '../../shell/shell-state'
import { makePlayerSession, makeSignedInSession } from '../../test-support/auth-session'
import { fakeBoard, fakeComment, fakePost, type FakePost } from '../../test-support/board-graphql'
import { graphqlOperation } from '../../test-support/graphql-request'
import { renderInShell } from '../../test-support/relay-shell'
import { RoutedScreen } from '../../test-support/routed-screen'
import { BoardTab } from './board-tab'
import * as feed from './board/board-feed'
import * as postPane from './board/board-post'

let board: ReturnType<typeof fakeBoard>
const frames = new Set<observer.ObserverListener>()

function openBoard(posts: readonly FakePost[], address = '/knowledge/board', prepare = () => {}) {
  board = fakeBoard(posts)
  prepare()
  vi.stubGlobal('fetch', board.fetch)
  resetRouterForTests(address)
  const [, , , entityId] = new URL(address, 'http://dashboard.test').pathname.split('/')
  return renderInShell(html`<${RoutedScreen} screen=${BoardTab} entityId=${entityId} />`)
}

/** The account dashboard bridge omits the post id, while a direct notice can name the post. */
function announce(postId?: string, eventType = 'post.changed') {
  const params = postId === undefined
    ? { type: 'board_changed', event_type: 'board.changed' }
    : { post_id: postId, event_type: eventType }
  act(() => {
    for (const tell of frames) {
      tell({ event: 'message', id: null, raw: '', data: {
        jsonrpc: '2.0', method: 'notifications/board', params,
      } })
    }
  })
}

const creation = 'BoardPostComposerCreateMutation'

/** Holds the answers to one operation until the function it gives is called. */
function hold(operation: string): () => Promise<void> {
  let release = () => {}
  const held = new Promise<void>((resolve) => { release = resolve })
  board.instead.set(operation, async (answer) => {
    await held
    return answer()
  })
  return () => act(async () => {
    board.instead.delete(operation)
    release()
    await held
  })
}

function holdReply(operation: string, data: unknown) {
  let give = () => {}
  const pending = new Promise<Response>(resolve => { give = () => resolve(Response.json({ data })) })
  board.instead.set(operation, () => pending)
  return () => act(async () => { give(); await pending })
}

const failing = () => Response.json({ error: 'the Board is away' }, { status: 503 })
const denied = () => Response.json({ error: 'read refused' }, { status: 403 })

/** The session is still signed in after the Board refused this read. */
function keepReader(reader: ReturnType<typeof makeSignedInSession>) {
  vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : input, 'http://dashboard.test')
    if (url.pathname === '/api/v1/auth/whoami') {
      return Response.json({ principal: { kind: 'human', id: reader.accountId }, role: reader.role })
    }
    return board.fetch(input, init)
  })
}

const never = () => new Promise<Response>(() => {})
const pane = (name: '게시글 목록' | '게시글 상세') => within(screen.getByLabelText(name))
const list = () => pane('게시글 목록')
const post = () => pane('게시글 상세')
const press = (button: HTMLElement) => { fireEvent.click(button) }
/** What became of the read of the list, under its rows. */
const readState = () => list().queryByTestId('read-state')
const readAgain = () => press(within(readState()!).getByRole('button', { name: /다시 읽기|읽는 중/ }))
const hearths = () => list().getByLabelText('Hearth') as HTMLSelectElement
const pick = (hearth: string) => { fireEvent.change(hearths(), { target: { value: hearth } }) }
const write = (field: HTMLElement, value: string) => { fireEvent.input(field, { target: { value } }) }
const draft = () => (post().getByRole('textbox') as HTMLTextAreaElement).value
const submitComment = () => post().getByRole('button', { name: '댓글 등록' })
async function holdComment(text: string) {
  const release = hold('BoardCommentWriteMutation')
  write(post().getByRole('textbox'), text)
  press(submitComment())
  await waitFor(() => expect(board.variablesOf('BoardCommentWriteMutation')).toHaveLength(1))
  return release
}
const deleteIt = () => {
  press(post().getByRole('button', { name: '삭제' }))
  press(within(post().getByRole('alertdialog')).getByRole('button', { name: '삭제 확인' }))
}
const many = (count: number, over: Partial<FakePost> = {}) =>
  Array.from({ length: count }, (_, index) => fakePost(`p-${index}`, over))
/** Comments a minute apart, oldest first. */
const thread = (count: number) => Array.from({ length: count }, (_, index) => fakeComment(`c-${index}`, {
  createdAtIso: new Date(Date.UTC(2026, 11, 24, 6, index)).toISOString(),
}))

beforeEach(() => {
  authSession.value = makeSignedInSession({ role: 'admin' })
  vi.spyOn(observer, 'subscribeObserverFrames').mockImplementation((listener) => {
    frames.add(listener)
    return () => { frames.delete(listener) }
  })
  // The list draws the rows that fit its box, and a test page has no layout.
  for (const [name, size] of [['clientHeight', 480], ['offsetHeight', 480], ['clientWidth', 600], ['offsetWidth', 600]] as const) {
    vi.spyOn(HTMLElement.prototype, name, 'get').mockReturnValue(size)
  }
})

afterEach(() => {
  cleanup()
  // End the writer's session even if it was the first one in this test.
  bumpSessionEpoch()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  resetRelayEnvironmentForTest()
  resetAuthStateForTests()
  resetShellStateForTests()
  expect(board.faults).toEqual([])
})

describe('the list', () => {
  it('keeps a choice made after the rows appear and before the first post opens', async () => {
    // React commits the rows before running the effect that opens the first one.
    const draw = feed.BoardFeed
    let picked = false
    const chooseOnCommit = () => {
      if (picked) return
      const second = list().queryByText('Title of p-2')
      if (!second) return
      picked = true
      second.click()
    }
    vi.spyOn(feed, 'BoardFeed').mockImplementation(props => html`
      <${Profiler} id="feed" onRender=${chooseOnCommit}><${draw} ...${props} /><//>
    `)
    openBoard([fakePost('p-1'), fakePost('p-2')])
    await screen.findByText('Body of p-2')
    expect(picked).toBe(true)
    expect(board.variablesOf('BoardPostQuery').map(v => v.postId)).toEqual(['p-2'])
    expect(post().queryByText('Body of p-1')).toBeNull()
  })

  it('opens its first post, and a picked post shows what its row knew until it has been read', async () => {
    openBoard([fakePost('p-1'), fakePost('p-2')])
    await screen.findByText('Body of p-1')

    const release = hold('BoardPostQuery')
    press(list().getByText('Title of p-2'))
    expect(screen.getByRole('button', { name: '게시글 상세', pressed: true })).toBeTruthy()
    expect(post().getByText('Title of p-2')).toBeTruthy()
    expect(screen.queryByText('Body of p-1')).toBeNull()
    await release()
    await screen.findByText('Body of p-2')
  })

  it('stays until the posts of another filter are here, and leaves the open post alone', async () => {
    openBoard([fakePost('p-1', { hearth: 'ops' }), fakePost('p-2', { hearth: 'lab' })])
    await screen.findByText('Body of p-1')

    const release = hold('BoardListQuery')
    pick('lab')
    expect(list().getByText('Title of p-1')).toBeTruthy()
    await release()
    await waitFor(() => expect(list().queryByText('Title of p-1')).toBeNull())
    expect(list().getByText('Title of p-2')).toBeTruthy()
    expect(post().getByText('Body of p-1')).toBeTruthy()
  })

  it('sends the draft to the post the reader picked even when a new filter hides it', async () => {
    const first = fakePost('p-1', { hearth: 'ops' })
    const selected = fakePost('p-2', { hearth: 'lab' })
    openBoard([first, selected])
    await screen.findByText('Body of p-1')
    press(list().getByText('Title of p-2'))
    await post().findByText('Body of p-2')
    const reply = 'Reply to the selected post'
    write(post().getByRole('textbox'), reply)

    pick('ops')
    await waitFor(() => expect(list().queryByText('Title of p-2')).toBeNull())
    expect(list().getByText('Title of p-1')).toBeTruthy()
    expect(post().getByText('Body of p-2')).toBeTruthy()
    expect(draft()).toBe(reply)
    press(submitComment())
    await waitFor(() => expect(selected.comments.map((c) => c.content)).toEqual([reply]))
    expect(first.comments).toEqual([])
    expect(board.variablesOf('BoardCommentWriteMutation')).toHaveLength(1)
  })

  it('searches for what was typed, and shows noise only when asked to', async () => {
    openBoard([fakePost('p-1'), fakePost('p-2', { postKind: 'SYSTEM' })])
    await list().findByText('Title of p-1')
    expect(list().queryByText('Title of p-2')).toBeNull()

    press(list().getByRole('button', { name: '전체 글' }))
    await list().findByText('Title of p-2')
    write(list().getByLabelText('Board 검색'), 'of p-2')
    await waitFor(() => expect(list().queryByText('Title of p-1')).toBeNull())
    expect(list().getByText('Title of p-2')).toBeTruthy()
  })

  it('reads as many posts again as it has loaded', async () => {
    openBoard(many(120))
    press(await list().findByRole('button', { name: '글 더 불러오기' }))
    await waitFor(() => expect(board.variablesOf('BoardFeedPageQuery')).toMatchObject([{ cursor: 'p-49' }]))
    await list().findByRole('button', { name: '글 더 불러오기' })

    announce('p-7')
    await waitFor(() => expect(board.variablesOf('BoardListQuery').at(-1)).toMatchObject({ count: 100 }))
  })

  it('does not lose a page that is asked for while the list is read again', async () => {
    openBoard(many(70))
    const more = await list().findByRole('button', { name: '글 더 불러오기' })
    const release = hold('BoardListQuery')
    announce('p-7')
    await waitFor(() => expect(board.variablesOf('BoardListQuery')).toHaveLength(2))

    press(more)
    // All seventy are here, so there is no next page, and the reread that gave way goes again.
    await waitFor(() => expect(list().queryByRole('button', { name: /글 더|글 불러오는/ })).toBeNull())
    await release()
    await waitFor(() => expect(board.variablesOf('BoardListQuery')).toHaveLength(3))
  })

  it('brings a page that is on its way when a press reads the list again', async () => {
    openBoard(many(70))
    const more = await list().findByRole('button', { name: '글 더 불러오기' })
    board.instead.set('BoardListQuery', failing)
    announce('p-7')
    await waitFor(() => expect(readState()?.textContent).toContain('마지막 조회 결과'))
    board.instead.delete('BoardListQuery')
    const release = hold('BoardFeedPageQuery')
    press(more)
    readAgain()
    await waitFor(() => expect(list().queryByRole('button', { name: /글 더|글 불러오는/ })).toBeNull())
    await release()
  })

  it('offers to start over when its first read is slow', async () => {
    vi.useFakeTimers()
    try {
      openBoard([fakePost('p-1')], undefined, () => { board.instead.set('BoardListQuery', never) })
      expect(readState()?.textContent).toContain('불러오는 중')
      await act(async () => { await vi.advanceTimersByTimeAsync(READ_LATE_AFTER_MS) })
    } finally {
      vi.useRealTimers()
    }
    board.instead.delete('BoardListQuery')
    readAgain()
    await list().findByText('Title of p-1')
  })

  it('gives up a reread that never answers, and follows the next notice', async () => {
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    board.instead.set('BoardListQuery', never)
    vi.useFakeTimers()
    try {
      announce('p-2')
      await act(async () => { await vi.advanceTimersByTimeAsync(DEFAULT_GET_TIMEOUT_MS + 1_000) })
    } finally {
      vi.useRealTimers()
    }
    await list().findByRole('alert')
    board.instead.delete('BoardListQuery')
    board.posts.unshift(fakePost('p-2'))
    announce('p-2')
    await list().findByText('Title of p-2')
    expect(list().queryByRole('alert')).toBeNull()
  })

  it('tells of a page that did not come until another list is asked for', async () => {
    openBoard(many(60))
    const more = await list().findByRole('button', { name: '글 더 불러오기' })
    board.instead.set('BoardFeedPageQuery', failing)
    press(more)
    await list().findByRole('alert')
    press(list().getByRole('button', { name: '전체 글' }))
    await waitFor(() => expect(list().queryByRole('alert')).toBeNull())
  })

  it('keeps its posts when a reread fails, and says they are from the last read', async () => {
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    board.instead.set('BoardListQuery', failing)
    announce('p-2')
    await waitFor(() => expect(readState()?.textContent).toContain('마지막 조회 결과'))
    expect(list().getByText('Title of p-1')).toBeTruthy()

    board.instead.delete('BoardListQuery')
    readAgain()
    await waitFor(() => expect(list().queryByRole('alert')).toBeNull())
    expect(list().getByText('Title of p-1')).toBeTruthy()
  })

  it.each(['BoardListQuery', 'BoardFeedPageQuery'])('drops posts and Hearths when the same reader is refused on %s', async (operation) => {
    const reader = makeSignedInSession({ role: 'admin' })
    authSession.value = reader
    openBoard(many(60, { hearth: 'lab' }))
    await screen.findByText('Body of p-0')
    expect(within(hearths()).getByRole('option', { name: /#lab/ })).toBeTruthy()
    keepReader(reader)
    board.instead.set(operation, denied)
    if (operation === 'BoardListQuery') announce('p-2')
    else press(list().getByRole('button', { name: '글 더 불러오기' }))
    const retry = await screen.findByRole('button', { name: '다시 시도' })
    expect(screen.queryByText('Title of p-0')).toBeNull()
    expect(screen.queryByText('Body of p-0')).toBeNull()
    expect(screen.queryByLabelText('Hearth')).toBeNull()
    expect(screen.queryByRole('textbox')).toBeNull()

    board.instead.delete(operation)
    const release = hold('BoardListQuery')
    press(retry)
    expect(list().queryByText('Title of p-0')).toBeNull()
    expect(list().queryByLabelText('Hearth')).toBeNull()
    await release()
    await list().findByText('Title of p-0')
    expect(within(hearths()).getByRole('option', { name: /#lab/ })).toBeTruthy()
    await post().findByText('Body of p-0')
  })

  it('shows no post of the last filter under one that cannot be read, and still leads to the other Hearths', async () => {
    // The post is in the Hearth that is picked, so a list that still had it could show it.
    openBoard([fakePost('p-1', { hearth: 'lab' }), fakePost('p-2', { hearth: 'ops' })])
    await screen.findByText('Body of p-1')
    board.instead.set('BoardListQuery', failing)
    pick('lab')
    await waitFor(() => expect(readState()?.textContent).toContain('게시글 조회 불가'))
    expect(readState()?.textContent).not.toContain('마지막 조회 결과')
    expect(list().queryByText('Title of p-1')).toBeNull()

    // Nor while it is read again, nor while one that is picked next is read.
    const release = hold('BoardListQuery')
    readAgain()
    expect(list().queryByText('Title of p-1')).toBeNull()
    expect([...hearths().options].map((option) => option.value)).toEqual(['', 'lab', 'ops'])
    pick('ops')
    expect(list().queryByText('Title of p-1')).toBeNull()
    await release()
    await list().findByText('Title of p-2')

    pick('')
    await list().findByText('Title of p-1')
    expect(readState()).toBeNull()
  })

  it('shows its posts when the sub-boards cannot be read', async () => {
    openBoard([fakePost('p-1')], undefined, () => {
      board.subBoards = () => ({ __typename: 'BoardSubBoardsUnavailable', detail: 'the sub-boards are away' })
    })
    await list().findByText(/the sub-boards are away/)
    expect(list().getByText('Title of p-1')).toBeTruthy()
  })

  it('says which records of the Board the server could not read, on every page', async () => {
    openBoard(many(60), undefined, () => { board.unreadableSources = ['POSTS', 'VOTES'] })
    const more = await list().findByRole('button', { name: '글 더 불러오기' })
    expect(list().getByRole('status').textContent).toContain('글·투표')

    board.unreadableSources = []
    press(more)
    await waitFor(() => expect(list().queryByRole('status')).toBeNull())
  })

  it('empties its search on the first Escape and leaves it on the second', async () => {
    openBoard([fakePost('p-1')])
    await list().findByText('Title of p-1')
    const search = list().getByLabelText('Board 검색') as HTMLInputElement
    search.focus()
    write(search, 'nothing has this')
    await waitFor(() => expect(list().queryByText('Title of p-1')).toBeNull())
    fireEvent.keyDown(search, { key: 'Escape' })
    await list().findByText('Title of p-1')
    expect(search.value).toBe('')
    expect(document.activeElement).toBe(search)
    fireEvent.keyDown(search, { key: 'Escape' })
    expect(document.activeElement).not.toBe(search)
  })

  it('keeps a picked Hearth when no post is left there', async () => {
    openBoard([fakePost('p-1', { hearth: 'ops' }), fakePost('p-2', { hearth: 'lab' })])
    await list().findByText('Title of p-1')
    pick('lab')
    await waitFor(() => expect(list().queryByText('Title of p-1')).toBeNull())
    board.posts.pop()
    announce('p-2')
    await waitFor(() => expect(list().queryByText('Title of p-2')).toBeNull())
    expect(hearths().value).toBe('lab')
  })

  it('moves with the keyboard and opens the post it stands on', async () => {
    openBoard([fakePost('p-1'), fakePost('p-2')])
    await screen.findByText('Body of p-1')
    fireEvent.keyDown(window, { key: 'j', code: 'KeyJ' })
    fireEvent.keyDown(window, { key: 'Enter', code: 'Enter' })
    await screen.findByText('Body of p-2')
  })
})

describe('an open post', () => {
  it('copies the post id accepted by Keeper tools from the thread the reader opened', async () => {
    const linked = 'p-2ed2ef716b1f48a59137d889d52d61ba'
    const title = 'Same title'
    openBoard([
      fakePost('p-other', { title }),
      fakePost(linked, { title, postKind: 'SYSTEM', comments: [fakeComment('c-linked')] }),
    ], `/knowledge/board/${linked}?comment=c-linked`)
    await screen.findByText('Says c-linked')
    const writeText = vi.fn().mockResolvedValueOnce(undefined).mockRejectedValueOnce(new Error('refused'))
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })
    const copy = () => post().getByRole('button', { name: /^글 번호 복사/ })
    const reads = board.asked.length
    press(copy())
    await waitFor(() => expect(copy().textContent?.trim()).toBe('복사됨'))
    expect(writeText.mock.calls).toEqual([[linked]])
    expect(board.asked).toHaveLength(reads)

    const release = hold('BoardPostQuery')
    press(await list().findByText(title))
    expect(post().queryByRole('button', { name: /^글 번호 복사/ })).toBeNull()
    await release()
    await screen.findByText('Body of p-other')
    press(copy())
    await waitFor(() => expect(copy().textContent?.trim()).toBe('복사 안 됨'))
    expect(writeText.mock.calls).toEqual([[linked], ['p-other']])
    expect(post().getByText('p-other')).toBeTruthy()
  })

  it('stays when a link opened it and the list does not have it', async () => {
    openBoard([fakePost('p-1'), fakePost('p-beat', { postKind: 'SYSTEM' })], '/knowledge/board/p-beat')
    await screen.findByText('Body of p-beat')
    await list().findByText('Title of p-1')
    expect(list().queryByText('Title of p-beat')).toBeNull()
    expect(board.variablesOf('BoardPostQuery')).toMatchObject([{ postId: 'p-beat' }])
  })

  it('is read again when the server names it, and not when it names another', async () => {
    const open = fakePost('p-1')
    openBoard([open, fakePost('p-2')])
    await screen.findByText('Body of p-1')
    announce('p-2')
    await waitFor(() => expect(board.variablesOf('BoardListQuery')).toHaveLength(2))
    expect(board.variablesOf('BoardPostQuery')).toHaveLength(1)

    open.comments.push(fakeComment('c-1'))
    announce('p-1')
    await screen.findByText('Says c-1')
    // A stream that comes back can have missed any of them.
    open.comments.push(fakeComment('c-2'))
    act(() => observer.rereadMountedViews())
    await screen.findByText('Says c-2')
  })

  it('is read again when it changed while its first read was out', async () => {
    const other = fakePost('p-2')
    openBoard([fakePost('p-1'), other])
    await screen.findByText('Body of p-1')
    let release = () => {}
    board.instead.set('BoardPostQuery', (answer) => {
      board.instead.delete('BoardPostQuery')
      const early = answer()
      return new Promise((resolve) => { release = () => resolve(early) })
    })
    press(list().getByText('Title of p-2'))
    other.comments.push(fakeComment('c-late'))
    announce('p-2')
    // The notice is told before the answer is here.
    await waitFor(() => expect(board.variablesOf('BoardListQuery')).toHaveLength(2))
    act(() => release())
    await screen.findByText('Says c-late')
  })

  it.each([
    ['the server fails', failing],
    ['the Board cannot read it', () => Response.json({ data: {
      boardPost: { __typename: 'BoardPostUnavailable', detail: 'the posts are away' },
    } })],
  ])('stays, with the draft under it, when %s', async (_, answer) => {
    openBoard([fakePost('p-1'), fakePost('p-2')])
    await screen.findByText('Body of p-1')
    write(post().getByRole('textbox'), 'half a thought')
    board.instead.set('BoardPostQuery', answer)
    announce('p-1')
    await post().findByRole('alert')
    expect(post().getByText('Body of p-1')).toBeTruthy()
    expect(draft()).toBe('half a thought')

    // Of a post that was never read there is what its row knew.
    press(list().getByText('Title of p-2'))
    const retry = await post().findByRole('button', { name: '다시 시도' })
    expect(post().getByText('Title of p-2')).toBeTruthy()
    board.instead.delete('BoardPostQuery')
    press(retry)
    await screen.findByText('Body of p-2')
  })

  it('says when it is not there', async () => {
    openBoard([], '/knowledge/board/p-gone')
    await post().findByRole('status')
    expect(post().queryByRole('button', { name: /^글 번호 복사/ })).toBeNull()
  })

  it('never appends a late comment from a different thread or changes the open draft', async () => {
    const operation = 'BoardCommentWriteMutation'
    openBoard([fakePost('p-1'), fakePost('p-2')])
    await screen.findByText('Body of p-1')
    const reply = holdReply(operation, { addBoardComment: {
      __typename: 'BoardCommentAdded',
      comment: {
        id: btoa('BoardComment:other'), commentId: 'other', content: 'first draft', parent: null,
        post: { id: btoa('BoardPost:p-2'), replyCount: 32 }, attachments: [],
      },
    } })
    write(post().getByRole('textbox'), 'first draft')
    press(submitComment())
    await waitFor(() => expect(board.variablesOf(operation)).toHaveLength(1))
    press(list().getByText('Title of p-2'))
    await screen.findByText('Body of p-2')
    write(post().getByRole('textbox'), 'second draft')
    const release = hold('BoardListQuery')
    await reply()
    await waitFor(() => expect(board.variablesOf('BoardListQuery')).toHaveLength(2))
    expect(post().getByText('Body of p-2')).toBeTruthy()
    expect(draft()).toBe('second draft')
    expect(board.variablesOf('BoardPostQuery').map(v => v.postId)).toEqual(['p-1', 'p-2'])
    expect(list().getByText('Title of p-1')).toBeTruthy()
    expect(list().getByText('Title of p-2')).toBeTruthy()
    await release()
    press(list().getByText('Title of p-1'))
    await screen.findByText('Body of p-1')
    expect(post().queryByText('first draft', { selector: 'p' })).toBeNull()
    expect(board.variablesOf(operation)).toHaveLength(1)
  })

  it('stays, with the draft under it, when the answer to a write under another post comes late', async () => {
    openBoard([fakePost('p-1'), fakePost('p-2'), fakePost('p-3')])
    await screen.findByText('Body of p-1')
    const commented = hold('BoardCommentWriteMutation')
    write(post().getByRole('textbox'), 'a comment on p-1')
    press(post().getByRole('button', { name: '댓글 등록' }))
    const deleted = hold('BoardPostModerationDeleteMutation')
    deleteIt()
    press(list().getByText('Title of p-3'))
    await screen.findByText('Body of p-3')
    write(post().getByRole('textbox'), 'half a thought')

    await commented()
    await deleted()
    await waitFor(() => expect(list().queryByText('Title of p-1')).toBeNull())
    expect(post().getByText('Body of p-3')).toBeTruthy()
    expect(draft()).toBe('half a thought')
  })

  it('opens the post it continues, and leads back to the later one', async () => {
    const closed = { closedBy: 'sangsu', summary: null, successorId: 'p-2' }
    openBoard([fakePost('p-2'), fakePost('p-1', { closed })])
    await screen.findByText('Body of p-2')
    expect(list().queryByText('Title of p-1')).toBeNull()
    press(post().getByRole('button', { name: '이전 체인 펼치기' }))
    press(post().getByText('Title of p-1'))
    await screen.findByText('Body of p-1')
    expect(post().queryByRole('textbox')).toBeNull()
    press(post().getByRole('button', { name: 'Title of p-2' }))
    await screen.findByText('Body of p-2')
    expect(draft()).toBe('')
  })

  it('keeps votes and reactions but offers no replies on a closed post without a successor', async () => {
    const comment = fakeComment('c-1')
    const closed = { closedBy: 'sangsu', summary: 'See [minutes](https://example.com/meeting).', successorId: null }
    openBoard([fakePost('p-1', { closed, comments: [comment] })])
    await screen.findByText('Says c-1')
    const minutes = await post().findByRole<HTMLAnchorElement>('link', { name: 'minutes' })
    expect(minutes.href).toBe('https://example.com/meeting')
    expect(post().queryByRole('textbox')).toBeNull()
    expect(post().queryByTestId('attachment-file-input')).toBeNull()
    expect(post().queryByRole('button', { name: '답글' })).toBeNull()

    const thread = within(post().getByLabelText('댓글 스레드'))
    press(thread.getByRole('button', { name: '추천 0' }))
    await waitFor(() => expect(comment.currentVote).toBe('UP'))
    press(thread.getByRole('button', { name: '반응 추가' }))
    press(thread.getByRole('button', { name: '🔥' }))
    await waitFor(() => expect(comment.reactions).toEqual([{ emoji: '🔥', count: 1, reacted: true }]))
    expect(board.variablesOf('BoardCommentWriteMutation')).toEqual([])
  })

  it('keeps the draft if the post closes before the Board answers a comment', async () => {
    const open = fakePost('p-1')
    openBoard([open])
    await screen.findByText('Body of p-1')
    const release = await holdComment('Late comment')
    open.closed = { closedBy: open.author, summary: null, successorId: null }
    announce(open.postId)
    await post().findByRole('textbox', { name: '댓글 초안' })
    await release()
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain('the post is closed'))
    expect(draft()).toBe('Late comment')
    expect(open.comments).toEqual([])
    expect(board.variablesOf('BoardCommentWriteMutation')).toHaveLength(1)
  })

  it('plays its media, and leaves out what it cannot play', async () => {
    openBoard([fakePost('p-1', { media: [
      { __typename: 'BoardPostMediaUrl', kind: 'AUDIO', name: null, url: 'https://example.com/a.mp3' },
      { __typename: 'BoardPostMediaUrl', kind: 'IMAGE', name: null, url: 'https://example.com/a.png' },
      { __typename: 'BoardPostMediaArtifact', kind: 'YOUTUBE', name: 'A stored file', sha256: 'd'.repeat(64), bytes: 4 },
    ] })])
    await screen.findByText('Body of p-1')
    expect(document.querySelector('audio')?.getAttribute('src')).toBe('https://example.com/a.mp3')
    expect(post().queryByText('A stored file')).toBeNull()
    expect(document.querySelector('[data-testid="board-typed-media"] img')).toBeNull()
  })

  it('only lets the reader vote on the other author’s entry in each thread', async () => {
    // The peer's id matches the reader's display name, not their account id.
    const me = 'acct-writer'
    const peer = 'sangsu'
    authSession.value = makeSignedInSession({ role: 'admin', accountId: me, displayName: peer })
    const theirReply = fakeComment('their-reply', { author: peer })
    const myPost = fakePost('mine', { author: me, votes: 4, comments: [theirReply] })
    const myReply = fakeComment('my-reply', { author: me, votes: 3 })
    const theirPost = fakePost('theirs', { author: peer, comments: [myReply] })
    openBoard([myPost, theirPost])
    await screen.findByText(theirReply.content)
    const thread = () => within(post().getByLabelText('댓글 스레드'))
    const ballots = () => post().queryAllByRole('button', { name: /^(추천 \d+|비추천)$/ })
    expect(post().getByText('▲ 4')).toBeTruthy()
    expect(ballots()).toHaveLength(2)
    press(thread().getByRole('button', { name: '추천 0' }))
    await waitFor(() => expect(theirReply.currentVote).toBe('UP'))
    expect(myPost.currentVote).toBe('NONE')

    press(list().getByText(theirPost.title))
    await screen.findByText(myReply.content)
    expect(thread().getByText('▲ 3')).toBeTruthy()
    expect(thread().queryByRole('button', { name: /추천/ })).toBeNull()
    expect(ballots()).toHaveLength(2)
    press(post().getByRole('button', { name: '비추천' }))
    await waitFor(() => expect(theirPost.currentVote).toBe('DOWN'))
    expect(myReply.currentVote).toBe('NONE')
    press(thread().getByRole('button', { name: '반응 추가' }))
    press(thread().getByRole('button', { name: '👍' }))
    await waitFor(() => expect(myReply.reactions).toEqual([{ emoji: '👍', count: 1, reacted: true }]))
    expect(board.variablesOf('BoardVotesCastMutation')).toHaveLength(2)
  })

  it('reads the same author again on a confirmed vote even when the stream is silent', async () => {
    const reply = fakeComment('c-1', { author: 'moon' })
    const original = fakePost('p-1', { author: reply.author, votes: 4, comments: [reply] })
    openBoard([original], undefined, () => { board.credits.set(reply.author, 9) })
    await screen.findByText(reply.content)
    const comments = () => within(post().getByLabelText('댓글 스레드'))
    expect(post().getAllByText('받은 추천 9')).toHaveLength(2)
    expect(post().getByRole('button', { name: '추천 4' })).toBeTruthy()
    write(post().getByRole('textbox'), 'Still writing')
    // Other people voted elsewhere while this page was open. Only the server has the sum.
    board.credits.set(reply.author, 12)
    press(comments().getByRole('button', { name: '추천 0' }))
    await comments().findByRole('button', { name: '추천 1' })
    await waitFor(() => expect(post().getAllByText('받은 추천 12')).toHaveLength(2))
    expect(board.variablesOf('BoardPostQuery')).toHaveLength(2)

    board.credits.set(reply.author, 11)
    press(comments().getByRole('button', { name: '비추천' }))
    announce()
    await comments().findByRole('button', { name: '추천 -1' })
    await waitFor(() => expect(post().getAllByText('받은 추천 11')).toHaveLength(2))
    expect(board.variablesOf('BoardPostQuery')).toHaveLength(3)
    expect(draft()).toBe('Still writing')

    board.refusal = 'entry not writable'
    press(comments().getByRole('button', { name: '추천 -1' }))
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain(board.refusal))
    expect(post().getAllByText('받은 추천 11')).toHaveLength(2)
    expect(reply.currentVote).toBe('DOWN')
  })

  it('keeps partial sums out of the thread and reads a commenter’s credits after a vote on another post', async () => {
    const reply = fakeComment('c-1', { author: 'moon', votes: 2 })
    openBoard([fakePost('p-1', { comments: [reply] })], undefined, () => {
      board.credits.set(reply.author, 8)
      board.unreadableSources = ['VOTES']
    })
    await screen.findByText(reply.content)
    expect(post().queryByText('받은 추천 8')).toBeNull()
    const disclosures = post().getAllByText('추천 합계 확인 불가')
    expect(disclosures).toHaveLength(2)
    for (const summary of disclosures) {
      fireEvent.click(summary)
      const expanded = summary.closest('details')
      expect(expanded?.open).toBe(true)
      expect(expanded?.textContent).toContain('투표 기록')
    }
    board.unreadableSources = ['REACTIONS']
    announce('p-2', 'vote.changed')
    const comments = within(post().getByLabelText('댓글 스레드'))
    await comments.findByText('받은 추천 8')
    expect(post().queryByText('추천 합계 확인 불가')).toBeNull()
    expect(post().getByText('받은 추천 0')).toBeTruthy()
    expect(comments.getByRole('button', { name: '추천 2' })).toBeTruthy()
    expect(board.variablesOf('BoardVotesCastMutation')).toEqual([])
  })

  it('does not keep the previous author’s credits when a list read replaces the author', async () => {
    const original = fakePost('p-1', { author: 'moon' })
    openBoard([original], undefined, () => {
      board.credits.set('moon', 9)
      board.credits.set('dawn', 2)
    })
    await post().findByText(original.body)
    const credit = () => screen.getByLabelText('게시글 상세').querySelector<HTMLDataElement>('data')?.value
    expect(credit()).toBe('9')
    board.posts[0] = { ...original, author: 'dawn' }
    const release = hold('BoardPostQuery')
    announce('p-2')
    await waitFor(() => expect(board.variablesOf('BoardPostQuery')).toHaveLength(2))
    expect(credit()).toBeUndefined()
    await release()
    await waitFor(() => expect(credit()).toBe('2'))
    expect(board.variablesOf('BoardPostQuery')).toHaveLength(2)
  })

  it('does not let a delayed list response restore a total the thread could not read', async () => {
    const reply = fakeComment('c-1', { author: 'moon' })
    openBoard([fakePost('p-1', { author: reply.author, comments: [reply] }), fakePost('p-2')], undefined,
      () => { board.credits.set(reply.author, 9) })
    await post().findByText(reply.content)
    expect(post().getAllByText('받은 추천 9')).toHaveLength(2)
    const other = fakePost('p-2', { title: 'Other post updated' })
    board.posts[1] = other
    let complete = () => {}
    const held = new Promise<void>(resolve => { complete = resolve })
    board.instead.set('BoardListQuery', async answer => {
      const earlier = answer()
      await held
      return earlier
    })
    board.instead.set('BoardPostQuery', answer => {
      board.unreadableSources = ['VOTES']
      const partial = answer()
      board.unreadableSources = []
      return partial
    })
    announce()
    await waitFor(() => expect(post().getAllByText('추천 합계 확인 불가')).toHaveLength(2))
    expect(list().queryByText(other.title)).toBeNull()
    complete()
    await list().findByText(other.title)
    expect(screen.getByLabelText('게시글 상세').querySelector('data')).toBeNull()
    expect(post().getAllByText('추천 합계 확인 불가')).toHaveLength(2)
    expect(board.variablesOf('BoardPostQuery')).toHaveLength(2)
  })

  it('withdraws old totals after a vote if refreshing its thread fails, without repeating the vote', async () => {
    const reply = fakeComment('c-1', { author: 'moon' })
    openBoard([fakePost('p-1', { comments: [reply] })], undefined, () => { board.credits.set(reply.author, 9) })
    await post().findByText(reply.content)
    write(post().getByRole('textbox'), 'unsubmitted')
    board.instead.set('BoardPostQuery', failing)
    board.credits.set(reply.author, 10)
    const comments = () => within(post().getByLabelText('댓글 스레드'))
    press(comments().getByRole('button', { name: '추천 0' }))
    const retry = await post().findByRole('button', { name: '다시 시도' })
    expect(reply.currentVote).toBe('UP')
    expect(screen.getByLabelText('게시글 상세').querySelector('data')).toBeNull()
    expect(draft()).toBe('unsubmitted')
    board.instead.delete('BoardPostQuery')
    press(retry)
    await comments().findByText('받은 추천 10')
    expect(board.variablesOf('BoardVotesCastMutation')).toHaveLength(1)
    expect(draft()).toBe('unsubmitted')
  })

  it('gives its votes without the buttons when they cannot be read', async () => {
    openBoard([fakePost('p-1', { votes: 4, currentVote: null })])
    await post().findByText('내 투표를 읽지 못했습니다.')
    expect(post().getByText('▲ 4')).toBeTruthy()
    expect(post().queryByRole('button', { name: /추천/ })).toBeNull()
  })

  it('shows a vote, a reaction and a pin as the Board answers them', async () => {
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    press(post().getByRole('button', { name: '추천 0' }))
    expect((await post().findByRole('button', { name: '추천 1' })).getAttribute('aria-pressed')).toBe('true')
    press(post().getByRole('button', { name: '반응 추가' }))
    press(post().getByRole('button', { name: '🔥' }))
    expect((await post().findByRole('button', { name: /🔥 1/ })).getAttribute('aria-pressed')).toBe('true')
    press(post().getByRole('button', { name: '고정' }))
    await post().findByRole('button', { name: '고정 해제' })

    board.refusal = 'the Board takes no writes'
    press(post().getByRole('button', { name: '비추천' }))
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain('the Board takes no writes'))
    expect(post().getByRole('button', { name: '추천 1' }).getAttribute('aria-pressed')).toBe('true')
  })

  it.each([
    { operation: 'BoardReactionsSetMutation', commentId: null },
    { operation: 'BoardVotesCastMutation', commentId: 'c+1&n=2' },
  ])('can reopen the target of a late $operation refusal without losing a new draft', async ({ operation, commentId }) => {
    const opened = vi.spyOn(window, 'open').mockReturnValue(null)
    const first = fakePost('earlier/one', { comments: commentId === null ? [] : [fakeComment(commentId)] })
    const second = fakePost('p-2', { reactions: [{ emoji: '🔥', count: 1, reacted: true }] })
    openBoard([first, second])
    await screen.findByText(first.body)
    const release = hold(operation)
    if (commentId === null) {
      press(post().getByRole('button', { name: '반응 추가' }))
      press(post().getByRole('button', { name: '🔥' }))
    } else {
      press(within(post().getByLabelText('댓글 스레드')).getByRole('button', { name: '추천 0' }))
    }
    await waitFor(() => expect(board.variablesOf(operation)).toHaveLength(1))
    press(list().getByText(second.title))
    await screen.findByText(second.body)
    write(post().getByRole('textbox'), 'Keep this here')
    board.refusal = 'writes paused'
    await release()
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain('writes paused'))
    const notice = shellToasts.value.at(-1)
    expect(opened).not.toHaveBeenCalled()
    expect(post().getByRole('button', { name: /🔥 1/ }).getAttribute('aria-pressed')).toBe('true')
    expect(notice?.message).toContain(first.postId)
    if (commentId !== null) expect(notice?.message).toContain(commentId)
    const action = notice?.action
    if (!action) throw new Error('the refusal gives no way back to its entry')
    action.run()
    expect(opened).toHaveBeenCalledTimes(1)
    const [address, target, features] = opened.mock.calls[0] ?? []
    expect([target, features]).toEqual(['_blank', 'noopener,noreferrer'])
    const route = resolveRoute(String(address))
    expect(route).toMatchObject({ workspace: 'knowledge', subroute: 'board', entityId: first.postId })
    expect(route.query.comment ?? null).toBe(commentId)
    expect(post().getByText(second.body)).toBeTruthy()
    expect(draft()).toBe('Keep this here')
    expect(board.variablesOf(operation)).toHaveLength(1)
    await act(async () => { bumpSessionEpoch() })
    // The new session reads the list and opens its first post afresh.
    await screen.findByText(first.body)
    expect(shellToasts.value).not.toContain(notice)
    action.run()
    expect(opened).toHaveBeenCalledTimes(1)
  })

  it('links a transport failure to the original comment without attempting the reaction again', async () => {
    const opened = vi.spyOn(window, 'open').mockReturnValue(null)
    const comment = fakeComment('c-1')
    openBoard([fakePost('p-1', { comments: [comment] })])
    await screen.findByText(comment.content)
    const operation = 'BoardReactionsSetMutation'
    board.instead.set(operation, failing)
    const thread = within(post().getByLabelText('댓글 스레드'))
    press(thread.getByRole('button', { name: '반응 추가' }))
    press(thread.getByRole('button', { name: '👍' }))
    await waitFor(() => expect(shellToasts.value.at(-1)?.tone).toBe('error'))
    const notice = shellToasts.value.at(-1)
    expect(notice?.message).toContain('👍')
    notice?.action?.run()
    const route = resolveRoute(String(opened.mock.calls[0]?.[0]))
    expect([route.entityId, route.query.comment]).toEqual(['p-1', comment.commentId])
    expect(board.variablesOf(operation)).toHaveLength(1)
    expect(comment.reactions).toEqual([])
  })

  it.each([
    { __typename: 'BoardPostDeleted', deletedId: btoa('BoardPost:p-2') },
    { __typename: 'BoardPostDeletionPending', goneId: btoa('BoardPost:p-2'), detail: 'storage pending' },
    { __typename: 'BoardPostDeletionPending', detail: 'missing removal observation' },
  ])('keeps both rows before Relay can apply an unrelated deletion receipt ($__typename)', async answer => {
    openBoard([fakePost('p-1'), fakePost('p-2')])
    await screen.findByText('Body of p-1')
    const releaseList = hold('BoardListQuery')
    const releasePost = hold('BoardPostQuery')
    const operation = 'BoardPostModerationDeleteMutation'
    board.instead.set(operation, () => Response.json({ data: { deleteBoardPost: answer } }))
    deleteIt()
    await waitFor(() => expect(shellToasts.value.at(-1)?.tone).toBe('error'))
    expect(list().getByText('Title of p-1')).toBeTruthy()
    expect(list().getByText('Title of p-2')).toBeTruthy()
    expect(post().getByText('Body of p-1')).toBeTruthy()
    expect(board.variablesOf(operation)).toHaveLength(1)
    await releaseList()
    await releasePost()
  })

  it('keeps an undecided deletion visible and reports a pending deletion separately', async () => {
    openBoard([fakePost('p-1'), fakePost('p-2')])
    await screen.findByText('Body of p-1')
    const operation = 'BoardPostModerationDeleteMutation'
    board.instead.set(operation, () => Response.json({
      data: { deleteBoardPost: { __typename: 'BoardPostDeletionPending', detail: 'decision pending', goneId: null } },
    }))
    deleteIt()
    await waitFor(() => expect(shellToasts.value.at(-1)?.tone).toBe('warning'))
    expect(list().getByText('Title of p-1')).toBeTruthy()
    expect(post().getByText('Body of p-1')).toBeTruthy()
    expect(board.variablesOf(operation)).toHaveLength(1)
  })

  it.each([
    { entry: null },
    { entry: { __typename: 'BoardPost', id: btoa('BoardPost:p-1'), currentVote: 'DOWN', votes: -1 } },
    { entry: { __typename: 'BoardPost', id: btoa('BoardPost:p-2'), currentVote: 'UP', votes: 7 } },
  ])('rereads an unconfirmed vote once and never applies the mismatched vote', async ({ entry }) => {
    openBoard([fakePost('p-1'), fakePost('p-2')])
    await screen.findByText('Body of p-1')
    const operation = 'BoardVotesCastMutation'
    board.instead.set(operation, () => Response.json({
      data: { castBoardVote: { __typename: 'BoardEntryWritten', entry } },
    }))
    const release = hold('BoardPostQuery')
    press(post().getByRole('button', { name: '추천 0' }))
    await waitFor(() => expect(board.variablesOf('BoardPostQuery')).toHaveLength(2))
    expect(shellToasts.value.at(-1)?.tone).toBe('error')
    const vote = () => post().getByRole('button', { name: '추천 0' }) as HTMLButtonElement
    expect(vote().getAttribute('aria-pressed')).toBe('false')
    expect(vote().disabled).toBe(true)
    await release()
    await waitFor(() => expect(vote().disabled).toBe(false))
    expect(board.variablesOf(operation)).toHaveLength(1)
  })

  it('keeps the old pin until a matching observation arrives and sends only one change', async () => {
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    const operation = 'BoardPostModerationPinMutation'
    const release = hold('BoardPostQuery')
    board.instead.set(operation, () => Response.json({
      data: { setBoardPostPinned: { __typename: 'BoardEntryWritten', entry: {
        __typename: 'BoardPost', id: btoa('BoardPost:p-1'), pinned: false,
      } } },
    }))
    const pin = () => post().getByRole('button', { name: '고정' }) as HTMLButtonElement
    press(pin())
    await waitFor(() => expect(board.variablesOf('BoardPostQuery')).toHaveLength(2))
    expect(pin().disabled).toBe(true)
    press(pin())
    expect(board.variablesOf(operation)).toHaveLength(1)
    await release()
    await waitFor(() => expect(pin().disabled).toBe(false))
  })

  it('does not unlock a reconciling pin mutation from a slow pre-write BoardPostQuery read', async () => {
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    const pin = () => post().getByRole('button', { name: '고정' }) as HTMLButtonElement
    expect(pin().disabled).toBe(false)

    // Start a slow pre-write BoardPostQuery via board notice before the pin write settles.
    const releasePreWriteRead = hold('BoardPostQuery')
    announce('p-1')
    await waitFor(() => expect(board.variablesOf('BoardPostQuery')).toHaveLength(2))

    // Advance wall-clock time so the reconciling timestamp is strictly later than the pre-write read's start.
    await new Promise((resolve) => setTimeout(resolve, 10))
    const postNodeId = btoa('BoardPost:p-1')
    await mutationOutbox.submit(
      {
        domain: 'board_pin',
        actionKind: 'set_board_post_pinned',
        targetId: postNodeId,
        expectedRevision: 'pinned:false',
        payload: { postId: postNodeId, pinned: true },
      },
      async () => err({ kind: 'network', status: null, code: 'network_down', message: 'offline', retryable: true }),
    )
    await waitFor(() => {
      expect(pin().disabled).toBe(true)
      expect(pin().getAttribute('data-reconciling')).toBe('true')
    })

    // The slow pre-write BoardPostQuery now arrives late: MUST NOT unlock the reconciling pin.
    await releasePreWriteRead()
    expect(mutationOutbox.isTargetReconciling('board_pin', postNodeId)).toBe(true)
    expect(pin().disabled).toBe(true)
    expect(pin().getAttribute('data-reconciling')).toBe('true')

    // A fresh post-write BoardPostQuery starts AFTER the reconciling timestamp and unlocks cleanly.
    announce('p-1')
    await waitFor(() => expect(board.variablesOf('BoardPostQuery')).toHaveLength(3))
    await waitFor(() => {
      expect(mutationOutbox.isTargetReconciling('board_pin', postNodeId)).toBe(false)
      expect(pin().disabled).toBe(false)
    })
  })

  it('rereads once after the result of a reaction write cannot be verified, without sending it again', async () => {
    const row = fakePost('p-1')
    openBoard([row])
    await screen.findByText(row.body)
    const operation = 'BoardReactionsSetMutation'
    board.instead.set(operation, () => Response.json({
      data: { setBoardReaction: { __typename: 'BoardEntryWritten', entry: {
        __typename: 'BoardPost', id: btoa('BoardPost:p-1'), supportedReactionEmojis: ['🔥'],
        reactions: [{ emoji: '🔥', count: 3, reacted: false }],
      } } },
    }))
    press(post().getByRole('button', { name: '반응 추가' }))
    press(post().getByRole('button', { name: '🔥' }))
    await waitFor(() => expect(shellToasts.value.at(-1)?.tone).toBe('error'))
    expect(post().queryByRole('button', { name: /🔥 3/ })).toBeNull()
    await waitFor(() => expect(board.variablesOf('BoardPostQuery')).toHaveLength(2))
    expect(board.variablesOf(operation)).toHaveLength(1)
  })

  it('goes from the list when it is deleted, which it asks about first', async () => {
    openBoard([fakePost('p-1'), fakePost('p-2')])
    await screen.findByText('Body of p-1')
    press(post().getByRole('button', { name: '삭제' }))
    press(within(post().getByRole('alertdialog')).getByRole('button', { name: '취소' }))
    expect(post().queryByRole('alertdialog')).toBeNull()

    // The posts of another filter are on their way. The list on the screen is the one that loses the row.
    const release = hold('BoardListQuery')
    press(list().getByRole('button', { name: '전체 글' }))
    deleteIt()
    await screen.findByText('Body of p-2')
    expect(list().queryByText('Title of p-1')).toBeNull()
    await release()
  })

  it('restores focus to cancel after a refused delete so Escape dismisses without stealing external focus', async () => {
    openBoard([fakePost('p-1'), fakePost('p-2')])
    await screen.findByText('Body of p-1')

    // Refused delete keeps alertdialog open and moves focus back to 취소 so Escape closes it
    press(post().getByRole('button', { name: '삭제' }))
    const dialog1 = post().getByRole('alertdialog')
    const cancel1 = within(dialog1).getByRole<HTMLButtonElement>('button', { name: '취소' })
    const confirm1 = within(dialog1).getByRole<HTMLButtonElement>('button', { name: '삭제 확인' })
    board.refusal = 'locked by policy'
    const release1 = hold('BoardPostModerationDeleteMutation')
    confirm1.focus()
    press(confirm1)
    await waitFor(() => expect(cancel1.disabled).toBe(true))
    await release1()
    await waitFor(() => expect(cancel1.disabled).toBe(false))
    expect(post().getByRole('alertdialog')).toBeTruthy()
    expect(document.activeElement).toBe(cancel1)
    fireEvent.keyDown(cancel1, { key: 'Escape' })
    expect(post().queryByRole('alertdialog')).toBeNull()

    // Does NOT steal focus when the operator moved focus elsewhere while delete was pending
    press(post().getByRole('button', { name: '삭제' }))
    const dialog2 = post().getByRole('alertdialog')
    const cancel2 = within(dialog2).getByRole<HTMLButtonElement>('button', { name: '취소' })
    const confirm2 = within(dialog2).getByRole<HTMLButtonElement>('button', { name: '삭제 확인' })
    const release2 = hold('BoardPostModerationDeleteMutation')
    press(confirm2)
    await waitFor(() => expect(cancel2.disabled).toBe(true))
    const commentBox = post().getByRole('textbox')
    commentBox.focus()
    expect(document.activeElement).toBe(commentBox)
    await release2()
    await waitFor(() => expect(cancel2.disabled).toBe(false))
    expect(post().getByRole('alertdialog')).toBeTruthy()
    expect(document.activeElement).toBe(commentBox)
    board.refusal = null
  })
})

describe('editing a post as its author', () => {
  const operation = 'BoardPostEditMutation'
  const mine = (id: string) => fakePost(id, { author: 'acct-admin-1' })
  const button = (name: string) => post().getByRole<HTMLButtonElement>('button', { name })
  const edit = async () => press(await post().findByRole('button', { name: '글 수정' }))
  const title = () => post().getByRole<HTMLInputElement>('textbox', { name: '제목 수정' })
  const body = () => post().getByRole<HTMLTextAreaElement>('textbox', { name: '본문 수정' })
  const save = () => button('수정 저장')

  it('saves once, reports missing recipients and keeps the post closed with the existing replies', async () => {
    const original = mine('p-mine')
    original.comments.push(fakeComment('keep'))
    original.closed = { closedBy: original.author, summary: 'resolved', successorId: null }
    openBoard([original])
    await edit()
    expect(title().value).toBe(original.title)
    expect(body().value).toBe(original.body)
    expect(save().disabled).toBe(true)
    write(title(), '   ')
    write(body(), 'See @nobody')
    expect(save().disabled).toBe(true)
    write(title(), 'Review')
    board.unresolvedRecipients = ['nobody']
    const release = hold(operation)
    const form = post().getByRole('form', { name: '글 수정' })
    fireEvent.submit(form)
    fireEvent.submit(form)
    await waitFor(() => expect(board.variablesOf(operation)).toHaveLength(1))
    expect(body().disabled).toBe(true)
    expect(button('수정 취소').disabled).toBe(true)
    await release()
    await post().findByRole('heading', { name: 'Review' })
    await list().findByText('Review')
    expect(board.variablesOf(operation)).toEqual([{ input: {
      postId: btoa('BoardPost:p-mine'), title: 'Review', body: 'See @nobody', expectedAuthorRevision: expect.any(String),
    } }])
    expect(shellToasts.value.at(-1)?.message).toContain('nobody')
    expect(post().getByText('Says keep')).toBeTruthy()
    expect(button('글 다시 열기')).toBeTruthy()
    expect(post().queryByRole('button', { name: '댓글 등록' })).toBeNull()
    await edit()
    expect(body().value).toBe('See @nobody')
  })

  it('cannot overwrite a new title with an unchanged one when editing the body', async () => {
    const original = mine('p-mine')
    openBoard([original])
    await edit()
    write(body(), 'my new paragraph')
    board.posts[0] = { ...original, title: 'Title from another tab' }
    press(save())
    await post().findByText('post changed')
    await post().findByRole('button', { name: '비교한 내용 반영' })
    expect(save().disabled).toBe(true)
    expect(body().value).toBe('my new paragraph')
    press(button('비교한 내용 반영'))
    expect(title().value).toBe('Title from another tab')
    expect(body().value).toBe('my new paragraph')
    press(save())
    await post().findByRole('button', { name: '글 수정' })
    await post().findByText('my new paragraph')
    expect(board.posts[0]).toMatchObject({ title: 'Title from another tab', body: 'my new paragraph' })
  })

  it('requires a choice for each competing field and checks again on the next change', async () => {
    const original = mine('p-mine')
    openBoard([original])
    await edit()
    write(title(), 'my title')
    write(body(), 'my paragraph')
    board.posts[0] = { ...original, title: 'different title', body: 'first concurrent edit' }
    announce(original.postId)
    await post().findByRole('button', { name: '저장된 제목 사용' })
    const titleDiff = post().getByRole('group', { name: '현재 저장된 제목' })
    const bodyDiff = post().getByRole('group', { name: '현재 저장된 본문' })
    expect(titleDiff.tabIndex).toBe(0)
    expect(bodyDiff.tabIndex).toBe(0)
    const apply = () => button('비교한 내용 반영')
    expect(apply().disabled).toBe(true)
    press(button('저장된 제목 사용'))
    expect(apply().disabled).toBe(true)
    press(button('내 본문 유지'))
    expect(apply().disabled).toBe(false)
    board.posts[0] = { ...original, title: 'different title', body: 'second concurrent edit' }
    announce(original.postId)
    await post().findByRole('button', { name: '내 본문 유지' })
    expect(apply().disabled).toBe(true)
    fireEvent.submit(post().getByRole('form', { name: '글 수정' }))
    expect(board.variablesOf(operation)).toHaveLength(0)
    press(button('내 본문 유지'))
    press(apply())
    press(save())
    await post().findByRole('button', { name: '글 수정' })
    await post().findByRole('heading', { name: 'different title' })
    await post().findByText('my paragraph')
    expect(board.posts[0]).toMatchObject({ title: 'different title', body: 'my paragraph' })
    expect(board.variablesOf(operation)).toHaveLength(1)
  })

  it('keeps a draft after losing the reply and will not resubmit text already saved', async () => {
    openBoard([mine('p-mine')])
    await edit()
    write(body(), 'a single edit')
    board.instead.set(operation, answer => { answer(); return failing() })
    press(save())
    await post().findByText(/저장 결과를 확인하지 못했습니다/)
    press(await post().findByRole('button', { name: '비교한 내용 반영' }))
    expect(body().value).toBe('a single edit')
    expect(save().disabled).toBe(true)
    expect(board.variablesOf(operation)).toHaveLength(1)
    press(button('수정 취소'))
    await post().findByText('a single edit')
  })

  it('only retries a read while a lost edit is unconfirmed, including when the read fails', async () => {
    const original = mine('p-mine')
    openBoard([original])
    await edit()
    write(body(), 'still my draft')
    let failRead = () => {}
    const pending = new Promise<Response>(resolve => { failRead = () => resolve(failing()) })
    board.instead.set('BoardPostQuery', () => pending)
    board.instead.set(operation, failing)
    press(save())
    await post().findByText(/저장 결과를 확인하지 못했습니다/)
    await waitFor(() => expect(board.variablesOf('BoardPostQuery')).toHaveLength(2))
    const cannotSave = () => {
      expect(save().disabled).toBe(true)
      expect(body().value).toBe('still my draft')
      fireEvent.submit(post().getByRole('form', { name: '글 수정' }))
      expect(board.variablesOf(operation)).toHaveLength(1)
    }
    cannotSave()
    await act(async () => { failRead(); await pending })
    await post().findByRole('button', { name: '다시 시도' })
    cannotSave()
    const release = hold('BoardPostQuery')
    press(button('글 다시 읽기'))
    await waitFor(() => expect(board.variablesOf('BoardPostQuery')).toHaveLength(3))
    cannotSave()
    await release()
    await waitFor(() => expect(save().disabled).toBe(false))
    expect(board.variablesOf(operation)).toHaveLength(1)
    board.instead.delete(operation)
    press(save())
    await post().findByRole('button', { name: '글 수정' })
    await post().findByText('still my draft')
    expect(board.variablesOf(operation)).toHaveLength(2)
  })

  it('does not close an editor for a different post when an earlier write completes', async () => {
    const next = mine('p-next')
    openBoard([mine('p-first'), next])
    await edit()
    write(body(), 'sent in the first editor')
    const release = hold(operation)
    press(save())
    await waitFor(() => expect(board.variablesOf(operation)).toHaveLength(1))
    press(list().getByText(next.title))
    await post().findByText(next.body)
    await edit()
    write(body(), 'unfinished second edit')
    await release()
    await waitFor(() => expect(board.posts[0]?.body).toBe('sent in the first editor'))
    expect(body().value).toBe('unfinished second edit')
    expect(title().value).toBe(next.title)
  })
})

describe('closing a post as its author', () => {
  const close = 'BoardPostClosureCloseMutation'
  const reopen = 'BoardPostClosureReopenMutation'
  const mine = () => fakePost('p-mine', { author: 'acct-admin-1', comments: [fakeComment('before')] })
  const button = (name: string) => post().getByRole<HTMLButtonElement>('button', { name })
  const summary = () => post().getByRole<HTMLTextAreaElement>('textbox', { name: '닫는 이유와 결론' })
  const begin = async () => press(await post().findByRole('button', { name: '글 닫기' }))

  it('does not change the newly selected thread when a late close names it', async () => {
    const original = mine()
    const next = fakePost('p-next')
    openBoard([original, next])
    await begin()
    write(summary(), 'first decision')
    const reply = holdReply(close, { closeBoardPost: {
      __typename: 'BoardEntryWritten', __isBoardEntryWriteResult: 'BoardEntryWritten',
      entry: { __typename: 'BoardPost', id: btoa('BoardPost:p-next'),
        closed: { summary: 'first decision' }, successor: null },
    } })
    press(button('닫기 확인'))
    await waitFor(() => expect(board.variablesOf(close)).toHaveLength(1))
    press(list().getByText(next.title))
    await post().findByText(next.body)
    write(post().getByRole('textbox'), 'unfinished reply')
    const release = hold('BoardListQuery')
    await reply()
    await waitFor(() => expect(board.variablesOf('BoardListQuery')).toHaveLength(2))
    expect(draft()).toBe('unfinished reply')
    expect(post().getByText(next.body)).toBeTruthy()
    expect(list().getByText(original.title)).toBeTruthy()
    expect(list().getByText(next.title)).toBeTruthy()
    expect(shellToasts.value.at(-1)?.tone).toBe('error')
    expect(board.variablesOf(close)).toHaveLength(1)
    await release()
  })

  it('retains a reopen decision if the receipt still reports a closed post', async () => {
    const row = mine()
    row.closed = { closedBy: row.author, summary: 'still closed', successorId: null }
    openBoard([row], '/knowledge/board/p-mine')
    press(await post().findByRole('button', { name: '글 다시 열기' }))
    const reply = holdReply(reopen, { reopenBoardPost: {
      __typename: 'BoardEntryWritten', __isBoardEntryWriteResult: 'BoardEntryWritten',
      entry: { __typename: 'BoardPost', id: btoa('BoardPost:p-mine'),
        closed: { summary: 'still closed' }, successor: null },
    } })
    press(button('다시 열기 확인'))
    await waitFor(() => expect(board.variablesOf(reopen)).toHaveLength(1))
    await reply()
    await post().findByRole('alert')
    expect(button('다시 열기 확인')).toBeTruthy()
    expect(post().queryByRole('button', { name: '댓글 등록' })).toBeNull()
    expect(board.variablesOf(reopen)).toHaveLength(1)
  })

  it('closes once, links the next post and allows another comment only after reopening', async () => {
    const original = mine()
    const next = fakePost('p-next')
    openBoard([original, next])
    await begin()
    write(summary(), '   ')
    expect(button('닫기 확인').disabled).toBe(true)
    write(summary(), '  다음 글에서 계속합니다.  ')
    write(post().getByLabelText('이어지는 글 번호 (선택)'), '  p-next  ')
    const release = hold(close)
    const closing = post().getByRole('form', { name: '글 닫기' })
    fireEvent.submit(closing)
    fireEvent.submit(closing)
    await waitFor(() => expect(board.variablesOf(close)).toHaveLength(1))
    expect(summary().disabled).toBe(true)
    expect(original.closed).toBeNull()
    await release()
    await post().findByText('다음 글에서 계속합니다.')
    expect(board.variablesOf(close)).toEqual([{ input: {
      postId: btoa('BoardPost:p-mine'), summary: '다음 글에서 계속합니다.', successorPostId: 'p-next',
      expectedAuthorRevision: expect.any(String),
    } }])
    expect(button(next.title)).toBeTruthy()
    expect(post().getByText('Says before')).toBeTruthy()
    expect(post().queryByRole('button', { name: '댓글 등록' })).toBeNull()
    await waitFor(() => expect(list().queryByText(original.title)).toBeNull())

    press(button('글 다시 열기'))
    press(button('취소'))
    expect(board.variablesOf(reopen)).toEqual([])
    press(button('글 다시 열기'))
    press(button('다시 열기 확인'))
    await post().findByRole('button', { name: '댓글 등록' })
    expect(original.closed).toBeNull()
    expect(post().queryByText('다음 글에서 계속합니다.')).toBeNull()
    expect(post().queryByRole('button', { name: next.title })).toBeNull()
    await list().findByText(original.title)
    write(post().getByRole('textbox'), 'after reopening')
    press(submitComment())
    await post().findByText('after reopening')
    expect(original.comments.map(one => one.content)).toEqual(['Says before', 'after reopening'])
  })

  it('keeps the draft through a refusal and only reuses it with an explicitly reviewed revision', async () => {
    const original = mine()
    openBoard([original])
    await begin()
    write(summary(), '남겨 둘 결론')
    board.posts[0] = { ...original, body: 'a different question' }
    press(button('닫기 확인'))
    await post().findByText('post changed')
    await post().findByText('a different question')
    expect(summary().value).toBe('남겨 둘 결론')
    expect(button('닫기 확인').disabled).toBe(true)
    fireEvent.submit(post().getByRole('form', { name: '글 닫기' }))
    expect(board.variablesOf(close)).toHaveLength(1)
    press(button('현재 글을 확인했습니다'))
    press(button('닫기 확인'))
    await post().findByRole('button', { name: '글 다시 열기' })
    expect(board.posts[0]?.closed?.summary).toBe('남겨 둘 결론')
    expect(board.posts[0]?.closed?.successorId).toBeNull()
  })

  it('rereads after a lost receipt without resending or dropping the decision', async () => {
    const original = mine()
    openBoard([original])
    await begin()
    write(summary(), '결론')
    board.instead.set(close, answer => { answer(); return failing() })
    press(button('닫기 확인'))
    await post().findByText(/저장 결과를 확인하지 못했습니다/)
    await post().findByText(/새 댓글을 달 수 없습니다/)
    expect(summary().value).toBe('결론')
    expect(button('닫기 확인').disabled).toBe(true)
    expect(board.variablesOf(close)).toHaveLength(1)
    press(button('취소'))
    expect(button('글 다시 열기')).toBeTruthy()
  })

  it('does not let a failed read after a lost close unlock a different author form', async () => {
    openBoard([mine()])
    await begin()
    write(summary(), '첫 결론')
    board.instead.set('BoardPostQuery', failing)
    board.instead.set(close, failing)
    press(button('닫기 확인'))
    await post().findByRole('button', { name: '다시 시도' })
    expect(summary().value).toBe('첫 결론')
    expect(button('닫기 확인').disabled).toBe(true)
    press(button('취소'))
    press(button('글 수정'))
    write(post().getByLabelText('본문 수정'), 'later edit')
    expect(button('수정 저장').disabled).toBe(true)
    fireEvent.submit(post().getByRole('form', { name: '글 수정' }))
    expect(board.variablesOf('BoardPostEditMutation')).toEqual([])
    board.instead.delete('BoardPostQuery')
    press(button('다시 시도'))
    await waitFor(() => expect(button('수정 저장').disabled).toBe(false))
    expect(board.variablesOf(close)).toHaveLength(1)
  })

  it('does not repeat a lost close when another tab has already reopened the same text', async () => {
    const original = mine()
    openBoard([original])
    await begin()
    write(summary(), '이전 결론')
    board.instead.set(close, answer => {
      answer()
      expect(original.closed?.summary).toBe('이전 결론')
      original.closed = null
      original.authorChanges++
      return failing()
    })
    press(button('닫기 확인'))
    await post().findByText(/저장 결과를 확인하지 못했습니다/)
    await post().findByRole('button', { name: '현재 글을 확인했습니다' })
    expect(summary().value).toBe('이전 결론')
    expect(button('닫기 확인').disabled).toBe(true)
    fireEvent.submit(post().getByRole('form', { name: '글 닫기' }))
    expect(board.variablesOf(close)).toHaveLength(1)
    expect(original.closed).toBeNull()
    expect(submitComment()).toBeTruthy()
  })

  it('keeps author actions off another admin’s screen even with the same display name', async () => {
    authSession.value = makeSignedInSession({ accountId: 'another', displayName: mine().author })
    openBoard([mine()])
    await post().findByText('Says before')
    expect(button('고정')).toBeTruthy()
    expect(post().queryByRole('button', { name: '글 수정' })).toBeNull()
    expect(post().queryByRole('button', { name: '글 닫기' })).toBeNull()
  })

  it('keeps a shared read-only view read-only for its author', async () => {
    authSession.value = makeSignedInSession({ contentAccess: 'shared_read_only' })
    openBoard([mine()])
    await post().findByText('Says before')
    expect(post().queryByRole('button', { name: '글 수정' })).toBeNull()
    expect(post().queryByRole('button', { name: '글 닫기' })).toBeNull()
  })
})

describe('the comments', () => {
  it('blocks same-tick double-submit on the comment composer and scopes aria-invalid to empty validation', async () => {
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    const box = post().getByRole<HTMLTextAreaElement>('textbox', { name: '댓글 내용' })
    const form = box.closest('form')!

    // Empty submit sets aria-invalid="true" and links alert via aria-describedby; typing clears both
    fireEvent.submit(form)
    const emptyAlert = post().getByRole('alert')
    expect(box.getAttribute('aria-invalid')).toBe('true')
    expect(box.getAttribute('aria-describedby')).toBe(emptyAlert.id)
    write(box, 'Double submit guard')
    expect(box.getAttribute('aria-invalid')).toBeNull()
    expect(post().queryByRole('alert')).toBeNull()

    // Same-tick double-submit dispatches only one BoardCommentWriteMutation
    const release = hold('BoardCommentWriteMutation')
    fireEvent.submit(form)
    fireEvent.submit(form)
    await waitFor(() => expect(board.variablesOf('BoardCommentWriteMutation')).toHaveLength(1))
    await release()
    await screen.findByText('Double submit guard')
    expect(board.variablesOf('BoardCommentWriteMutation')).toHaveLength(1)

    // Server refusal links alert via aria-describedby without marking the textarea aria-invalid
    board.refusal = 'writes paused'
    write(box, 'Will fail on server')
    fireEvent.submit(form)
    const serverAlert = await post().findByRole('alert')
    expect(box.getAttribute('aria-invalid')).toBeNull()
    expect(box.getAttribute('aria-describedby')).toBe(serverAlert.id)
    board.refusal = null
  })

  /** The button that reads the missing comments stands between these two. */
  const expectMissingBetween = (before: string, after: string) => {
    const button = post().getByRole('button', { name: /댓글 더 불러오기/ })
    expect(button.compareDocumentPosition(post().getByText(before))).toBe(Node.DOCUMENT_POSITION_PRECEDING)
    expect(button.compareDocumentPosition(post().getByText(after))).toBe(Node.DOCUMENT_POSITION_FOLLOWING)
  }

  it('stand at a linked comment that is on no loaded page, under the one it answers and past the missing ones', async () => {
    const comments = thread(90)
    comments[80] = { ...comments[80]!, parentId: 'c-70' }
    openBoard([fakePost('p-1', { comments })], '/knowledge/board/p-1?comment=c-80')
    await screen.findByText('Says c-80')
    expect(post().getByText('Says c-70')).toBeTruthy()
    expect(post().queryByText('Says c-60')).toBeNull()
    expect(document.querySelector('[aria-current="location"]')?.textContent).toContain('Says c-80')
    expectMissingBetween('Says c-39', 'Says c-70')
  })

  it('uses the latest page total for earlier and linked comments by the same author', async () => {
    const comments = thread(81).map((row) => ['c-0', 'c-40', 'c-80'].includes(row.commentId)
      ? { ...row, author: 'moon' } : row)
    openBoard([fakePost('p-1', { comments })], '/knowledge/board/p-1?comment=c-80', () => {
      board.credits.set('moon', 9)
    })
    await post().findByText('Says c-80')
    const credit = (index: number) => post().getByText(`Says c-${index}`)
      .closest('.kn-comment')?.querySelector<HTMLDataElement>('data')?.value
    expect([credit(0), credit(80)]).toEqual(['9', '9'])
    board.credits.set('moon', 12)
    press(post().getByRole('button', { name: /댓글 더 불러오기/ }))
    await post().findByText('Says c-79')
    expect([credit(0), credit(40), credit(80)]).toEqual(['12', '12', '12'])

    board.unreadableSources = ['VOTES']
    press(post().getByRole('button', { name: /댓글 더 불러오기/ }))
    await waitFor(() => expect(screen.getByLabelText('게시글 상세').querySelector('data')).toBeNull())
    expect(post().getByText('Says c-0')).toBeTruthy()
    expect(board.variablesOf('BoardCommentsPageQuery')).toMatchObject([{ cursor: 'c-39' }, { cursor: 'c-79' }])
    expect(board.variablesOf('BoardPostQuery')).toHaveLength(1)
  })

  it('restores only authors read since an incomplete middle page, then all after a fresh thread read', async () => {
    const comments = thread(81).map((row, index) => ({
      ...row, author: index === 0 ? 'moon' : index === 1 || index === 80 ? 'sky' : 'dawn',
    }))
    openBoard([fakePost('p-1', { author: 'sun', comments })], undefined, () => {
      board.credits.set('moon', 9)
      board.credits.set('sky', 4)
    })
    const comment = (index: number) => post().getByText(`Says c-${index}`).closest('.kn-comment')
    const credit = (index: number) => comment(index)?.querySelector<HTMLDataElement>('data')?.value
    await post().findByText('Says c-39')
    expect([credit(0), credit(1)]).toEqual(['9', '4'])
    board.unreadableSources = ['VOTES']
    press(post().getByRole('button', { name: /댓글 더 불러오기/ }))
    await post().findByText('Says c-79')
    expect(credit(0)).toBeUndefined()
    board.unreadableSources = []
    board.credits.set('moon', 13)
    board.credits.set('sky', 6)
    press(post().getByRole('button', { name: /댓글 더 불러오기/ }))
    await post().findByText('Says c-80')
    expect(credit(0)).toBeUndefined()
    expect(comment(0)?.querySelector('summary')).toBeTruthy()
    expect([credit(1), credit(80)]).toEqual(['6', '6'])
    expect(board.variablesOf('BoardPostQuery')).toHaveLength(1)
    announce('p-1', 'vote.changed')
    await waitFor(() => expect(credit(0)).toBe('13'))
    expect(post().queryByText('추천 합계 확인 불가')).toBeNull()
  })

  it('come a page at a time, and those that came stay when the post is read again', async () => {
    openBoard([fakePost('p-1', { comments: thread(90) })])
    await screen.findByText('Says c-39')
    press(post().getByRole('button', { name: /댓글 더 불러오기/ }))
    await screen.findByText('Says c-79')
    announce('p-1')
    await waitFor(() => expect(board.variablesOf('BoardPostQuery').at(-1)).toMatchObject({ count: 80 }))
    expect(post().getByText('Says c-79')).toBeTruthy()
    expect(post().queryByText('Says c-80')).toBeNull()
  })

  it('withdraws the thread when the next page has no post, then reads its replacement from the beginning', async () => {
    openBoard([fakePost('p-1', { comments: thread(41) })])
    await screen.findByText('Says c-39')
    board.posts.pop()
    press(post().getByRole('button', { name: /댓글 더 불러오기/ }))
    const retry = await post().findByRole('button', { name: '다시 시도' })
    expect(post().queryByText('Says c-39')).toBeNull()
    expect(post().queryByText('Body of p-1')).toBeNull()
    expect(post().queryByRole('textbox')).toBeNull()
    board.instead.set('BoardPostQuery', failing)
    press(retry)
    await waitFor(() => expect(post().getByRole('alert').textContent).toContain('the Board is away'))
    expect(post().queryByText('Title of p-1')).toBeNull()
    expect(post().queryByText('Body of p-1')).toBeNull()
    board.instead.delete('BoardPostQuery')
    board.posts.push(fakePost('p-1', { comments: [fakeComment('restored')] }))
    press(post().getByRole('button', { name: '다시 시도' }))
    await post().findByText('Says restored')
    expect(post().queryByText('Says c-39')).toBeNull()
    expect(board.variablesOf('BoardPostQuery').at(-1)).toMatchObject({ postId: 'p-1', count: 40 })
  })

  it('keeps a draft on a page outage but withdraws the thread when the next page is refused', async () => {
    const reader = makeSignedInSession({ role: 'admin' })
    authSession.value = reader
    openBoard([fakePost('p-1', { comments: thread(41) }), fakePost('p-2')])
    await screen.findByText('Says c-39')
    press(list().getByText('Title of p-2'))
    await post().findByText('Body of p-2')
    press(list().getByText('Title of p-1'))
    await post().findByText('Says c-39')
    keepReader(reader)
    write(post().getByRole('textbox'), 'working reply')
    const more = () => press(post().getByRole('button', { name: /댓글 더 불러오기/ }))
    board.instead.set('BoardCommentsPageQuery', failing)
    more()
    await post().findByRole('alert')
    expect(post().getByText('Says c-39')).toBeTruthy()
    expect(draft()).toBe('working reply')

    board.instead.set('BoardCommentsPageQuery', () => Response.json({
      data: { node: null },
      errors: [{ message: 'Board read denied', extensions: { code: 'FORBIDDEN' } }],
    }))
    more()
    const retry = await screen.findByRole('button', { name: '다시 시도' })
    expect(document.activeElement).toBe(retry)
    expect(screen.queryByText('Title of p-2')).toBeNull()
    expect(screen.queryByText('Body of p-1')).toBeNull()
    expect(screen.queryByText('Says c-39')).toBeNull()
    expect(screen.queryByRole('textbox')).toBeNull()

    // Neither the refused thread nor the other one may use its earlier answer on retry.
    const release = hold('BoardPostQuery')
    press(retry)
    const other = await list().findByText('Title of p-2')
    expect(post().queryByText('Says c-39')).toBeNull()
    press(other)
    expect(post().queryByText('Body of p-2')).toBeNull()
    expect(post().queryByRole('textbox')).toBeNull()
    await release()
    await post().findByText('Body of p-2')
    press(list().getByText('Title of p-1'))
    await post().findByText('Says c-39')
    expect(draft()).toBe('')
  })

  it('stay loaded while another post is open', async () => {
    const shown = new Set<PreloadedQuery<BoardPostQuery>>()
    const readAfterRelease: string[] = []
    const draw = postPane.BoardPostPane
    vi.spyOn(postPane, 'BoardPostPane').mockImplementation((props) => {
      const { queryRef, waiting } = props.live
      if (queryRef && !waiting) {
        shown.add(queryRef)
        if (queryRef.isDisposed) readAfterRelease.push(queryRef.variables.postId)
      }
      return draw(props)
    })
    const view = openBoard([fakePost('p-1', { comments: thread(90) }), fakePost('p-2')])
    await screen.findByText('Says c-39')
    press(post().getByRole('button', { name: /댓글 더 불러오기/ }))
    await screen.findByText('Says c-79')
    press(list().getByText('Title of p-2'))
    // Back in the moment p-2 is drawn, before the effects of that draw have run.
    await waitFor(() => {
      screen.getByText('Body of p-2')
      press(list().getByText('Title of p-1'))
    })
    expect(post().getByText('Says c-79')).toBeTruthy()
    await waitFor(() => expect(board.variablesOf('BoardPostQuery').at(-1)).toMatchObject({ postId: 'p-1', count: 80 }))
    expect(readAfterRelease).toEqual([])
    const retained = () => [...shown].filter(ref => !ref.isDisposed).map(ref => ref.variables.postId)
    expect([...shown].some(ref => ref.variables.postId === 'p-2')).toBe(true)
    await waitFor(() => expect(retained()).toEqual(['p-1']))
    view.unmount()
    expect(retained()).toEqual([])
  })

  it('all stay when two are written in a row and a page was on its way', async () => {
    openBoard([fakePost('p-1', { comments: thread(60) })])
    await screen.findByText('Says c-39')
    const release = hold('BoardCommentsPageQuery')
    press(post().getByRole('button', { name: /댓글 더 불러오기/ }))
    for (const said of ['My first', 'My second']) {
      write(post().getByRole('textbox'), said)
      press(post().getByRole('button', { name: '댓글 등록' }))
      await waitFor(() => expect(post().getByText(said).closest('[aria-current="location"]')).not.toBeNull())
    }
    await release()
    announce('p-1')
    await waitFor(() => expect(board.variablesOf('BoardPostQuery').length).toBeGreaterThan(3))
    for (const said of ['Says c-59', 'My first', 'My second']) expect(post().getByText(said)).toBeTruthy()
  })

  it('leave alone what is typed while one of them is sent, and which comment it answers', async () => {
    openBoard([fakePost('p-1', { comments: [fakeComment('c-1')] })])
    await screen.findByText('Says c-1')
    const release = hold('BoardCommentWriteMutation')
    press(post().getByRole('button', { name: '답글' }))
    write(post().getByRole('textbox'), 'first')
    press(post().getByRole('button', { name: '댓글 등록' }))
    write(post().getByRole('textbox'), 'second')
    await release()
    await post().findByText('first')
    expect(draft()).toBe('second')

    await waitFor(() => expect(post().getByRole<HTMLButtonElement>('button', { name: '댓글 등록' }).disabled).toBe(false))
    press(post().getByRole('button', { name: '댓글 등록' }))
    await waitFor(() => expect(draft()).toBe(''))
    expect(board.posts[0]?.comments.map((one) => one.parentId)).toEqual([null, 'c-1', 'c-1'])
  })

  it('keeps the same words when the reader has chosen a reply target since sending them', async () => {
    openBoard([fakePost('p-1', { comments: [fakeComment('c-1')] })])
    await screen.findByText('Says c-1')
    const release = await holdComment('I agree')
    press(post().getByRole('button', { name: '답글' }))
    await release()
    await waitFor(() => expect(submitComment().hasAttribute('disabled')).toBe(false))
    expect(draft()).toBe('I agree')
    press(submitComment())
    await waitFor(() => expect(draft()).toBe(''))
    expect(board.posts[0]?.comments.map(({ parentId }) => parentId)).toEqual([null, null, 'c-1'])
  })

  it('preserves a comment edited back to the submitted text', async () => {
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    const release = await holdComment('first')
    write(post().getByRole('textbox'), 'second')
    write(post().getByRole('textbox'), 'first')
    await release()
    await waitFor(() => expect(submitComment().hasAttribute('disabled')).toBe(false))
    expect(board.posts[0]?.comments.map(comment => comment.content)).toEqual(['first'])
    expect(draft()).toBe('first')
  })

  it('keeps the refusal of a previous comment out of the edited draft', async () => {
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    const release = await holdComment('first')
    write(post().getByRole('textbox'), 'next')
    board.refusal = 'the post is closed'
    await release()
    await waitFor(() => expect(shellToasts.value.map(toast => toast.message).join()).toContain('the post is closed'))
    expect(post().queryByRole('alert')).toBeNull()
    expect(draft()).toBe('next')
  })

  it('keep an answer on the screen when the pages it stands behind are not loaded', async () => {
    openBoard([fakePost('p-1', { comments: thread(90) })])
    await screen.findByText('Says c-39')
    press(post().getAllByRole('button', { name: '답글' })[0]!)
    write(post().getByRole('textbox'), 'My answer')
    const release = hold('BoardPostQuery')
    press(post().getByRole('button', { name: '댓글 등록' }))
    await post().findByText('My answer')
    expectMissingBetween('Says c-39', 'My answer')
    await release()
    await waitFor(() => expect(post().getByText('My answer').closest('[aria-current="location"]')).not.toBeNull())
    expect(board.posts[0]?.comments.at(-1)).toMatchObject({ parentId: 'c-0' })

    announce('p-1')
    await waitFor(() => expect(board.variablesOf('BoardPostQuery').length).toBeGreaterThan(2))
    expect(post().getByText('My answer')).toBeTruthy()
    expect(draft()).toBe('')
  })

  it('tell of a comment the Board did not take after another post was opened', async () => {
    openBoard([fakePost('p-1'), fakePost('p-2')])
    await screen.findByText('Body of p-1')
    write(post().getByRole('textbox'), 'Too late')
    const release = hold('BoardCommentWriteMutation')
    press(post().getByRole('button', { name: '댓글 등록' }))
    press(list().getByText('Title of p-2'))
    await screen.findByText('Body of p-2')

    board.refusal = 'the post is closed'
    await release()
    await waitFor(() => expect(shellToasts.value.map((toast) => toast.message).join()).toContain('the post is closed'))
  })

  it('keep a draft the Board did not take', async () => {
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    board.refusal = 'the Board takes no writes'
    write(post().getByRole('textbox'), 'My comment')
    press(post().getByRole('button', { name: '댓글 등록' }))
    await post().findByText(/the Board takes no writes/)
    expect(draft()).toBe('My comment')
  })
})

describe('files', () => {
  const sha256 = 'a'.repeat(64)
  const attachmentId = `att_${sha256}`
  const image = new File([new Uint8Array(8)], 'shot.png', { type: 'image/png' })
  type UploadAnswer = (request: RequestInit) => Response | Promise<Response>
  /** Answers uploads beside the Board. */
  const uploads = (answer: UploadAnswer) => vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    if (!String(input).includes('/api/v1/attachments')) return board.fetch(input, init)
    return init?.method === 'POST' ? answer(init) : new Response(null, { status: 404 })
  })
  const attach = () => fireEvent.change(post().getByTestId('attachment-file-input'), { target: { files: [image] } })
  const chip = (status: string) => waitFor(() =>
    expect(post().getByTestId('attachment-chip').getAttribute('data-status')).toBe(status))

  function uploadedFile(init: RequestInit, filename: string, hash: string) {
    return storedUpload(init, { attachment_id: `att_${hash}`, mime_type: 'image/png', kind: 'image', filename })
  }
  const uploaded = (init: RequestInit) => uploadedFile(init, 'shot.png', sha256)

  it('checks a previous Direct send without replacing the current workspace post or its upload', async () => {
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    press(list().getByRole('button', { name: /새 글/ }))
    const title = () => list().getByPlaceholderText<HTMLInputElement>('제목')
    const body = () => list().getByPlaceholderText<HTMLTextAreaElement>(/Markdown/)
    press(list().getByRole('radio', { name: '지정한 수신자' }))
    write(title(), 'Warehouse')
    write(body(), '@alice actual count')
    board.directRecipients = ['alice']
    const direct = 'BoardDirectCreateMutation'
    board.instead.set(direct, answer => {
      answer()
      return failing()
    })
    press(list().getByRole('button', { name: '수신자 확인' }))
    press(await list().findByRole('button', { name: '이 수신자에게 게시' }))
    await list().findByRole('button', { name: '전송 결과 확인' })
    const saved = board.posts[0]
    const release = hold(direct)
    press(list().getByRole('radio', { name: '작업공간 구성원 모두' }))
    write(title(), 'Sketch')
    write(body(), 'My revised plan')
    uploads(uploaded)
    fireEvent.change(list().getByTestId('attachment-file-input'), { target: { files: [image] } })
    await waitFor(() => expect(list().getByTestId('attachment-chip').getAttribute('data-status')).toBe('ready'))

    press(list().getByText('Warehouse', { selector: 'summary' }))
    const previous = list().getByRole('button', { name: 'Warehouse 전송 결과 확인', description: /@alice actual count/ })
    press(previous)
    press(previous)
    await waitFor(() => expect(board.variablesOf(direct)).toHaveLength(2))
    await release()
    await waitFor(() => expect(list().queryByRole('button', { name: 'Warehouse 전송 결과 확인' })).toBeNull())
    expect(board.variablesOf(direct)[1]).toMatchObject({ input: {
      title: 'Warehouse', body: '@alice actual count', confirmedTargets: ['alice'], submission: { mode: 'RECOVER' },
    } })
    expect(board.posts[0]).toBe(saved)
    expect(board.posts).toHaveLength(2)
    expect(board.variablesOf(creation)).toEqual([])
    press(send())
    await waitFor(() => expect(board.variablesOf(creation)).toEqual([{ input: {
      title: 'Sketch', body: 'My revised plan', hearth: null, attachmentIds: [attachmentId],
    } }]))
  })

  it('distinguishes a failed upload from a saved attachment when a post closes', async () => {
    const open = fakePost('p-1')
    openBoard([open])
    await screen.findByText('Body of p-1')
    uploads(() => Response.json({ ok: false, error: 'no room' }, { status: 507 }))
    attach()
    await chip('error')
    open.closed = { closedBy: open.author, summary: null, successorId: null }
    announce(open.postId)
    await waitFor(() => expect(post().queryByTestId('attachment-file-input')).toBeNull())
    expect(post().getByRole('alert').textContent).toContain(image.name)
    expect(board.variablesOf('BoardCommentWriteMutation')).toEqual([])
  })

  it('leaves a reply readable and aborts its pending upload when the post closes', async () => {
    const open = fakePost('p-1', { comments: [fakeComment('c-1')] })
    openBoard([open, fakePost('p-2')])
    await screen.findByText('Says c-1')
    press(post().getByRole('button', { name: '답글' }))
    const text = '  Keep this reply.\nWith its spacing.  '
    write(post().getByRole('textbox'), text)
    uploads(uploaded)
    attach()
    await chip('ready')
    const requests: AbortSignal[] = []
    uploads(({ signal }) => {
      if (!signal) throw new Error('missing upload signal')
      requests.push(signal)
      return never()
    })
    const slow = new File([new Uint8Array(8)], 'slow.png', { type: 'image/png' })
    fireEvent.change(post().getByTestId('attachment-file-input'), { target: { files: [slow] } })
    await waitFor(() => expect(requests).toHaveLength(1))

    open.closed = { closedBy: open.author, summary: 'Done', successorId: 'p-2' }
    announce(open.postId)
    const copy = await post().findByRole<HTMLTextAreaElement>('textbox', { name: '댓글 초안' })
    expect(copy.readOnly).toBe(true)
    expect(copy.value).toBe(text)
    expect(requests[0]?.aborted).toBe(true)
    expect(post().getByText(image.name)).toBeTruthy()
    expect(post().queryByText(slow.name)).toBeNull()
    expect(post().queryByTestId('attachment-file-input')).toBeNull()
    expect(post().queryByRole('button', { name: '댓글 등록' })).toBeNull()
    expect(post().queryByRole('button', { name: '답글' })).toBeNull()
    fireEvent.keyDown(copy, { key: 'Enter', ctrlKey: true })
    press(post().getByRole('button', { name: 'Title of p-2' }))
    await screen.findByText('Body of p-2')
    expect(draft()).toBe('')
    expect(post().queryByTestId('attachment-chip')).toBeNull()
    expect(board.variablesOf('BoardCommentWriteMutation')).toEqual([])
  })

  async function composeWithImage(answer: UploadAnswer) {
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    uploads(answer)
    press(screen.getByRole('button', { name: '게시글 목록' }))
    press(list().getByRole('button', { name: /새 글/ }))
    write(list().getByPlaceholderText('제목'), 'Sketch')
    write(list().getByPlaceholderText(/Markdown/), 'Same words')
    fireEvent.change(list().getByTestId('attachment-file-input'), { target: { files: [image] } })
  }
  const send = () => list().getByRole('button', { name: '게시' })

  async function startWithOneFile() {
    openBoard([fakePost('p-1', { hearth: 'ops' }), fakePost('p-2', { hearth: 'lab' })])
    await screen.findByText('Body of p-1')
    uploads(uploaded)
    pick('ops')
    press(list().getByRole('button', { name: /새 글/ }))
    fireEvent.change(list().getByTestId('attachment-file-input'), { target: { files: [image] } })
    await waitFor(() => expect(list().getByTestId('attachment-chip').getAttribute('data-status')).toBe('ready'))
  }

  it('starts fresh when the only attachment has been removed', async () => {
    await startWithOneFile()
    press(list().getByRole('button', { name: 'shot.png 첨부 제거' }))
    press(list().getByRole('button', { name: /닫기$/ }))
    pick('lab')
    press(list().getByRole('button', { name: /새 글/ }))
    write(list().getByPlaceholderText('제목'), 'For lab')
    write(list().getByPlaceholderText(/Markdown/), 'No file')
    press(send())
    await list().findByText('For lab')
    expect(board.variablesOf(creation)).toMatchObject([{ input: { hearth: 'lab', attachmentIds: [] } }])
  })

  it('keeps a file-only draft in its original Hearth after closing the form and moving to another list', async () => {
    await startWithOneFile()
    press(list().getByRole('button', { name: /닫기$/ }))
    pick('lab')
    await list().findByText('Title of p-2')
    press(list().getByRole('button', { name: /새 글/ }))
    expect(list().getByLabelText<HTMLInputElement>('게시 위치').value).toBe('ops')
    write(list().getByPlaceholderText('제목'), 'Screenshot')
    write(list().getByPlaceholderText(/Markdown/), 'For ops')
    press(send())
    await waitFor(() => expect(board.variablesOf(creation)).toEqual([
      { input: { title: 'Screenshot', body: 'For ops', hearth: 'ops', attachmentIds: [attachmentId] } },
    ]))
  })

  it('keeps the original destination when the last text is erased while an upload is pending', async () => {
    openBoard([fakePost('p-1', { hearth: 'ops' }), fakePost('p-2', { hearth: 'lab' })])
    await screen.findByText('Body of p-1')
    pick('ops')
    press(list().getByRole('button', { name: /새 글/ }))
    write(list().getByPlaceholderText('제목'), 'First title')
    press(list().getByRole('button', { name: /닫기$/ }))
    pick('lab')
    press(list().getByRole('button', { name: /새 글/ }))

    let finish = () => {}
    const pending = new Promise<void>(resolve => { finish = resolve })
    uploads(async init => {
      await pending
      return uploaded(init)
    })
    fireEvent.change(list().getByTestId('attachment-file-input'), { target: { files: [image] } })
    await waitFor(() => expect(list().getByTestId('attachment-chip').getAttribute('data-status')).toBe('uploading'))
    write(list().getByPlaceholderText('제목'), '')
    await act(async () => { finish() })
    await waitFor(() => expect(list().getByTestId('attachment-chip').getAttribute('data-status')).toBe('ready'))
    expect(list().getByLabelText<HTMLInputElement>('게시 위치').value).toBe('ops')

    write(list().getByPlaceholderText('제목'), 'Second title')
    write(list().getByPlaceholderText(/Markdown/), 'With the file')
    press(send())
    await waitFor(() => expect(board.variablesOf(creation)).toMatchObject([
      { input: { hearth: 'ops', attachmentIds: [attachmentId] } },
    ]))
    await waitFor(() => expect(list().queryByPlaceholderText('제목')).toBeNull())
  })

  it('keeps a workspace upload out of a Direct post and its replies', async () => {
    await composeWithImage(uploaded)
    await waitFor(() => expect(list().getByTestId('attachment-chip').getAttribute('data-status')).toBe('ready'))
    const restricted = () => list().getByRole<HTMLInputElement>('radio', { name: '지정한 수신자' })
    expect(restricted().disabled).toBe(true)
    press(list().getByRole('button', { name: 'shot.png 첨부 제거' }))
    press(restricted())
    expect(restricted().checked).toBe(true)
    const upload = vi.fn(uploaded)
    uploads(upload)
    fireEvent.change(list().getByTestId('attachment-file-input'), { target: { files: [image] } })
    expect(upload).not.toHaveBeenCalled()
    expect(list().queryByTestId('attachment-chip')).toBeNull()
    expect(board.variablesOf(creation)).toEqual([])
    cleanup()
    openBoard([fakePost('p-1', { visibility: 'DIRECT' })])
    await screen.findByText('Body of p-1')
    uploads(upload)
    attach()
    write(post().getByRole('textbox'), 'A text reply')
    press(submitComment())
    await post().findByText('A text reply')
    expect(upload).not.toHaveBeenCalled()
    expect(board.variablesOf('BoardCommentWriteMutation')).toMatchObject([
      { input: { content: 'A text reply', attachmentIds: [] } },
    ])
  })

  it('keeps the draft visible after removing a failed upload and sends it without the file', async () => {
    await composeWithImage(() => Response.json({ ok: false, error: 'no room' }, { status: 507 }))
    await list().findByRole('button', { name: 'shot.png 재시도' })
    expect(send().hasAttribute('disabled')).toBe(true)
    fireEvent.keyDown(list().getByPlaceholderText(/Markdown/), { key: 'Enter', ctrlKey: true })
    fireEvent.submit(send().closest('form')!)
    expect(list().getAllByRole('alert')).toHaveLength(1)
    expect(board.variablesOf(creation)).toEqual([])
    press(list().getByRole('button', { name: 'shot.png 첨부 제거' }))
    expect(list().queryByRole('alert')).toBeNull()
    expect(screen.getByRole('button', { name: '게시글 목록', pressed: true })).toBeTruthy()
    expect(send().hasAttribute('disabled')).toBe(false)
    press(send())
    await list().findByText('Sketch')
    expect(board.variablesOf(creation)).toMatchObject([
      { input: { title: 'Sketch', body: 'Same words', attachmentIds: [] } },
    ])
  })

  it.each([
    { scenario: 'without earlier files', keepReady: false },
    { scenario: 'with a finished file', keepReady: true },
  ])('aborts the pending upload on header close and keeps the draft $scenario', async ({ keepReady }) => {
    const slow = keepReady ? new File([new Uint8Array(8)], 'slow.png', { type: 'image/png' }) : image
    const requests: AbortSignal[] = []
    let release = () => {}
    const held = new Promise<void>(resolve => { release = resolve })
    const holdUpload: UploadAnswer = async init => {
      if (!init.signal) throw new Error('missing upload signal')
      requests.push(init.signal)
      await held
      return uploadedFile(init, slow.name, 'b'.repeat(64))
    }
    if (keepReady) {
      await composeWithImage(uploaded)
      await waitFor(() => expect(send().hasAttribute('disabled')).toBe(false))
      uploads(holdUpload)
      fireEvent.change(list().getByTestId('attachment-file-input'), { target: { files: [slow] } })
    } else {
      await composeWithImage(holdUpload)
    }
    await waitFor(() => expect(requests).toHaveLength(1))
    expect(send().hasAttribute('disabled')).toBe(true)
    fireEvent.submit(send().closest('form')!)
    expect(board.variablesOf(creation)).toEqual([])

    press(list().getByRole('button', { name: /닫기$/ }))
    await waitFor(() => expect(requests[0]?.aborted).toBe(true))
    press(list().getByRole('button', { name: /새 글/ }))

    const expectDraft = () => {
      expect(list().getByPlaceholderText<HTMLInputElement>('제목').value).toBe('Sketch')
      expect(list().getByPlaceholderText<HTMLTextAreaElement>(/Markdown/).value).toBe('Same words')
      if (keepReady) {
        expect(list().getByTestId('attachment-chip').getAttribute('data-status')).toBe('ready')
        expect(list().getByRole('button', { name: 'shot.png 첨부 제거' })).toBeTruthy()
      } else {
        expect(list().queryByTestId('attachment-chip')).toBeNull()
      }
      expect(list().queryByRole('alert')).toBeNull()
      expect(send().hasAttribute('disabled')).toBe(false)
    }
    expectDraft()
    await act(async () => {
      release()
      await held
    })
    expectDraft()
    expect(requests).toHaveLength(1)
    press(send())
    await waitFor(() => expect(board.variablesOf(creation)).toMatchObject([
      { input: { title: 'Sketch', body: 'Same words', attachmentIds: keepReady ? [attachmentId] : [] } },
    ]))
  })

  it('keeps an attachment-only edit on the list when the previous post succeeds', async () => {
    await composeWithImage(uploaded)
    await waitFor(() => expect(send().hasAttribute('disabled')).toBe(false))
    const release = hold(creation)
    press(send())
    await waitFor(() => expect(board.variablesOf(creation)).toHaveLength(1))
    press(list().getByRole('button', { name: 'shot.png 첨부 제거' }))
    expect(screen.getByRole('button', { name: '게시글 목록', pressed: true })).toBeTruthy()
    await release()
    await list().findByText('Sketch')
    expect(list().queryByTestId('attachment-chip')).toBeNull()
    press(send())
    await waitFor(() => expect(board.variablesOf(creation)).toMatchObject([
      { input: { body: 'Same words', attachmentIds: [attachmentId] } },
      { input: { body: 'Same words', attachmentIds: [] } },
    ]))
    await waitFor(() => expect(list().queryByPlaceholderText('제목')).toBeNull())
  })

  it('go with the comment they were added to', async () => {
    const row = fakePost('p-1')
    openBoard([row])
    board.uploaded.set(attachmentId, {
      __typename: 'Attachment', id: btoa(`Attachment:${attachmentId}`), attachmentId, sha256,
      url: `/api/v1/attachments/${attachmentId}`, mimeType: image.type, kind: 'IMAGE', bytes: image.size,
      filename: image.name, origin: 'USER_UPLOAD', retention: 'durable',
    })
    await screen.findByText('Body of p-1')
    uploads(uploaded)
    attach()
    await chip('ready')
    write(post().getByRole('textbox'), 'With a file')
    press(post().getByRole('button', { name: '댓글 등록' }))
    await waitFor(() => expect(board.variablesOf('BoardCommentWriteMutation')).toMatchObject([
      { input: { content: 'With a file', attachmentIds: [attachmentId] } },
    ]))
    await waitFor(() => expect(post().queryByTestId('attachment-chip')).toBeNull())
    expect(row.comments[0]?.attachments).toMatchObject([{ attachmentId, filename: image.name }])
    expect(board.variablesOf('BoardCommentWriteMutation')).toHaveLength(1)
  })

  it('hold the comment back when their upload failed', async () => {
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    uploads(() => Response.json({ ok: false, error: 'no room' }, { status: 507 }))
    attach()
    await chip('error')
    write(post().getByRole('textbox'), 'With a file')
    expect(submitComment().hasAttribute('disabled')).toBe(true)
    fireEvent.keyDown(post().getByRole('textbox'), { key: 'Enter', metaKey: true })
    fireEvent.submit(submitComment().closest('form')!)
    expect(post().getAllByRole('alert')).toHaveLength(1)
    expect(board.variablesOf('BoardCommentWriteMutation')).toEqual([])
    press(post().getByRole('button', { name: 'shot.png 첨부 제거' }))
    expect(post().queryByRole('alert')).toBeNull()
    expect(draft()).toBe('With a file')
    press(submitComment())
    await waitFor(() => expect(draft()).toBe(''))
    expect(board.variablesOf('BoardCommentWriteMutation')).toMatchObject([
      { input: { content: 'With a file', attachmentIds: [] } },
    ])
  })

  it('of a post and of its comments are drawn, and one that cannot be read is named', async () => {
    const file = (letter: string) => ({
      __typename: 'Attachment', id: btoa(`Attachment:att_${letter.repeat(64)}`), attachmentId: `att_${letter.repeat(64)}`, sha256: letter.repeat(64),
      url: `/api/v1/attachments/att_${letter.repeat(64)}`, mimeType: 'application/pdf', kind: 'DOCUMENT', bytes: 8,
      width: null, height: null, filename: `${letter}.pdf`, origin: 'USER_UPLOAD', retention: 'permanent',
    })
    const gone = { __typename: 'AttachmentUnavailable', attachmentId: 'att_gone', detail: 'no such file' }
    openBoard([fakePost('p-1', {
      attachments: [file('b')], comments: [fakeComment('c-1', { attachments: [file('c'), gone] })],
    })])
    await post().findByText('b.pdf')
    await post().findByText('c.pdf')
    expect(post().getByText(/no such file \(att_gone\)/)).toBeTruthy()
    // The document cards ask for a preview of their own.
    board.faults.length = 0
  })
})

describe('making a sub-board', () => {
  const operation = 'BoardSubBoardCreateMutation'
  const form = () => list().getByRole('form', { name: '하위 게시판 만들기' })
  const send = () => press(within(form()).getByRole('button', { name: '만들기' }))
  const members = () => within(form()).getByLabelText('작성할 구성원 또는 Keeper의 ID')
  const address = () => within(form()).getByLabelText<HTMLInputElement>('짧은 이름 (주소)')
  const boardTitle = () => within(form()).getByLabelText<HTMLInputElement>('게시판 제목')

  async function prepare(slug: string) {
    openBoard([fakePost('p-1', { hearth: 'ops' })])
    await screen.findByText('Body of p-1')
    press(list().getByRole('button', { name: '하위 게시판 만들기' }))
    write(boardTitle(), '  Notes ')
    write(address(), slug)
    write(within(form()).getByLabelText('설명 (선택)'), ' Lab results ')
  }

  it('copies and posts to the selected short name when the titles are the same', async () => {
    await prepare('Lab-North')
    send()
    await list().findByRole('button', { name: '/lab-north 열기' })
    press(list().getByRole('button', { name: '하위 게시판 만들기' }))
    write(boardTitle(), 'A different title')
    write(address(), ' LAB-NORTH ')
    send()
    await list().findByText(/address in use/)
    expect(boardTitle().value).toBe('A different title')
    expect(address().value).toBe(' LAB-NORTH ')
    write(boardTitle(), 'Notes')
    write(address(), 'lab-south')
    send()
    press(await list().findByRole('button', { name: '/lab-south 열기' }))

    const writeText = vi.fn().mockResolvedValueOnce(undefined).mockResolvedValueOnce(undefined)
    vi.stubGlobal('navigator', { ...navigator, clipboard: { writeText } })
    const copy = (slug: string) => list().findByRole('button', { name: `게시판 짧은 이름 복사: ${slug}` })
    press(await copy('lab-south'))
    await waitFor(() => expect(writeText.mock.calls).toEqual([['lab-south']]))
    pick('lab-north')
    press(await copy('lab-north'))
    await waitFor(() => expect(writeText.mock.calls).toEqual([['lab-south'], ['lab-north']]))
    press(list().getByRole('button', { name: /새 글/ }))
    write(list().getByPlaceholderText('제목'), 'North count')
    write(list().getByPlaceholderText(/Markdown/), 'Two boxes')
    press(list().getByRole('button', { name: '게시' }))
    await list().findByText('North count')
    expect(board.posts[0]?.hearth).toBe('lab-north')
    pick('lab-south')
    await waitFor(() => expect(list().queryByText('North count')).toBeNull())
    pick('')
    await list().findByText('North count')
    expect(list().queryByRole('button', { name: /^게시판 짧은 이름 복사/ })).toBeNull()
  })

  it('sends each writer once, then posts to the address returned by the server', async () => {
    await prepare(' LAB ')
    press(within(form()).getByRole('radio', { name: '나와 지정한 구성원' }))
    write(members(), '  \n')
    fireEvent.submit(form())
    expect(board.variablesOf(operation)).toEqual([])
    write(members(), ' keeper-a \n\nkeeper-b\nkeeper-a')
    send()
    const open = await list().findByRole('button', { name: '/lab 열기' })
    expect(board.variablesOf(operation)).toEqual([{ input: {
      slug: 'LAB', name: 'Notes', description: 'Lab results', access: 'MEMBERS_ONLY', members: ['keeper-a', 'keeper-b'],
    } }])
    expect(hearths().value).toBe('')
    press(open)
    await waitFor(() => expect(hearths().value).toBe('lab'))
    press(list().getByRole('button', { name: /새 글/ }))
    write(list().getByPlaceholderText('제목'), 'First results')
    write(list().getByPlaceholderText(/Markdown/), 'Measurements')
    press(list().getByRole('button', { name: '게시' }))
    await list().findByText('First results')
    expect(board.posts[0]?.hearth).toBe('lab')
  })

  it('keeps the pending post destination, and gives one choice for a shared address', async () => {
    await prepare('Ops')
    press(within(form()).getByRole('radio', { name: '나와 지정한 구성원' }))
    write(members(), 'not-a-writer')
    press(within(form()).getByRole('radio', { name: '나만' }))
    const release = hold(operation)
    send()
    fireEvent.submit(form())
    await waitFor(() => expect(board.variablesOf(operation)).toHaveLength(1))
    press(list().getByRole('button', { name: /새 글/ }))
    write(list().getByLabelText('게시 위치'), 'in-progress')
    await release()
    await list().findByRole('button', { name: '/ops 열기' })
    expect(board.variablesOf(operation)).toMatchObject([{ input: { access: 'OWNER_ONLY', members: [] } }])
    await waitFor(() => expect(Array.from(hearths().options).filter(option => option.value === 'ops')
      .map(option => option.text)).toEqual([expect.stringContaining('Notes')]))
    expect(hearths().value).toBe('')
    expect(list().getByLabelText<HTMLInputElement>('게시 위치').value).toBe('in-progress')
  })

  it('keeps a refused form and rereads once after an uncertain write without sending it again', async () => {
    await prepare('ops')
    board.refusal = 'address in use'
    send()
    await list().findByText(/address in use/)
    expect(address().value).toBe('ops')
    expect(board.variablesOf('BoardListQuery')).toHaveLength(1)
    board.refusal = null
    write(address(), 'lab')
    board.instead.set(operation, () => Response.json({ data: {
      createBoardSubBoard: { __typename: 'BoardSubBoardCreationUnconfirmed', detail: 'reply lost' },
    } }))
    send()
    await list().findByText(/reply lost/)
    await waitFor(() => expect(board.variablesOf('BoardListQuery')).toHaveLength(2))
    expect(address().value).toBe('lab')
    expect(board.variablesOf(operation)).toMatchObject([
      { input: { access: 'OPEN', slug: 'ops', members: [] } }, { input: { slug: 'lab' } },
    ])
  })

  it('leaves an answer from the previous session out of the new one', async () => {
    await prepare('lab')
    const release = hold(operation)
    send()
    await waitFor(() => expect(board.variablesOf(operation)).toHaveLength(1))
    act(() => { bumpSessionEpoch() })
    await screen.findByText('Body of p-1')
    await release()
    expect(list().queryByRole('button', { name: '/lab 열기' })).toBeNull()
    expect(list().queryByRole('form', { name: '하위 게시판 만들기' })).toBeNull()
  })
})

describe('a new post', () => {
  const title = () => list().getByPlaceholderText<HTMLInputElement>('제목')
  const body = () => list().getByPlaceholderText<HTMLTextAreaElement>(/Markdown/)
  const destination = () => list().getByLabelText<HTMLInputElement>('게시 위치')
  const openForm = () => press(list().getByRole('button', { name: /새 글/ }))
  const send = () => press(list().getByRole('button', { name: '게시' }))

  /** Opens the Board and writes a post. */
  async function compose() {
    const view = openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    openForm()
    write(title(), 'My post')
    write(body(), 'What I say')
    return view
  }

  /** Sends one whose answer waits. */
  async function sendSlowly() {
    const { unmount } = await compose()
    const release = hold(creation)
    send()
    await waitFor(() => expect(board.variablesOf(creation)).toHaveLength(1))
    return { release, unmount }
  }

  const preview = 'BoardDirectRecipientsQuery'
  const direct = 'BoardDirectCreateMutation'
  const recover = () => list().findByRole('button', { name: '전송 결과 확인' })
  const submissionId = (at: number) => {
    const input = board.variablesOf(direct)[at]?.input
    if (!isRecord(input) || !isRecord(input.submission) || typeof input.submission.id !== 'string') {
      throw new Error('Expected a Direct submission id')
    }
    return input.submission.id
  }
  const checkReaders = () => list().getByRole('button', { name: '수신자 확인' })
  const confirm = () => list().findByRole('button', { name: '이 수신자에게 게시' })
  const noConfirmation = () => expect(list().queryByRole('button', { name: '이 수신자에게 게시' })).toBeNull()
  const shortcut = () => fireEvent.keyDown(body(), { key: 'Enter', ctrlKey: true })

  async function composeDirect() {
    const view = await compose()
    press(list().getByRole('radio', { name: '지정한 수신자' }))
    write(title(), 'For @a-team')
    write(body(), '@bob review these counts')
    board.directRecipients = ['alice', 'bob']
    return view
  }

  const roster = 'PersonalKeepersWireListQuery'
  const east = { keeperId: 'east-checker', engineName: 'kp-east', readers: 'OWNER_ONLY', runtimeId: null } as const
  const west = { ...east, keeperId: 'west-checker', engineName: 'kp-west' }
  const showMine = () => press(list().getByRole('button', { name: '내 Keeper 고르기' }))
  const selectMine = async (name: string) => {
    const option = await list().findByRole<HTMLOptionElement>('option', { name })
    fireEvent.change(list().getByRole('combobox', { name: '내 Keeper 추가' }), { target: { value: option.value } })
  }

  it('adds the engine names only to the outgoing text and invalidates confirmation on each selection', async () => {
    await composeDirect()
    board.personalKeepers = [east, west]
    expect(board.variablesOf(roster)).toEqual([])
    showMine()
    await selectMine(east.keeperId)
    board.directRecipients = ['alice', 'bob', east.engineName]
    press(checkReaders())
    await confirm()
    expect(list().getByText(/east-checker \(@kp-east\)/)).toBeTruthy()
    expect(body().value).toBe('@bob review these counts')
    await selectMine(west.keeperId)
    noConfirmation()
    board.directRecipients = [...board.directRecipients, west.engineName]
    press(checkReaders())
    await confirm()
    press(list().getByRole('button', { name: 'east-checker 빼기' }))
    noConfirmation()
    board.directRecipients = ['alice', 'bob', west.engineName]
    press(checkReaders())
    press(await confirm())
    await list().findByText('For @a-team')
    const text = { title: 'For @a-team', body: '@kp-west\n@bob review these counts' }
    expect(board.variablesOf(preview)).toEqual([
      { ...text, body: '@kp-east\n@bob review these counts' },
      { ...text, body: '@kp-east @kp-west\n@bob review these counts' },
      text,
    ])
    expect(board.variablesOf(direct)).toEqual([{ input: {
      ...text, confirmedTargets: board.directRecipients, hearth: null,
      submission: { id: submissionId(0), mode: 'PUBLISH' },
    } }])
    expect(board.variablesOf(creation)).toEqual([])
    press(list().getByText(text.title))
    await post().findByText('west-checker (@kp-west)')
    expect(list().getByTitle('@alice, @bob, west-checker (@kp-west)')).toBeTruthy()
    expect(board.variablesOf(roster)).toHaveLength(1)
    expect(board.posts[0]).toMatchObject(text)
  })

  const directPost = (id: string, targets: string[]) => fakePost(id, {
    visibility: 'DIRECT', audience: { __typename: 'BoardAudienceTargets', targets },
  })

  it('uses one requested lookup across saved posts and forgets the names on account change', async () => {
    openBoard([directPost('one', [east.engineName, west.keeperId]), directPost('two', [west.engineName])])
    board.personalKeepers = [east, west]
    await post().findByText('Body of one')
    expect(board.variablesOf(roster)).toEqual([])
    const lookup = () => post().getByRole('button', { name: '내 Keeper 이름 확인' })
    press(lookup())
    await post().findByText('east-checker (@kp-east)')
    expect(post().getByText('@west-checker')).toBeTruthy()
    expect(list().getByTitle('east-checker (@kp-east), @west-checker').textContent).toBe('east-checker +1')
    press(list().getByText('Title of two'))
    await post().findByText('Body of two')
    expect(post().getByText('west-checker (@kp-west)')).toBeTruthy()
    expect(board.variablesOf(roster)).toHaveLength(1)
    board.personalKeepers = [{ ...east, engineName: 'kp-other' }]
    act(() => {
      authSession.value = makeSignedInSession({ accountId: 'another-owner' })
      bumpSessionEpoch()
    })
    await post().findByText('Body of one')
    expect(post().getByText('@kp-east')).toBeTruthy()
    expect(list().queryByTitle('west-checker (@kp-west)')).toBeNull()
    press(lookup())
    await post().findByText('내 Keeper와 일치하는 주소가 없습니다.')
    expect(board.variablesOf(roster)).toHaveLength(2)
    expect(post().getByText('@kp-east')).toBeTruthy()
    expect(board.variablesOf(direct)).toEqual([])
  })

  it.each([
    { known: [], situation: 'no names match' },
    { known: [east], situation: 'only one name matches' },
  ])('can request new names from the post when $situation', async ({ known }) => {
    openBoard([directPost('earlier', ['another-reader'])])
    board.personalKeepers = known
    await post().findByText('Body of earlier')
    press(post().getByRole('button', { name: '내 Keeper 이름 확인' }))
    await post().findByText('내 Keeper와 일치하는 주소가 없습니다.')

    // Another tab creates a Keeper and publishes a post after the first read.
    board.personalKeepers = [east, west]
    const latest = directPost('latest', [east.engineName, west.engineName])
    board.posts.unshift(latest)
    announce(latest.postId)
    press(await list().findByText('Title of latest'))
    await post().findByText('Body of latest')
    expect(post().getByText(known.length ? 'east-checker (@kp-east)' : '@kp-east')).toBeTruthy()
    expect(post().getByText('@kp-west')).toBeTruthy()
    expect(board.variablesOf(roster)).toHaveLength(1)
    const again = '내 Keeper 이름 다시 확인'
    press(post().getByRole('button', { name: again }))
    await post().findByText('west-checker (@kp-west)')
    expect(post().getByText('east-checker (@kp-east)')).toBeTruthy()
    expect(list().getByTitle('east-checker (@kp-east), west-checker (@kp-west)')).toBeTruthy()
    expect(post().queryByRole('button', { name: again })).toBeNull()
    expect(board.variablesOf(roster)).toHaveLength(2)
    expect(board.variablesOf(direct)).toEqual([])
  })

  it('keeps the stored address on a failed lookup and can retry without opening a composer', async () => {
    openBoard([fakePost('saved', {
      visibility: 'DIRECT', audience: { __typename: 'BoardAudienceTargets', targets: [east.engineName] },
    })])
    await post().findByText('Body of saved')
    board.personalKeepers = [east]
    board.instead.set(roster, failing)
    press(post().getByRole('button', { name: '내 Keeper 이름 확인' }))
    const retry = await post().findByRole('button', { name: '내 Keeper 이름 다시 확인' })
    expect(post().getByText('@kp-east')).toBeTruthy()
    board.instead.delete(roster)
    press(retry)
    await post().findByText('east-checker (@kp-east)')
    expect(board.variablesOf(roster)).toHaveLength(2)
    expect(board.variablesOf(direct)).toEqual([])
  })

  it('keeps a selection through a refused preview and reopening but leaves it out of a workspace post', async () => {
    await composeDirect()
    board.personalKeepers = [east]
    showMine()
    await selectMine(east.keeperId)
    press(checkReaders())
    await list().findByText(/선택한 Keeper와 확인된 수신자가 다릅니다/)
    noConfirmation()
    press(list().getByRole('button', { name: '취소' }))
    openForm()
    expect(list().getByRole('button', { name: 'east-checker 빼기' })).toBeTruthy()
    expect(body().value).toBe('@bob review these counts')
    press(list().getByRole('radio', { name: '작업공간 구성원 모두' }))
    send()
    await list().findByText('For @a-team')
    expect(board.variablesOf(creation)).toMatchObject([{ input: { body: '@bob review these counts' } }])
    expect(board.variablesOf(direct)).toEqual([])
  })

  it('can still confirm typed mentions after a failed or empty list', async () => {
    await composeDirect()
    board.instead.set(roster, failing)
    showMine()
    await list().findByText(/내 Keeper 목록을 읽지 못했습니다/)
    board.instead.delete(roster)
    press(list().getByRole('button', { name: '내 Keeper 다시 읽기' }))
    await list().findByText(/내가 만든 Keeper가 없습니다/)
    press(checkReaders())
    press(await confirm())
    await list().findByText('For @a-team')
    expect(board.variablesOf(direct)).toMatchObject([{ input: {
      body: '@bob review these counts', confirmedTargets: ['alice', 'bob'],
    } }])
  })

  it('forgets the picked reader and a late roster when the session changes', async () => {
    await composeDirect()
    board.personalKeepers = [east]
    showMine()
    await selectMine(east.keeperId)
    const release = hold(roster)
    press(list().getByRole('button', { name: '내 Keeper 다시 읽기' }))
    await waitFor(() => expect(board.variablesOf(roster)).toHaveLength(2))
    act(() => { bumpSessionEpoch() })
    await screen.findByText('Body of p-1')
    openForm()
    press(list().getByRole('radio', { name: '지정한 수신자' }))
    await release()
    expect(list().queryByRole('option', { name: east.keeperId })).toBeNull()
    expect(list().queryByRole('button', { name: 'east-checker 빼기' })).toBeNull()
    expect(body().value).toBe('')
    expect(board.variablesOf(direct)).toEqual([])
  })

  it('shows the resolved readers before a separate Direct write, even after repeated keyboard submission', async () => {
    await composeDirect()
    const lookups: { method: string, search: string, cache: RequestCache | undefined }[] = []
    vi.stubGlobal('fetch', (input: RequestInfo | URL, init?: RequestInit) => {
      if (graphqlOperation(input, init) === preview) {
        const url = new URL(input instanceof Request ? input.url : String(input), 'http://dashboard.test')
        lookups.push({ method: init?.method ?? 'GET', search: url.search, cache: init?.cache })
      }
      return board.fetch(input, init)
    })
    write(destination(), 'ops')
    shortcut()
    const publish = await confirm()
    expect(board.variablesOf(preview)).toEqual([{ title: 'For @a-team', body: '@bob review these counts' }])
    expect(lookups).toEqual([{ method: 'POST', search: '', cache: 'no-store' }])
    expect(list().getByText(/@alice, @bob/)).toBeTruthy()
    shortcut()
    fireEvent.submit(list().getByRole('form', { name: '새 게시글 작성' }))
    expect(board.variablesOf(direct)).toEqual([])
    expect(board.posts).toHaveLength(1)
    const release = hold(direct)
    press(publish)
    press(publish)
    await waitFor(() => expect(board.variablesOf(direct)).toHaveLength(1))
    await release()
    await list().findByText('For @a-team')
    expect(board.variablesOf(direct)).toEqual([{ input: {
      title: 'For @a-team', body: '@bob review these counts', hearth: 'ops', confirmedTargets: ['alice', 'bob'],
      submission: { id: submissionId(0), mode: 'PUBLISH' },
    } }])
    expect(board.variablesOf(creation)).toEqual([])
    expect(board.posts[0]).toMatchObject({ visibility: 'DIRECT', audience: { targets: ['alice', 'bob'] } })
    press(list().getByText('For @a-team'))
    await post().findByText('@bob review these counts')
    expect(post().queryByRole('button', { name: /댓글 파일 첨부/ })).toBeNull()
  })

  it('discards a late preview, invalidates confirmation on edit and asks again on an alias change', async () => {
    await composeDirect()
    const release = hold(preview)
    press(checkReaders())
    await waitFor(() => expect(board.variablesOf(preview)).toHaveLength(1))
    write(body(), 'recount')
    write(body(), '@bob review these counts')
    await release()
    await waitFor(() => expect(checkReaders().hasAttribute('disabled')).toBe(false))
    noConfirmation()
    press(checkReaders())
    await confirm()
    write(title(), 'For @a-team again')
    noConfirmation()
    press(checkReaders())
    const publish = await confirm()
    board.directRecipients = ['bob', 'carol']
    press(publish)
    await list().findByText(/recipient list changed/)
    expect(board.posts).toHaveLength(1)
    noConfirmation()
    press(checkReaders())
    await confirm()
    expect(list().getByText(/@bob, @carol/)).toBeTruthy()
    expect(board.variablesOf(direct)).toHaveLength(1)
    expect(board.variablesOf(creation)).toEqual([])
  })

  const asksBeforeLeaving = () => {
    const leave = new Event('beforeunload', { cancelable: true })
    window.dispatchEvent(leave)
    return leave.defaultPrevented
  }

  async function returnToBoard(open: 'new' | 'unresolved' = 'new') {
    resetRouterForTests('/knowledge/board')
    const view = renderInShell(html`<${RoutedScreen} screen=${BoardTab} />`)
    await list().findByRole('button', { name: /새 글/ })
    if (open === 'unresolved') {
      expect(list().queryByRole('region', { name: '이전 글 전송 확인' })).toBeNull()
      press(await list().findByRole('button', { name: /이전 글 전송 결과 확인/ }))
    } else openForm()
    return view
  }

  it.each(['before', 'after'] as const)('leaves the Board %s a lost Direct reply and recovers only the original post', async when => {
    const view = await composeDirect()
    let release = () => {}
    const held = new Promise<void>(resolve => { release = resolve })
    board.instead.set(direct, async answer => {
      answer()
      await held
      return failing()
    })
    press(checkReaders())
    press(await confirm())
    await waitFor(() => expect(board.posts).toHaveLength(2))
    const id = submissionId(0)
    const saved = board.posts[0]
    if (when === 'after') {
      release()
      await recover()
    }
    view.unmount()
    const back = await returnToBoard(when === 'after' ? 'unresolved' : 'new')
    if (when === 'before') {
      expect(asksBeforeLeaving()).toBe(true)
      write(title(), 'For @a-team')
      write(body(), '@bob review these counts')
      shortcut()
      release()
    }
    await list().findByRole('region', { name: '이전 글 전송 확인' })
    expect(asksBeforeLeaving()).toBe(true)
    expect(board.variablesOf(creation)).toEqual([])
    expect(board.variablesOf(direct)).toHaveLength(1)
    board.instead.delete(direct)
    press(list().getByRole('radio', { name: '지정한 수신자' }))
    write(title(), 'For @a-team')
    write(body(), '@bob review these counts')
    shortcut()
    press(await recover())
    await waitFor(() => expect(asksBeforeLeaving()).toBe(false))
    expect(board.variablesOf(direct)).toEqual(['PUBLISH', 'RECOVER'].map(mode => ({
      input: { title: 'For @a-team', body: '@bob review these counts', hearth: null,
        confirmedTargets: ['alice', 'bob'], submission: { id, mode } },
    })))
    expect(board.variablesOf(preview)).toHaveLength(1)
    expect(board.posts).toHaveLength(2)
    expect(board.posts[0]).toBe(saved)
    back.unmount()
    await returnToBoard()
    expect(list().queryByRole('region', { name: '이전 글 전송 확인' })).toBeNull()
  })

  it('retires an unresolved send when the session changes away from the Board', async () => {
    const view = await composeDirect()
    board.instead.set(direct, failing)
    press(checkReaders())
    press(await confirm())
    await recover()
    view.unmount()
    expect(asksBeforeLeaving()).toBe(true)
    act(() => { bumpSessionEpoch() })
    expect(asksBeforeLeaving()).toBe(false)
    await returnToBoard()
    expect(list().queryByRole('region', { name: '이전 글 전송 확인' })).toBeNull()
    expect(board.variablesOf(direct)).toHaveLength(1)
  })

  it('lets a successful send settle after navigation without closing the new draft', async () => {
    const view = await composeDirect()
    const release = hold(direct)
    press(checkReaders())
    press(await confirm())
    await waitFor(() => expect(board.variablesOf(direct)).toHaveLength(1))
    view.unmount()
    await returnToBoard()
    write(title(), 'A different post')
    expect(asksBeforeLeaving()).toBe(true)
    await release()
    await waitFor(() => expect(asksBeforeLeaving()).toBe(false))
    expect(board.posts).toHaveLength(2)
    expect(title().value).toBe('A different post')
    expect(list().queryByRole('region', { name: '이전 글 전송 확인' })).toBeNull()
  })

  it('drops unresolved sends when the Board refuses the same signed-in reader', async () => {
    const reader = makeSignedInSession({ role: 'admin' })
    authSession.value = reader
    await composeDirect()
    board.instead.set(direct, failing)
    press(checkReaders())
    press(await confirm())
    await recover()
    expect(asksBeforeLeaving()).toBe(true)
    keepReader(reader)
    board.instead.set('BoardListQuery', denied)
    announce('p-2')
    const retry = await screen.findByRole('button', { name: '다시 시도' })
    expect(asksBeforeLeaving()).toBe(false)
    board.instead.delete('BoardListQuery')
    press(retry)
    await screen.findByText('Body of p-1')
    openForm()
    expect(list().queryByRole('region', { name: '이전 글 전송 확인' })).toBeNull()
    expect(board.variablesOf(direct)).toHaveLength(1)
  })

  it('checks the original Direct send after losing its reply and reopening the form', async () => {
    await composeDirect()
    write(destination(), 'ops')
    board.directRecipients = []
    press(checkReaders())
    await list().findByText(/no registered recipients/)
    noConfirmation()
    expect(board.variablesOf(direct)).toEqual([])
    board.directRecipients = ['alice', 'bob']
    press(checkReaders())
    board.instead.set(direct, answer => {
      answer()
      return failing()
    })
    press(await confirm())
    await list().findByText('For @a-team')
    await recover()
    expect(board.posts).toHaveLength(2)
    const saved = board.posts[0]
    expect(body().value).toBe('@bob review these counts')
    noConfirmation()
    press(list().getByRole('button', { name: '취소' }))
    openForm()
    shortcut()
    fireEvent.submit(list().getByRole('form', { name: '새 게시글 작성' }))
    expect(board.variablesOf(direct)).toHaveLength(1)
    board.instead.delete(direct)
    const check = await recover()
    press(check)
    press(check)
    await waitFor(() => expect(list().queryByPlaceholderText('제목')).toBeNull())
    const fields = {
      title: 'For @a-team', body: '@bob review these counts', hearth: 'ops', confirmedTargets: ['alice', 'bob'],
    }
    expect(board.variablesOf(direct)).toEqual(['PUBLISH', 'RECOVER'].map(mode => ({
      input: { ...fields, submission: { id: submissionId(0), mode } },
    })))
    expect(board.posts).toHaveLength(2)
    expect(board.posts[0]).toBe(saved)
    expect(board.variablesOf(creation)).toEqual([])

    openForm()
    press(list().getByRole('radio', { name: '지정한 수신자' }))
    write(title(), fields.title)
    write(body(), fields.body)
    write(destination(), fields.hearth)
    press(checkReaders())
    press(await confirm())
    await waitFor(() => expect(board.posts).toHaveLength(3))
    expect(submissionId(2)).not.toBe(submissionId(0))
  })

  it.each(['confirmed', 'lost'] as const)('recovers the first Direct send after a second reply is %s', async secondReply => {
    await composeDirect()
    write(destination(), 'ops')
    board.instead.set(direct, answer => {
      answer()
      return failing()
    })
    press(checkReaders())
    press(await confirm())
    await recover()
    const first = board.posts[0]
    const firstId = submissionId(0)

    if (secondReply === 'confirmed') board.instead.delete(direct)
    write(title(), 'Second @a-team')
    board.directRecipients = ['bob', 'carol']
    press(checkReaders())
    press(await confirm())
    if (secondReply === 'lost') {
      await recover()
      board.instead.delete(direct)
    } else {
      await waitFor(() => expect(list().queryByPlaceholderText('제목')).toBeNull())
      openForm()
      press(list().getByRole('radio', { name: '지정한 수신자' }))
      write(body(), '@bob review these counts')
      write(destination(), 'ops')
    }

    const secondId = submissionId(1)
    expect(secondId).not.toBe(firstId)
    board.directRecipients = ['alice', 'bob']
    write(title(), 'For @a-team')
    const check = await recover()
    press(check)
    await waitFor(() => expect(list().queryByPlaceholderText('제목')).toBeNull())
    expect(board.variablesOf(preview)).toHaveLength(2)
    expect(board.variablesOf(direct)).toHaveLength(3)
    expect(board.variablesOf(direct)[2]).toEqual({ input: {
      title: 'For @a-team', body: '@bob review these counts', hearth: 'ops', confirmedTargets: ['alice', 'bob'],
      submission: { id: firstId, mode: 'RECOVER' },
    } })
    expect(board.posts).toHaveLength(3)
    expect(board.posts).toContain(first)
    if (secondReply === 'lost') {
      board.directRecipients = ['bob', 'carol']
      openForm()
      press(list().getByRole('radio', { name: '지정한 수신자' }))
      write(title(), 'Second @a-team')
      write(body(), '@bob review these counts')
      write(destination(), 'ops')
      press(await recover())
      await waitFor(() => expect(list().queryByPlaceholderText('제목')).toBeNull())
      expect(board.variablesOf(direct)[3]).toEqual({ input: {
        title: 'Second @a-team', body: '@bob review these counts', hearth: 'ops',
        confirmedTargets: ['bob', 'carol'], submission: { id: secondId, mode: 'RECOVER' },
      } })
      expect(board.variablesOf(preview)).toHaveLength(2)
      expect(board.posts).toHaveLength(3)
    }
  })

  it('keeps a previous Direct send available after another post succeeds and its own check is refused', async () => {
    await composeDirect()
    write(destination(), 'ops')
    board.instead.set(direct, answer => {
      answer()
      return failing()
    })
    press(checkReaders())
    press(await confirm())
    await recover()
    const id = submissionId(0)
    board.instead.delete(direct)
    write(title(), 'Another @a-team')
    press(checkReaders())
    press(await confirm())
    await waitFor(() => expect(list().queryByPlaceholderText('제목')).toBeNull())

    openForm()
    press(list().getByText('For @a-team', { selector: 'summary' }))
    const check = () => list().getByRole('button', { name: 'For @a-team 전송 결과 확인' })
    board.directRecipients = ['carol']
    press(check())
    await waitFor(() => expect(board.variablesOf(direct)).toHaveLength(3))
    await waitFor(() => expect(check().hasAttribute('disabled')).toBe(false))
    expect(title().value).toBe('')
    expect(body().value).toBe('')
    board.directRecipients = ['alice', 'bob']
    press(check())
    await waitFor(() => expect(list().queryByRole('button', { name: 'For @a-team 전송 결과 확인' })).toBeNull())
    const expected = { input: {
      title: 'For @a-team', body: '@bob review these counts', hearth: 'ops',
      confirmedTargets: ['alice', 'bob'], submission: { id, mode: 'RECOVER' },
    } }
    expect(board.variablesOf(direct).slice(2)).toEqual([expected, expected])
    expect(board.variablesOf(preview)).toHaveLength(2)
    expect(board.posts).toHaveLength(3)
    expect(title().value).toBe('')
    expect(body().value).toBe('')
  })

  it('distinguishes identical titles by the original message when a check fails and is repeated', async () => {
    await composeDirect()
    board.instead.set(direct, answer => {
      answer()
      return failing()
    })
    press(checkReaders())
    press(await confirm())
    await recover()
    write(body(), '@bob later count')
    press(checkReaders())
    press(await confirm())
    await recover()
    board.instead.delete(direct)
    write(title(), 'Work in progress')
    const summaries = list().getAllByText('For @a-team', { selector: 'summary' })
    expect(summaries).toHaveLength(2)
    summaries.forEach(press)
    const check = (description: RegExp) => list().getByRole('button', { name: 'For @a-team 전송 결과 확인', description })
    const first = check(/review these counts/)
    const second = check(/later count/)
    board.directRecipients = ['carol']
    press(first)
    await waitFor(() => expect(board.variablesOf(direct)).toHaveLength(3))
    await waitFor(() => expect(first.hasAttribute('disabled')).toBe(false))
    expect(list().getAllByText('For @a-team', { selector: 'summary' })).toEqual(summaries)
    board.directRecipients = ['alice', 'bob']
    press(second)
    await waitFor(() => expect(second.isConnected).toBe(false))
    expect(check(/review these counts/)).toBe(first)
    expect(board.variablesOf(direct).slice(2)).toMatchObject([0, 1].map(at => ({
      input: { submission: { mode: 'RECOVER', id: submissionId(at) } },
    })))
    expect(title().value).toBe('Work in progress')
    expect(body().value).toBe('@bob later count')
    expect(board.posts).toHaveLength(3)
  })

  it('retains a saved send when the current audience temporarily differs from the confirmed one', async () => {
    await composeDirect()
    board.instead.set(direct, answer => {
      answer()
      return failing()
    })
    press(checkReaders())
    press(await confirm())
    await recover()
    const saved = board.posts[0]
    const id = submissionId(0)
    board.instead.delete(direct)
    board.directRecipients = ['bob', 'carol']
    press(await recover())
    await list().findByRole('button', { name: '새 글로 작성' })
    expect(title().value).toBe('For @a-team')
    expect(board.posts[0]).toBe(saved)

    board.directRecipients = ['alice', 'bob']
    press(await recover())
    await waitFor(() => expect(list().queryByPlaceholderText('제목')).toBeNull())
    expect(board.variablesOf(direct)).toMatchObject(['PUBLISH', 'RECOVER', 'RECOVER'].map(mode =>
      ({ input: { confirmedTargets: ['alice', 'bob'], submission: { mode, id } } })))
    expect(board.variablesOf(preview)).toHaveLength(1)
    expect(board.posts).toHaveLength(2)
    expect(board.posts[0]).toBe(saved)
  })

  it('keeps recovery read-only until a missing post is explicitly started over', async () => {
    await composeDirect()
    board.instead.set(direct, () => failing())
    press(checkReaders())
    press(await confirm())
    press(await recover())
    await waitFor(() => expect(board.variablesOf(direct)).toHaveLength(2))
    await waitFor(() => expect(list().getByRole('button', { name: '전송 결과 확인' }).hasAttribute('disabled')).toBe(false))
    board.instead.delete(direct)
    press(await recover())
    const start = await list().findByRole('button', { name: '새 글로 작성' })
    expect(board.variablesOf(direct)).toMatchObject(['PUBLISH', 'RECOVER', 'RECOVER'].map(mode =>
      ({ input: { submission: { mode, id: submissionId(0) } } })))
    expect(board.posts).toHaveLength(1)
    press(start)
    noConfirmation()
    expect(body().value).toBe('@bob review these counts')
    press(checkReaders())
    press(await confirm())
    await waitFor(() => expect(board.posts).toHaveLength(2))
    expect(submissionId(3)).not.toBe(submissionId(0))
    expect(board.variablesOf(direct)[3]).toMatchObject({ input: { submission: { mode: 'PUBLISH' } } })
  })

  it('clears a previous send notice on account change and ignores a later check result', async () => {
    await composeDirect()
    board.instead.set(direct, () => failing())
    press(checkReaders())
    press(await confirm())
    await recover()
    write(title(), 'A later post')
    press(list().getByText('For @a-team', { selector: 'summary' }))
    const check = () => list().getByRole('button', { name: 'For @a-team 전송 결과 확인' })
    board.instead.delete(direct)
    press(check())
    const privateNotice = () => shellToasts.value.find(toast => toast.message.includes('For @a-team'))
    await waitFor(() => expect(privateNotice()).toBeDefined())
    const release = hold(direct)
    press(check())
    await waitFor(() => expect(board.variablesOf(direct)).toHaveLength(3))
    act(() => {
      authSession.value = makeSignedInSession({ accountId: 'next-writer' })
      bumpSessionEpoch()
    })
    await screen.findByText('Body of p-1')
    expect(privateNotice()).toBeUndefined()
    await release()
    expect(privateNotice()).toBeUndefined()
    expect(board.posts).toHaveLength(1)
  })

  it('recovers only the sent draft and does not pass it to another account', async () => {
    await composeDirect()
    board.instead.set(direct, () => Response.json({ data: {
      createDirectBoardPost: { __typename: 'BoardPostCreationUnconfirmed', detail: 'pending' },
    } }))
    press(checkReaders())
    press(await confirm())
    await recover()
    write(destination(), 'elsewhere')
    expect(checkReaders()).toBeTruthy()
    write(destination(), '')
    await recover()
    write(body(), 'another draft')
    expect(checkReaders()).toBeTruthy()
    press(list().getByText('For @a-team', { selector: 'summary' }))
    expect(list().getByRole('button', { name: 'For @a-team 전송 결과 확인' })).toBeTruthy()
    write(body(), '@bob review these counts')
    const oldCheck = await recover()
    act(() => {
      authSession.value = makeSignedInSession({ accountId: 'another-writer' })
      bumpSessionEpoch()
      press(oldCheck)
    })
    await screen.findByText('Body of p-1')
    openForm()
    expect(title().value).toBe('')
    expect(body().value).toBe('')
    expect(list().queryByRole('region', { name: '이전 글 전송 확인' })).toBeNull()
    expect(board.variablesOf(direct)).toHaveLength(1)
    expect(board.posts).toHaveLength(1)
  })

  it('posts into the selected empty sub-board, then starts a new post with the next selection', async () => {
    openBoard([fakePost('p-1', { hearth: 'ops' })], undefined, () => {
      board.subBoards = () => ({ __typename: 'BoardSubBoardsReady', subBoards: [
        { id: btoa('BoardSubBoard:lab'), slug: 'lab', name: 'Lab team', description: 'Testing', postCount: 0 },
      ] })
    })
    await list().findByText('Title of p-1')
    pick('lab')
    await waitFor(() => expect(list().queryByText('Title of p-1')).toBeNull())
    openForm()
    expect(destination().value).toBe('lab')
    write(title(), 'In the lab')
    write(body(), 'A test result')
    send()
    await list().findByText('In the lab')
    expect(board.posts[0]?.hearth).toBe('lab')
    pick('ops')
    await list().findByText('Title of p-1')
    openForm()
    expect(destination().value).toBe('ops')
    expect(Array.from(destination().list?.options ?? [], option => option.value).sort()).toEqual(['lab', 'ops'])
  })

  it('keeps the original destination across a refusal and changes it only on request', async () => {
    openBoard([fakePost('p-1', { hearth: 'ops' }), fakePost('p-2', { hearth: 'lab' })])
    await list().findByText('Title of p-1')
    pick('ops')
    openForm()
    pick('lab')
    await list().findByText('Title of p-2')
    write(title(), 'Test this')
    write(body(), 'Two teams')
    board.refusal = 'posting denied'
    send()
    await list().findByText(/posting denied/)
    expect(destination().value).toBe('ops')
    press(list().getByRole('button', { name: /닫기$/ }))
    openForm()
    expect(destination().value).toBe('ops')
    press(list().getByRole('button', { name: 'lab에 게시하도록 변경' }))
    expect(board.variablesOf(creation)).toHaveLength(1)
    board.refusal = null
    send()
    await list().findByText('Test this')
    expect(board.variablesOf(creation)).toMatchObject([
      { input: { hearth: 'ops' } }, { input: { hearth: 'lab', body: 'Two teams' } },
    ])
  })

  it('releases an inherited destination when all text is erased but keeps an explicit choice', async () => {
    openBoard([fakePost('p-1', { hearth: 'ops' }), fakePost('p-2', { hearth: 'lab' })])
    await list().findByText('Title of p-1')
    pick('ops')
    openForm()
    write(body(), 'Will remove')
    write(body(), '')
    press(list().getByRole('button', { name: /닫기$/ }))
    pick('lab')
    openForm()
    expect(destination().value).toBe('lab')
    write(destination(), 'research')
    press(list().getByRole('button', { name: /닫기$/ }))
    pick('ops')
    openForm()
    write(title(), 'For research')
    write(body(), 'A note')
    send()
    await waitFor(() => expect(board.variablesOf(creation)).toMatchObject([{ input: { hearth: 'research' } }]))
    await waitFor(() => expect(list().queryByPlaceholderText('제목')).toBeNull())
  })

  it('preserves an explicitly blank destination even while the current filter is selected', async () => {
    openBoard([fakePost('p-1', { hearth: 'ops' })])
    await list().findByText('Title of p-1')
    pick('ops')
    openForm()
    write(destination(), '')
    write(title(), 'General')
    write(body(), 'For the workspace')
    fireEvent.keyDown(body(), { key: 'Enter', ctrlKey: true })
    await waitFor(() => expect(board.variablesOf(creation)).toMatchObject([{ input: { hearth: null } }]))
    await waitFor(() => expect(list().queryByPlaceholderText('제목')).toBeNull())
    expect(list().queryByText('General')).toBeNull()
    pick('')
    await list().findByText('General')
  })

  it('comes into the list, and the form closes', async () => {
    await compose()
    send()
    await list().findByText('My post')
    expect(list().queryByPlaceholderText('제목')).toBeNull()
  })

  it('leaves its draft open when nobody knows whether the Board has it, and reads the list again', async () => {
    await compose()
    board.instead.set(creation, () => Response.json({ data: {
      createBoardPost: { __typename: 'BoardPostCreationUnconfirmed', detail: 'the Board did not say' },
    } }))
    send()
    await list().findByText(/the Board did not say/)
    expect(title().value).toBe('My post')
    await waitFor(() => expect(board.variablesOf('BoardListQuery')).toHaveLength(2))
  })

  it('leaves the form as it is to whoever has typed on before the answer', async () => {
    const { release } = await sendSlowly()
    write(body(), 'What I say next')
    await release()
    await list().findByText('My post')
    expect([title().value, body().value]).toEqual(['My post', 'What I say next'])

    send()
    await waitFor(() => expect(list().queryByPlaceholderText('제목')).toBeNull())
    expect(board.posts.map((one) => one.body)).toEqual(['What I say next', 'What I say', 'Body of p-1'])
  })

  it('is not in the form any more when that was closed before the answer', async () => {
    const { release } = await sendSlowly()
    press(list().getByRole('button', { name: '취소' }))
    await release()
    await list().findByText('My post')
    openForm()
    expect([title().value, body().value]).toEqual(['', ''])
  })

  it('keeps a reopened draft even if its words match an earlier accepted post', async () => {
    const { release } = await sendSlowly()
    press(list().getByRole('button', { name: '취소' }))
    openForm()
    await release()
    await list().findByText('My post')
    expect([title().value, body().value]).toEqual(['My post', 'What I say'])
    write(body(), 'A separate post')
    send()
    await waitFor(() => expect(list().queryByPlaceholderText('제목')).toBeNull())
    expect(board.posts.map((one) => one.body)).toEqual(['A separate post', 'What I say', 'Body of p-1'])
  })

  it('keeps an edit undone before the first post came back', async () => {
    const { release } = await sendSlowly()
    write(body(), 'Changed before delivery')
    write(body(), 'What I say')
    await release()
    await list().findByText('My post')
    expect(body().value).toBe('What I say')
    expect(board.variablesOf(creation)).toHaveLength(1)
  })

  it('delivers a late refusal outside a reopened form', async () => {
    const { release } = await sendSlowly()
    press(list().getByRole('button', { name: '취소' }))
    openForm()
    board.refusal = 'the earlier post was refused'
    await release()
    await waitFor(() => expect(shellToasts.value).toHaveLength(1))
    expect(list().queryByRole('alert')).toBeNull()
    expect([title().value, body().value]).toEqual(['My post', 'What I say'])
    expect(board.posts).toHaveLength(1)
    board.refusal = null
    send()
    await list().findByText('My post')
    expect(board.posts).toHaveLength(2)
  })

  it('is named by its title when it is refused and another one stands in the form', async () => {
    const { release } = await sendSlowly()
    write(title(), 'Another post')
    board.refusal = 'the Board takes no writes'
    await release()
    expect((await list().findByRole('alert')).textContent).toMatch(/「My post」.*the Board takes no writes/)
    expect(title().value).toBe('Another post')
  })

  it('reads no list for a screen that was left', async () => {
    const { release, unmount } = await sendSlowly()
    unmount()
    await release()
    await waitFor(() => expect(shellToasts.value).toHaveLength(1))
    // Long enough for a read to have gone out.
    await act(() => new Promise<void>((resolve) => { setTimeout(resolve) }))
    expect(board.variablesOf('BoardListQuery')).toHaveLength(1)
  })

  it('does not tell a new session about a pending post, comment, reaction or vote', async () => {
    const { release } = await sendSlowly()
    const releaseVote = hold('BoardVotesCastMutation')
    const releaseReaction = hold('BoardReactionsSetMutation')
    const releaseComment = await holdComment('By the previous account')
    press(post().getByRole('button', { name: '반응 추가' }))
    press(post().getByRole('button', { name: '🔥' }))
    await waitFor(() => expect(board.variablesOf('BoardReactionsSetMutation')).toHaveLength(1))
    press(post().getByRole('button', { name: '추천 0' }))
    await waitFor(() => expect(board.variablesOf('BoardVotesCastMutation')).toHaveLength(1))
    act(() => { bumpSessionEpoch() })
    await screen.findByText('Body of p-1')
    await release()
    await releaseVote()
    await releaseComment()
    board.refusal = 'previous account only'
    await releaseReaction()
    board.refusal = null
    announce('p-1')
    await list().findByText('My post')
    expect(shellToasts.value).toEqual([])
    expect(list().queryByRole('alert')).toBeNull()
  })
})

describe('who may do what', () => {
  it('keeps a shared admin read-only when a comment loses its unavailable attachment', async () => {
    authSession.value = makeSignedInSession({ role: 'admin', contentAccess: 'shared_read_only' })
    const shared = fakePost('shared', {
      audience: { __typename: 'BoardAudienceTargets', targets: ['one', 'two'] },
      comments: [fakeComment('call', {
        audience: { __typename: 'BoardAudienceBroadcast', broadcast: true },
        attachments: [{ __typename: 'AttachmentUnavailable', attachmentId: 'att_lost', detail: 'attachment unreadable' }],
      })],
    })
    openBoard([shared])
    await post().findByText(/attachment unreadable \(att_lost\)/)
    for (const audience of ['@one', '@two', '@broadcast']) expect(post().getByText(audience)).toBeTruthy()
    const expectReadOnly = () => {
      expect(post().queryByRole('button', { name: /댓글 등록|답글|추천|고정|삭제|반응 추가/ })).toBeNull()
      expect(list().queryByRole('button', { name: /새 글/ })).toBeNull()
      expect(screen.queryByTestId('attachment-composer')).toBeNull()
      expect(post().queryByTestId('attachment-gallery')).toBeNull()
    }
    expectReadOnly()
    shared.comments[0] = fakeComment('call', { content: 'No attachment' })
    act(() => observer.rereadMountedViews())
    await post().findByText('No attachment')
    expect(post().queryByText(/att_lost/)).toBeNull()
    expectReadOnly()
    expect(board.variablesOf('BoardCommentWriteMutation')).toEqual([])
  })

  it('gives a reader the posts without the controls, and a player nothing', async () => {
    authSession.value = makeSignedInSession({ role: 'worker', contentAccess: 'shared_read_only' })
    openBoard([fakePost('p-1', { comments: [fakeComment('c-1')] })])
    await screen.findByText('Says c-1')
    expect(post().queryByRole('button', { name: /추천|답글|고정|삭제|반응 추가|댓글 등록/ })).toBeNull()
    expect(list().queryByRole('button', { name: /새 글/ })).toBeNull()
    expect(list().queryByRole('button', { name: '하위 게시판 만들기' })).toBeNull()
    cleanup()

    authSession.value = makePlayerSession()
    openBoard([fakePost('p-1')])
    expect(board.asked).toEqual([])
  })

  it('lets a worker write but not take a post away', async () => {
    authSession.value = makeSignedInSession({ role: 'worker' })
    openBoard([fakePost('p-1')])
    await screen.findByText('Body of p-1')
    expect(post().getByRole('button', { name: '댓글 등록' })).toBeTruthy()
    expect(post().queryByRole('button', { name: /고정|삭제/ })).toBeNull()
  })
})

describe('optimistic votes and desired-state reactions', () => {
  it('shows immediate optimistic UI for vote and desired-state reaction before server replies', async () => {
    const comment = fakeComment('c-1')
    const row = fakePost('p-1', { comments: [comment] })
    openBoard([row])
    await screen.findByText('Says c-1')
    const thread = () => within(post().getByLabelText('댓글 스레드'))
    const postHead = () => post().getAllByRole('button', { name: '추천 0' })[0]!

    const releaseVote = hold('BoardVotesCastMutation')
    const releaseReaction = hold('BoardReactionsSetMutation')

    // Post upvote updates optimistically before server resolves.
    press(postHead())
    const optimisticUp = post().getByRole('button', { name: '추천 1' }) as HTMLButtonElement
    expect(optimisticUp.getAttribute('aria-pressed')).toBe('true')
    expect(optimisticUp.disabled).toBe(true)

    // Post desired-state reaction (active: true) updates optimistically before server resolves.
    const postReactions = post().getAllByRole('button', { name: '반응 추가' })[0]!
    press(postReactions)
    press(post().getByRole('button', { name: '🔥' }))
    const optimisticFire = post().getByRole('button', { name: /🔥 1/ }) as HTMLButtonElement
    expect(optimisticFire.getAttribute('aria-pressed')).toBe('true')
    expect(optimisticFire.disabled).toBe(true)
    expect(board.variablesOf('BoardReactionsSetMutation')).toEqual([
      { input: { targetId: btoa('BoardPost:p-1'), emoji: '🔥', active: true } },
    ])

    await releaseVote()
    await releaseReaction()
    await waitFor(() => expect((post().getByRole('button', { name: '추천 1' }) as HTMLButtonElement).disabled).toBe(false))
    await waitFor(() => expect((post().getByRole('button', { name: /🔥 1/ }) as HTMLButtonElement).disabled).toBe(false))
    expect(row.votes).toBe(1)
    expect(row.currentVote).toBe('UP')
    expect(row.reactions).toEqual([{ emoji: '🔥', count: 1, reacted: true }])

    // Comment vote and reaction also update optimistically before server resolves.
    const releaseCommentVote = hold('BoardVotesCastMutation')
    const releaseCommentReaction = hold('BoardReactionsSetMutation')
    press(thread().getByRole('button', { name: '추천 0' }))
    expect(thread().getByRole('button', { name: '추천 1' }).getAttribute('aria-pressed')).toBe('true')
    press(thread().getByRole('button', { name: '반응 추가' }))
    press(thread().getByRole('button', { name: '👍' }))
    expect(thread().getByRole('button', { name: /👍 1/ }).getAttribute('aria-pressed')).toBe('true')
    await releaseCommentVote()
    await releaseCommentReaction()
    expect(comment.votes).toBe(1)
    expect(comment.reactions).toEqual([{ emoji: '👍', count: 1, reacted: true }])

    // Removing the post reaction sends active: false and removes optimistically.
    const releaseRemove = hold('BoardReactionsSetMutation')
    press(post().getByRole('button', { name: /🔥 1/ }))
    expect(post().queryByRole('button', { name: /🔥 1/ })).toBeNull()
    expect(board.variablesOf('BoardReactionsSetMutation')).toHaveLength(3)
    expect(board.variablesOf('BoardReactionsSetMutation')[2]).toEqual({
      input: { targetId: btoa('BoardPost:p-1'), emoji: '🔥', active: false },
    })
    await releaseRemove()
    expect(row.reactions).toEqual([])
    expect(board.faults).toEqual([])
  })

  it.each([
    {
      label: 'HTTP 403 permission denied',
      reply: () => Response.json({ error: 'permission denied' }, { status: 403 }),
      expectedMessage: 'permission denied',
    },
    {
      label: 'HTTP 400 validation error',
      reply: () => Response.json({ error: 'invalid target' }, { status: 400 }),
      expectedMessage: 'invalid target',
    },
    {
      label: 'typed GraphQL BoardWriteFailed',
      reply: () => Response.json({ data: { castBoardVote: { __typename: 'BoardWriteFailed', detail: 'Already_voted' } } }),
      expectedMessage: 'Already_voted',
    },
    {
      label: 'typed GraphQL FORBIDDEN error',
      reply: () => Response.json({ errors: [{ message: 'vote denied', extensions: { code: 'FORBIDDEN' } }] }),
      expectedMessage: 'vote denied',
    },
  ])('rolls back optimistic vote cleanly without reconciling lock on confirmed rejection ($label)', async ({ reply, expectedMessage }) => {
    const reader = makeSignedInSession({ role: 'admin' })
    authSession.value = reader
    openBoard([fakePost('p-1')])
    keepReader(reader)
    await screen.findByText('Body of p-1')
    expect(board.variablesOf('BoardPostQuery')).toHaveLength(1)

    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    board.instead.set('BoardVotesCastMutation', async () => {
      await held
      return reply()
    })

    press(post().getByRole('button', { name: '추천 0' }))
    expect(post().getByRole('button', { name: '추천 1' }).getAttribute('aria-pressed')).toBe('true')

    await act(async () => { release(); await held })
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain(expectedMessage))

    const rolledBack = post().getByRole('button', { name: '추천 0' }) as HTMLButtonElement
    expect(rolledBack.getAttribute('aria-pressed')).toBe('false')
    expect(rolledBack.disabled).toBe(false)
    expect(rolledBack.getAttribute('data-reconciling')).toBeNull()
    expect(post().queryByText('확인 중')).toBeNull()
    // Confirmed rejection rolls back cleanly without forcing an uncertain-write refetch.
    expect(board.variablesOf('BoardPostQuery')).toHaveLength(1)
  })

  it.each([
    {
      label: 'HTTP 403 permission denied',
      reply: () => Response.json({ error: 'reaction forbidden' }, { status: 403 }),
      expectedMessage: 'reaction forbidden',
    },
    {
      label: 'typed GraphQL BoardWriteFailed',
      reply: () => Response.json({ data: { setBoardReaction: { __typename: 'BoardWriteFailed', detail: 'unsupported emoji' } } }),
      expectedMessage: 'unsupported emoji',
    },
  ])('rolls back optimistic reaction cleanly without reconciling lock on confirmed rejection ($label)', async ({ reply, expectedMessage }) => {
    const reader = makeSignedInSession({ role: 'admin' })
    authSession.value = reader
    openBoard([fakePost('p-1')])
    keepReader(reader)
    await screen.findByText('Body of p-1')
    expect(board.variablesOf('BoardPostQuery')).toHaveLength(1)

    let release!: () => void
    const held = new Promise<void>((resolve) => { release = resolve })
    board.instead.set('BoardReactionsSetMutation', async () => {
      await held
      return reply()
    })

    press(post().getByRole('button', { name: '반응 추가' }))
    press(post().getByRole('button', { name: '🔥' }))
    expect(post().getByRole('button', { name: /🔥 1/ }).getAttribute('aria-pressed')).toBe('true')

    await act(async () => { release(); await held })
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain(expectedMessage))

    expect(post().queryByRole('button', { name: /🔥/ })).toBeNull()
    expect(post().queryByText('확인 중')).toBeNull()
    const addButton = post().getByRole('button', { name: '반응 추가' }) as HTMLButtonElement
    expect(addButton.disabled).toBe(false)
    expect(board.variablesOf('BoardPostQuery')).toHaveLength(1)
  })

  it.each([
    {
      label: 'transport drop after server commit',
      dropAfterCommit: () => Promise.reject(new TypeError('Failed to fetch')),
    },
    {
      label: 'HTTP 503 after server commit',
      dropAfterCommit: () => failing(),
    },
  ])('reconciles committed reaction via refetch on $label without silently rolling back or flipping it off', async ({ dropAfterCommit }) => {
    const row = fakePost('p-1')
    openBoard([row])
    await screen.findByText(row.body)

    // Server commits the reaction, then the response is lost in transit.
    board.instead.set('BoardReactionsSetMutation', (answer) => {
      answer()
      return dropAfterCommit()
    })
    const releaseRefetch = hold('BoardPostQuery')

    press(post().getByRole('button', { name: '반응 추가' }))
    press(post().getByRole('button', { name: '🔥' }))

    // Server has already persisted 🔥, while client saw an unknown transport failure.
    await waitFor(() => expect(row.reactions).toEqual([{ emoji: '🔥', count: 1, reacted: true }]))
    await waitFor(() => expect(board.variablesOf('BoardPostQuery')).toHaveLength(2))
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain('🔥 반응 변경 확인 필요'))

    // Control enters explicit reconciling state — NOT silent rollback to unlocked pre-click state.
    const reconcilingPill = post().getByRole('button', { name: /🔥 확인 중/ }) as HTMLButtonElement
    expect(reconcilingPill.disabled).toBe(true)
    expect(reconcilingPill.getAttribute('aria-pressed')).toBe('mixed')
    expect(reconcilingPill.getAttribute('aria-busy')).toBe('true')
    expect(reconcilingPill.getAttribute('data-reconciling')).toBe('true')
    expect((post().getByRole('button', { name: '반응 추가' }) as HTMLButtonElement).disabled).toBe(true)

    // Pressing again while reconciling cannot issue a second mutation or flip the reaction off.
    press(reconcilingPill)
    expect(board.variablesOf('BoardReactionsSetMutation')).toHaveLength(1)

    // Authoritative refetch completes: control converges cleanly to committed 🔥 1 (reacted=true).
    await releaseRefetch()
    const settled = await post().findByRole('button', { name: /🔥 1/ }) as HTMLButtonElement
    expect(settled.getAttribute('aria-pressed')).toBe('true')
    expect(settled.disabled).toBe(false)
    expect(settled.getAttribute('data-reconciling')).toBeNull()
    expect(post().queryByText('확인 중')).toBeNull()
    expect(row.reactions).toEqual([{ emoji: '🔥', count: 1, reacted: true }])
    expect(board.variablesOf('BoardReactionsSetMutation')).toHaveLength(1)
  })

  it('keeps reaction locked in reconciling state when initial refetch fails until retry succeeds', async () => {
    const row = fakePost('p-1')
    openBoard([row])
    await screen.findByText(row.body)

    board.instead.set('BoardReactionsSetMutation', (answer) => {
      answer()
      return Promise.reject(new TypeError('network down'))
    })
    board.instead.set('BoardPostQuery', failing)

    press(post().getByRole('button', { name: '반응 추가' }))
    press(post().getByRole('button', { name: '🔥' }))

    const retry = await post().findByRole('button', { name: '다시 시도' })
    const reconcilingPill = post().getByRole('button', { name: /🔥 확인 중/ }) as HTMLButtonElement
    expect(reconcilingPill.disabled).toBe(true)
    expect(reconcilingPill.getAttribute('data-reconciling')).toBe('true')

    board.instead.delete('BoardPostQuery')
    press(retry)
    const settled = await post().findByRole('button', { name: /🔥 1/ }) as HTMLButtonElement
    expect(settled.getAttribute('aria-pressed')).toBe('true')
    expect(settled.disabled).toBe(false)
    expect(post().queryByText('확인 중')).toBeNull()
    expect(board.variablesOf('BoardReactionsSetMutation')).toHaveLength(1)
  })

  it('reconciles committed vote via refetch on transport drop without losing server commit', async () => {
    const row = fakePost('p-1')
    openBoard([row])
    await screen.findByText(row.body)

    board.instead.set('BoardVotesCastMutation', (answer) => {
      answer()
      return Promise.reject(new TypeError('connection reset'))
    })
    const releaseListRefetch = hold('BoardListQuery')
    const releasePostRefetch = hold('BoardPostQuery')

    press(post().getByRole('button', { name: '추천 0' }))
    await waitFor(() => expect(board.variablesOf('BoardPostQuery')).toHaveLength(2))
    await waitFor(() => expect(shellToasts.value.at(-1)?.message).toContain('투표 확인 필요'))

    expect(post().getByText('확인 중')).toBeTruthy()
    const upButton = post().getByRole('button', { name: '추천 0' }) as HTMLButtonElement
    expect(upButton.disabled).toBe(true)
    expect(upButton.getAttribute('data-reconciling')).toBe('true')
    expect(upButton.getAttribute('aria-busy')).toBe('true')
    press(upButton)
    expect(board.variablesOf('BoardVotesCastMutation')).toHaveLength(1)

    await releaseListRefetch()
    await releasePostRefetch()
    const settled = await post().findByRole('button', { name: '추천 1' }) as HTMLButtonElement
    expect(settled.getAttribute('aria-pressed')).toBe('true')
    expect(settled.disabled).toBe(false)
    expect(settled.getAttribute('data-reconciling')).toBeNull()
    expect(post().queryByText('확인 중')).toBeNull()
  })

  it('discards stale in-flight vote and reaction error callbacks when sessionEpoch changes', async () => {
    const row = fakePost('p-1')
    openBoard([row])
    await screen.findByText(row.body)

    let dropVote!: () => void
    let dropReaction!: () => void
    const voteHeld = new Promise<Response>((_, reject) => {
      dropVote = () => reject(new TypeError('stale vote drop'))
    })
    const reactionHeld = new Promise<Response>((_, reject) => {
      dropReaction = () => reject(new TypeError('stale reaction drop'))
    })
    board.instead.set('BoardVotesCastMutation', () => voteHeld)
    board.instead.set('BoardReactionsSetMutation', () => reactionHeld)

    press(post().getByRole('button', { name: '추천 0' }))
    expect(post().getByRole('button', { name: '추천 1' }).getAttribute('aria-pressed')).toBe('true')
    press(post().getByRole('button', { name: '반응 추가' }))
    press(post().getByRole('button', { name: '🔥' }))
    expect(post().getByRole('button', { name: /🔥 1/ }).getAttribute('aria-pressed')).toBe('true')

    await waitFor(() => expect(board.variablesOf('BoardVotesCastMutation')).toHaveLength(1))
    await waitFor(() => expect(board.variablesOf('BoardReactionsSetMutation')).toHaveLength(1))

    // Account/workspace switch bumps sessionEpoch and remounts BoardSession cleanly.
    act(() => { bumpSessionEpoch() })
    await screen.findByText(row.body)
    const postQueriesAfterSwitch = board.variablesOf('BoardPostQuery').length

    // Late epoch-1 transport drops settle after the switch: must be discarded completely.
    await act(async () => {
      dropVote()
      dropReaction()
      await Promise.allSettled([voteHeld, reactionHeld])
    })

    expect(shellToasts.value).toEqual([])
    expect(post().queryByText('확인 중')).toBeNull()
    expect((post().getByRole('button', { name: '추천 0' }) as HTMLButtonElement).disabled).toBe(false)
    expect(post().queryByRole('button', { name: /🔥/ })).toBeNull()
    expect(board.variablesOf('BoardPostQuery')).toHaveLength(postQueriesAfterSwitch)
  })
})
