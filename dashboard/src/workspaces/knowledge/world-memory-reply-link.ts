import { html } from '../../lib/html'
import { type RefObject, useEffect, useRef, useState } from 'react'
import { apiGetV2 } from '../../core/transport'
import type { WorldMemoryReplyLink } from '../../routes/world-memory-link'
import { buildWorldMemoryChronology, type WorldMemoryChronicleEvent } from './world-memory-chronology-model'
import { decodeWorldDiff, type WorldClaimRow, type WorldDiffViewModel } from './types'
import { isRecord } from '../../lib/type-guards'

function findLinkedChange(diff: WorldDiffViewModel | null, claims: readonly WorldClaimRow[], link: WorldMemoryReplyLink): WorldMemoryChronicleEvent | null {
  if (diff?.sourceKind !== 'world_memory_db' || !link.version) return null
  const { revision, seq } = link.version
  const matches = (items: readonly unknown[], field: 'payload' | 'after') => items.filter((row) => {
    if (!isRecord(row) || row.seq !== seq || row.fact_id !== link.claimId || row.claim_id !== link.claimId) return false
    const event = row[field]
    if (!isRecord(event) || event.seq !== seq || event.target_id !== link.claimId || !isRecord(event.evidence)
      || event.evidence.kind !== 'fact' || !isRecord(event.evidence.current)) return false
    const version = event.evidence.current
    return version.revision === revision && typeof version.claim === 'string' && version.claim.trim() !== ''
      && version.claim === row.claim_text
      && (version.lifecycle === 'working' || version.lifecycle === 'consolidated' || version.lifecycle === 'canonical')
  })
  const added = matches(diff.added, 'payload')
  const updated = matches(diff.updated, 'after')
  if (added.length + updated.length !== 1) return null
  const [event] = buildWorldMemoryChronology({ ...diff, added, updated, retracted: [], revisions: [] }, claims).events
  return event && event.timestampSec !== null ? event : null
}

export function WorldMemoryLinkContext({
  link, claim, railRef, showCurrentText, diff, claims, isWorldCurrent,
  onOpenClaim, onOpenReplacement, onStartChange, onOpenChange, onClose,
}: {
  readonly link: WorldMemoryReplyLink
  readonly claim: WorldClaimRow | undefined
  readonly railRef: RefObject<HTMLElement>
  readonly showCurrentText: boolean
  readonly diff: WorldDiffViewModel | null
  readonly claims: readonly WorldClaimRow[]
  readonly isWorldCurrent: () => boolean
  readonly onOpenClaim: () => void
  readonly onOpenReplacement?: () => void
  readonly onStartChange: () => void
  readonly onOpenChange: (event: WorldMemoryChronicleEvent) => void
  readonly onClose: () => void
}) {
  const [read, setRead] = useState<'idle' | 'loading' | 'missing' | 'failed' | 'retry'>('idle')
  const inFlight = useRef<AbortController | null>(null)
  useEffect(() => () => inFlight.current?.abort(), [])
  const openClaim = () => {
    inFlight.current?.abort()
    inFlight.current = null
    setRead('idle')
    onOpenClaim()
  }
  const openChange = async () => {
    if (!link.version || inFlight.current) return
    if (!isWorldCurrent()) {
      setRead('retry')
      return
    }
    onStartChange()
    const inWindow = read === 'retry' ? null : findLinkedChange(diff, claims, link)
    if (inWindow) {
      setRead('idle')
      onOpenChange(inWindow)
      return
    }
    const abort = new AbortController()
    inFlight.current = abort
    setRead('loading')
    const revision = String(link.version.seq)
    const query = new URLSearchParams({ scope: 'world', from_rev: revision, to_rev: revision })
    const result = await apiGetV2(`/api/v1/memory/diff?${query}`, {
      signal: abort.signal,
      decode: (raw) => {
        const decoded = decodeWorldDiff(raw)
        if (!decoded.ok) throw new Error(decoded.error)
        return findLinkedChange(decoded.value, claims, link)
      },
    })
    if (abort.signal.aborted) return
    inFlight.current = null
    if (!isWorldCurrent()) {
      setRead('retry')
      return
    }
    if (!result.ok || !result.value) {
      setRead(result.ok ? 'missing' : 'failed')
      return
    }
    setRead('idle')
    onOpenChange(result.value)
  }

  return html`
    <section className="wm-reply-link" ref=${railRef} tabIndex="-1" aria-label="연결된 공유 기억">
      <div className="wm-reply-link-content">
        <h4>답변에 쓰인 기억</h4>
        <p className="wm-reply-link-versions">
          ${link.version && html`<span className="wm-reply-link-version wm-reply-link-version--reply">링크 버전 ${link.version.revision}</span>`}
          ${claim && html`<span className="wm-reply-link-version">현재 지도${claim.revision === null ? '' : ` · 버전 ${claim.revision}`}</span>`}
        </p>
        ${claim && showCurrentText && html`<p className="wm-reply-link-origin"><span>현재 원문</span> <strong>${claim.claim}</strong></p>`}
        ${!claim && !onOpenReplacement && html`<p role="status" data-testid="world-memory-link-unavailable">현재 공개 지도에서 이 기억을 확인할 수 없습니다.</p>`}
        ${read === 'missing' && html`<p role="status">공개 변경 기록에서 이 버전을 확인할 수 없습니다.</p>`}
        ${read === 'failed' && html`<p role="status">이 버전의 변경 기록을 불러오지 못했습니다.</p>`}
        ${read === 'retry' && html`<p role="status">지도가 갱신되었습니다. 연결된 변경을 다시 조회할 수 있습니다.</p>`}
      </div>
      <div className="wm-reply-link-actions">
        ${claim && html`<button type="button" className="btn-ghost" onClick=${openClaim}>현재 지도 열기</button>`}
        ${onOpenReplacement && html`<button type="button" className="btn-ghost" onClick=${() => {
          inFlight.current?.abort()
          inFlight.current = null
          setRead('idle')
          onOpenReplacement()
        }}>최근 대체 관계 보기</button>`}
        ${link.version && html`<button type="button" className="btn-ghost" disabled=${read === 'loading'} onClick=${openChange}>
          ${read === 'loading' ? '변경 기록을 불러오는 중…' : read === 'retry' ? '연결된 변경 다시 조회' : '연결된 변경 열기'}
        </button>`}
        <button type="button" className="wm-reply-link-dismiss" aria-label="연결된 공유 기억 닫기" onClick=${() => {
          inFlight.current?.abort()
          onClose()
        }}>×</button>
      </div>
    </section>
  `
}
