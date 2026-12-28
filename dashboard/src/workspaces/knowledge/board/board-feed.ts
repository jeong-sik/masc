/** The posts the filters let through, a page at a time. */

import { useEffect, useEffectEvent, useRef, useState } from 'react'
import { graphql, useFragment } from 'react-relay'
import { ConnectionHandler, ROOT_ID } from 'relay-runtime'
import type { BoardFeedPageQuery } from '../../../__generated__/BoardFeedPageQuery.graphql'
import type { BoardFeed_query$data, BoardFeed_query$key } from '../../../__generated__/BoardFeed_query.graphql'
import type { BoardListQuery, BoardListQuery$variables } from '../../../__generated__/BoardListQuery.graphql'
import { VirtualList, type VirtualListHandle } from '../../../components/primitives/virtual-list'
import { fetchRelayQuery } from '../../../core/relay-environment'
import { rowsToRead, useNextPage, type LiveQuery } from '../../../core/relay-live-query'
import { unreadBoardNote } from '../../../lib/board-sources'
import { html } from '../../../lib/html'
import { listNavDelta } from '../../../lib/list-keyboard-shortcuts'
import { isPhoneOnItsSide } from '../../../shell/shell-state'
import { BOARD_FEED_PAGE } from './board-filters'
import { BoardRow } from './board-row'

const feedFragment = graphql`
  fragment BoardFeed_query on Query
  @argumentDefinitions(
    count: { type: "Int!" }
    cursor: { type: "String" }
    excludeSystem: { type: "Boolean!" }
    hearth: { type: "String" }
    search: { type: "String" }
    sortBy: { type: "BoardSortOrder!" }
  ) {
    boardPosts(
      first: $count
      after: $cursor
      excludeSuperseded: true
      excludeSystem: $excludeSystem
      hearth: $hearth
      query: $search
      sortBy: $sortBy
    ) @connection(key: "BoardFeed_boardPosts", filters: ["excludeSystem", "hearth", "query", "sortBy"]) {
      edges {
        node {
          postId
          ...BoardPostHead_post
          ...BoardRow_post
        }
      }
      pageInfo {
        endCursor
        hasNextPage
      }
      unreadableSources
    }
  }
`

const pageQuery = graphql`
  query BoardFeedPageQuery(
    $count: Int!
    $cursor: String
    $excludeSystem: Boolean!
    $hearth: String
    $search: String
    $sortBy: BoardSortOrder!
  ) {
    ...BoardFeed_query
      @arguments(
        count: $count
        cursor: $cursor
        excludeSystem: $excludeSystem
        hearth: $hearth
        search: $search
        sortBy: $sortBy
      )
  }
`

export type BoardFeedPost = BoardFeed_query$data['boardPosts']['edges'][number]['node']
export type OpenFeedPost = (post: BoardFeedPost, intent: 'if-empty' | 'pick') => void

/** The list an answer holds, by the id of its connection. */
export function boardFeedConnection({ excludeSystem, hearth, search, sortBy }: BoardListQuery$variables): string {
  return ConnectionHandler.getConnectionID(ROOT_ID, 'BoardFeed_boardPosts', { excludeSystem, hearth, query: search, sortBy })
}

const postKey = (post: BoardFeedPost) => post.postId

/** How many posts are loaded, and whether there are more. */
export function BoardFeedSize(props: { readonly query: BoardFeed_query$key }) {
  const { boardPosts: { edges, pageInfo } } = useFragment(feedFragment, props.query)
  return html`<span className="kn-count">(${edges.length}${pageInfo.hasNextPage ? '+' : ''})</span>`
}

export function BoardFeed(props: {
  readonly query: BoardFeed_query$key
  readonly live: LiveQuery<BoardListQuery>
  /** What `query` was asked. */
  readonly asked: BoardListQuery$variables
  readonly openPostId: string | null
  readonly onOpen: OpenFeedPost
}) {
  const { asked, live, openPostId, onOpen } = props
  const { rows } = live
  const { boardPosts: { edges, pageInfo, unreadableSources } } = useFragment(feedFragment, props.query)
  const unread = unreadBoardNote(unreadableSources)
  const posts = edges.map((edge) => edge.node)
  const page = useNextPage(live, BOARD_FEED_PAGE, (count, options) =>
    fetchRelayQuery<BoardFeedPageQuery>(pageQuery, { ...asked, count, cursor: pageInfo.endCursor }, options))
  const list = useRef<VirtualListHandle | null>(null)
  const [cursor, setCursor] = useState<string | null>(null)

  useEffect(() => { rows.current = rowsToRead(posts.length, pageInfo.hasNextPage, BOARD_FEED_PAGE) })

  // An empty pane shows the first post. A post that is open stays, whatever the list shows.
  const first = posts[0]
  const openFirst = useEffectEvent(onOpen)
  useEffect(() => {
    if (openPostId === null && first !== undefined) openFirst(first, 'if-empty')
  }, [first, openPostId])

  const steer = useEffectEvent((event: KeyboardEvent) => {
    const step = listNavDelta(event, { arrows: 'outside-vlist', homeEnd: 'outside-vlist' })
    if (step === null || posts.length === 0) return
    event.preventDefault()
    const last = posts.length - 1
    const standing = posts.findIndex((post) => post.postId === cursor)
    const from = standing >= 0 ? standing : posts.findIndex((post) => post.postId === openPostId)
    const to = step === 'home' ? 0
      : step === 'end' ? last
        : step === 'enter' ? Math.max(0, from)
          : from < 0 ? 0 : Math.max(0, Math.min(last, from + step))
    const target = posts[to]
    if (target === undefined) return
    setCursor(target.postId)
    if (step === 'enter') {
      onOpen(target, 'pick')
      return
    }
    list.current?.scrollToIndex(to)
    list.current?.focusIndex(to)
  })
  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => steer(event)
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [])

  return html`
    ${unread && html`<div className="kn-notice kn-notice--err kn-inset" role="status">${unread}</div>`}
    <${VirtualList}
      navRef=${list}
      selectedKey=${openPostId}
      scrollParent=${isPhoneOnItsSide.value}
      items=${posts}
      estimateSize=${84}
      height="100%"
      ariaLabel="Board 목록"
      keyboardNavigation=${true}
      getItemKey=${postKey}
      empty=${!live.waiting && html`<div className="kn-detail-pad"><span className="dtable-absent">표시할 게시글이 없습니다.</span></div>`}
      renderItem=${(post: BoardFeedPost) => html`
        <${BoardRow}
          post=${post}
          open=${post.postId === openPostId}
          cursor=${post.postId === cursor}
          onCursor=${() => setCursor(post.postId)}
          onOpen=${() => {
            setCursor(post.postId)
            onOpen(post, 'pick')
          }}
        />
      `}
    />
    ${page.failure && html`
      <div className="kn-notice kn-notice--err kn-inset" role="alert">다음 글을 불러오지 못했습니다: ${page.failure.message}</div>
    `}
    ${pageInfo.hasNextPage && html`
      <button type="button" className="btn-ghost kn-load-more" disabled=${page.loading || live.waiting} onClick=${page.load}>
        ${page.loading ? '글 불러오는 중…' : '글 더 불러오기'}
      </button>
    `}
  `
}
