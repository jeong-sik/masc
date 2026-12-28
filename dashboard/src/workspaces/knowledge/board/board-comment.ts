/** One comment under a post. */

import { useEffect, useRef } from 'react'
import { graphql, useFragment } from 'react-relay'
import type { BoardComment_comment$key } from '../../../__generated__/BoardComment_comment.graphql'
import { AttachmentNodes } from '../../../components/attachments/attachment-nodes'
import { MarkdownContent } from '../../../components/common/markdown-renderer'
import { prefersReducedMotion } from '../../../components/common/pan-zoom'
import { KeeperBadge } from '../../../components/keeper-badge'
import { formatRelativeTime } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { BoardAudience } from './board-audience'
import { BoardAuthorKarma, type AuthorKarma } from './board-author-karma'
import type { ReplyTarget } from './board-comment-composer'
import type { WriteComment } from './board-comment-write'
import { BoardCommentId } from './board-entry-write'
import { BoardReactions } from './board-reactions'
import { BoardVotes } from './board-votes'

const commentFragment = graphql`
  fragment BoardComment_comment on BoardComment {
    id
    commentId
    parent {
      id
    }
    author
    content
    createdAtIso
    audience {
      ...BoardAudience_audience
    }
    attachments {
      ...AttachmentNodes_attachments
    }
    ...BoardReactions_entry
    ...BoardVotes_entry
  }
`

export function BoardComment(props: {
  readonly comment: BoardComment_comment$key
  readonly karma: AuthorKarma
  readonly canWrite: boolean
  readonly write: WriteComment | null
  /** The reader came for this comment, so it comes into view. */
  readonly here: boolean
  readonly onReply: (target: ReplyTarget) => void
}) {
  const { canWrite, here, write } = props
  const comment = useFragment(commentFragment, props.comment)
  const { id, commentId } = comment
  const card = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (here) card.current?.scrollIntoView?.({ block: 'nearest', behavior: prefersReducedMotion() ? 'auto' : 'smooth' })
  }, [here])
  return html`<${BoardCommentId.Provider} value=${commentId}>
    <div
      ref=${card}
      className=${comment.parent === null ? 'kn-comment' : 'kn-comment kn-comment--nested'}
      aria-current=${here ? 'location' : undefined}
    >
      <div className="kn-row-top">
        <div className="kn-row-meta">
          <${KeeperBadge} id=${comment.author} />
          <${BoardAuthorKarma} total=${props.karma} />
          <${BoardAudience} audience=${comment.audience} />
          <span>${formatRelativeTime(comment.createdAtIso)}</span>
        </div>
        <div className="kn-actions">
          <${BoardVotes} entry=${comment} author=${comment.author} canWrite=${canWrite} compact />
          ${write && html`
            <button type="button" className="btn-ghost kn-btn-compact" onClick=${() => props.onReply({ id, commentId })}>답글</button>
          `}
        </div>
      </div>
      <${MarkdownContent} class="kn-body-md" text=${comment.content} document />
      <${AttachmentNodes}
        attachments=${comment.attachments}
        compact
        publish=${write ? (file: string, caption: string) => write({ content: caption, parentId: id, attachmentIds: [file] }) : undefined}
      />
      <${BoardReactions} entry=${comment} canReact=${canWrite} />
    </div>
  <//>`
}
