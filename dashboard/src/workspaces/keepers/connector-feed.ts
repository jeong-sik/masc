/**
 * The connector timeline's first screen: what Keepers did in connected
 * services, as posts (RFC connector-activity-is-read-as-posts-and-threads
 * §3.6).
 *
 * The list has one card for each thread, the newest first, and the card shows
 * the thread's last post. Beside it is what a card opens: a thread, or every
 * post on one subject whatever thread it is in. With neither open it lists the
 * subjects that come up in two or more posts.
 *
 * Both groups are made from the posts loaded so far, and the screen says how
 * far back those go. Relay holds the posts. The browser keeps one number: how
 * far the reader got.
 */

import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type FocusEvent as ReactFocusEvent,
  type ReactNode,
  type Ref,
  type RefObject,
} from 'react'
import { defaultRangeExtractor, type Range } from '@tanstack/virtual-core'
import { useFragment, usePreloadedQuery, useRelayEnvironment } from 'react-relay'
import { graphql } from 'relay-runtime'
import { RefreshCw } from 'lucide-react'
import type { ConnectorFeed_turns$data, ConnectorFeed_turns$key } from '../../__generated__/ConnectorFeed_turns.graphql'
import type { ConnectorFeedReadQuery } from '../../__generated__/ConnectorFeedReadQuery.graphql'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { KeeperBadge } from '../../components/keeper-badge'
import { MasterDetail } from '../../components/primitives/master-detail'
import { useVirtualList } from '../../components/primitives/virtual-list'
import { html } from '../../lib/html'
import { NAV_ACCESS_COPY, resolveCopy } from '../../lib/copy'
import { causeOf, continuingSubjects, postTime, readSeen, threadsOf, writeSeen, type FeedTurn } from './connector-feed-model'
import { CauseLine, CauseWords, Line, Strip, subjectName, Subjects } from './connector-feed-parts'
import { FeedPost } from './connector-feed-post'
import { feedQuery, heldFeed, useFeedRead, type FeedRead, type HeldFeed, type Unread } from './connector-feed-read'
import { NearEnd, useGoUp, useKeptPlace } from './connector-feed-scroll'
import { Continuing, OpenedPosts } from './connector-feed-side'
import './connector-feed.css'
import './connector-feed-looks/index.css'

const feedFragment = graphql`
  fragment ConnectorFeed_turns on Query
  @argumentDefinitions(
    first: { type: "Int" }
    after: { type: "String" }
    last: { type: "Int" }
    before: { type: "String" }
    keepers: { type: "[String!]" }
  ) {
    connectorTurns(first: $first, after: $after, last: $last, before: $before, keepers: $keepers)
    @connection(key: "ConnectorFeed_connectorTurns", filters: ["keepers"]) {
      edges {
        node {
          id
          keeperName
          closedAt
          cause {
            __typename
            ... on KeeperTurnScheduleCause {
              scheduleId
              title
            }
            ... on KeeperTurnTaskCause {
              taskId
              task {
                title
              }
            }
            ... on KeeperTurnBoardCause {
              postId
              post {
                title
              }
            }
            ... on KeeperTurnOtherCause {
              kind
              sender
            }
          }
          subjects {
            providerId
            label
            reference
            opaque
            url
          }
          ...ConnectorFeedPost_turn
        }
      }
      pageInfo {
        endCursor
        hasNextPage
      }
      hiddenKeepers
    }
  }
`

type Page = ConnectorFeed_turns$data['connectorTurns']

interface FeedProps {
  readonly personal: boolean
  /** Keepers that have a connected service, for the row the reader picks one from. */
  readonly connected: readonly string[]
  readonly nameOf: (keeper: string) => string
  readonly onKeeper: (keeper: string) => void
  /** What the screen around the feed adds to its bar. */
  readonly controls: ReactNode
  /** What that screen could not read, so a Keeper may be missing from the row. */
  readonly notice?: ReactNode
}

/** The one Keeper the reader picked, with the row as it stood then, so the faces stay in place. */
interface Picked {
  readonly name: string
  readonly row: readonly string[]
}

/** How far the reader got. The line is drawn at `line` until the list is read again. */
interface Reading {
  readonly line: number | null
  /** The browser would not keep it. */
  readonly unsaved: boolean
  /** The reader has passed everything up to `at`. The line stays while they look at the list. */
  readonly passed: (at: number) => void
  readonly moveLine: (at: number) => void
}

export function ConnectorFeed({ keepers, seenKey, ...props }: FeedProps & {
  /** Whose posts to ask for. `null` asks for every Keeper the reader may read. */
  readonly keepers: readonly string[] | null
  /** Where the browser keeps how far this reader got in this list. */
  readonly seenKey: string | null
}) {
  const [picked, setPicked] = useState<Picked | null>(null)
  const [pressed, setPressed] = useState<string | null>(null)
  const [line, setLine] = useState(() => readSeen(seenKey))
  const [unsaved, setUnsaved] = useState(false)
  const passed = (at: number) => {
    if (seenKey !== null) setUnsaved(!writeSeen(seenKey, at))
  }
  const reading: Reading = {
    line, unsaved, passed,
    moveLine: at => {
      passed(at)
      setLine(at)
    },
  }
  const onPress = (name: string, row: readonly string[]) => {
    setPressed(name)
    setPicked(picked?.name === name ? null : { name, row })
  }
  const asked = picked ? [picked.name] : keepers
  return html`<${Feed} key=${JSON.stringify(asked)} ...${props} keepers=${asked} whole=${keepers} picked=${picked} pressed=${pressed} onPress=${onPress}
    reading=${reading} onReread=${() => setLine(readSeen(seenKey))} />`
}

interface OpenFeedProps extends FeedProps {
  readonly picked: Picked | null
  /** The face pressed last, to pick a Keeper or to let it go. */
  readonly pressed: string | null
  readonly onPress: (name: string, row: readonly string[]) => void
  readonly reading: Reading
}

/** The posts, and beside them what a post opens. */
const PANES = {
  splitId: 'connector-feed',
  masterLabel: '최신 글',
  detailLabel: '이어지는 일',
  defaultMasterWidth: 640,
  minMasterWidth: 320,
  detailWithoutPick: true,
} as const

function Feed({ keepers, whole, onReread, ...props }: OpenFeedProps & {
  readonly keepers: readonly string[] | null
  /** Whose posts the list has while no Keeper is picked. */
  readonly whole: readonly string[] | null
  readonly onReread: () => void
}) {
  const environment = useRelayEnvironment()
  const { held, read, missed, readFirst, readOlder, showNewer } = useFeedRead(keepers)
  const reread = () => {
    onReread()
    readFirst()
  }
  // Until the picked Keeper's own list is read, its posts in the whole list stand in for it.
  const part = held === null && props.picked ? heldFeed(environment, whole) : null
  const shown = held ?? part
  if (shown) {
    return html`<${LoadedFeed} ...${props} held=${shown} only=${part && props.picked?.name} read=${read} missed=${missed}
      reread=${reread} readOlder=${readOlder} showNewer=${(newest: string | undefined) => {
        onReread()
        showNewer(newest)
      }} />`
  }
  const list = html`<${Frame} ...${props} row=${props.picked?.row ?? props.connected} read=${read} reread=${reread}>
    ${read.kind === 'first_failed'
      ? html`<p className="cf-empty" role="alert">글을 읽지 못했습니다. ${read.message}</p>`
      : html`<p className="cf-empty" role="status"><${InlineSpinner} /> 글을 불러오는 중…</p>`}
  <//>`
  // Both panes stand while the posts are read, so nothing moves when they come.
  return html`<div className="cf-view"><${MasterDetail} ...${PANES} selectionKey=${null} master=${list} detail=${null} /></div>`
}

/**
 * Picking a Keeper asks the server again and draws the row anew. The pressed
 * face comes back into view, with the focus it lost.
 */
function backToFace(face: HTMLElement | null) {
  face?.scrollIntoView?.({ block: 'nearest', inline: 'nearest' })
  if (document.activeElement === document.body) face?.focus({ preventScroll: true })
}

/** The bar and the row of Keepers, which are there before the posts are. */
function Frame({ personal, picked, pressed, onPress, nameOf, controls, notice, row, withNews, read, reread, newsLine, bar, children }: OpenFeedProps & {
  readonly row: readonly string[]
  readonly withNews?: ReadonlySet<string>
  readonly read: FeedRead
  readonly reread: () => void
  readonly newsLine?: ReactNode
  readonly bar?: Ref<HTMLDivElement>
  readonly children: ReactNode
}) {
  return html`
    <div className="cf-bar" ref=${bar}>
      <h1>${resolveCopy(NAV_ACCESS_COPY.connectorTimeline)}</h1>
      ${newsLine}
      <div className="cf-controls">
        ${controls}
        <button type="button" className="btn-ghost btn-compact" aria-label="새로고침" title="새로고침"
          disabled=${read.kind === 'reading_first'} onClick=${reread}><${RefreshCw} size=${14} aria-hidden="true" /></button>
      </div>
    </div>
    ${notice && html`<div className="cf-notice">${notice}</div>`}
    ${row.length > 0 && html`
      <div className="cf-faces ap-scroll-shadow-x" role="group" aria-label=${personal ? '개인 Keeper 고르기' : 'Keeper 고르기'}>
        ${row.map(name => html`
          <button key=${name} type="button" aria-pressed=${picked?.name === name} data-news=${withNews?.has(name)}
            ref=${name === pressed ? backToFace : undefined} onClick=${() => onPress(name, row)}>
            <${KeeperBadge} id=${name} name=${nameOf(name)} variant="persona" portrait=${true} />
          </button>`)}
      </div>`}
    ${children}
  `
}

/** What the side pane shows, and which pane it was opened from. */
interface Opened {
  readonly kind: 'thread' | 'subject'
  readonly key: string
  readonly from: 'list' | 'side'
}
/** The side pane with nothing opened, which is a view of its own. */
const CONTINUING = 'continuing'
/** Keepers shown on the button that brings the waiting posts. */
const FACES_WAITING = 3
const THREAD_CARD_ESTIMATE_PX = 210
const THREAD_LINE_EXTRA_PX = 50

function useMasterScrollMargin(listRef: RefObject<HTMLDivElement | null>, enabled: boolean): number {
  const [offset, setOffset] = useState(0)
  useLayoutEffect(() => {
    const list = listRef.current
    const parent = list?.closest<HTMLElement>('.md-master') ?? list?.parentElement ?? null
    if (!enabled || !list || !parent) return
    const measure = () => {
      const raw = Math.round(
        list.getBoundingClientRect().top - parent.getBoundingClientRect().top - parent.clientTop + parent.scrollTop,
      )
      setOffset(Math.max(0, raw))
    }
    measure()
    if (typeof ResizeObserver === 'undefined' || typeof MutationObserver === 'undefined') return
    const sizes = new ResizeObserver(measure)
    const watchSiblings = () => {
      sizes.disconnect()
      for (const child of parent.children) if (child !== list) sizes.observe(child)
    }
    const siblings = new MutationObserver(() => {
      watchSiblings()
      measure()
    })
    watchSiblings()
    siblings.observe(parent, { childList: true })
    return () => {
      siblings.disconnect()
      sizes.disconnect()
    }
  }, [enabled, listRef])
  return enabled ? offset : 0
}

function LoadedFeed({ held, only, read, missed, reread, readOlder, showNewer, ...props }: OpenFeedProps & {
  readonly held: HeldFeed
  /** Shows this Keeper's posts of a list that has everyone's. */
  readonly only: string | null
  readonly read: FeedRead
  readonly missed: string | null
  readonly reread: () => void
  readonly readOlder: (after: string) => void
  /** Told the newest post that is loaded. */
  readonly showNewer: (newest: string | undefined) => void
}) {
  const { picked, connected, reading, personal, nameOf, onKeeper } = props
  const query = usePreloadedQuery<ConnectorFeedReadQuery>(feedQuery, held.queryRef)
  const { connectorTurns: page } = useFragment<ConnectorFeed_turns$key>(feedFragment, query)
  const loaded = useMemo(() => page.edges.map(edge => edge.node), [page.edges])
  // The posts above the reader's top wait until they are asked for, so nothing moves under them.
  const top = held.top === null ? loaded.length : Math.max(0, loaded.findIndex(turn => turn.id === held.top))
  const waiting = loaded.slice(0, top)
  const turns = useMemo(
    () => loaded.slice(top).filter(turn => only === null || turn.keeperName === only),
    [loaded, top, only],
  )
  const bar = useRef<HTMLDivElement>(null)
  const threadListRef = useRef<HTMLDivElement>(null)
  const threads = useMemo(() => threadsOf(turns), [turns])
  const subjects = useMemo(() => continuingSubjects(turns), [turns])
  const [opened, setOpened] = useState<Opened | null>(null)
  const [detailShown, setDetailShown] = useState(false)
  const now = new Date()
  const newest = turns[0]?.closedAt
  const isNew = (turn: FeedTurn) => reading.line !== null && turn.closedAt > reading.line
  const unseen = turns.filter(isNew)
  // One loaded post that is not new says every new one is loaded.
  const reached = unseen.length < turns.length
  // Threads are in the order of their last post, so the ones with news come
  // first. The line goes below them, and below the last card when all have news.
  const lineAt = unseen.length > 0 && reached ? threads.filter(thread => isNew(thread.latest)).length : null
  const [expandedPosts, setExpandedPosts] = useState<ReadonlySet<string>>(() => new Set())
  const [expandedSubjects, setExpandedSubjects] = useState<ReadonlySet<string>>(() => new Set())
  const [focusedCardKey, setFocusedCardKey] = useState<string | null>(null)
  const [heldCardKey, setHeldCardKey] = useState<string | null>(() => (only === null ? held.place.current?.card ?? null : null))

  // Reset hoisted card expansion and focus when switching between stand-in and own feed.
  useEffect(() => {
    setExpandedPosts(new Set())
    setExpandedSubjects(new Set())
    setFocusedCardKey(null)
    setHeldCardKey(only === null ? held.place.current?.card ?? null : null)
  }, [only, held.place])

  // Release the initial `held.place` pin once `useKeptPlace` finishes its restore frame.
  useEffect(() => {
    if (heldCardKey === null) return
    let cancelled = false
    const frame = requestAnimationFrame(() => {
      if (!cancelled) setHeldCardKey(null)
    })
    return () => {
      cancelled = true
      cancelAnimationFrame(frame)
    }
  }, [heldCardKey])

  const togglePostExpanded = useCallback((cardKey: string, open: boolean) => {
    setExpandedPosts(prev => {
      if (prev.has(cardKey) === open) return prev
      const next = new Set(prev)
      if (open) next.add(cardKey)
      else next.delete(cardKey)
      return next
    })
  }, [])

  const expandCardSubjects = useCallback((cardKey: string) => {
    setExpandedSubjects(prev => {
      if (prev.has(cardKey)) return prev
      const next = new Set(prev)
      next.add(cardKey)
      return next
    })
  }, [])

  const hasThreads = threads.length > 0
  const scrollMargin = useMasterScrollMargin(threadListRef, hasThreads)
  const getScrollElement = useCallback(
    () => (hasThreads
      ? (threadListRef.current?.closest<HTMLElement>('.md-master') ?? threadListRef.current?.parentElement ?? null)
      : null),
    [hasThreads],
  )
  const pinnedLineIndex = lineAt !== null && lineAt >= 0 && lineAt < threads.length ? lineAt : -1
  const heldPlaceIndex = heldCardKey !== null ? threads.findIndex(item => item.key === heldCardKey) : -1
  const focusedCardIndex = focusedCardKey !== null ? threads.findIndex(item => item.key === focusedCardKey) : -1
  const rangeExtractor = useCallback((range: Range) => {
    const indices = defaultRangeExtractor(range)
    const pinned = [pinnedLineIndex, heldPlaceIndex, focusedCardIndex].filter(
      index => index >= 0 && index < range.count && !indices.includes(index),
    )
    return pinned.length === 0 ? indices : [...new Set([...indices, ...pinned])].sort((a, b) => a - b)
  }, [pinnedLineIndex, heldPlaceIndex, focusedCardIndex])
  const getItemKey = useCallback((index: number) => threads[index]?.key ?? index, [threads])
  const estimateSize = useCallback(
    (index: number) => (index === pinnedLineIndex ? THREAD_CARD_ESTIMATE_PX + THREAD_LINE_EXTRA_PX : THREAD_CARD_ESTIMATE_PX),
    [pinnedLineIndex],
  )
  const virtual = useVirtualList({
    count: threads.length,
    getScrollElement,
    estimateSize,
    overscan: 6,
    initialHeight: 600,
    getItemKey,
    rangeExtractor,
    scrollMargin,
  })
  // Run after `useVirtualList` so restoring `held.place` is never clobbered on mount.
  useKeptPlace(bar, only === null ? held.place : null)
  const goUp = useGoUp(bar, held.top)
  const atEnd = !page.pageInfo.hasNextPage
  const seen = (above: ReactNode) => picked || newest === undefined ? above
    : html`<${SeenMark} key=${newest} detailShown=${detailShown} onSeen=${() => reading.passed(newest)}>${above}<//>`
  const line = seen(html`<${Line} at=${reading.line} now=${now} />`)
  // Nothing marks a first visit, so the reader starts from its newest post.
  const firstVisit = reading.line === null && !picked ? newest : undefined
  useEffect(() => {
    if (firstVisit !== undefined) reading.moveLine(firstVisit)
  }, [firstVisit])

  const span = { from: held.lookedBackTo ?? newest ?? 0, until: newest ?? 0 }
  const counts = new Map(subjects.map(subject => [subject.key, subject.turns.length]))
  const open = (kind: Opened['kind'], from: Opened['from']) => (key: string) => setOpened({ kind, key, from })
  const post = { now, personal, nameOf, onKeeper }
  // Where the list last read on by itself, and what it had then. A page that
  // brought no post ends that: a quiet Keeper's history is read when asked for.
  const readOnFrom = useRef<{ readonly after: string; readonly had: number } | null>(null)
  const readOn = (after: string) => {
    const last = readOnFrom.current
    if (last && last.after !== after && last.had === turns.length) return
    readOnFrom.current = { after, had: turns.length }
    readOlder(after)
  }
  // The page before a stand-in is not a page of the picked Keeper's list.
  const olderPosts = (onNear?: (after: string) => void) => only === null
    && html`<${Older} page=${page} lookedBackTo=${held.lookedBackTo} read=${read} now=${now} readOlder=${readOlder} onNear=${onNear} />`
  const older = olderPosts()
  const listEnd = olderPosts(readOn)
  const subjectRows = (from: Opened['from'], cardKey?: string) => (turn: FeedTurn) => html`
    <${Subjects}
      subjects=${turn.subjects}
      counts=${counts}
      onOpen=${open('subject', from)}
      expanded=${cardKey ? expandedSubjects.has(cardKey) : undefined}
      onExpand=${cardKey ? () => expandCardSubjects(cardKey) : undefined}
    />
  `

  const thread = opened?.kind === 'thread' ? threads.find(({ key }) => key === opened.key) : undefined
  const subject = opened?.kind === 'subject' ? subjects.find(({ key }) => key === opened.key) : undefined
  const sidePosts = { ...post, line: reading.line, older, from: opened?.from, onBack: () => setOpened(null) }
  const side = thread ? html`
      <${OpenedPosts} key=${thread.key} ...${sidePosts} group=${thread} title=${html`<${CauseWords} cause=${causeOf(thread.latest)} />`}
        path=${causeOf(thread.latest).path} below=${subjectRows('side')} />`
    : subject ? html`
      <${OpenedPosts} key=${subject.key} ...${sidePosts} group=${subject} title=${subjectName(subject.subject)}
        url=${subject.subject.url}
        lead=${(turn: FeedTurn) => html`<${CauseLine} turn=${turn} onOpen=${open('thread', 'side')} />`} />`
    : html`<${Continuing} subjects=${subjects} span=${span} now=${now} nameOf=${nameOf} onOpen=${open('subject', 'side')} older=${older} />`

  const row = picked?.row ?? [...new Set([...turns.map(turn => turn.keeperName), ...connected])]
  const newsLine = only === null && (waiting.length > 0 || held.parted) ? html`
      <button type="button" className="cf-waiting" disabled=${read.kind === 'reading_first'} onClick=${() => {
        goUp()
        showNewer(loaded[0]?.id)
      }}>
        ${[...new Set(waiting.map(turn => turn.keeperName))].slice(0, FACES_WAITING).map(name => html`
          <${KeeperBadge} key=${name} id=${name} name=${nameOf(name)} variant="sigil" portrait=${true} />`)}
        새 글 ${waiting.length > 0 && `${waiting.length}개${held.parted ? ' 이상' : ''} `}보기
      </button>`
    : unseen.length > 0 && newest !== undefined && html`
      <span className="cf-news">새 글 ${unseen.length}개${reached || atEnd ? '' : ' 이상'}</span>
      ${!picked && html`<button type="button" className="btn-ghost btn-compact" onClick=${() => reading.moveLine(newest)}>모두 본 것으로</button>`}`
  const list = html`
    <${Frame} ...${props} row=${row} withNews=${new Set(unseen.map(turn => turn.keeperName))} read=${read} reread=${reread} newsLine=${newsLine} bar=${bar}>
      ${read.kind === 'first_failed' && html`<p className="cf-notice" role="alert">새 글을 읽지 못했습니다. ${read.message}</p>`}
      ${missed !== null && html`<p className="cf-notice" role="status">새 글이 있는지 확인하지 못했습니다. ${missed}</p>`}
      ${reading.unsaved && html`<p className="cf-notice" role="status">이 기기에 읽은 곳을 저장하지 못했습니다.</p>`}
      ${only === null && html`<${Missing} unread=${held.unread} hidden=${page.hiddenKeepers} nameOf=${nameOf} />`}
      ${turns.length === 0 && only === null && html`<p className="cf-empty">
        ${atEnd ? 'Keeper가 연결된 서비스를 쓰고 턴을 끝내면 여기에 글이 올라옵니다.' : '살펴본 턴에는 연결된 서비스를 쓴 것이 없습니다.'}
      </p>`}
      ${threads.length > 0 && html`
        <div
          ref=${threadListRef}
          className="vlist"
          data-scroll-parent="true"
          data-testid="connector-feed-virtual-list"
          onFocus=${(e: ReactFocusEvent) => {
            const target = e.target instanceof Element ? e.target : null
            const card = target?.closest<HTMLElement>('[data-card]')?.dataset.card ?? null
            setFocusedCardKey(prev => (prev === card ? prev : card))
          }}
          onBlur=${(e: ReactFocusEvent) => {
            const next = e.relatedTarget instanceof Node ? e.relatedTarget : null
            if (next && e.currentTarget.contains(next)) return
            setFocusedCardKey(null)
          }}
        >
          <div className="vlist-inner" role="presentation" style=${{ height: `${virtual.totalSize}px` }}>
            ${virtual.virtualItems.map((vItem) => {
              const item = threads[vItem.index]
              if (!item) return null
              const count = item.turns.length
              const newPosts = item.turns.filter(isNew).length
              return html`
                <div
                  key=${String(vItem.key)}
                  ref=${virtual.measureElement}
                  className="vlist-row"
                  data-index=${vItem.index}
                  data-card=${item.key}
                  style=${{ transform: `translateY(${vItem.start - scrollMargin}px)` }}
                >
                  ${vItem.index === lineAt && line}
                  <${FeedPost}
                    ...${post}
                    turn=${item.latest}
                    expanded=${expandedPosts.has(item.key)}
                    cardKey=${item.key}
                    onToggleExpanded=${togglePostExpanded}
                    isNew=${newPosts > 0}
                    fresh=${newPosts > 0 && html`<span className="cf-news">새 글 ${newPosts}개</span>`}
                    lead=${html`<${CauseLine} turn=${item.latest} onOpen=${open('thread', 'list')} />`}>
                    ${subjectRows('list', item.key)(item.latest)}
                    ${count > 1 && html`
                      <button type="button" className="cf-thread" data-opens-detail="true" onClick=${() => open('thread', 'list')(item.key)}>
                        <${Strip} turns=${item.turns} ...${span} />타래 보기 · 글 ${count}개
                      </button>`}
                  <//>
                </div>
              `
            })}
          </div>
        </div>
      `}
      ${lineAt === threads.length && line}
      ${unseen.length > 0 && !reached && atEnd ? seen(listEnd) : listEnd}
      ${only !== null && read.kind === 'reading_first' && html`<p className="cf-empty" role="status"><${InlineSpinner} /> 글을 불러오는 중…</p>`}
    <//>
  `
  return html`
    <div className="cf-view">
      <${MasterDetail} ...${PANES} selectionKey=${thread?.key ?? subject?.key ?? CONTINUING}
        onReturnToList=${() => setOpened(null)} onDetailVisibilityChange=${setDetailShown} master=${list} detail=${side} />
    </div>
  `
}

/**
 * Says when what it holds is on the screen: whatever is above it has gone by.
 * On a phone the list keeps its place, hidden, while the other pane is shown.
 * An observer does not tell the two apart, so it looks again when they change.
 */
function SeenMark({ detailShown, onSeen, children }: {
  readonly detailShown: boolean
  readonly onSeen: () => void
  readonly children: ReactNode
}) {
  const mark = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const element = mark.current
    if (!element || typeof IntersectionObserver === 'undefined' || getComputedStyle(element).visibility === 'hidden') return undefined
    const observer = new IntersectionObserver((entries) => {
      if (entries.some(entry => entry.isIntersecting)) onSeen()
    })
    observer.observe(element)
    return () => observer.disconnect()
  }, [detailShown])
  return html`<div ref=${mark}>${children}</div>`
}

/** How far back the loaded posts go, and the way to the ones before. */
function Older({ page, lookedBackTo, read, now, readOlder, onNear }: {
  readonly page: Page
  readonly lookedBackTo: number | null
  readonly read: FeedRead
  readonly now: Date
  readonly readOlder: (after: string) => void
  /** Told the cursor when the reader comes near this end of the list. */
  readonly onNear?: (after: string) => void
}) {
  const after = page.pageInfo.hasNextPage ? page.pageInfo.endCursor : null
  if (after == null) return html`<p className="cf-older">남아 있는 기록은 여기까지입니다.</p>`
  return html`
    <div className="cf-older">
      ${onNear && read.kind === 'answered' && html`<${NearEnd} key=${after} onNear=${() => onNear(after)} />`}
      ${lookedBackTo !== null && html`<p>${postTime(lookedBackTo, now)}까지 살펴봤습니다.</p>`}
      <button type="button" className="btn-ghost" disabled=${read.kind === 'reading_first' || read.kind === 'reading_older'}
        onClick=${() => readOlder(after)}>${read.kind === 'reading_older' ? html`<${InlineSpinner} /> 불러오는 중…` : '이전 글 더 보기'}</button>
      ${read.kind === 'older_failed' && html`<p role="alert">이전 글을 읽지 못했습니다. ${read.message}</p>`}
    </div>
  `
}

/** Whose posts may be missing from the list, and why. */
function Missing({ unread, hidden, nameOf }: {
  readonly unread: Unread
  readonly hidden: number
  readonly nameOf: (keeper: string) => string
}) {
  // One Keeper can have several.
  const reasons = new Map<string, Set<string>>()
  for (const { keeperName, detail } of unread) {
    reasons.set(keeperName, (reasons.get(keeperName) ?? new Set()).add(detail))
  }
  return html`
    ${reasons.size > 0 && html`<details className="cf-notice">
      <summary>기록을 다 읽지 못한 Keeper ${reasons.size}명</summary>
      ${Array.from(reasons, ([keeper, details]) => html`<p key=${keeper}><bdi>${nameOf(keeper)}</bdi> · ${[...details].join(' · ')}</p>`)}
      <p>빠진 글 가운데 읽은 곳보다 먼저 끝난 것은, 나중에 나와도 새 글로 표시되지 않습니다.</p>
    </details>`}
    ${hidden > 0 && html`<p className="cf-notice">볼 권한이 없는 Keeper ${hidden}명의 글은 빠졌습니다.</p>`}
  `
}
