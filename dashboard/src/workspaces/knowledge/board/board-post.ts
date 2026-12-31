/** An open post: what it says, what can be done with it, and its comments. */

import { useEffect, useMemo, useRef, useState } from 'react'
import { graphql, useFragment, usePreloadedQuery, type PreloadedQuery } from 'react-relay'
import type { BoardPostHead_post$key } from '../../../__generated__/BoardPostHead_post.graphql'
import type { BoardPostQuery, BoardPostQuery$data, BoardPostQuery$variables } from '../../../__generated__/BoardPostQuery.graphql'
import type { BoardPost_post$key } from '../../../__generated__/BoardPost_post.graphql'
import type { BoardComments_focus$key } from '../../../__generated__/BoardComments_focus.graphql'
import { AttachmentNodes } from '../../../components/attachments/attachment-nodes'
import { BoardTypedMediaList } from '../../../components/attachments/board-typed-media'
import { MarkdownContent } from '../../../components/common/markdown-renderer'
import { ShortId } from '../../../components/common/short-id'
import { KeeperBadge } from '../../../components/keeper-badge'
import { authSession, canManageWorkspaceContent, canWriteWorkspaceContent, currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import type { LiveQuery } from '../../../core/relay-live-query'
import { html } from '../../../lib/html'
import { karmaOf, type AuthorKarma } from './board-author-karma'
import { useWriteComment, type WriteComment } from './board-comment-write'
import { BoardComments } from './board-comments'
import { BoardPostWrite } from './board-entry-write'
import { BOARD_COMMENT_PAGE } from './board-filters'
import { BoardPostChain, type BoardPostInChain } from './board-post-chain'
import { BoardPostClosure } from './board-post-closure'
import { BoardPostEdit } from './board-post-edit'
import { BoardPostHead } from './board-post-head'
import { BoardPostDeletion, BoardPostModeration } from './board-post-moderation'
import { BoardReactions } from './board-reactions'
import { BoardVotes } from './board-votes'

export const boardPostQuery = graphql`
  query BoardPostQuery($postId: String!, $commentId: String!, $linked: Boolean!, $count: Int!) {
    boardPost(id: $postId) {
      __typename
      ... on BoardPost {
        author
        ...BoardPost_post @arguments(count: $count) @alias(as: "post")
        comment(id: $commentId) @include(if: $linked) {
          ...BoardComments_focus
        }
      }
      ... on BoardPostNotFound {
        postId
      }
      ... on BoardPostUnavailable {
        detail
      }
    }
  }
`

const postFragment = graphql`
  fragment BoardPost_post on BoardPost @argumentDefinitions(count: { type: "Int!" }) {
    id
    postId
    author
    authorRevision
    title
    ...BoardAuthorKarma_entry
    body
    closed {
      closedBy
      summary
    }
    attachments {
      ...AttachmentNodes_attachments
    }
    media {
      ...BoardTypedMedia_media
    }
    ...BoardComments_post @arguments(count: $count)
    ...BoardPostChain_post
    ...BoardPostHead_post
    ...BoardPostModeration_post
    ...BoardReactions_entry
    ...BoardVotes_entry
  }
`

export interface OpenPost {
  readonly postId: string
  /** The comment to stand at: one a link points at, or one just written. */
  readonly commentId: string | null
  /** What a list already knows of the post. It stands in the pane until the post has been read. */
  readonly head: BoardPostHead_post$key | null
}

export function boardPostQuestion({ postId, commentId }: OpenPost): BoardPostQuery$variables {
  return { postId, commentId: commentId ?? '', linked: commentId !== null, count: BOARD_COMMENT_PAGE }
}

/** A post that cannot be read now is a read that failed: the post on the screen, and what is typed under it, stay. */
export function boardPostRefusal({ boardPost }: BoardPostQuery$data): string | null {
  return boardPost.__typename === 'BoardPostUnavailable' ? boardPost.detail : null
}

interface BoardPostProps {
  readonly live: LiveQuery<BoardPostQuery>
  /** The lists a deleted post leaves. */
  readonly connections: readonly string[]
  readonly onOpen: (post: BoardPostInChain) => void
  readonly onChange: () => void
  readonly onUncertain: (postId: string) => void | Promise<void>
  readonly onWritten: (commentId: string) => void
  readonly onGone: () => void
}

function AuthorActions(props: {
  readonly id: string
  readonly revision: string
  readonly title: string
  readonly body: string
  readonly closed: boolean
}) {
  const [action, setAction] = useState<'edit' | 'closure' | null>(null)
  const done = () => setAction(null)
  switch (action) {
    case 'edit':
      return html`<${BoardPostEdit} id=${props.id} current=${props} onDone=${done} />`
    case 'closure':
      return html`<${BoardPostClosure} id=${props.id} revision=${props.revision} closed=${props.closed} onDone=${done} />`
    case null:
      return html`
        <div className="kn-actions">
          <button type="button" className="btn-ghost" onClick=${() => setAction('edit')}>글 수정</button>
          <button type="button" className="btn-ghost" onClick=${() => setAction('closure')}>
            ${props.closed ? '글 다시 열기' : '글 닫기'}
          </button>
        </div>
      `
  }
}

function BoardPost(props: BoardPostProps & {
  readonly post: BoardPost_post$key
  readonly focus: BoardComments_focus$key | null
}) {
  const post = useFragment(postFragment, props.post)
  // Only a thread read (including a page) loads totals. A list read may arrive later and
  // replace the author, so wait for that author's thread before showing any of its totals.
  const { confirmed, confirmedReadStartedAt, failure, observation, reread } = props.live
  const answer = confirmed?.boardPost
  const changedAuthor = answer?.__typename === 'BoardPost' && answer.author !== post.author
  const refreshAuthor = changedAuthor && failure === null && observation.kind === 'value' && !observation.stale
  useEffect(() => {
    if (refreshAuthor) void reread('notice')
  }, [refreshAuthor, reread])
  const karma: AuthorKarma = failure === null && (changedAuthor || !confirmed)
    ? { kind: 'pending' }
    : karmaOf(post, failure)
  const session = authSession.value
  const canWrite = canWriteWorkspaceContent(session)
  const canManage = canManageWorkspaceContent(session)
  const add = useWriteComment(post.id, () => props.onUncertain(post.postId))
  const write: WriteComment | null = canWrite && post.closed === null ? async (comment) => {
    const epoch = currentSessionEpoch()
    const commentId = await add(comment)
    if (isEpochCurrent(epoch)) props.onWritten(commentId)
    return commentId
  } : null
  const [asking, setAsking] = useState(false)
  const askButton = useRef<HTMLButtonElement>(null)
  const confirmedThread = confirmed !== null
  const scope = useMemo(() => ({
    postId: post.postId,
    confirmedThread,
    confirmedReadStartedAt,
    onChange: props.onChange,
    onUncertain: props.onUncertain,
  }), [post.postId, confirmedThread, confirmedReadStartedAt, props.onChange, props.onUncertain])
  return html`<${BoardPostWrite.Provider} value=${scope}>
    <${BoardPostHead} post=${post} karma=${karma} actions=${(author: string) => html`
      <div className="kn-actions">
        <${BoardVotes} entry=${post} author=${author} canWrite=${canWrite} />
        ${canManage && html`
          <${BoardPostModeration} post=${post} asking=${asking} askButton=${askButton} onAsk=${() => setAsking(true)} />
        `}
      </div>
    `} />
    <div className="kn-row-meta kn-board-reference">
      <span>글 번호</span>
      <${ShortId} key=${post.postId} value=${post.postId} what="글 번호" />
    </div>
    ${canManage && asking && html`
      <${BoardPostDeletion}
        post=${post}
        connections=${props.connections}
        onGone=${props.onGone}
        onCancel=${() => {
          setAsking(false)
          askButton.current?.focus()
        }}
      />
    `}
    ${post.closed === undefined && html`
      <div className="kn-notice kn-notice--err" role="alert">이 글에 댓글을 달 수 있는지 확인하지 못했습니다.</div>
    `}
    ${post.closed && html`
      <div className="kn-notice kn-notice--info" role="status">
        <${KeeperBadge} id=${post.closed.closedBy} /> 님이 글을 닫았습니다. 새 댓글을 달 수 없습니다.
        ${post.closed.summary && html`<${MarkdownContent} class="kn-body-sm" text=${post.closed.summary} />`}
      </div>
    `}
    ${canWrite && session.kind === 'signed_in' && session.accountId === post.author
      && post.authorRevision && post.closed !== undefined && html`
        <${AuthorActions} id=${post.id} revision=${post.authorRevision} title=${post.title}
          body=${post.body} closed=${post.closed !== null} />
      `}
    <${BoardPostChain} post=${post} onOpen=${props.onOpen} />
    <article>
      <${MarkdownContent} text=${post.body} document />
      <${AttachmentNodes}
        attachments=${post.attachments}
        publish=${write ? (file: string, caption: string) => write({ content: caption, parentId: null, attachmentIds: [file] }) : undefined}
      />
      <${BoardTypedMediaList} media=${post.media} />
    </article>
    <${BoardReactions} entry=${post} canReact=${canWrite} />
    <${BoardComments}
      post=${post}
      karma=${karma}
      focus=${props.focus}
      live=${props.live}
      canWrite=${canWrite}
      write=${write}
    />
  <//>`
}

function BoardPostAnswer(props: BoardPostProps & { readonly queryRef: PreloadedQuery<BoardPostQuery> }) {
  const { boardPost } = usePreloadedQuery<BoardPostQuery>(boardPostQuery, props.queryRef)
  switch (boardPost.__typename) {
    case 'BoardPost':
      return html`
        ${boardPost.comment === null && html`
          <div className="kn-notice kn-notice--info" role="status">링크한 댓글을 찾지 못했습니다.</div>
        `}
        ${boardPost.post && html`<${BoardPost} ...${props} post=${boardPost.post} focus=${boardPost.comment ?? null} />`}
      `
    case 'BoardPostNotFound':
      return html`<span className="dtable-absent" role="status">게시글을 찾지 못했습니다.</span>`
    // `boardPostRefusal` keeps this answer out of the store.
    case 'BoardPostUnavailable':
      return null
    default: {
      const unnamed: '%other' = boardPost.__typename
      void unnamed
      return html`<div className="kn-notice kn-notice--err" role="alert">게시글 조회 실패: 이 화면이 모르는 답입니다. 화면을 새로고침하세요.</div>`
    }
  }
}

export function BoardPostPane(props: BoardPostProps & { readonly open: OpenPost }) {
  const { live, open } = props
  const { failure, queryRef, waiting } = live
  return html`
    <div className="kn-detail-pad">
      ${failure && html`
        <div className="kn-notice kn-notice--err">
          <span role="alert">게시글 조회 실패: ${failure.message}</span>
          <button type="button" className="btn-ghost kn-btn-ml" onClick=${() => void live.reread('press')}>다시 시도</button>
        </div>
      `}
      ${queryRef && !waiting ? html`<${BoardPostAnswer} key=${open.postId} ...${props} queryRef=${queryRef} />` : html`
        ${open.head && html`<${BoardPostHead} post=${open.head} />`}
        ${waiting && html`<span className="dtable-absent">게시글 불러오는 중…</span>`}
      `}
    </div>
  `
}
