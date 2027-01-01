import { useCallback, useLayoutEffect, useRef, useState, type MouseEvent, type Ref, type RefObject } from 'react'
import { formatMilliCandleObserved } from '../../../api/keeper-diagnostics'
import { KeeperBadge } from '../../../components/keeper-badge'
import { formatDateTimeKo } from '../../../lib/format-time'
import { html } from '../../../lib/html'
import { keeperPath } from '../../../routes/paths'
import { boardMemorySourceHref } from '../memory-graph-model'
import { useSnapshot } from '../use-snapshot'
import { readingLabel } from './reading'
import { readSeat, type Book, type Discussion, type Edition } from './world-constitution'

interface Seat {
  readonly name: string
  readonly roles: Set<string>
  readonly keeper: boolean
}

// A witness in a thread is neither a vote nor necessarily a Keeper.
function seats(book: Book, page: Edition, debate: Discussion | null) {
  const people = new Map<string, Seat>()
  function add(name: string, role: string, keeper = false) {
    const person = people.get(name)
    const roles = person?.roles ?? new Set<string>()
    roles.add(role)
    people.set(name, { name, roles, keeper: keeper || !!person?.keeper })
  }
  add(page.article.author, '조문 작성', true)
  if (page.kind === 'REPLACED') add(page.by, '개정 기록', true)
  for (const id of page.previous) {
    const before = book.byRecord.get(id)
    if (before) add(before.article.author, '이전 문안', true)
  }
  const end = book.endedBy.get(page.sequence)
  if (end) add(end.by, end.kind === 'REMOVED' ? '철회 기록' : '후속 문안', true)
  if (debate) {
    const { post, cited, comments } = debate
    add(post.author, '근거 글')
    if (cited) add(cited.author, '인용 댓글')
    if (post.closed) add(post.closed.closedBy, '토론 마감')
    for (const comment of comments) add(comment.author, '댓글')
    if (post.audience?.__typename === 'BoardAudienceTargets') {
      for (const name of post.audience.targets) add(name, '글 수신자')
    }
    if (cited?.audience?.__typename === 'BoardAudienceTargets') {
      for (const name of cited.audience.targets) add(name, '댓글 수신자')
    }
  }
  return Array.from(people.values())
}

function Contributions({ name, debate }: { name: string; debate: Discussion }) {
  const { post, cited, comments } = debate
  const href = (commentId: string | null) => boardMemorySourceHref({ kind: 'observed_board', postId: post.postId, commentId })
  const replies = (cited ? [cited, ...comments] : comments).filter(comment => comment.author === name)
  return html`<div className="cb-contributions">
    ${post.author === name && html`<a href=${href(null)}>근거 글 · ${readingLabel(post.title)} ↗</a>`}
    ${replies.map(comment => html`<details key=${comment.commentId}>
      <summary>${formatDateTimeKo(comment.createdAt)} · ${readingLabel(comment.content)}</summary>
      <a href=${href(comment.commentId)}>해당 댓글로 이동 ↗</a>
    </details>`)}
  </div>`
}

function Member({ person, book, page, debate, reveal }: {
  person: Seat; book: Book; page: Edition; debate: Discussion | null; reveal: RefObject<HTMLButtonElement | null>
}) {
  const { name } = person
  const region = useRef<HTMLDivElement>(null)
  const [result, retry] = useSnapshot(useCallback((signal: AbortSignal) => readSeat(name, signal), [name]))
  // Reveal the balance once for the click that asked for it. A witness
  // returning to an updated thread must never pull the reader down again.
  useLayoutEffect(() => {
    if (result.kind === 'loading' || !reveal.current) return
    const trigger = reveal.current
    reveal.current = null
    if (trigger.isConnected) region.current?.scrollIntoView?.({ block: 'nearest' })
  }, [name, result.kind, reveal])
  const member = result.kind === 'value' ? result.data : null
  const balance = formatMilliCandleObserved(member?.candleBalanceMilli)
  const works = [...book.current, ...book.archive].filter(row =>
    row.sequence !== page.sequence && (row.article.author === name || row.by === name || book.endedBy.get(row.sequence)?.by === name))
  return html`<div className="cb-member" ref=${region} role="region" aria-label=${`${name}의 참여 기록`}>
    <div className="cb-line">
      ${member && !person.keeper && html`<span aria-hidden="true"><${KeeperBadge} variant="sigil" id=${name} portrait /></span>`}
      <strong>${name}</strong>
      <span>${Array.from(person.roles).join(' · ')}</span>
      ${result.kind === 'loading' && html`<span role="status">명부 확인 중…</span>`}
      ${result.kind === 'failed' && html`<button type="button" className="btn-ghost" onClick=${retry}>명부 다시 읽기</button>`}
      ${result.kind === 'value' && !member && html`<span>현재 명부에서 확인되지 않는 이름입니다.</span>`}
      ${member && html`
        ${member.group && html`<span>${member.group}</span>`}
        <span>현재 잔액 ${balance.kind === 'value' ? `${balance.data} Candle` : '확인 불가'}</span>
        <a href=${`#${keeperPath(name, 'portrait-candle')}`}>초상화와 Candle 원장 ↗</a>`}
    </div>
    ${debate && html`<${Contributions} name=${name} debate=${debate} />`}
    ${works.length > 0 && html`<details>
      <summary>함께 기록한 다른 조항 · ${works.length}</summary>
      <ol className="cb-index">
        ${works.map(row => html`<li key=${row.sequence}>
          <a href=${`#${book.pathTo(row)}`}>${book.current.includes(row) ? '현행' : '이전'} · ${readingLabel(row.article.text)}</a>
        </li>`)}
      </ol>
    </details>`}
  </div>`
}

export function Assembly({ book, page, debate, chamber }: {
  book: Book; page: Edition; debate: Discussion | null; chamber: Ref<HTMLElement>
}) {
  const [opened, choose] = useState<string | null>(null)
  const reveal = useRef<HTMLButtonElement>(null)
  const members = seats(book, page, debate)
  const active = members.find(person => person.name === opened)
  return html`<section className="cb-assembly" ref=${chamber} tabIndex="-1" aria-label="조항에 참여한 사람들">
    <h2>촛불 의석</h2>
    <p>${book.current.includes(page)
      ? '조회한 원장의 현행 조항입니다. 원장에는 Keeper별 열람 여부가 기록되지 않습니다.'
      : '조회한 원장의 지난 문안입니다.'} 이름을 눌러 역할과 기록을 살펴보세요.</p>
    <div className="cb-benches">
      ${members.map(member => html`<button className="cb-seat" type="button" key=${member.name}
          aria-expanded=${active === member} onClick=${(event: MouseEvent<HTMLButtonElement>) => {
            const selected = active === member ? null : member.name
            reveal.current = selected ? event.currentTarget : null
            choose(selected)
          }}>
        <span className="cb-portrait" aria-hidden="true">
          <${KeeperBadge} variant="sigil" id=${member.name} portrait=${member.keeper} />
        </span>
        <b>${member.name}</b>
        <small>${[...member.roles].join(' · ')}</small>
      </button>`)}
    </div>
    ${active && html`<${Member} key=${active.name} person=${active} book=${book} page=${page}
      debate=${debate} reveal=${reveal} />`}
    <small>수신자는 글이나 댓글에서 지목된 사람입니다. 찬반은 추정하지 않습니다.</small>
  </section>`
}
