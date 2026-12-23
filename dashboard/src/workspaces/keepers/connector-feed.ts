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

import { useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { useFragment, usePreloadedQuery, type PreloadedQuery } from 'react-relay'
import { graphql } from 'relay-runtime'
import { RefreshCw } from 'lucide-react'
import type { ConnectorFeed_turns$data, ConnectorFeed_turns$key } from '../../__generated__/ConnectorFeed_turns.graphql'
import type { ConnectorFeedReadQuery } from '../../__generated__/ConnectorFeedReadQuery.graphql'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { KeeperBadge } from '../../components/keeper-badge'
import { MasterDetail } from '../../components/primitives/master-detail'
import { html } from '../../lib/html'
import { causeOf, continuingSubjects, postTime, readSeen, threadsOf, writeSeen, type FeedTurn } from './connector-feed-model'
import { CauseLine, CauseWords, Line, Strip, subjectName, Subjects } from './connector-feed-parts'
import { FeedPost } from './connector-feed-post'
import { feedQuery, useFeedRead, type FeedRead, type Unread } from './connector-feed-read'
import { Continuing, OpenedPosts } from './connector-feed-side'
import './connector-feed.css'

const feedFragment = graphql`
  fragment ConnectorFeed_turns on Query
  @argumentDefinitions(
    first: { type: "Int!" }
    after: { type: "String" }
    keepers: { type: "[String!]" }
  ) {
    connectorTurns(first: $first, after: $after, keepers: $keepers)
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
      lookedBackTo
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
  return html`<${Feed} key=${JSON.stringify(asked)} ...${props} keepers=${asked} picked=${picked} pressed=${pressed} onPress=${onPress}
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
  minMasterWidth: 360,
  detailWithoutPick: true,
} as const

function Feed({ keepers, onReread, ...props }: OpenFeedProps & {
  readonly keepers: readonly string[] | null
  readonly onReread: () => void
}) {
  const { queryRef, read, unread, readFirst, readOlder } = useFeedRead(keepers)
  const reread = () => {
    onReread()
    readFirst()
  }
  if (queryRef) {
    return html`<${LoadedFeed} ...${props} queryRef=${queryRef} read=${read} unread=${unread}
      reread=${reread} readOlder=${readOlder} />`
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
function Frame({ personal, picked, pressed, onPress, nameOf, controls, notice, row, withNews, read, reread, news, children }: OpenFeedProps & {
  readonly row: readonly string[]
  readonly withNews?: ReadonlySet<string>
  readonly read: FeedRead
  readonly reread: () => void
  readonly news?: ReactNode
  readonly children: ReactNode
}) {
  return html`
    <div className="cf-bar">
      <h2>커넥터 타임라인</h2>
      ${news}
      <div className="cf-controls">
        ${controls}
        <button type="button" className="btn-ghost btn-compact" aria-label="새로고침" title="새로고침"
          disabled=${read.kind === 'reading_first'} onClick=${reread}><${RefreshCw} size=${14} aria-hidden="true" /></button>
      </div>
    </div>
    ${notice && html`<div className="cf-notice">${notice}</div>`}
    ${row.length > 0 && html`
      <div className="cf-faces ap-scroll-shadow-x" role="group" aria-label=${personal ? '내 Keeper 고르기' : 'Keeper 고르기'}>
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

function LoadedFeed({ queryRef, read, unread, reread, readOlder, ...props }: OpenFeedProps & {
  readonly queryRef: PreloadedQuery<ConnectorFeedReadQuery>
  readonly read: FeedRead
  readonly unread: Unread
  readonly reread: () => void
  readonly readOlder: (after: string) => void
}) {
  const { picked, connected, reading, personal, nameOf, onKeeper } = props
  const query = usePreloadedQuery<ConnectorFeedReadQuery>(feedQuery, queryRef)
  const { connectorTurns: page } = useFragment<ConnectorFeed_turns$key>(feedFragment, query)
  const turns = useMemo(() => page.edges.map(edge => edge.node), [page.edges])
  const threads = useMemo(() => threadsOf(turns), [turns])
  const subjects = useMemo(() => continuingSubjects(turns), [turns])
  const [opened, setOpened] = useState<Opened | null>(null)
  const [detailShown, setDetailShown] = useState(false)
  const now = new Date()
  const newest = turns[0]?.closedAt
  const isNew = (turn: FeedTurn) => reading.line !== null && turn.closedAt > reading.line
  const news = turns.filter(isNew)
  // One loaded post that is not new says every new one is loaded.
  const reached = news.length < turns.length
  // Threads are in the order of their last post, so the ones with news come
  // first. The line goes below them, and below the last card when all have news.
  const lineAt = news.length > 0 && reached ? threads.filter(thread => isNew(thread.latest)).length : null
  const atEnd = !page.pageInfo.hasNextPage
  const seen = (above: ReactNode) => picked || newest === undefined ? above
    : html`<${SeenMark} key=${newest} detailShown=${detailShown} onSeen=${() => reading.passed(newest)}>${above}<//>`
  const line = seen(html`<${Line} at=${reading.line} now=${now} />`)
  // Nothing marks a first visit, so the reader starts from its newest post.
  const firstVisit = reading.line === null && !picked ? newest : undefined
  useEffect(() => {
    if (firstVisit !== undefined) reading.moveLine(firstVisit)
  }, [firstVisit])

  const span = { from: page.lookedBackTo ?? newest ?? 0, until: newest ?? 0 }
  const counts = new Map(subjects.map(subject => [subject.key, subject.turns.length]))
  const open = (kind: Opened['kind'], from: Opened['from']) => (key: string) => setOpened({ kind, key, from })
  const post = { now, personal, nameOf, onKeeper }
  const older = html`<${Older} page=${page} read=${read} now=${now} readOlder=${readOlder} />`
  const subjectRows = (from: Opened['from']) => (turn: FeedTurn) =>
    html`<${Subjects} subjects=${turn.subjects} counts=${counts} onOpen=${open('subject', from)} />`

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
  const list = html`
    <${Frame} ...${props} row=${row} withNews=${new Set(news.map(turn => turn.keeperName))} read=${read} reread=${reread}
      news=${news.length > 0 && newest !== undefined && html`
        <span className="cf-news">새 글 ${news.length}개${reached || atEnd ? '' : ' 이상'}</span>
        ${!picked && html`<button type="button" className="btn-ghost btn-compact" onClick=${() => reading.moveLine(newest)}>모두 본 것으로</button>`}`}>
      ${read.kind === 'first_failed' && html`<p className="cf-notice" role="alert">새 글을 읽지 못했습니다. ${read.message}</p>`}
      ${reading.unsaved && html`<p className="cf-notice" role="status">이 기기에 읽은 곳을 저장하지 못했습니다.</p>`}
      <${Missing} unread=${unread} hidden=${page.hiddenKeepers} nameOf=${nameOf} />
      ${turns.length === 0 && html`<p className="cf-empty">
        ${atEnd ? 'Keeper가 연결된 서비스를 쓰고 턴을 끝내면 여기에 글이 올라옵니다.' : '살펴본 턴에는 연결된 서비스를 쓴 것이 없습니다.'}
      </p>`}
      ${threads.map((item, index) => {
        const count = item.turns.length
        const newPosts = item.turns.filter(isNew).length
        return html`<div key=${item.key}>
          ${index === lineAt && line}
          <${FeedPost} ...${post} turn=${item.latest}
            fresh=${newPosts > 0 && html`<span className="cf-news">새 글 ${newPosts}개</span>`}
            lead=${html`<${CauseLine} turn=${item.latest} onOpen=${open('thread', 'list')} />`}>
            ${subjectRows('list')(item.latest)}
            ${count > 1 && html`
              <button type="button" className="cf-thread" data-opens-detail="true" onClick=${() => open('thread', 'list')(item.key)}>
                <${Strip} turns=${item.turns} ...${span} />타래 보기 · 글 ${count}개
              </button>`}
          <//>
        </div>`
      })}
      ${lineAt === threads.length && line}
      ${news.length > 0 && !reached && atEnd ? seen(older) : older}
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
function Older({ page, read, now, readOlder }: {
  readonly page: Page
  readonly read: FeedRead
  readonly now: Date
  readonly readOlder: (after: string) => void
}) {
  const after = page.pageInfo.hasNextPage ? page.pageInfo.endCursor : null
  if (after == null) return html`<p className="cf-older">남아 있는 기록은 여기까지입니다.</p>`
  return html`
    <div className="cf-older">
      ${page.lookedBackTo != null && html`<p>${postTime(page.lookedBackTo, now)}까지 살펴봤습니다.</p>`}
      <button type="button" className="btn-ghost" disabled=${read.kind === 'reading_first' || read.kind === 'reading_older'}
        onClick=${() => readOlder(after)}>${read.kind === 'reading_older' ? '불러오는 중…' : '이전 글 더 보기'}</button>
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
  // Each page says it again, and one Keeper can have several.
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
