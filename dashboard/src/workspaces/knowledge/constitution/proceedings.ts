import { useCallback, useEffect, useState, type ChangeEvent, type ReactNode, type Ref } from 'react'
import { subscribeObserverResync } from '../../../core/observer'
import { formatDateTimeKo } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { useBoardNotices } from '../board/board-notices'
import { boardMemorySourceHref } from '../memory-graph-model'
import { useSnapshot } from '../use-snapshot'
import { Assembly } from './assembly'
import { Passage, readingLabel } from './reading'
import { readDebate, type Book, type Discussion, type Edition } from './world-constitution'

function RelatedText({ book, page, label }: ArticleProps & { label?: string }) {
  return html`<a className="cb-related" href=${`#${book.pathTo(page)}`}>
    <b>${label ?? page.article.author}</b> · ${readingLabel(page.article.text)}
  </a>`
}

function Changes({ book, page }: { book: Book; page: Edition }) {
  const end = book.endedBy.get(page.sequence)
  const prior = page.previous.flatMap(id => book.byRecord.get(id) ?? [])
  return html`<ol className="cb-changes">
    <li>
      <div className="cb-moment">
        <b>${page.kind === 'REPLACED' ? '개정' : prior.length ? '문안 수정' : '제정'}</b>
        <span>${page.by} · ${formatDateTimeKo(page.at)}</span>
      </div>
      ${page.reason && html`<p><${Passage} text=${page.reason} /></p>`}
      ${prior.length > 0 && html`<details>
        <summary>이전 문안 · ${prior.length}</summary>
        ${prior.map(row => html`<${RelatedText} key=${row.sequence} book=${book} page=${row} />`)}
      </details>`}
    </li>
    ${end && html`<li>
      <div className="cb-moment">
        <b>${end.kind === 'REMOVED' ? '철회' : '후속 개정'}</b>
        <span>${end.by} · ${formatDateTimeKo(end.at)}</span>
      </div>
      ${end.reason ? html`<p><${Passage} text=${end.reason} /></p>` : html`<small>원장에 별도 사유가 없습니다.</small>`}
      ${end.article && html`<a className="cb-related" href=${`#${book.pathTo({ ...end, article: end.article })}`}>후속 문안 → ${readingLabel(end.article.text)}</a>`}
    </li>`}
    ${!end && !book.current.includes(page) && html`<li>열람할 수 있는 기록만으로는 이 문안의 변경 경위를 알 수 없습니다.</li>`}
  </ol>`
}

function Thread({ debate, page }: { debate: Discussion; page: Edition }) {
  const { post, comments, cited } = debate
  const href = (commentId: string | null) => boardMemorySourceHref({ kind: 'observed_board', postId: post.postId, commentId })
  // A reply added after the entry must not be presented as the adoption
  // discussion. An explicit reference always wins, even off the last page.
  const featured = cited ?? comments.find(comment => comment.createdAt <= page.at)
  const others = comments.filter(comment => comment !== featured)
  // A post may cover several articles. A full identifier in a later reply
  // makes it findable here without treating it as an approval.
  const mentions = others.filter(comment => comment.createdAt > page.at
    && comment.content.split(/[^A-Za-z0-9_-]+/).includes(page.article.articleId))
  function reply(comment: Discussion['comments'][number], label = '') {
    return html`<blockquote key=${comment.commentId}>
      <a href=${href(comment.commentId)}>${label}${comment.author} ↗</a>
      <small>${formatDateTimeKo(comment.createdAt)}</small>
      <p><${Passage} text=${comment.content} /></p>
    </blockquote>`
  }
  return html`<div className="cb-thread">
    <a href=${href(null)}>${readingLabel(post.title)} ↗</a>
    <small>${post.author} · ${formatDateTimeKo(post.createdAt)}</small>
    ${!cited && html`<p className="cb-opening" aria-hidden="true">${readingLabel(post.body)}</p>`}
    ${featured && reply(featured, cited ? '인용 댓글 · ' : '원장 기록 전 댓글 · ')}
    ${post.closed?.summary && html`<blockquote>
      <b>마감 기록 · ${post.closed.closedBy}</b><p><${Passage} text=${post.closed.summary} /></p>
    </blockquote>`}
    ${mentions.length > 0 && html`<details>
      <summary>기록 뒤 이 조항 ID를 언급한 댓글 · ${mentions.length}</summary>
      ${mentions.map(comment => reply(comment))}
    </details>`}
    <details className="cb-full-thread">
      <summary>${mentions.length ? '글과 나머지 댓글 읽기' : '글과 댓글 읽기'}</summary>
      <p><${Passage} text=${post.body} /></p>
      ${others.filter(comment => !mentions.includes(comment)).map(comment => reply(comment))}
    </details>
    ${post.comments.pageInfo.hasPreviousPage && html`<small>의석에는 여기 실린 댓글만 반영했습니다. <a href=${href(null)}>Board에서 앞선 댓글 보기</a></small>`}
  </div>`
}

type ArticleProps = { book: Book; page: Edition }

// Many proposals yielded several articles. Only join on the same Board
// coordinate, never a similar title, a shared author or a piece of prose.
function SameSource({ book, page, id }: ArticleProps & { id: string }) {
  const related = [...book.current, ...book.archive].filter(row =>
    row.sequence !== page.sequence && row.article.evidence.some(ref => ref.boardNodeId === id))
  if (!related.length) return null
  return html`<details className="cb-siblings">
    <summary>같은 근거를 인용한 다른 조항 · ${related.length}</summary>
    ${related.map(row => html`<${RelatedText} key=${row.sequence} book=${book} page=${row}
      label=${book.current.includes(row) ? '현행' : '지난 문안'} />`)}
  </details>`
}

type ProceedingsProps = ArticleProps & { chamber: Ref<HTMLElement> }
type CitationProps = ProceedingsProps & { index: number; select: (index: number) => void }

function Citation({ book, page, chamber, index, select, debate, notice, refreshing }: CitationProps & {
  debate: Discussion | null; notice?: ReactNode; refreshing?: boolean
}) {
  const evidence = page.article.evidence
  const citation = evidence[index]
  const id = citation?.boardNodeId
  return html`
    <section className="cb-paper cb-right" aria-label="제정과 개정 경위" aria-busy=${refreshing || undefined}>
      <h2>어떻게 조항이 됐을까</h2>
      <${Changes} book=${book} page=${page} />
      <div className="cb-line">
        <h3>근거로 남긴 토론</h3>
        ${evidence.length > 1 && html`<select aria-label="근거 선택" value=${index}
            onChange=${(event: ChangeEvent<HTMLSelectElement>) => select(Number(event.currentTarget.value))}>
          ${evidence.map((_, i) => html`<option value=${i} key=${i}>근거 ${i + 1}</option>`)}
        </select>`}
      </div>
      ${!citation ? html`<p>이 조항에는 Board 출처가 기록되지 않았습니다.</p>` : html`
        ${!id ? html`<p>Board 원문을 찾을 수 없습니다. 조문 아래의 원장 정보에서 근거를 확인하세요.</p>`
          : debate ? html`<${Thread} debate=${debate} page=${page} />` : notice}
        ${id && html`<${SameSource} book=${book} page=${page} id=${id} />`}
      `}
    </section>
    <${Assembly} book=${book} page=${page} debate=${debate} chamber=${chamber} />
  `
}

// Mount the read and its subscriptions only for an actual Board coordinate.
function LinkedCitation({ id, ...props }: CitationProps & { id: string }) {
  const fetch = useCallback((signal: AbortSignal) => readDebate(id, signal), [id])
  const [result, reload, revalidate] = useSnapshot(fetch)
  const debate = result.kind === 'value' ? result.data : null
  useBoardNotices((changed, deleted) => {
    if (debate && changed && !changed.has(debate.post.postId)) return
    if (!debate || !deleted || deleted.has(debate.post.postId)) reload()
    else revalidate()
  }, 'content')
  useEffect(() => subscribeObserverResync(reload), [reload])
  const notice = result.kind === 'loading' ? html`<p role="status">토론을 읽는 중…</p>`
    : html`<p role="status">${result.kind === 'failed' ? '토론 조회에 실패했습니다.' : '원문이 없거나 읽을 권한이 없습니다.'}
        <button type="button" className="btn-ghost" onClick=${reload}>다시 읽기</button></p>`
  return html`<${Citation} ...${props} debate=${debate} notice=${notice}
    refreshing=${result.kind === 'value' && result.stale} />`
}

export function Proceedings(props: ProceedingsProps) {
  const [index, select] = useState(0)
  const id = props.page.article.evidence[index]?.boardNodeId
  return id
    ? html`<${LinkedCitation} ...${props} key=${id} id=${id} index=${index} select=${select} />`
    : html`<${Citation} ...${props} debate=${null} index=${index} select=${select} />`
}
