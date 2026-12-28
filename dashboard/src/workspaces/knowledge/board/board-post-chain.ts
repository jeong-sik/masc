/** The posts before and after an open one, which the list does not show together: a post gives way to the next. */

import { useState } from 'react'
import { graphql, useFragment } from 'react-relay'
import type { BoardPostChain_post$data, BoardPostChain_post$key } from '../../../__generated__/BoardPostChain_post.graphql'
import { MarkdownContent } from '../../../components/common/markdown-renderer'
import { html } from '../../../lib/html'

const chainFragment = graphql`
  fragment BoardPostChain_post on BoardPost {
    predecessors {
      postId
      title
      closed {
        summary
      }
      ...BoardPostHead_post
    }
    successor {
      postId
      title
      ...BoardPostHead_post
    }
  }
`

export type BoardPostInChain = BoardPostChain_post$data['predecessors'][number] | NonNullable<BoardPostChain_post$data['successor']>

export function BoardPostChain(props: {
  readonly post: BoardPostChain_post$key
  readonly onOpen: (post: BoardPostInChain) => void
}) {
  const { predecessors, successor } = useFragment(chainFragment, props.post)
  const [unfolded, setUnfolded] = useState(false)
  return html`
    ${successor && html`
      <div className="kn-notice kn-notice--info" role="status">
        이 글은 다른 글로 이어집니다.
        <button type="button" className="btn-ghost kn-btn-ml" onClick=${() => props.onOpen(successor)}>${successor.title}</button>
      </div>
    `}
    ${predecessors.length > 0 && html`
      <section className="kn-section" aria-label="접힌 계승 체인">
        <div className="kn-section-head">
          <span className="kn-section-title">Succession Chain (${predecessors.length}개 이전 글 접힘)</span>
          <button type="button" className="btn-ghost" aria-expanded=${unfolded} onClick=${() => setUnfolded(!unfolded)}>
            ${unfolded ? '접기' : '이전 체인 펼치기'}
          </button>
        </div>
        ${unfolded && html`
          <div className="kn-stack-1">
            ${predecessors.map((post) => html`
              <div key=${post.postId} className="kn-card-row">
                <button type="button" className="kn-row-btn" onClick=${() => props.onOpen(post)}>
                  <span className="kn-row-top">
                    <span className="kn-row-title" title=${post.title}>${post.title}</span>
                    <span className="kn-badge kn-badge--idle">대체됨</span>
                  </span>
                  <span className="kn-row-meta mono">${post.postId}</span>
                </button>
                ${post.closed?.summary && html`<${MarkdownContent} class="kn-body-sm" text=${post.closed.summary} />`}
              </div>
            `)}
          </div>
        `}
      </section>
    `}
  `
}
