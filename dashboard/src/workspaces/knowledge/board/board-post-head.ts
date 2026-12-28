/** The top of an open post: who wrote it, where, when, and its title. */

import type { ReactNode } from 'react'
import { graphql, useFragment } from 'react-relay'
import type { BoardPostHead_post$key } from '../../../__generated__/BoardPostHead_post.graphql'
import { KeeperBadge } from '../../../components/keeper-badge'
import { formatRelativeTime } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { BoardAudience } from './board-audience'
import { BoardReaderLookup } from './board-personal-readers'
import { BoardAuthorKarma, type AuthorKarma } from './board-author-karma'

const headFragment = graphql`
  fragment BoardPostHead_post on BoardPost {
    title
    author
    visibility
    hearth
    pinned
    createdAtIso
    updatedAtIso
    audience {
      ...BoardAudience_audience
    }
    origin {
      turnRef
    }
  }
`

export function BoardPostHead(props: {
  readonly post: BoardPostHead_post$key
  /** A list heading has no confirmed thread total. */
  readonly karma?: AuthorKarma
  /** The temporary heading shown while opening a post has no actions. */
  readonly actions?: (author: string) => ReactNode
}) {
  const post = useFragment(headFragment, props.post)
  // Only the open post says it came from a Keeper. Nearly every post does, so on a row it would only push
  // the author's name out of the line.
  const { origin } = post
  return html`
    <div className="kn-section-head">
      <div className="kn-min-w-0">
        <div className="kn-row-meta">
          ${post.visibility === 'DIRECT' && html`<span className="kn-badge kn-badge--info">수신자 지정</span>`}
          <${KeeperBadge} id=${post.author} />
          ${props.karma && html`<${BoardAuthorKarma} total=${props.karma} />`}
          ${origin && html`
            <span className="kn-badge kn-badge--info" title=${origin.turnRef ?? undefined}>
              ${origin.turnRef ? 'Keeper 턴' : 'Keeper 작성'}
            </span>
          `}
          ${post.hearth && html`<span className="kn-badge">#${post.hearth}</span>`}
          <${BoardAudience} audience=${post.audience} />
          ${post.pinned && html`<span className="kn-badge kn-badge--info">고정됨</span>`}
          <span>${formatRelativeTime(post.createdAtIso)}</span>
          ${post.updatedAtIso !== post.createdAtIso && html`<span>· 수정 ${formatRelativeTime(post.updatedAtIso)}</span>`}
        </div>
        <h2 className="kn-heading">${post.title}</h2>
        ${post.visibility === 'DIRECT' && html`
          <p className="kn-body-sm">작성자, 수신자와 해당 Keeper의 소유자가 글과 댓글을 읽습니다. 글을 고칠 때 수신자를 바꿀 수 없습니다.</p>
          <${BoardReaderLookup} />
        `}
      </div>
      ${props.actions?.(post.author)}
    </div>
  `
}
