import './world-memory-keeper-comparison.css'
import { html } from '../../lib/html'
import { useMemo, useState, type SyntheticEvent } from 'react'
import { KeeperBadge } from '../../components/keeper-badge'
import { labelForWorldEdgeKind, type WorldMemoryEdge } from './memory-graph-model'
import { type WorldClaimRow } from './types'
import { WorldMemoryDirectRequestComparison, type DirectRequestAccess, type DirectRequestPair } from './world-memory-direct-requests'
import { projectWorldMemoryKeeperEvidence, type WorldMemoryKeeperRelation } from './world-memory-keeper-evidence'
import type { WorldMemoryRelationRevisionRef } from './world-memory-chronology-model'
import type { indexWorldMemoryParticipation } from './world-memory-participation'
import { asNonEmptyString } from '../../lib/json-coerce'

interface KeeperComparisonProps {
  readonly claims: readonly WorldClaimRow[]
  readonly edges: readonly WorldMemoryEdge[]
  readonly participation: ReturnType<typeof indexWorldMemoryParticipation>
  readonly visibleClaimIds?: ReadonlySet<string>
  readonly directRequestAccess: DirectRequestAccess
  readonly directRequestRefreshVersion: number
  readonly selectedClaimId: string | null
  readonly state: WorldMemoryKeeperComparisonState
  readonly onChange: (update: (state: WorldMemoryKeeperComparisonState) => WorldMemoryKeeperComparisonState) => void
  readonly onOpenClaim: (claimId: string) => void
  readonly onOpenRelation: (ref: WorldMemoryRelationRevisionRef) => void
}

type KeeperPair = readonly [first: string, second: string]
type EvidenceView = 'shared' | 'relations' | 'direct'

export interface WorldMemoryKeeperComparisonState {
  readonly pair: KeeperPair
  readonly evidenceView: EvidenceView | null
  readonly page: number
}

const PAGE_SIZE = 12

function ClaimCard({ claim, pair, selectedClaimId, onOpenClaim }: {
  readonly claim: WorldClaimRow | undefined
  readonly pair: KeeperPair
  readonly selectedClaimId: string | null
  readonly onOpenClaim: (claimId: string) => void
}) {
  if (!claim) return null
  const provenance = claim.provenance
  const proposals = !provenance ? [] : provenance.kind === 'proposed_by' ? [provenance] : provenance.proposals
  const proposers = new Set(proposals.map((proposal) => asNonEmptyString(proposal.keeperId)))
  const contributors = new Set(claim.supportingKeepers.map(asNonEmptyString))
  return html`
    <button type="button" className="wk-comparison-claim" aria-current=${claim.claimId === selectedClaimId ? 'true' : undefined}
      onClick=${() => onOpenClaim(claim.claimId)}>
      <span className="wk-comparison-claim-category">${claim.category ?? 'fact'}</span>
      <strong>${claim.claim}</strong>
      <span className="wk-comparison-roles">
        ${pair.map((keeper) => {
          const proposed = proposers.has(keeper)
          if (!proposed && !contributors.has(keeper)) return null
          return html`<span key=${keeper} className="wk-comparison-role">
            <${KeeperBadge} id=${keeper} />
            <span>${proposed ? '제안' : '기여'}</span>
          </span>`
        })}
      </span>
      <span className="wk-comparison-open">지도에서 원본 보기 <span aria-hidden="true">↗</span></span>
    </button>
  `
}

function ClaimRelation({ record, claims, pair, selectedClaimId, onOpenClaim, onOpenRelation }: {
  readonly record: WorldMemoryKeeperRelation
  readonly claims: ReadonlyMap<string, WorldClaimRow>
  readonly pair: KeeperPair
  readonly selectedClaimId: string | null
  readonly onOpenClaim: (claimId: string) => void
  readonly onOpenRelation: (ref: WorldMemoryRelationRevisionRef) => void
}) {
  const directed = record.kind === 'directed'
  const leftId = directed ? record.sourceClaimId : record.leftClaimId
  const rightId = directed ? record.resultClaimId : record.rightClaimId
  const kind = directed ? record.relation : 'contradicts'
  const seq = record.createdSeq
  return html`
    <li className=${`wk-comparison-record wk-comparison-record--${kind}`}>
      <div className="wk-comparison-path">
        <${ClaimCard} claim=${claims.get(leftId)} pair=${pair} selectedClaimId=${selectedClaimId} onOpenClaim=${onOpenClaim} />
        <span className="wk-comparison-relation" aria-label=${directed ? `출처에서 결과로 ${labelForWorldEdgeKind(kind)}` : '두 주장 사이의 충돌'}>
          <b aria-hidden="true">${directed ? '→' : '↔'}</b> ${labelForWorldEdgeKind(kind)}
        </span>
        <${ClaimCard} claim=${claims.get(rightId)} pair=${pair} selectedClaimId=${selectedClaimId} onOpenClaim=${onOpenClaim} />
      </div>
      ${record.reason && html`<p className="wk-comparison-reason">${record.reason}</p>`}
      ${seq !== null && Number.isSafeInteger(seq) && seq > 0 && html`
        <button className="wk-comparison-revision" type="button"
          onClick=${() => onOpenRelation({ seq, factId: record.recordedFactId })}>
          관계 기록 r${seq} 보기 <span aria-hidden="true">↗</span>
        </button>
      `}
    </li>
  `
}

export function WorldMemoryKeeperComparison(props: KeeperComparisonProps) {
  const { participation, edges, visibleClaimIds, claims, selectedClaimId, onOpenClaim, onOpenRelation, onChange, state } = props
  const { pair, evidenceView, page } = state
  const [first, second] = pair
  const [directPair, setDirectPair] = useState<DirectRequestPair | null>(null)
  const firstAvailable = participation.byKeeper.has(first) ? first : ''
  const secondAvailable = participation.byKeeper.has(second) ? second : ''
  const claimById = useMemo(() => new Map(claims.map((claim) => [claim.claimId, claim])), [claims])
  const evidence = useMemo(
    () => firstAvailable && secondAvailable && firstAvailable !== secondAvailable
      ? projectWorldMemoryKeeperEvidence(participation, edges, [firstAvailable, secondAvailable], visibleClaimIds)
      : null,
    [edges, firstAvailable, participation, secondAvailable, visibleClaimIds],
  )
  const activeView = evidenceView ?? (evidence?.sharedClaimIds.length ? 'shared' : 'relations')
  const records = activeView === 'shared' ? evidence?.sharedClaimIds.length ?? 0 : evidence?.relations.length ?? 0
  const currentPage = Math.min(page, Math.max(0, Math.ceil(records / PAGE_SIZE) - 1))
  const start = currentPage * PAGE_SIZE
  const end = start + PAGE_SIZE

  const chooseView = (view: EvidenceView) => {
    onChange((current) => ({ ...current, evidenceView: view, page: 0 }))
  }

  const chooseKeeper = (index: number, value: string) => {
    onChange(({ pair: [first, second] }) => ({
      pair: index === 0 ? [value, second] : [first, value],
      evidenceView: null,
      page: 0,
    }))
  }

  return html`
    <section className="wk-comparison" aria-label="두 Keeper 비교">
      <div className="wk-comparison-head">
        <div>
          <h3>두 Keeper 비교</h3>
          <p>${activeView === 'direct' ? '선택한 방향의 요청을 접수 시각순으로 봅니다.' :
            '현재 지도 범위에서 공동 기여와 기록된 기억 관계를 비교합니다.'}</p>
        </div>
        ${activeView !== 'direct' && html`<div className="wk-comparison-pair">
          ${[firstAvailable, secondAvailable].map((value, index) => html`
            <label key=${index}>
              <span>${index === 0 ? '첫 번째 Keeper' : '두 번째 Keeper'}</span>
              <select value=${value} onChange=${(event: SyntheticEvent) => chooseKeeper(index, (event.currentTarget as HTMLSelectElement).value)}>
                <option value="">Keeper 선택</option>
                ${participation.keepers.map(({ id, claimCount }) => html`
                  <option key=${id} value=${id} disabled=${id === (index === 0 ? secondAvailable : firstAvailable)}>
                    ${id} · 전체 ${claimCount.toLocaleString()}건
                  </option>`)}
              </select>
            </label>
          `)}
        </div>`}
      </div>
      <div className="wk-comparison-views" role="group" aria-label="관계 근거 종류">
        <button type="button" className="mg-cat-btn" aria-pressed=${activeView === 'shared'} onClick=${() => chooseView('shared')}>
          공동 기여 ${evidence && html`<strong>${evidence.sharedClaimIds.length.toLocaleString()}</strong>`}
        </button>
        <button type="button" className="mg-cat-btn" aria-pressed=${activeView === 'relations'} onClick=${() => chooseView('relations')}>
          기억 관계 ${evidence && html`<strong>${evidence.relations.length.toLocaleString()}</strong>`}
        </button>
        <button type="button" className="mg-cat-btn" aria-pressed=${activeView === 'direct'} onClick=${() => chooseView('direct')}>직접 요청</button>
      </div>
      ${activeView === 'direct' ? html`
        <${WorldMemoryDirectRequestComparison} pair=${directPair ?? pair} onChange=${setDirectPair}
          access=${props.directRequestAccess} refreshVersion=${props.directRequestRefreshVersion} />
      ` : !evidence ? html`
        <p className="wk-comparison-empty" role="status">${participation.keepers.length < 2
          ? '공유 기억을 비교할 Keeper가 두 명 이상 필요합니다.'
          : '공유 기억을 비교할 Keeper 두 명을 선택하세요.'}</p>
      ` : html`
        ${records === 0 ? html`<p className="wk-comparison-empty" role="status">
          ${activeView === 'shared' ? '이 범위에서 두 Keeper가 함께 기여한 기억이 없습니다.' : '이 범위에서 두 Keeper의 기억 사이에 기록된 관계가 없습니다.'}
        </p>` : html`
          <ul key=${JSON.stringify([firstAvailable, secondAvailable, activeView, currentPage])}
            className="wk-comparison-records" aria-label=${activeView === 'shared' ? '두 Keeper가 함께 기여한 기억' : '두 Keeper의 기억 사이에 기록된 관계'}>
            ${activeView === 'shared'
              ? evidence.sharedClaimIds.slice(start, end).map((claimId) => html`
                  <li key=${claimId} className="wk-comparison-record">
                    <${ClaimCard} claim=${claimById.get(claimId)} pair=${pair}
                      selectedClaimId=${selectedClaimId} onOpenClaim=${onOpenClaim} />
                  </li>`)
              : evidence.relations.slice(start, end).map((record) => html`
                  <${ClaimRelation} key=${record.createdSeq === null ? JSON.stringify(record) : JSON.stringify([record.recordedFactId, record.createdSeq])}
                    record=${record} claims=${claimById} pair=${pair}
                    selectedClaimId=${selectedClaimId} onOpenClaim=${onOpenClaim} onOpenRelation=${onOpenRelation} />`)}
          </ul>
          ${records > PAGE_SIZE && html`
            <div className="wk-comparison-pages" role="group" aria-label="관계 근거 페이지">
              <button type="button" className="mg-zoom-btn" aria-disabled=${currentPage === 0}
              onClick=${() => { if (currentPage > 0) onChange((current) => ({ ...current, page: currentPage - 1 })) }}>이전</button>
              <span aria-live="polite">${start + 1}–${Math.min(end, records)} / ${records.toLocaleString()}</span>
              <button type="button" className="mg-zoom-btn" aria-disabled=${end >= records}
              onClick=${() => { if (end < records) onChange((current) => ({ ...current, page: currentPage + 1 })) }}>다음</button>
            </div>`}
        `}
      `}
    </section>
  `
}
