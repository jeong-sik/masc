/** The Board's list: its search, its filters, a form for a new post, and the posts. */

import { useId, useRef, useState } from 'react'
import { graphql, usePreloadedQuery, type PreloadedQuery } from 'react-relay'
import type { BoardListQuery } from '../../../__generated__/BoardListQuery.graphql'
import { createButtonFace } from '../../../components/common/list-head-buttons'
import { ReadState } from '../../../components/common/read-state'
import { authSession, canWriteWorkspaceContent } from '../../../core/auth'
import { useLateRead } from '../../../core/late-read'
import type { LiveQuery } from '../../../core/relay-live-query'
import { NAV_SUBTAB_COPY, resolveCopy } from '../../../lib/copy'
import { html } from '../../../lib/html'
import { useShortcutSearchTarget } from '../../../lib/shortcut-search'
import { ShellIcon } from '../../../shell/icons'
import { isMobileViewport } from '../../../shell/shell-state'
import { BoardFeed, BoardFeedSize, boardFeedConnection, type OpenFeedPost } from './board-feed'
import { BoardFilterBar } from './board-filter-bar'
import type { BoardFilters } from './board-filters'
import { BoardHearths } from './board-hearths'
import { BoardPostComposer } from './board-post-composer'
import { BoardSubBoard } from './board-sub-board'

export const boardListQuery = graphql`
  query BoardListQuery(
    $count: Int!
    $excludeSystem: Boolean!
    $hearth: String
    $search: String
    $sortBy: BoardSortOrder!
  ) {
    ...BoardFeed_query
      @arguments(count: $count, excludeSystem: $excludeSystem, hearth: $hearth, search: $search, sortBy: $sortBy)
    ...BoardHearths_query
  }
`

interface BoardListProps {
  readonly list: LiveQuery<BoardListQuery>
  readonly filters: BoardFilters
  readonly onFilter: (change: Partial<BoardFilters>) => void
  readonly openPostId: string | null
  readonly onOpen: OpenFeedPost
}

type Read = { readonly queryRef: PreloadedQuery<BoardListQuery> }

/** The connections on the screen, as a mutation names them to take a row out. */
export function drawnFeeds({ queryRef }: LiveQuery<BoardListQuery>): readonly string[] {
  return queryRef === null ? [] : [boardFeedConnection(queryRef.variables)]
}

function Size({ queryRef }: Read) {
  return html`<${BoardFeedSize} query=${usePreloadedQuery<BoardListQuery>(boardListQuery, queryRef)} />`
}

function Hearths({ queryRef, filters, onFilter, destinations }: Read & Pick<BoardListProps, 'filters' | 'onFilter'> & {
  readonly destinations: string
}) {
  const query = usePreloadedQuery<BoardListQuery>(boardListQuery, queryRef)
  return html`<${BoardHearths} query=${query} picked=${filters.hearth} destinations=${destinations}
    onPick=${(hearth: string) => onFilter({ hearth })} />`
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
  const { lastRef, observation, queryRef, waiting } = list
  const late = useLateRead(observation)
  const canWrite = canWriteWorkspaceContent(authSession.value)
  // A blank destination is a valid choice. Only null closes the form.
  const [openedAt, setOpenedAt] = useState<string | null>(null)
  const [creating, setCreating] = useState(false)
  const writing = openedAt !== null
  const destinations = useId()
  const pane = useRef<HTMLDivElement>(null)
  useShortcutSearchTarget(pane)

  const mobile = isMobileViewport.value
  const create = createButtonFace(mobile, writing, '새 글')
  const subBoardLabel = creating ? '하위 게시판 양식 접기' : '하위 게시판 만들기'
  const createButton = canWrite && html`
    <button type="button" className=${mobile ? 'btn-ghost btn-icon' : 'btn-ghost btn-sm'}
      aria-expanded=${creating} aria-label=${subBoardLabel} title=${subBoardLabel}
      onClick=${() => setCreating(now => !now)}>
      ${mobile ? html`<${ShellIcon} name="layers" size=${20} />` : creating ? '접기' : '+ 하위 게시판'}
    </button>
    <button type="button" className=${create.className} aria-label=${create.ariaLabel}
      onClick=${() => setOpenedAt(writing ? null : filters.hearth)}>
      ${create.content}
    </button>
  `
  return html`
    <div ref=${pane} className="kn-pane-col">
      <h1 className="sr-only">${resolveCopy(NAV_SUBTAB_COPY.board)} ${queryRef && html`<${Size} queryRef=${queryRef} />`}</h1>
      <${BoardFilterBar} filters=${filters} onFilter=${onFilter} createButton=${createButton}>
        ${lastRef
          ? html`<${Hearths} queryRef=${lastRef} filters=${filters} onFilter=${onFilter} destinations=${destinations} />`
          : html`<${BoardHearths} query=${null} picked=${filters.hearth} onPick=${(hearth: string) => onFilter({ hearth })} />`}
      <//>
      ${canWrite && html`
        <${BoardSubBoard} open=${creating} onClose=${() => setCreating(false)}
          onRefresh=${(reason: 'press' | 'uncertain-write') => void list.reread(reason)}
          onPick=${(hearth: string) => {
            setCreating(false)
            onFilter({ hearth })
          }} />
        <${BoardPostComposer} openedAt=${openedAt} picked=${filters.hearth} destinations=${destinations}
          onOpen=${() => setOpenedAt(filters.hearth)}
          onClose=${() => setOpenedAt(null)} onPosted=${() => void list.reread('press')} />
      `}
      ${queryRef && html`<${Posts} queryRef=${queryRef} list=${list} openPostId=${props.openPostId} onOpen=${props.onOpen} />`}
      <${ReadState}
        reads=${[{ label: '게시글', observation, late, retained: waiting && queryRef !== null }]}
        onReread=${() => list.reread('press')}
      />
    </div>
  `
}
