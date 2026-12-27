/** The comments of a post, oldest first, and a field for a new one. */

import { Fragment, useEffect, useState } from 'react'
import { graphql, useFragment } from 'react-relay'
import type { BoardCommentsPageQuery } from '../../../__generated__/BoardCommentsPageQuery.graphql'
import type { BoardComments_focus$key } from '../../../__generated__/BoardComments_focus.graphql'
import type { BoardComments_post$key } from '../../../__generated__/BoardComments_post.graphql'
import type { BoardComment_comment$key } from '../../../__generated__/BoardComment_comment.graphql'
import type { BoardPostQuery } from '../../../__generated__/BoardPostQuery.graphql'
import { fetchRelayQuery } from '../../../core/relay-environment'
import { rowsToRead, useNextPage, type LiveQuery } from '../../../core/relay-live-query'
import type { ApiError } from '../../../core/transport'
import { html } from '../../../lib/html'
import { err } from '../../../lib/result'
import { BoardComment } from './board-comment'
import { BoardCommentComposer, type ReplyTarget } from './board-comment-composer'
import type { WriteComment } from './board-comment-write'
import { BOARD_COMMENT_PAGE } from './board-filters'

const commentsFragment = graphql`
  fragment BoardComments_post on BoardPost
  @argumentDefinitions(count: { type: "Int!" }, cursor: { type: "String" }) {
    id
    replyCount
    comments(first: $count, after: $cursor) @connection(key: "BoardComments_comments", filters: []) {
      edges {
        cursor
        node {
          id
          createdAt
          ...BoardComment_comment
        }
      }
      pageInfo {
        endCursor
        hasNextPage
      }
    }
  }
`

const pageQuery = graphql`
  query BoardCommentsPageQuery($id: ID!, $count: Int!, $cursor: String) {
    node(id: $id) {
      ...BoardComments_post @arguments(count: $count, cursor: $cursor) @alias
    }
  }
`

const focusFragment = graphql`
  fragment BoardComments_focus on BoardComment {
    id
    createdAt
    ...BoardComment_comment
    ancestors {
      id
      createdAt
      ...BoardComment_comment
    }
  }
`

type Comment = BoardComment_comment$key & { readonly id: string; readonly createdAt: number }

/** Every comment once, oldest first. The Board keeps this order, so comments of one instant stay as they came. */
function inOrder(comments: readonly Comment[]): readonly Comment[] {
  const byId = new Map<string, Comment>()
  for (const comment of comments) if (!byId.has(comment.id)) byId.set(comment.id, comment)
  return [...byId.values()].sort((a, b) => a.createdAt - b.createdAt)
}

export function BoardComments(props: {
  readonly post: BoardComments_post$key
  /** The comment the reader came for, or wrote. It is drawn with those it answers, whether or not its page is loaded. */
  readonly focus: BoardComments_focus$key | null
  readonly live: LiveQuery<BoardPostQuery>
  readonly canWrite: boolean
  readonly write: WriteComment | null
}) {
  const { canWrite, live, write } = props
  const { rows } = live
  const { id, replyCount, comments: { edges, pageInfo } } = useFragment(commentsFragment, props.post)
  const focus = useFragment(focusFragment, props.focus)
  const loaded = edges.map((edge) => edge.node)
  const shown = inOrder(focus ? [...loaded, ...focus.ancestors, focus] : loaded)
  const page = useNextPage(live, BOARD_COMMENT_PAGE, async (count, options) => {
    const answer = await fetchRelayQuery<BoardCommentsPageQuery>(pageQuery, { id, count, cursor: pageInfo.endCursor }, options)
    // A post that is gone and one this reader cannot see both give node: null.
    if (!answer.ok || answer.value.node !== null) return answer
    return err<ApiError>({ kind: 'not_found', status: 200, code: null, message: '게시글을 찾지 못했습니다.', retryable: false })
  })
  const [replyTo, setReplyTo] = useState<ReplyTarget | null>(null)
  useEffect(() => { rows.current = rowsToRead(loaded.length, pageInfo.hasNextPage, BOARD_COMMENT_PAGE) })

  const count = replyCount > shown.length ? `${shown.length} / ${replyCount}` : String(shown.length)
  const row = (comment: Comment) => html`
    <${BoardComment}
      key=${comment.id}
      comment=${comment}
      canWrite=${canWrite}
      write=${write}
      here=${comment.id === focus?.id}
      onReply=${setReplyTo}
    />
  `
  // The missing comments follow the end of the last page. What the reader came for, or wrote, can stand past them.
  const pageEnd = edges.find((edge) => edge.cursor === pageInfo.endCursor)?.node.id
  const gap = shown.findIndex((comment) => comment.id === pageEnd) + 1
  const missing = pageInfo.hasNextPage && html`
    <${Fragment} key="missing">
      ${page.failure && html`<div className="kn-notice kn-notice--err" role="alert">추가 댓글 조회 실패: ${page.failure.message}</div>`}
      <div className="kn-actions">
        <button type="button" className="btn-ghost" disabled=${page.loading} onClick=${page.load}>
          ${page.loading ? '댓글 불러오는 중…' : `댓글 더 불러오기 (${count})`}
        </button>
      </div>
    <//>
  `
  return html`
    <section className="kn-section" aria-label="댓글 스레드">
      <h3 className="kn-section-title">Comments (${count})</h3>
      ${shown.length === 0 && html`<span className="dtable-absent">아직 댓글이 없습니다.</span>`}
      ${[...shown.slice(0, gap).map(row), missing, ...shown.slice(gap).map(row)]}
      ${canWrite && html`
        <${BoardCommentComposer}
          write=${write}
          replyTo=${replyTo}
          onStopReply=${(target: ReplyTarget) => setReplyTo((now) => now === target ? null : now)}
        />
      `}
    </section>
  `
}
