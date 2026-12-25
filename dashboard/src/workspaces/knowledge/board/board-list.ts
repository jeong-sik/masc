/** The Board's list: its search, its filters, a form for a new post, and the posts. */

import { useRef, useState } from 'react'
import { graphql, usePreloadedQuery, type PreloadedQuery } from 'react-relay'
import type { BoardListQuery } from '../../../__generated__/BoardListQuery.graphql'
import { createButtonFace, refreshIcon } from '../../../components/common/list-head-buttons'
import { RefreshButton } from '../../../components/primitives/refresh-button'
import { authSession, canWriteWorkspaceContent } from '../../../core/auth'
import type { LiveQuery } from '../../../core/relay-live-query'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../../lib/copy'
import { html } from '../../../lib/html'
import { useShortcutSearchTarget } from '../../../lib/shortcut-search'
import { isMobileViewport } from '../../../shell/shell-state'
import { BoardFeed, BoardFeedSize, boardFeedConnection, type BoardFeedPost } from './board-feed'
import { BoardFilterBar } from './board-filter-bar'
import type { BoardFilters } from './board-filters'
import { BoardHearths } from './board-hearths'
import { BoardPostComposer } from './board-post-composer'

export const boardListQuery = graphql`
  query BoardListQuery(
    $count: Int!
    $hearth: String
    $search: String
    $signalOnly: Boolean!
    $sortBy: BoardSortOrder!
  ) {
    ...BoardFeed_query
      @arguments(count: $count, hearth: $hearth, search: $search, signalOnly: $signalOnly, sortBy: $sortBy)
    ...BoardHearths_query
  }
`

interface BoardListProps {
  readonly list: LiveQuery<BoardListQuery>
  readonly filters: BoardFilters
  readonly onFilter: (change: Partial<BoardFilters>) => void
  readonly openPostId: string | null
  readonly onOpen: (post: BoardFeedPost) => void
}

type Read = { readonly queryRef: PreloadedQuery<BoardListQuery> }

/** The connections on the screen, as a mutation names them to take a row out. */
export function drawnFeeds({ queryRef }: LiveQuery<BoardListQuery>): readonly string[] {
  return queryRef === null ? [] : [boardFeedConnection(queryRef.variables)]
}

function Size({ queryRef }: Read) {
  return html`<${BoardFeedSize} query=${usePreloadedQuery<BoardListQuery>(boardListQuery, queryRef)} />`
}

function Hearths({ queryRef, filters, onFilter }: Read & Pick<BoardListProps, 'filters' | 'onFilter'>) {
  const query = usePreloadedQuery<BoardListQuery>(boardListQuery, queryRef)
  return html`<${BoardHearths} query=${query} picked=${filters.hearth} onPick=${(hearth: string) => onFilter({ hearth })} />`
}

function Posts({ queryRef, list, openPostId, onOpen }: Read & Pick<BoardListProps, 'list' | 'openPostId' | 'onOpen'>) {
  const query = usePreloadedQuery<BoardListQuery>(boardListQuery, queryRef)
  const { variables } = queryRef
  // Another question starts at the top of its own list.
  return html`
    <${BoardFeed}
      key=${boardFeedConnection(variables)}
      query=${query}
      live=${list}
      asked=${variables}
      openPostId=${openPostId}
      onOpen=${onOpen}
    />
  `
}

export function BoardList(props: BoardListProps) {
  const { list, filters, onFilter } = props
  const { failure, queryRef } = list
  const mobile = isMobileViewport.value
  const canWrite = canWriteWorkspaceContent(authSession.value)
  const [writing, setWriting] = useState(false)
  const pane = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(pane)

  const title = resolveCopy(NAV_SUBTAB_COPY.board)
  const create = createButtonFace(mobile, writing, '새 글')
  const buttons = html`
    ${canWrite && html`
      <button type="button" className=${create.className} aria-label=${create.ariaLabel} onClick=${() => setWriting(!writing)}>
        ${create.content}
      </button>
    `}
    <${RefreshButton} onRefresh=${() => list.reread('press')} reading=${list.waiting} icon=${refreshIcon(mobile)} />
  `
  return html`
    <div ref=${pane} className="kn-pane-col">
      ${mobile ? html`<h1 className="sr-only">${title}</h1>` : html`
        <div className="kn-pane-head">
          <h1 className="kn-pane-title">${title} ${queryRef && html`<${Size} queryRef=${queryRef} />`}</h1>
          <div className="kn-actions">${buttons}</div>
        </div>
      `}
      <${BoardFilterBar} filters=${filters} onFilter=${onFilter} buttons=${buttons}>
        ${queryRef
          ? html`<${Hearths} queryRef=${queryRef} filters=${filters} onFilter=${onFilter} />`
          : html`<${BoardHearths} query=${null} picked=${filters.hearth} onPick=${(hearth: string) => onFilter({ hearth })} />`}
      <//>
      ${canWrite && html`
        <${BoardPostComposer} open=${writing} onClose=${() => setWriting(false)} onPosted=${() => void list.reread('press')} />
      `}
      ${failure && html`
        <div className="kn-notice kn-notice--err kn-inset" role="alert">
          게시글 목록 조회 실패: ${failure.message}
          <button type="button" className="btn-ghost kn-btn-ml" onClick=${() => void list.reread('press')}>다시 시도</button>
        </div>
      `}
      ${queryRef
        ? html`<${Posts} queryRef=${queryRef} list=${list} openPostId=${props.openPostId} onOpen=${props.onOpen} />`
        : !failure && html`<div className="kn-detail-pad"><span className="dtable-absent">게시글 불러오는 중…</span></div>`}
    </div>
  `
}
