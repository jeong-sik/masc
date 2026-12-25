/**
 * What the World memory tab draws of a period's changes: the two totals, the flow over time and the changes to the
 * memories one by one.
 */

import { useMemo } from 'react'
import { graphql, useFragment } from 'react-relay'
import type uPlot from 'uplot'
import type {
  WorldMemoryDiffChanges_diff$data,
  WorldMemoryDiffChanges_diff$key,
} from '../../__generated__/WorldMemoryDiffChanges_diff.graphql'
import type {
  WorldMemoryDiffFlow_diff$data,
  WorldMemoryDiffFlow_diff$key,
} from '../../__generated__/WorldMemoryDiffFlow_diff.graphql'
import type {
  WorldMemoryDiffTotals_diff$data,
  WorldMemoryDiffTotals_diff$key,
} from '../../__generated__/WorldMemoryDiffTotals_diff.graphql'
import { KeeperBadge } from '../../components/keeper-badge'
import { UPlotChart, formatBrushRangeLabel, type UPlotBrushRange, type UPlotSeriesSpec } from '../../components/primitives/uplot-chart'
import {
  SECONDS_PER_DAY, SECONDS_PER_HOUR, SECONDS_PER_MINUTE, formatDateTimeKo, unixSecondsToDate,
} from '../../lib/format-time'
import { html } from '../../lib/html'
import type { WorldMemoryHistoryStatus } from './world-memory-diff-reads'

const totalsFragment = graphql`
  fragment WorldMemoryDiffTotals_diff on WorldMemoryDiff {
    changes {
      __typename
      ... on WorldMemoryDiffClaimChange {
        kind
      }
    }
    retrievalHeat {
      hot
      warm
      cold
      neverRetrieved
    }
  }
`

const flowFragment = graphql`
  fragment WorldMemoryDiffFlow_diff on WorldMemoryDiff {
    range {
      endTotal
    }
    changes {
      __typename
      ... on WorldMemoryDiffClaimChange {
        recordedAt
        kind
      }
      ... on WorldMemoryDiffAddedEdge {
        recordedAt
      }
      ... on WorldMemoryDiffUpdatedIndex {
        recordedAt
      }
    }
  }
`

const changesFragment = graphql`
  fragment WorldMemoryDiffChanges_diff on WorldMemoryDiff {
    changes {
      __typename
      ... on WorldMemoryDiffClaimChange {
        seq
        recordedAt
        kind
        claimId
        actor
        summary
        claim
        previousClaim
      }
      ... on WorldMemoryDiffAddedEdge {
        recordedAt
      }
      ... on WorldMemoryDiffUpdatedIndex {
        recordedAt
      }
    }
  }
`

const CLAIM_CHANGE_KINDS = ['ADDED', 'UPDATED', 'RETRACTED'] as const
export type ClaimChangeKind = typeof CLAIM_CHANGE_KINDS[number]
const KIND_LABELS: Record<ClaimChangeKind, string> = { ADDED: '추가', UPDATED: '수정', RETRACTED: '철회' }

function countOf(diff: WorldMemoryDiffTotals_diff$data | WorldMemoryDiffChanges_diff$data, kind: ClaimChangeKind): number {
  let count = 0
  for (const change of diff.changes) if (change.__typename === 'WorldMemoryDiffClaimChange' && change.kind === kind) count += 1
  return count
}

const NO_ANSWER = {
  loading: '불러오는 중…', failed: '오류', unavailable: '없음',
} satisfies Record<Exclude<WorldMemoryHistoryStatus, 'ready'>, string>

export function WorldMemoryDiffTotals(props: {
  readonly diff: WorldMemoryDiffTotals_diff$key | null
  readonly period: string
  readonly status: WorldMemoryHistoryStatus
}) {
  const diff = useFragment(totalsFragment, props.diff)
  const total = (text: (answer: WorldMemoryDiffTotals_diff$data) => string) =>
    diff ? text(diff) : props.status === 'ready' ? null : NO_ANSWER[props.status]
  return html`
    <div className="ov-kpi">
      <div className="ov-kpi-k">바뀐 기억 · ${props.period}</div>
      <div className="ov-kpi-v kn-kpi-compact">
        ${total((answer) => `+${countOf(answer, 'ADDED')} / ~${countOf(answer, 'UPDATED')} / -${countOf(answer, 'RETRACTED')}`)}
      </div>
    </div>
    <div className="ov-kpi">
      <div className="ov-kpi-k">꺼내 쓴 정도 (최근·자주/가끔/뜸하게/안 씀)</div>
      <div className="ov-kpi-v kn-kpi-compact">
        ${total(({ retrievalHeat }) => retrievalHeat
          ? `${retrievalHeat.hot}/${retrievalHeat.warm}/${retrievalHeat.cold}/${retrievalHeat.neverRetrieved}`
          : '기록을 다 읽지 못함')}
      </div>
    </div>
  `
}

type LoggedChange = (WorldMemoryDiffFlow_diff$data | WorldMemoryDiffChanges_diff$data)['changes'][number]

function recordedAtOf(change: LoggedChange): number | null {
  switch (change.__typename) {
    case 'WorldMemoryDiffClaimChange':
    case 'WorldMemoryDiffAddedEdge':
    case 'WorldMemoryDiffUpdatedIndex':
      return change.recordedAt ?? null
    default: {
      const unnamed: '%other' = change.__typename
      void unnamed
      return null
    }
  }
}

/** How wide a bar of the flow is: it follows how far apart the first and the last change are. */
function barSeconds(changes: readonly LoggedChange[]): number {
  let first = Infinity
  let last = -Infinity
  for (const change of changes) {
    const at = recordedAtOf(change)
    if (at === null) continue
    first = Math.min(first, at)
    last = Math.max(last, at)
  }
  const span = last - first
  if (span > 3 * SECONDS_PER_DAY) return 6 * SECONDS_PER_HOUR
  return span >= 2 * SECONDS_PER_HOUR ? SECONDS_PER_HOUR : SECONDS_PER_MINUTE
}

/** Where the bar of a change starts, in Unix seconds. */
function barStart(change: LoggedChange, seconds: number): number | null {
  const at = recordedAtOf(change)
  return at === null ? null : Math.floor(at / seconds) * seconds
}

const ADDED_SERIES: UPlotSeriesSpec = { label: '추가 ▲', colorToken: '--ok-fg', width: 1.75, fillAlpha: 0.14 }
const RETRACTED_SERIES: UPlotSeriesSpec = { label: '철회 ▼', colorToken: '--err-fg', width: 1.75, fillAlpha: 0.12 }
const FLOW_SERIES = [ADDED_SERIES, RETRACTED_SERIES]
const FLOW_AND_TOTAL_SERIES = [...FLOW_SERIES, { label: '전체', colorToken: '--info-fg', width: 2.0 }]

function flowOf({ range, changes }: WorldMemoryDiffFlow_diff$data): uPlot.AlignedData {
  const seconds = barSeconds(changes)
  const byStart = new Map<number, { added: number; retracted: number }>()
  for (const change of changes) {
    const start = barStart(change, seconds)
    if (start === null) continue
    const bar = byStart.get(start) ?? { added: 0, retracted: 0 }
    if (change.__typename === 'WorldMemoryDiffClaimChange') {
      if (change.kind === 'ADDED') bar.added += 1
      if (change.kind === 'RETRACTED') bar.retracted += 1
    }
    byStart.set(start, bar)
  }
  const bars = [...byStart].sort(([left], [right]) => left - right)
  const flow: uPlot.AlignedData = [
    bars.map(([start]) => start),
    bars.map(([, bar]) => bar.added),
    bars.map(([, bar]) => 0 - bar.retracted),
  ]
  if (range.endTotal == null) return flow
  // The server counts the end of the period only when it can undo every change in it, down to the period's start.
  let total = bars.reduce((count, [, bar]) => count - bar.added + bar.retracted, range.endTotal)
  const totals: number[] = []
  for (const [, bar] of bars) {
    total += bar.added - bar.retracted
    totals.push(total)
  }
  return [...flow, totals]
}

export function WorldMemoryDiffFlow(props: {
  readonly diff: WorldMemoryDiffFlow_diff$key
  readonly period: string
  readonly brushRange: UPlotBrushRange | null
  readonly onBrushRange: (range: UPlotBrushRange | null) => void
}) {
  const diff = useFragment(flowFragment, props.diff)
  const flow = useMemo(() => flowOf(diff), [diff])
  const hasTotal = diff.range.endTotal != null
  return html`<${UPlotChart}
    id="world-memory-flow"
    title=${`기억이 늘고 준 흐름 · ${props.period}`}
    subtitle=${!hasTotal && flow[0].length > 0 && '구간 끝 수량을 확인할 수 없어 증감만 표시합니다.'}
    data=${flow}
    series=${hasTotal ? FLOW_AND_TOTAL_SERIES : FLOW_SERIES}
    height=${210}
    brushRange=${props.brushRange}
    onBrushRange=${props.onBrushRange}
    brushHint="드래그 범위 필터 · 핀치 확대 · 좌우 스와이프"
    emptyLabel="선택한 기간 내 메모리 변동 틱이 없습니다."
  />`
}

export function WorldMemoryDiffChanges(props: {
  readonly diff: WorldMemoryDiffChanges_diff$key | null
  readonly period: string
  readonly kind: ClaimChangeKind
  readonly onKind: (kind: ClaimChangeKind) => void
  readonly brushRange: UPlotBrushRange | null
  readonly onClearBrush: () => void
}) {
  const { kind, brushRange } = props
  const diff = useFragment(changesFragment, props.diff)
  const selection = useMemo(() => {
    if (!diff) return null
    const seconds = barSeconds(diff.changes)
    let undated = 0
    const entries = diff.changes.flatMap((change) => {
      if (change.__typename !== 'WorldMemoryDiffClaimChange' || change.kind !== kind) return []
      const start = barStart(change, seconds)
      // Only a change with a bar can be outside the selected bars.
      if (start === null) undated++
      else if (brushRange && (start < brushRange.fromSec || start > brushRange.toSec)) return []
      return [change]
    })
    return { entries, undated, dated: entries.length - undated }
  }, [diff, kind, brushRange])
  return html`
    <section className="kn-section" aria-label="시간별 기억 변화">
      <div className="kn-toolbar">
        <div className="kn-chips" role="group" aria-label="변경 유형">
          ${CLAIM_CHANGE_KINDS.map((value) => html`
            <button type="button" key=${value} className="btn-ghost btn-sm" aria-pressed=${kind === value} onClick=${() => props.onKind(value)}>
              ${KIND_LABELS[value]} <span className="kn-count">${diff ? countOf(diff, value) : '—'}</span>
            </button>
          `)}
        </div>
      </div>
      ${brushRange && selection && html`
        <div className="mg-brush-banner" role="status">
          <span>
            <strong className="mono">${formatBrushRangeLabel(brushRange)}</strong>
            ${' '}선택 구간 ${selection.dated}건${selection.undated > 0 && ` · 시각 미상 ${selection.undated}건`}
          </span>
          <button type="button" className="mg-zoom-btn" onClick=${props.onClearBrush}>필터 해제</button>
        </div>
      `}
      ${selection?.entries.length === 0 && html`<span className="dtable-absent">${props.period} 동안 ${KIND_LABELS[kind]}된 항목이 없습니다.</span>`}
      ${selection?.entries.map((change) => {
        const before = kind === 'RETRACTED' ? change.previousClaim ?? change.claim : change.previousClaim
        return html`
          <details key=${change.seq} className="ap-disclosure" data-testid="memory-diff-entry">
            <summary className="ap-disclosure-trigger">
              <span className="kn-diff-summary-text">${change.summary} · ${change.claim}</span>
              <span className="kn-chips">
                <${KeeperBadge} id=${change.actor} />
                <span className="mono kn-sub-id">#${change.seq}</span>
                <span className="mono kn-sub-id">변경 전/후</span>
              </span>
            </summary>
            <div className="ap-disclosure-body mg-diff-card">
              <div className="mg-diff-head">
                <span className="mono">${change.claimId}</span>
                ${change.recordedAt == null ? html`<span className="mono">시각 미상</span>` : html`
                  <time className="mono" dateTime=${unixSecondsToDate(change.recordedAt).toISOString()}>${formatDateTimeKo(change.recordedAt)}</time>
                `}
              </div>
              <div className="mg-diff-grid">
                ${before != null && html`
                  <div className="mg-diff-pane mg-diff-pane--before">
                    <span className="mg-diff-label">변경 전</span>
                    <p className="mg-diff-text">${before}</p>
                  </div>
                `}
                ${kind !== 'RETRACTED' && html`
                  <div className="mg-diff-pane mg-diff-pane--after">
                    <span className="mg-diff-label">변경 후</span>
                    <p className="mg-diff-text">${change.claim}</p>
                  </div>
                `}
              </div>
            </div>
          </details>
        `
      })}
    </section>
  `
}
