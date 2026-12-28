/** `3 Knowledge > Board`: the list of posts beside the one that is open. */

import { useCallback, useEffect, useRef, useState } from 'react'
import { RelayEnvironmentProvider } from 'react-relay'
import { commitLocalUpdate, type Environment } from 'relay-runtime'
import type { BoardListQuery } from '../../__generated__/BoardListQuery.graphql'
import type { BoardPostQuery } from '../../__generated__/BoardPostQuery.graphql'
import { MasterDetail } from '../../components/primitives/master-detail'
import { authSession, canAccessMemberWorkspace, sessionEpoch } from '../../core/auth'
import { createRelayEnvironment } from '../../core/relay-environment'
import { useLiveQuery } from '../../core/relay-live-query'
import { html } from '../../lib/html'
import { boardFeedConnection, type BoardFeedPost } from './board/board-feed'
import './board/board-audience.css'
import { BOARD_MOST_ROWS, OPENING_FILTERS, boardQuestion, type BoardFilters } from './board/board-filters'
import { BoardList, boardListQuery, drawnFeeds } from './board/board-list'
import { useBoardNotices } from './board/board-notices'
import { BoardReaderDirectory } from './board/board-personal-readers'
import { BoardPostPane, boardPostQuery, boardPostQuestion, boardPostRefusal, type OpenPost } from './board/board-post'
import type { BoardPostInChain } from './board/board-post-chain'
import type { WorkspaceViewProps } from './types'

function forgetFeed(environment: Environment, question: BoardListQuery['variables']) {
  commitLocalUpdate(environment, store => store.get(boardFeedConnection(question))?.invalidateRecord())
}

function BoardScreen({ entityId, route, onDenied }: WorkspaceViewProps & { readonly onDenied: () => void }) {
  const [open, setOpen] = useState<OpenPost | null>(null)
  const forgetThread = useCallback((environment: Environment, { postId }: BoardPostQuery['variables']) => {
    commitLocalUpdate(environment, store => {
      store.getRoot().getLinkedRecord('boardPost', { id: postId })?.invalidateRecord()
    })
    // A later retry can fail temporarily. The heading from the list is no longer a preview of this question.
    setOpen(now => now?.postId === postId ? { ...now, head: null } : now)
  }, [])
  const list = useLiveQuery<BoardListQuery>(boardListQuery, {
    mostRows: BOARD_MOST_ROWS, onMissing: forgetFeed, onDenied,
  })
  const post = useLiveQuery<BoardPostQuery>(boardPostQuery, {
    mostRows: BOARD_MOST_ROWS, refusal: boardPostRefusal, onMissing: forgetThread, onDenied,
  })
  const [filters, setFilters] = useState(OPENING_FILTERS)
  const asked = useRef(filters)
  const openId = useRef<string | null>(null)

  const filter = (change: Partial<BoardFilters>) => {
    asked.current = { ...asked.current, ...change }
    setFilters(asked.current)
    list.ask(boardQuestion(asked.current))
  }

  const { ask: askPost, askBeside: askPostBeside } = post
  const show = useCallback((next: OpenPost) => {
    // Another comment of the open post: the post, and an answer being written to it, stay on the screen.
    if (openId.current === next.postId) askPostBeside(boardPostQuestion(next))
    else askPost(boardPostQuestion(next))
    openId.current = next.postId
    setOpen(next)
  }, [askPost, askPostBeside])
  const openPost = (picked: BoardFeedPost | BoardPostInChain) => show({ postId: picked.postId, commentId: null, head: picked })

  const { ask: askList } = list
  useEffect(() => { askList(boardQuestion(OPENING_FILTERS)) }, [askList])

  const linkedComment = route.query.comment?.trim() || null
  useEffect(() => {
    if (entityId) show({ postId: entityId, commentId: linkedComment, head: null })
  }, [entityId, linkedComment, show])

  const onChange = useBoardNotices((posts) => {
    void list.reread('notice')
    if (open !== null && (posts === null || posts.has(open.postId))) void post.reread('notice')
  })
  const { reread: readList } = list
  const { reread: readPost } = post
  const onUncertain = useCallback((postId: string) => {
    void readList('notice')
    if (openId.current === postId) void readPost('uncertain-write')
  }, [readList, readPost])

  return html`
    <${MasterDetail}
      splitId="knowledge-board"
      masterLabel="게시글 목록"
      detailLabel="게시글 상세"
      hasSelection=${open !== null}
      selectionKey=${open?.postId ?? null}
      linkedKey=${entityId ?? null}
      emptyDetail=${html`<div className="kn-detail-pad"><span className="dtable-absent">게시글을 선택하세요.</span></div>`}
      master=${html`
        <${BoardList}
          list=${list}
          filters=${filters}
          onFilter=${filter}
          openPostId=${open?.postId ?? null}
          onOpen=${openPost}
        />
      `}
      detail=${open && html`
        <${BoardPostPane}
          live=${post}
          open=${open}
          onChange=${onChange}
          onUncertain=${onUncertain}
          connections=${drawnFeeds(list)}
          onOpen=${openPost}
          onWritten=${(commentId: string) => {
            // The answer to a write can come after another post was opened.
            if (openId.current !== open.postId) return
            // The new comment stands at the end of the thread, so the thread is read that far.
            post.rows.current = BOARD_MOST_ROWS
            show({ ...open, commentId })
          }}
          onGone=${() => {
            if (openId.current !== open.postId) return
            openId.current = null
            setOpen(null)
          }}
        />
      `}
    />
  `
}

/** The list, every filter and every thread share one read permission. Dropping the provider
 * also keeps a late answer from writing into the store the reader gets on retry. */
function BoardSession(props: WorkspaceViewProps) {
  const [environment, setEnvironment] = useState<Environment | null>(createRelayEnvironment)
  const onDenied = useCallback(() => setEnvironment(null), [])
  if (environment === null) {
    return html`
      <div className="kn-detail-pad">
        <div className="kn-notice kn-notice--err" role="alert">
          게시판 읽기 권한이 없어 목록과 글을 닫았습니다. 보내지 않은 글과 댓글은 저장되지 않았습니다.
        </div>
        <button type="button" className="btn-ghost" autoFocus onClick=${() => setEnvironment(createRelayEnvironment())}>
          다시 시도
        </button>
      </div>
    `
  }
  return html`
    <${RelayEnvironmentProvider} environment=${environment}>
      <${BoardReaderDirectory}>
        <${BoardScreen} ...${props} onDenied=${onDenied} />
      <//>
    <//>
  `
}

export function BoardTab(props: WorkspaceViewProps) {
  if (!canAccessMemberWorkspace(authSession.value)) {
    return html`<div className="kn-detail-pad"><span className="dtable-absent">게시판을 읽을 권한이 없습니다.</span></div>`
  }
  return html`<${BoardSession} key=${sessionEpoch.value} ...${props} />`
}
