import { act, cleanup, fireEvent, waitFor, within } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { resetAuthStateForTests } from '../../core/auth'
import type { ObserverFrame } from '../../core/observer'
import { resetRelayEnvironmentForTest } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { connectorTimelinePath, connectorTimelineTarget, type ConnectorTimelineTarget } from '../../routes/paths'
import { resolveRoute } from '../../routes/router'
import { renderInShell } from '../../test-support/relay-shell'
import { ConnectorFeed } from './connector-feed'
import { dayGone } from './connector-feed-model'
import { NEWS_DELAY_MS } from './connector-feed-read'

const frameListeners = vi.hoisted(() => new Set<(frame: ObserverFrame) => void>())
vi.mock('../../core/observer', async () => ({
  ...await vi.importActual<typeof import('../../core/observer')>('../../core/observer'),
  subscribeObserverFrames: (listener: (frame: ObserverFrame) => void) => {
    frameListeners.add(listener)
    return () => { frameListeners.delete(listener) }
  },
  subscribeObserverReconnect: () => () => {},
}))

const SEEN = 'feed.seen'
const DAY = 1_766_000_000

interface TurnFixture {
  readonly at: number
  readonly openedAt?: number
  readonly callsUntil?: number
  readonly keeper?: string
  readonly text?: string
  readonly cause?: Record<string, unknown>
  readonly outcome?: string
  readonly subjects?: readonly string[]
  /** Subjects whose id says nothing to a person. */
  readonly mails?: readonly string[]
  /** Calls among its two that were put to an approval. */
  readonly held?: number
}

const schedule = (id: string) => ({ __typename: 'KeeperTurnScheduleCause', scheduleId: id, title: `${id} check` })
const direct = { __typename: 'KeeperTurnOtherCause', kind: 'NOT_RECORDED', sender: null }

function edge({ at, openedAt = DAY + at - 60, callsUntil = DAY + at + 1, keeper = 'alpha', text = `post ${at}`, cause = direct, outcome = 'COMPLETED', subjects = [], mails = [], held = 0 }: TurnFixture) {
  return {
    cursor: `cursor-${at}`,
    node: {
      __typename: 'KeeperTurn', id: `turn-${keeper}-${at}`, keeperName: keeper, turnRef: `trace#${keeper}#${at}`, openedAt, closedAt: DAY + at, callsUntil,
      outcome, cause,
      services: [{ providerId: 'tracker', label: 'Tracker', calls: 2, failed: 0, held }],
      subjects: [
        ...subjects.map(reference => ({
          providerId: 'tracker', label: 'Ticket', reference, opaque: false, url: `https://tracker.example/${reference}`,
        })),
        ...mails.map(reference => ({ providerId: 'post-office', label: 'Mail', reference, opaque: true, url: null })),
      ],
      closing: { __typename: 'KeeperTurnClosingText', text },
    },
  }
}

interface PageFixture {
  readonly turns: readonly TurnFixture[]
  /** The cursor of a page before this one. */
  readonly next?: string
  /** Newer posts are left out of a page that was asked for above a cursor. */
  readonly parted?: boolean
  readonly lookedBackTo?: number
  /** Keepers whose records were not read to the end, and why. */
  readonly unread?: readonly (readonly [keeperName: string, detail: string])[]
}

interface Asked {
  readonly after?: string | null
  readonly before?: string | null
  readonly keepers?: string[] | null
}

/** Answers each read, by the cursor it asks after or before and the Keepers it names. */
function serve(answer: (variables: Asked) => PageFixture | Response | Promise<PageFixture>) {
  const asked: Asked[] = []
  vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
    const url = new URL(String(input), 'http://localhost')
    if (!url.searchParams.get('operationName')?.startsWith('ConnectorFeed')) return Response.json({})
    const variables = JSON.parse(url.searchParams.get('variables') ?? '{}') as Asked
    asked.push(variables)
    const page = await answer(variables)
    if (page instanceof Response) return page
    const oldest = page.turns.at(-1)?.at ?? 0
    return Response.json({ data: { connectorTurns: {
      edges: page.turns.map(edge),
      pageInfo: {
        startCursor: page.turns[0] ? `cursor-${page.turns[0].at}` : page.next ?? null, hasPreviousPage: page.parted ?? false,
        endCursor: page.next ?? null, hasNextPage: page.next !== undefined,
      },
      lookedBackTo: DAY + (page.lookedBackTo ?? oldest), hiddenKeepers: 0,
      unread: (page.unread ?? []).map(([keeperName, detail]) => ({ keeperName, detail })),
    } } })
  }))
  return asked
}

/** Lets the time from a finished turn's notice to the look for its post go by. */
async function finishTurn(during: () => void = () => {}) {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  try {
    for (const listener of frameListeners) {
      listener({ data: { type: 'workspace_dataset_changed', dataset: 'dashboard_observation', topic: 'keeper_turns' } } as ObserverFrame)
    }
    during()
    await act(() => vi.advanceTimersByTimeAsync(NEWS_DELAY_MS))
  } finally {
    vi.useRealTimers()
  }
}

/** Reports the elements the feed watches, so a test can bring one onto the screen. */
function watchScreen() {
  const watched = new Map<Element, (entries: { isIntersecting: boolean }[]) => void>()
  vi.stubGlobal('IntersectionObserver', class {
    private readonly report: (entries: { isIntersecting: boolean }[]) => void
    private readonly mine: Element[] = []
    constructor(report: (entries: { isIntersecting: boolean }[]) => void) { this.report = report }
    observe(element: Element) {
      this.mine.push(element)
      watched.set(element, this.report)
    }
    disconnect() { for (const element of this.mine) watched.delete(element) }
  })
  return (element: Element) => act(() => {
    for (const [holder, report] of watched) if (holder.contains(element)) report([{ isIntersecting: true }])
  })
}

const feed = (props: Record<string, unknown> = {}) => renderInShell(html`<${ConnectorFeed} personal=${false} keepers=${null}
  connected=${[]} seenKey=${SEEN} nameOf=${(name: string) => name} onKeeper=${vi.fn()} controls=${null} ...${props} />`)

type View = ReturnType<typeof feed>
const list = (view: View) => within(view.getByRole('region', { name: '최신 글' }))
const side = (view: View) => within(view.getByRole('region', { name: '이어지는 일' }))
const texts = (scope: ReturnType<typeof within>) => scope.queryAllByText(/^post \d+$/).map((node: HTMLElement) => node.textContent)
const line = (view: View) => list(view).queryByText(/^여기까지 봤습니다/)
// The panes of the first read give way to the panes of the posts, so each look finds the pane anew.
const older = (view: View) => waitFor(() => list(view).getByRole('button', { name: '이전 글 더 보기' }))
const reread = (view: View) => fireEvent.click(view.getByRole('button', { name: '새로고침' }))
const seenAt = (at: number) => window.localStorage.setItem(SEEN, String(DAY + at))
const seen = () => Number(window.localStorage.getItem(SEEN)) - DAY

describe('connector feed', () => {
  beforeEach(() => {
    window.localStorage.clear()
    resetAuthStateForTests()
    resetRelayEnvironmentForTest()
    vi.stubGlobal('IntersectionObserver', undefined)
  })
  afterEach(() => {
    cleanup()
    vi.unstubAllGlobals()
    vi.restoreAllMocks()
  })

  it.each([100, 160])('keeps a call stamped at closing in the records link for a turn opened at %i', async opened => {
    const openedAt = DAY + opened
    // The server reads [openedAt, callsUntil), including a call at closedAt.
    const callsUntil = 1_766_000_160.0000002
    serve(() => ({ turns: [{ at: 160, openedAt, callsUntil }] }))
    const view = feed()
    await view.findByText('post 160')
    const link = list(view).getByRole('link', { name: '기록' })
    const target = connectorTimelineTarget(resolveRoute(link.getAttribute('href')!.slice(1)).query)
    expect(target).toEqual({ kind: 'turn', keeper: 'alpha', turnRef: 'trace#alpha#160', from: openedAt, until: callsUntil })
  })

  it('marks the posts that came after the place where the reader stopped, in the list and in an opened thread', async () => {
    seenAt(100)
    serve(() => ({ turns: [
      { at: 160, cause: schedule('morning') }, { at: 90, keeper: 'beta' }, { at: 80, cause: schedule('morning') },
    ] }))
    const view = feed()
    await view.findByText('post 160')
    const news = (scope: ReturnType<typeof within>, text: string) =>
      scope.getByText(text).closest<HTMLElement>('article')?.dataset.news
    expect(news(list(view), 'post 160')).toBe('true')
    expect(news(list(view), 'post 90')).toBe('false')
    fireEvent.click(list(view).getByRole('button', { name: /타래 보기/ }))
    expect(news(side(view), 'post 80')).toBe('false')
    expect(news(side(view), 'post 160')).toBe('true')
  })

  it('counts how much of a day is gone since a post, and no more than one', () => {
    const later = (hours: number) => new Date((DAY + hours * 3600) * 1000)
    expect([-1, 0, 6, 24, 90].map(hours => dayGone(DAY, later(hours)))).toEqual([0, 0, 0.25, 1, 1])
  })

  it('has one card for a thread, with its last post, and opens the whole thread oldest first', async () => {
    serve(() => ({ turns: [
      { at: 500, cause: schedule('morning') }, { at: 400 }, { at: 300, cause: schedule('morning'), keeper: 'beta' },
      { at: 200 }, { at: 100, cause: schedule('evening') },
    ] }))
    const view = feed()
    await view.findByText('post 500')
    // The two turns nobody named a cause for are not one thread.
    expect(texts(list(view))).toEqual(['post 500', 'post 400', 'post 200', 'post 100'])

    fireEvent.click(list(view).getByRole('button', { name: /타래 보기/ }))
    expect(texts(side(view))).toEqual(['post 300', 'post 500'])

    fireEvent.click(side(view).getByRole('button', { name: '이어지는 일 목록' }))
    expect(texts(side(view))).toEqual([])
  })

  it('joins the posts on one subject across threads and Keepers', async () => {
    serve(() => ({ turns: [
      { at: 300, cause: schedule('morning'), subjects: ['T-1', 'T-2'] },
      { at: 200, keeper: 'beta', subjects: ['T-1'] },
      { at: 100, subjects: ['T-3'] },
    ] }))
    const view = feed()
    await view.findByText('post 300')
    const continuing = side(view).getAllByRole('listitem')
    expect(continuing).toHaveLength(1)
    expect(continuing[0]!.textContent).toContain('T-1')
    expect(continuing[0]!.querySelector('.cf-subject-ref')?.getAttribute('title')).toBe('T-1')
    expect(
      Array.from(view.getByRole('region', { name: '최신 글' }).querySelectorAll('.cf-subject-ref'))
        .map(node => node.getAttribute('title')),
    ).toContain('T-1')

    fireEvent.click(within(continuing[0]!).getByRole('button'))
    expect(texts(side(view))).toEqual(['post 200', 'post 300'])
    // From the subject back to the thread one of its posts is in.
    fireEvent.click(side(view).getByRole('button', { name: /morning check/ }))
    expect(texts(side(view))).toEqual(['post 300'])
  })

  it('counts the subjects it cannot name, and opens one from its posts', async () => {
    serve(() => ({ turns: [{ at: 200, mails: ['0a1b'] }, { at: 100, mails: ['0a1b'] }] }))
    const view = feed()
    await view.findByText('post 200')
    expect(side(view).queryAllByRole('listitem')).toHaveLength(0)
    expect(side(view).getByText(/Mail 1개/)).toBeTruthy()
    fireEvent.click(list(view).getAllByRole('button', { name: /^Mail/ })[0]!)
    expect(texts(side(view))).toEqual(['post 100', 'post 200'])
  })

  it('draws the line where the last visit ended, and moves it once the reader has passed it', async () => {
    const pages = [{ turns: [{ at: 100 }] }, { turns: [{ at: 300 }, { at: 200 }, { at: 100 }] }]
    serve(() => pages[0]!)
    const first = feed()
    await first.findByText('post 100')
    expect(line(first)).toBeNull()
    first.unmount()

    serve(() => pages[1]!)
    const bring = watchScreen()
    const second = feed()
    await second.findByText('post 300')
    expect(line(second)!.compareDocumentPosition(second.getByText('post 200'))).toBe(Node.DOCUMENT_POSITION_PRECEDING)
    expect(line(second)!.compareDocumentPosition(second.getByText('post 100'))).toBe(Node.DOCUMENT_POSITION_FOLLOWING)
    second.unmount()

    // Leaving before the line was on the screen keeps it where it was.
    const third = feed()
    await third.findByText('post 300')
    expect(line(third)).not.toBeNull()
    bring(line(third)!)
    expect(line(third)).not.toBeNull()
    third.unmount()

    const fourth = feed()
    await fourth.findByText('post 300')
    expect(line(fourth)).toBeNull()
  })

  it('draws the line below the last card when every thread has news', async () => {
    seenAt(150)
    serve(() => ({ turns: [{ at: 300, cause: schedule('morning') }, { at: 200 }, { at: 100, cause: schedule('morning') }] }))
    const bring = watchScreen()
    const view = feed()
    await view.findByText('post 300')
    expect(texts(list(view))).toEqual(['post 300', 'post 200'])
    expect(line(view)!.compareDocumentPosition(list(view).getByText('post 200'))).toBe(Node.DOCUMENT_POSITION_PRECEDING)
    // The thread's own older post says that no news is left to load.
    expect(list(view).getByText('새 글 2개')).toBeTruthy()
    bring(line(view)!)
    expect(seen()).toBe(300)
  })

  it('keeps the place while every loaded post is new, until the records end', async () => {
    seenAt(10)
    serve(({ after }) => after == null ? { turns: [{ at: 300 }], next: 'page-2' } : { turns: [{ at: 200 }] })
    const bring = watchScreen()
    const view = feed()
    const more = await older(view)
    expect(list(view).getByText('새 글 1개 이상')).toBeTruthy()
    bring(more)
    expect(seen()).toBe(10)

    fireEvent.click(more)
    await view.findByText('post 200')
    expect(list(view).getByText('새 글 2개')).toBeTruthy()
    expect(line(view)).toBeNull()
    bring(list(view).getByText('남아 있는 기록은 여기까지입니다.'))
    expect(seen()).toBe(300)
  })

  it('takes nothing for seen while a phone shows the other pane', async () => {
    seenAt(100)
    serve(() => ({ turns: [{ at: 300, cause: schedule('morning') }, { at: 200, cause: schedule('morning') }, { at: 100 }] }))
    // The stylesheet of a narrow screen hides the pane that is not shown.
    vi.spyOn(window, 'getComputedStyle').mockImplementation((element) => {
      const shown = element.closest('.md-split')?.getAttribute('data-pane')
      const hidden = element.closest('.md-master, .md-detail')?.classList.contains(`md-${shown}`) === false
      return { visibility: hidden ? 'hidden' : 'visible', getPropertyValue: () => '' } as unknown as CSSStyleDeclaration
    })
    const bring = watchScreen()
    const view = feed()
    await view.findByText('post 300')
    const mark = line(view)!
    fireEvent.click(list(view).getByRole('button', { name: /타래 보기/ }))
    expect(texts(side(view))).toEqual(['post 200', 'post 300'])
    bring(mark)
    expect(seen()).toBe(100)

    fireEvent.click(view.getByRole('button', { name: '최신 글' }))
    bring(mark)
    expect(seen()).toBe(300)
  })

  it('lets the reader drop the news without scrolling through it', async () => {
    seenAt(100)
    serve(() => ({ turns: [{ at: 300 }, { at: 100 }] }))
    const view = feed()
    await view.findByText('post 300')
    fireEvent.click(view.getByRole('button', { name: '모두 본 것으로' }))
    expect(line(view)).toBeNull()
    expect(seen()).toBe(300)
  })

  it('leaves the place alone when another tab got further', async () => {
    seenAt(100)
    serve(() => ({ turns: [{ at: 200 }, { at: 100 }] }))
    const view = feed()
    await view.findByText('post 200')
    seenAt(300)
    fireEvent.click(view.getByRole('button', { name: '모두 본 것으로' }))
    expect(seen()).toBe(300)
  })

  it('says when the browser does not keep the place', async () => {
    vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => { throw new Error('full') } })
    serve(() => ({ turns: [{ at: 100 }] }))
    const view = feed()
    await view.findByText('이 기기에 읽은 곳을 저장하지 못했습니다.')
  })

  it.each([
    ['at the first new post', 150, /^여기까지 봤습니다/],
    ['at its last post when none is new', 300, /post 300/],
    ['at its top when all are new', 50, null],
  ])('opens a thread %s', async (_where, place, expected) => {
    seenAt(place)
    serve(() => ({ turns: [300, 200, 100].map(at => ({ at, cause: schedule('morning') })) }))
    const shown: (string | null)[] = []
    vi.spyOn(Element.prototype, 'scrollIntoView').mockImplementation(function (this: Element) { shown.push(this.textContent) })
    const view = feed()
    await view.findByText('post 300')
    fireEvent.click(list(view).getByRole('button', { name: /타래 보기/ }))
    expect(texts(side(view))).toEqual(['post 100', 'post 200', 'post 300'])
    // It scrolls in the frame after the one that drew it.
    await act(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(undefined)))))
    if (expected === null) expect(shown).toEqual([])
    else expect(shown).toEqual([expect.stringMatching(expected)])
  })

  it('adds older posts to the threads they belong to, and keeps the list when that read fails', async () => {
    let broken = true
    const asked = serve(({ after }) => {
      if (after == null) return { turns: [{ at: 300, cause: schedule('morning') }], next: 'page-2' }
      return broken ? Response.json({ errors: [{ message: 'ledger busy' }] }) : { turns: [{ at: 200, cause: schedule('morning') }, { at: 100 }] }
    })
    const view = feed()
    fireEvent.click(await older(view))
    expect((await list(view).findByRole('alert')).textContent).toContain('ledger busy')
    expect(texts(list(view))).toEqual(['post 300'])

    broken = false
    fireEvent.click(await older(view))
    await view.findByText('post 100')
    expect(asked.map(({ after }) => after ?? null)).toEqual([null, 'page-2', 'page-2'])
    expect(texts(list(view))).toEqual(['post 300', 'post 100'])
    expect(view.queryByRole('button', { name: '이전 글 더 보기' })).toBeNull()
    fireEvent.click(list(view).getByRole('button', { name: /타래 보기/ }))
    expect(texts(side(view))).toEqual(['post 200', 'post 300'])
  })

  it('names every Keeper whose records a loaded page did not read, until the list is read again', async () => {
    serve(({ after }) => after == null
      ? { turns: [{ at: 300 }], next: 'page-2', unread: [['gamma', 'bad line'], ['gamma', 'bad catalog']] }
      : { turns: [{ at: 200 }], unread: [['delta', 'bad row']] })
    const view = feed()
    const more = await older(view)
    expect(view.getByText('기록을 다 읽지 못한 Keeper 1명')).toBeTruthy()
    fireEvent.click(more)
    await view.findByText('post 200')
    expect(view.getByText('기록을 다 읽지 못한 Keeper 2명')).toBeTruthy()
    expect(view.getByText(/bad line · bad catalog/)).toBeTruthy()

    reread(view)
    await view.findByText('기록을 다 읽지 못한 Keeper 1명')
    expect(texts(list(view))).toEqual(['post 300'])
  })

  it('reads one Keeper from the server when it is picked', async () => {
    const asked = serve(({ keepers }) => keepers?.[0] === 'beta'
      ? { turns: [{ at: 200, keeper: 'beta' }, { at: 50, keeper: 'beta' }] }
      : { turns: [{ at: 300 }, { at: 200, keeper: 'beta' }] })
    const view = feed({ connected: ['alpha', 'beta', 'quiet'] })
    await view.findByText('post 300')
    const faces = () => within(view.getByRole('group', { name: 'Keeper 고르기' })).getAllByRole('button').map(node => node.textContent)
    const beta = () => within(view.getByRole('group', { name: 'Keeper 고르기' })).getByRole('button', { name: /beta/ })
    const before = faces()
    beta().focus()
    fireEvent.click(beta())
    await view.findByText('post 50')
    // The row is drawn anew, and a reader on the keyboard goes on from the same face.
    expect(document.activeElement).toBe(beta())
    expect(texts(list(view))).toEqual(['post 200', 'post 50'])
    expect(faces()).toEqual(before)
    // One Keeper's posts do not tell how far the reader got in everyone's.
    expect(seen()).toBe(300)

    fireEvent.click(within(view.getByRole('group', { name: 'Keeper 고르기' })).getByRole('button', { pressed: true }))
    await view.findByText('post 300')
    expect(asked.map(({ keepers }) => keepers ?? null)).toEqual([null, ['beta'], null])
  })

  it('draws the list it read before at once, and what is newer when the server answers', async () => {
    serve(() => ({ turns: [{ at: 100 }] }))
    const first = feed()
    await first.findByText('post 100')
    first.unmount()

    let answer = (_page: PageFixture) => {}
    serve(() => new Promise(resolve => { answer = resolve }))
    const second = feed()
    expect(texts(list(second))).toEqual(['post 100'])
    await waitFor(() => expect(fetch).toHaveBeenCalled())
    answer({ turns: [{ at: 200 }, { at: 100 }] })
    await second.findByText('post 200')
    expect(texts(list(second))).toEqual(['post 200', 'post 100'])
  })

  it('shows a picked Keeper what the whole list has of it until its own list is read', async () => {
    let answer = (_page: PageFixture) => {}
    serve(({ keepers }) => keepers == null
      ? { turns: [{ at: 300 }, { at: 200, keeper: 'beta' }], next: 'page-2', unread: [['gamma', 'bad line']] }
      : new Promise(resolve => { answer = resolve }))
    const view = feed({ connected: ['alpha', 'beta'] })
    await view.findByText('post 300')
    fireEvent.click(within(view.getByRole('group', { name: 'Keeper 고르기' })).getByRole('button', { name: /beta/ }))
    expect(texts(list(view))).toEqual(['post 200'])
    expect(list(view).getByText('글을 불러오는 중…')).toBeTruthy()
    // What the whole list says of its pages is not said of this Keeper's.
    expect(list(view).queryByText('이전 글 더 보기')).toBeNull()
    expect(list(view).queryByText(/기록을 다 읽지 못한/)).toBeNull()

    await waitFor(() => expect(fetch).toHaveBeenCalledTimes(2))
    answer({ turns: [{ at: 200, keeper: 'beta' }, { at: 50, keeper: 'beta' }] })
    await view.findByText('post 50')
    expect(texts(list(view))).toEqual(['post 200', 'post 50'])
    expect(list(view).queryByText('글을 불러오는 중…')).toBeNull()
  })

  it('puts the posts that came above the list once the reader asks for them, and keeps the ones below', async () => {
    let above: PageFixture = { turns: [] }
    const asked = serve(({ after, before }) => before != null ? above
      : after != null ? { turns: [{ at: 50 }] } : { turns: [{ at: 100 }], next: 'page-2' })
    const scrolled = vi.fn()
    vi.stubGlobal('matchMedia', () => ({ matches: false }))
    Element.prototype.scrollTo = scrolled
    const view = feed()
    fireEvent.click(await older(view))
    await view.findByText('post 50')
    await finishTurn()
    expect(view.queryByRole('button', { name: /보기$/ })).toBeNull()

    above = { turns: [{ at: 300, keeper: 'beta' }, { at: 200 }] }
    await finishTurn()
    const waiting = await view.findByRole('button', { name: /새 글 2개 보기$/ })
    expect(texts(list(view))).toEqual(['post 100', 'post 50'])
    expect(scrolled).not.toHaveBeenCalled()
    fireEvent.click(waiting)
    expect(texts(list(view))).toEqual(['post 300', 'post 200', 'post 100', 'post 50'])
    expect(scrolled).toHaveBeenCalledExactlyOnceWith({ top: 0, behavior: 'smooth' })
    expect(view.queryByRole('button', { name: /보기$/ })).toBeNull()

    above = { turns: [{ at: 400 }] }
    await finishTurn()
    await view.findByRole('button', { name: /새 글 1개 보기$/ })
    expect(asked.map(({ after, before }) => after ?? before ?? null))
      .toEqual([null, 'page-2', 'cursor-100', 'cursor-100', 'cursor-300'])
  })

  it('reads the newest page again when more posts came than join the list', async () => {
    let came = false
    const asked = serve(({ before }) => before != null ? { turns: [{ at: 200 }], parted: true }
      : came ? { turns: [{ at: 900 }, { at: 800 }], next: 'page-2' } : { turns: [{ at: 100 }] })
    const view = feed()
    await view.findByText('post 100')
    came = true
    await finishTurn()
    const waiting = await view.findByRole('button', { name: /새 글 1개 이상 보기$/ })
    // Another page above would not reach the newest one either.
    await finishTurn()
    expect(asked).toHaveLength(2)
    fireEvent.click(waiting)
    await view.findByText('post 900')
    expect(texts(list(view))).toEqual(['post 900', 'post 800'])
  })

  it('opens again where the reader left it, and asks only for what came above', async () => {
    const asked = serve(({ before }) => before != null ? { turns: [{ at: 400 }] } : { turns: [{ at: 300 }, { at: 200 }, { at: 100 }] })
    // Every card is 100 high, below a pane whose top is at 10.
    vi.spyOn(Element.prototype, 'getBoundingClientRect').mockImplementation(function (this: Element) {
      const pane = this.closest('.md-master')
      const cards = [...pane?.querySelectorAll('[data-card]') ?? []]
      const top = this === pane ? 10 : 10 + cards.indexOf(this) * 100 - (pane?.scrollTop ?? 0)
      return { top, bottom: top + 100 } as DOMRect
    })
    const pane = (view: View) => view.container.querySelector('.md-master')!
    const first = feed()
    await first.findByText('post 300')
    pane(first).scrollTop = 130
    first.unmount()

    const second = feed()
    expect(texts(list(second))).toEqual(['post 300', 'post 200', 'post 100'])
    expect(pane(second).scrollTop).toBe(130)
    await second.findByRole('button', { name: /새 글 1개 보기$/ })
    expect(pane(second).scrollTop).toBe(130)
    expect(asked.map(({ before }) => before ?? null)).toEqual([null, 'cursor-300'])

    // From the top it is read anew.
    pane(second).scrollTop = 0
    second.unmount()
    const third = feed()
    await waitFor(() => expect(asked).toHaveLength(3))
    expect(asked[2]!.before ?? null).toBeNull()
    await waitFor(() => expect(texts(list(third))).toEqual(['post 300', 'post 200', 'post 100']))
  })

  it('says when it cannot tell whether newer posts came, and keeps the list', async () => {
    let down = false
    serve(() => down ? Response.json({ errors: [{ message: 'not now' }] }) : { turns: [{ at: 100 }] })
    const view = feed()
    await view.findByText('post 100')
    down = true
    await finishTurn()
    expect((await view.findByText(/새 글이 있는지 확인하지 못했습니다/)).textContent).toContain('not now')
    expect(texts(list(view))).toEqual(['post 100'])
  })

  it('does not look for newer posts while its tab is hidden, and looks once it is shown', async () => {
    const asked = serve(() => ({ turns: [{ at: 100 }] }))
    const view = feed()
    await view.findByText('post 100')
    const hidden = vi.spyOn(document, 'hidden', 'get').mockReturnValue(true)
    await finishTurn()
    expect(asked).toHaveLength(1)
    await finishTurn(() => {
      hidden.mockReturnValue(false)
      document.dispatchEvent(new Event('visibilitychange'))
    })
    await waitFor(() => expect(asked).toHaveLength(2))
  })

  it('reads the page before as the reader comes near the end, until a page brings no post', async () => {
    const pages: Record<string, PageFixture> = {
      '': { turns: [{ at: 300 }], next: 'page-2' },
      'page-2': { turns: [{ at: 200 }], next: 'page-3' },
      'page-3': { turns: [], next: 'page-4', lookedBackTo: 50 },
      'page-4': { turns: [{ at: 40 }] },
    }
    const asked = serve(({ after }) => pages[after ?? '']!)
    const bring = watchScreen()
    const view = feed()
    const end = async () => {
      await older(view)
      bring(view.container.querySelector('.cf-near-end')!)
    }
    await end()
    await view.findByText('post 200')
    await end()
    await waitFor(() => expect(asked).toHaveLength(3))
    await end()
    expect(asked.map(({ after }) => after ?? null)).toEqual([null, 'page-2', 'page-3'])
    fireEvent.click(await older(view))
    await view.findByText('post 40')
  })

  it('says how far it looked when a page holds no post, and reads on from there', async () => {
    const asked = serve(({ after }) => after == null
      ? { turns: [], next: 'before-the-quiet-hours', lookedBackTo: 100 } : { turns: [{ at: 50 }] })
    const view = feed()
    const more = await older(view)
    expect(list(view).getByText(/까지 살펴봤습니다\.$/)).toBeTruthy()
    fireEvent.click(more)
    await view.findByText('post 50')
    expect(asked.at(-1)?.after).toBe('before-the-quiet-hours')
  })

  it('keeps the posts it has when reading the newest again fails', async () => {
    let down = false
    serve(() => down ? Response.json({ errors: [{ message: 'not now' }] }) : { turns: [{ at: 100 }] })
    const view = feed()
    await view.findByText('post 100')
    down = true
    reread(view)
    expect((await view.findByRole('alert')).textContent).toContain('not now')
    expect(texts(list(view))).toEqual(['post 100'])
    down = false
    reread(view)
    await waitFor(() => expect(view.queryByRole('alert')).toBeNull())
  })

  it('says how many calls were put to an approval', async () => {
    serve(() => ({ turns: [{ at: 100, held: 1 }] }))
    const view = feed()
    expect(await view.findByText('승인 요청 1번')).toBeTruthy()
  })

  it('names a cause and an ending that only a newer server knows', async () => {
    serve(() => ({ turns: [{ at: 100, cause: { ...direct, kind: 'FULL_MOON' }, outcome: 'EVAPORATED' }] }))
    const view = feed()
    await view.findByText('post 100')
    expect(view.getByText('알 수 없는 이유 (FULL_MOON). 페이지를 새로고침하세요.')).toBeTruthy()
    expect(view.getByText('알 수 없는 결과 (EVAPORATED). 페이지를 새로고침하세요.')).toBeTruthy()
  })

  it.each([
    ['the newest page', reread],
    ['an older page', async (view: View) => { fireEvent.click(await older(view)) }],
  ])('takes the posts away when the session may no longer read %s', async (_what, readAgain) => {
    let allowed = true
    serve(() => allowed ? { turns: [{ at: 100 }], next: 'page-2' } : Response.json({}, { status: 403 }))
    const view = feed()
    await view.findByText('post 100')
    allowed = false
    await readAgain(view)
    await view.findByRole('alert')
    expect(view.queryByText('post 100')).toBeNull()
  })

  it('virtualizes a 500-thread feed while keeping off-screen SeenMark (lineAt) connected for IntersectionObserver', async () => {
    const total = 500
    // Newest turn at 1000 down to oldest at 501; last seen at 600 puts lineAt at index 400 (far off-screen).
    seenAt(600)
    const turns = Array.from({ length: total }, (_, index) => ({ at: 1000 - index }))
    serve(() => ({ turns }))
    const bring = watchScreen()
    const view = feed()
    await view.findByText('post 1000')

    const masterPane = view.container.querySelector<HTMLElement>('.md-master')!
    const initialCards = masterPane.querySelectorAll('[data-card]')
    expect(initialCards.length).toBeGreaterThan(0)
    expect(initialCards.length).toBeLessThan(35)
    expect(list(view).queryByText('post 750')).toBeNull()

    // Even at index 400, SeenMark's divider is pinned by rangeExtractor and observed.
    const unreadLine = line(view)
    expect(unreadLine).not.toBeNull()
    expect(unreadLine?.isConnected).toBe(true)
    bring(unreadLine!)
    expect(seen()).toBe(1000)

    // Scrolling deep into the feed mounts threads around index 250 without mounting all 500.
    Object.defineProperty(masterPane, 'clientHeight', { value: 600, configurable: true })
    Object.defineProperty(masterPane, 'scrollHeight', { value: total * 210, configurable: true })
    masterPane.scrollTop = 250 * 210
    fireEvent.scroll(masterPane)

    await waitFor(() => {
      expect(list(view).queryByText('post 750')).toBeTruthy()
    })
    expect(masterPane.querySelectorAll('[data-card]').length).toBeLessThan(35)
  })

  it('restores useKeptPlace into a deep 500-thread feed by pinning the saved card anchor on remount', async () => {
    const total = 500
    const turns = Array.from({ length: total }, (_, index) => ({ at: 1000 - index }))
    serve(({ before }) => (before != null ? { turns: [] } : { turns }))
    const ROW_H = 210
    vi.spyOn(Element.prototype, 'getBoundingClientRect').mockImplementation(function (this: Element) {
      const pane = this.closest('.md-master')
      if (this === pane) return { top: 0, bottom: 600, height: 600 } as DOMRect
      if (this.hasAttribute('data-card')) {
        const index = Number(this.getAttribute('data-index') ?? '0')
        const top = index * ROW_H - (pane?.scrollTop ?? 0)
        return { top, bottom: top + ROW_H, height: ROW_H } as DOMRect
      }
      return { top: 0, bottom: 0, height: 0 } as DOMRect
    })

    const first = feed()
    await first.findByText('post 1000')
    const firstPane = first.container.querySelector<HTMLElement>('.md-master')!
    Object.defineProperty(firstPane, 'clientHeight', { value: 600, configurable: true })
    Object.defineProperty(firstPane, 'scrollHeight', { value: total * ROW_H, configurable: true })
    // Scroll down to thread index 250 (offset 25px below viewport top) and unmount.
    const savedTop = 250 * ROW_H + 25
    firstPane.scrollTop = savedTop
    fireEvent.scroll(firstPane)
    await waitFor(() => expect(firstPane.querySelector('[data-index="250"]')).not.toBeNull())
    const savedCardKey = firstPane.querySelector<HTMLElement>('[data-index="250"]')!.dataset.card!
    first.unmount()

    // Remount: rangeExtractor pins index 250 even before scrolling so useKeptPlace restores scrollTop immediately.
    let aboveAnswered = false
    serve(({ before }) => {
      if (before != null) {
        aboveAnswered = true
        return { turns: [] }
      }
      return { turns }
    })
    const second = feed()
    const secondPane = second.container.querySelector<HTMLElement>('.md-master')!
    expect(secondPane.querySelector(`[data-card="${savedCardKey}"]`)).not.toBeNull()
    expect(secondPane.scrollTop).toBe(savedTop)
    expect(secondPane.querySelectorAll('[data-card]').length).toBeLessThan(35)
    await waitFor(() => expect(aboveAnswered).toBe(true))
  })

  it('keeps cards mounted without wrapper swap or scroll jump across 19 -> 29 threads', async () => {
    const firstPage = Array.from({ length: 19 }, (_, index) => ({ at: 1000 - index }))
    const secondPage = Array.from({ length: 10 }, (_, index) => ({ at: 981 - index }))
    serve(({ after }) => (after == null ? { turns: firstPage, next: 'page-2' } : { turns: secondPage }))

    vi.spyOn(Element.prototype, 'scrollTo').mockImplementation(function (
      this: Element,
      optionsOrX?: ScrollToOptions | number,
      y?: number,
    ) {
      const top = typeof optionsOrX === 'number' ? (y ?? 0) : (optionsOrX?.top ?? 0)
      this.scrollTop = top
    })

    const view = feed()
    await view.findByText('post 1000')
    const masterPane = view.container.querySelector<HTMLElement>('.md-master')!
    Object.defineProperty(masterPane, 'clientHeight', { value: 600, configurable: true })
    Object.defineProperty(masterPane, 'scrollHeight', { value: 29 * 210, configurable: true })

    // Virtualized container is mounted from the start — no DOM wrapper swap at 19 -> 20.
    const virtualListBefore = view.getByTestId('connector-feed-virtual-list')
    const firstCardBefore = masterPane.querySelector('[data-index="0"]')
    expect(firstCardBefore).not.toBeNull()

    masterPane.scrollTop = 1200
    fireEvent.click(await older(view))
    await waitFor(() => expect(view.queryByRole('button', { name: '이전 글 더 보기' })).toBeNull())
    expect(view.getByTestId('connector-feed-virtual-list')).toBe(virtualListBefore)
    expect(masterPane.scrollTop).toBe(1200)
  })

  it('preserves Clamped/Subjects expansion across offscreen unmount + return and pins focused cards', async () => {
    const turns = Array.from({ length: 60 }, (_, index) => index === 0
      ? { at: 1000, text: 'Long post 1000', subjects: ['T-1', 'T-2', 'T-3', 'T-4', 'T-5'] }
      : { at: 1000 - index })
    serve(() => ({ turns }))

    // Make Clamped measure overflow on `.cf-text` so "더 보기" button renders.
    const origScrollHeight = Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'scrollHeight')
    const origClientHeight = Object.getOwnPropertyDescriptor(HTMLElement.prototype, 'clientHeight')
    vi.spyOn(HTMLElement.prototype, 'scrollHeight', 'get').mockImplementation(function (this: HTMLElement) {
      if (this.classList.contains('cf-text')) return 400
      if (this.classList.contains('md-master')) return 60 * 210
      return origScrollHeight?.get?.call(this) ?? 0
    })
    vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockImplementation(function (this: HTMLElement) {
      if (this.classList.contains('cf-text')) return 100
      if (this.classList.contains('md-master')) return 600
      return origClientHeight?.get?.call(this) ?? 0
    })

    const view = feed()
    await view.findByText('Long post 1000')
    const masterPane = view.container.querySelector<HTMLElement>('.md-master')!

    // Expand both Clamped text ("더 보기") and Subjects ("Ticket 2개 더 보기") on card 0.
    const card0 = () => masterPane.querySelector<HTMLElement>('[data-index="0"]')
    const clampBtn = within(card0()!).getByRole('button', { name: '더 보기' })
    fireEvent.click(clampBtn)
    expect(within(card0()!).getByRole('button', { name: '접기' }).getAttribute('aria-expanded')).toBe('true')

    const moreSubjectsBtn = within(card0()!).getByRole('button', { name: /2개 더 보기/ })
    fireEvent.click(moreSubjectsBtn)
    expect(within(card0()!).queryByText('T-5')).not.toBeNull()

    // Move focus OUTSIDE card 0 (to refresh button), scroll far down so card 0 unmounts, then scroll back.
    const refreshBtn = view.getByRole('button', { name: '새로고침' })
    refreshBtn.focus()
    fireEvent.blur(view.getByTestId('connector-feed-virtual-list'), { relatedTarget: refreshBtn })

    masterPane.scrollTop = 45 * 210
    fireEvent.scroll(masterPane)
    await waitFor(() => expect(card0()).toBeNull())

    masterPane.scrollTop = 0
    fireEvent.scroll(masterPane)
    await waitFor(() => expect(card0()).not.toBeNull())
    expect(within(card0()!).getByRole('button', { name: '접기' }).getAttribute('aria-expanded')).toBe('true')
    expect(within(card0()!).queryByText('T-5')).not.toBeNull()

    // Focusing a control inside card 0 pins card 0 in rangeExtractor while scrolled far down.
    const card0NameBtn = within(card0()!).getByRole('button', { name: 'alpha' })
    card0NameBtn.focus()
    fireEvent.focus(card0NameBtn)
    masterPane.scrollTop = 45 * 210
    fireEvent.scroll(masterPane)
    await waitFor(() => expect(list(view).queryByText('post 955')).not.toBeNull())
    expect(card0()).not.toBeNull()
    expect(masterPane.querySelectorAll('[data-card]').length).toBeLessThan(35)
  })
})

describe('connector timeline links', () => {
  const target = (path: string) => connectorTimelineTarget(resolveRoute(path).query)

  it('opens the feed first, and the records for a link that names some', () => {
    const links: Readonly<Record<ConnectorTimelineTarget['kind'], ConnectorTimelineTarget>> = {
      records: { kind: 'records' },
      services: { kind: 'services', keeper: 'alpha' },
      turn: { kind: 'turn', keeper: 'alpha', turnRef: 'trace#alpha#42', from: 1_766_000_000.25, until: 1_766_000_060.5 },
      service: { kind: 'service', service: 'tracker', keeper: 'alpha' },
      tools: { kind: 'tools', keeper: 'alpha' },
      webhook: { kind: 'webhook', installation: 'door', binding: 'bell' },
      receipt: { kind: 'receipt', id: 'r-1' },
      patch: { kind: 'patch', id: 'p-1' },
      task: { kind: 'task', id: 'task-1' },
    }
    for (const personal of [false, true]) {
      expect(target(connectorTimelinePath(undefined, personal))).toBeUndefined()
      for (const link of Object.values(links)) expect(target(connectorTimelinePath(link, personal))).toEqual(link)
    }
  })
})
