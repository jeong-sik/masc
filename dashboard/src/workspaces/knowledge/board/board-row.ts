/** One post in the Board's list. */

import type { FocusEvent } from 'react'
import { graphql, useFragment } from 'react-relay'
import type { BoardRow_post$key } from '../../../__generated__/BoardRow_post.graphql'
import { KeeperBadge } from '../../../components/keeper-badge'
import { formatRelativeTime } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { BoardAudience } from './board-audience'

const rowFragment = graphql`
  fragment BoardRow_post on BoardPost {
    title
    author
    visibility
    hearth
    pinned
    votes
    replyCount
    attachmentCount
    predecessorCount
    updatedAtIso
    audience {
      ...BoardAudience_audience
    }
  }
`

export function BoardRow(props: {
  readonly post: BoardRow_post$key
  readonly open: boolean
  /** The keyboard stands on this row. */
  readonly cursor: boolean
  readonly onCursor: () => void
  readonly onOpen: () => void
}) {
  const post = useFragment(rowFragment, props.post)
  const { attachmentCount: files, predecessorCount: continued } = post
  return html`
    <button
      type="button"
      className="kn-row-btn kn-board-row"
      data-opens-detail
      data-selected=${props.open ? 'true' : 'false'}
      data-kbd-cursor=${props.cursor ? 'true' : undefined}
      onFocus=${({ currentTarget, relatedTarget }: FocusEvent<HTMLButtonElement>) => {
        // Focus that comes from outside the list leaves the keyboard where it stood.
        if (relatedTarget instanceof Node && currentTarget.closest('.vlist')?.contains(relatedTarget)) props.onCursor()
      }}
      onClick=${props.onOpen}
    >
      <div className="kn-row-top">
        ${post.visibility === 'DIRECT' && html`<span className="kn-badge kn-badge--info">수신자 지정</span>`}
        <span className="kn-row-title" title=${post.title}>${post.pinned ? '📌 ' : ''}${post.title}</span>
        ${post.hearth && html`<span className="kn-badge">#${post.hearth}</span>`}
      </div>
      <div className="kn-row-meta">
        <${KeeperBadge} id=${post.author} />
        <span className="tnum">▲ ${post.votes}</span>
        <span className="tnum">💬 ${post.replyCount}</span>
        ${files > 0 && html`<span className="tnum" aria-label=${`첨부 ${files}개`}>📎 ${files}</span>`}
        <span>${formatRelativeTime(post.updatedAtIso)}</span>
        <${BoardAudience} audience=${post.audience} compact />
        ${continued > 0 && html`<span className="kn-badge kn-badge--info">계승 체인 +${continued}</span>`}
      </div>
    </button>
  `
}
