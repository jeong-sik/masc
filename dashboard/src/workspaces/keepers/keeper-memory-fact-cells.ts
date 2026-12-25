/**
 * Cells of the Keeper memory fact tables (`/keepers/:name/memory`).
 *
 * A fact table has one column of prose, the claim, beside short ones. A short
 * cell stays on one line and is cut with an ellipsis; a claim shows its first
 * lines until it is opened.
 */

import { memoryInstant } from '../knowledge/memory-time'
import { html } from '../../lib/html'
import { type ReactNode, useId, useLayoutEffect, useRef, useState } from 'react'
import { formatDateTimeKo, formatTimeAgo } from '../../lib/format-time'
import type { OrdinaryMemoryFact, SourceBoundMemoryFact } from './types'
import type { RichOrdinaryMemoryFact } from './keeper-memory-graph-data'

/** As many digits as #54930 gave the ID cell. */
const DIGEST_HEAD_LENGTH = 8

/** What tells one fact of a table from the others. */
export function ordinaryFactKey(fact: OrdinaryMemoryFact): string {
  return fact.memory_id || fact.claim
}

/** Paths are unique in a source-bound snapshot; pairing the path with its claim
 *  keeps a replaced claim for the same path from inheriting open state. */
export function sourceBoundFactKey(fact: SourceBoundMemoryFact): string {
  return `${fact.path}\n${fact.claim}`
}

/** The start of a digest's hex, without the `sha256:` scheme in front of it. */
export function digestHead(digest: string): string {
  return digest.slice(digest.indexOf(':') + 1).slice(0, DIGEST_HEAD_LENGTH)
}

/** A digest cut to its head. The whole value is the tooltip. */
export function FactDigest(props: { readonly digest: string }) {
  if (!props.digest) return html`<span className="dtable-absent">없음</span>`
  return html`<span className="kp-mem-clip kp-mem-id" title=${props.digest}>${digestHead(props.digest)}</span>`
}

/** How long ago a fact was seen. The decoder reports a time it did not get as 0. */
export function FactSeen(props: { readonly seenAt: number; readonly firstSeenAt?: number }) {
  const time = memoryInstant(props.seenAt)
  if (time === null) return html`<span className="dtable-absent">없음</span>`
  const seen = formatDateTimeKo(time)
  const first = memoryInstant(props.firstSeenAt)
  const title = first !== null && first !== time
    ? `마지막 ${seen} · 처음 ${formatDateTimeKo(first)}`
    : seen
  return html`<span className="kp-mem-clip" title=${title}>${formatTimeAgo(time)}</span>`
}

/**
 * A claim, cut after its first lines. The button to open it is there only when
 * lines are cut, which is read from the drawn box: how many lines a claim
 * takes depends on the width of its column.
 */
export function FactClaim(props: {
  readonly open: boolean
  readonly onToggle: () => void
  readonly children: ReactNode
}) {
  const box = useRef<HTMLDivElement>(null)
  const boxId = useId()
  const [cut, setCut] = useState(false)

  useLayoutEffect(() => {
    const element = box.current
    if (!element) return undefined
    const read = () => setCut(element.scrollHeight > element.clientHeight + 1)
    read()
    if (typeof ResizeObserver === 'undefined') return undefined
    const observer = new ResizeObserver(read)
    observer.observe(element)
    return () => observer.disconnect()
  }, [props.open])

  return html`
    <div className="kp-mem-claim" data-open=${props.open ? 'true' : undefined}>
      <div ref=${box} id=${boxId} className="kp-mem-claim-text">${props.children}</div>
      ${(cut || props.open) && html`
        <button
          type="button"
          className="kp-mem-claim-toggle"
          aria-expanded=${props.open}
          aria-controls=${boxId}
          onClick=${props.onToggle}
        >
          ${props.open ? '접기' : '더 보기'}
        </button>
      `}
    </div>
  `
}

/** `set` with `key` added, or removed when it was there. */
export function withToggled(set: ReadonlySet<string>, key: string): ReadonlySet<string> {
  const next = new Set(set)
  if (!next.delete(key)) next.add(key)
  return next
}

/** Compact basis, merge/revision provenance, and graph focus cell for an ordinary fact. */
export function FactLineageCell(props: {
  readonly fact: RichOrdinaryMemoryFact
  readonly onFocusGraph: (memoryId: string) => void
}) {
  const { fact } = props
  let basisBadge: string
  let basisTone: 'ok' | 'info' | 'warn'
  switch (fact.basis.kind) {
    case 'observed':
      basisBadge = '관측'
      basisTone = 'ok'
      break
    case 'observed_board':
      basisBadge = 'Board'
      basisTone = 'ok'
      break
    case 'derived':
      basisBadge = `유도(${fact.basis.derivations.length})`
      basisTone = 'info'
      break
    case 'personal':
      basisBadge = '개인'
      basisTone = 'info'
      break
    case 'unknown':
      basisBadge = '미확인'
      basisTone = 'warn'
      break
  }

  return html`
    <div className="kp-pill-row">
      <span className="kp-pill" data-tone=${basisTone}>${basisBadge}</span>
      ${fact.merged_from.length > 0 && html`
        <span className="kp-pill" data-tone="warn" title=${`병합 원본 ${fact.merged_from.length}건`}>
          ⊕${fact.merged_from.length}
        </span>
      `}
      ${fact.revised_from.length > 0 && html`
        <span className="kp-pill" data-tone="info" title=${`수정 계승 ${fact.revised_from.length}건`}>
          ~${fact.revised_from.length}
        </span>
      `}
      ${fact.retrieved_count > 0 && html`
        <span className="kp-roster-sub mono">${fact.retrieved_count}x</span>
      `}
      <button
        type="button"
        className="btn-ghost btn-compact"
        onClick=${() => props.onFocusGraph(fact.memory_id)}
      >
        그래프
      </button>
    </div>
  `
}
