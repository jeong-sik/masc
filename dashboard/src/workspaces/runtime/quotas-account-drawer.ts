/**
 * The drawer of one account on 「한도」: its badge, what it has left in
 * each window, when it was last spent, its history, the runtimes, lanes and
 * Keepers that use it, and where its credential lives (never the credential).
 */

import { html } from '../../lib/html'
import {
  apiUnreportedBadgeLabel,
  apiUnreportedDescription,
  formatDurationKo,
  utilizationToPct,
  type EnrichedQuotaScope,
  type ScopeHistorySummary,
  type WindowBurnAnalysis,
} from './quota-scope-view'
import {
  formatCreditBalance,
  formatResetCountdown,
  formatUsd,
  isWindowResetElapsed,
  RESET_WITHOUT_OBSERVATION,
  resolveRuntimeMediaCapabilities,
  type ProviderUsageHistoryPoint,
  type ProviderUsageScope,
  type ProviderUsageWindow,
  type WorkspaceInspectPayload,
} from './types'
import { KeeperBadge } from '../../components/keeper-badge'
import { latestFailureAt, latestSuccessAt, NO_RUNTIME_LABEL, standingSentence, standingShortLabel } from './standing-view'
import {
  contextWindowLabel,
  credentialStateLabel,
  failedAttemptReasonLabel,
  runtimeIdentityParts,
  shouldHighlightCredentialState,
  standingTone,
} from './runtime-info-format'
import { windowLabels } from './quotas-overview-model'
import { formatPastClock, formatPastInstant, formatQuotaClock, formatQuotaInstant } from './quotas-freshness'
import './runtime-info-clarity.css'

/** What one window row of the drawer says of its value and its reset. A
 *  window whose reset passed with no report since says so instead of the
 *  value it held before the reset (RFC quotas D5-3). */
export function drawerWindowText(
  window: ProviderUsageWindow | undefined,
  burn: WindowBurnAnalysis,
  nowUnix: number,
): { readonly value: string; readonly reset: string; readonly resetElapsed: boolean } {
  if (window !== undefined && window.resets_at !== null && isWindowResetElapsed(window, nowUnix)) {
    return {
      value: RESET_WITHOUT_OBSERVATION,
      reset: ` · 리셋 ${formatPastInstant(window.resets_at, nowUnix)}`,
      resetElapsed: true,
    }
  }
  const u = window?.utilization
  const value = u?.unit === 'credit_balance'
    ? formatCreditBalance(u.remaining, u.total, u.currency)
    : u?.unit === 'credit_unlimited'
      ? '무제한 크레딧'
      : u?.unit === 'credit_overage'
        ? (u.in_use ? '추가 크레딧 사용 중' : '추가 크레딧 대기')
        : u?.unit === 'usd'
          ? (u.limit !== null ? `${formatUsd(u.value)} / ${formatUsd(u.limit)}` : `${formatUsd(u.value)} 사용`)
          : (burn.utilizationPct !== null ? `${burn.utilizationPct.toFixed(1)}%` : '미보고')
  const reset = burn.resetsAtSec !== null ? ` · 리셋 ${formatResetCountdown(burn.resetsAtSec, nowUnix)}` : ''
  return { value, reset, resetElapsed: false }
}

function scopeBadgeSpec(item: EnrichedQuotaScope): {
  readonly label: string
  readonly style: { readonly background: string; readonly border: string; readonly color: string }
} {
  if (item.usability.kind === 'held_back') {
    const held = item.usability.standing
    // A missing key or program is the operator's to add, and a deferral ends on
    // its own: neither is a failure.
    const style = held.cause === 'key_missing' || held.cause === 'program_missing'
      ? { background: 'var(--idle-soft)', border: '1px solid var(--idle-border)', color: 'var(--fg-3)' }
      : held.state === 'deferred'
        ? { background: 'var(--warn-soft)', border: '1px solid var(--warn-border)', color: 'var(--warn-fg)' }
        : { background: 'var(--err-soft)', border: '1px solid var(--err-border)', color: 'var(--err-fg)' }
    return { label: standingShortLabel(held), style }
  }
  if (item.usability.kind === 'no_runtime') {
    return {
      label: NO_RUNTIME_LABEL,
      style: { background: 'var(--idle-soft)', border: '1px solid var(--idle-border)', color: 'var(--fg-3)' },
    }
  }
  switch (item.classification.kind) {
    case 'amount':
      return {
        label: item.classification.badge,
        style: { background: 'var(--info-soft)', border: '1px solid var(--info-border)', color: 'var(--info-fg)' },
      }
    case 'overage':
      return {
        label: item.classification.badge,
        style: { background: 'var(--brass-soft)', border: '1px solid var(--brass-border)', color: 'var(--brass-1)' },
      }
    case 'subscription_zero':
      return {
        label: item.classification.badge,
        style: item.maxPct !== null && item.maxPct >= 90
          ? { background: 'var(--warn-soft)', border: '1px solid var(--warn-border)', color: 'var(--warn-fg)' }
          : { background: 'var(--ok-soft)', border: '1px solid var(--ok-border)', color: 'var(--ok-fg)' },
      }
    case 'exhausted_zero':
      return {
        label: item.classification.badge,
        style: { background: 'var(--err-soft)', border: '1px solid var(--err-border)', color: 'var(--err-fg)' },
      }
    case 'spend':
      return {
        label: item.classification.badge,
        style: { background: 'var(--chip-bg)', border: '1px solid var(--line-quiet)', color: 'var(--fg-2)' },
      }
    case 'unreported':
      if (item.apiUnreportedKind !== null) {
        return {
          label: apiUnreportedBadgeLabel(item.apiUnreportedKind),
          style: item.apiUnreportedKind === 'local_runtime'
            ? { background: 'var(--ok-soft)', border: '1px solid var(--ok-border)', color: 'var(--ok-fg)' }
            : { background: 'var(--chip-bg)', border: '1px solid var(--line-quiet)', color: 'var(--fg-2)' },
        }
      }
      return {
        label: item.classification.badge,
        style: { background: 'var(--idle-soft)', border: '1px solid var(--idle-border)', color: 'var(--fg-3)' },
      }
  }
}

function historyPointValueLabel(pt: ProviderUsageHistoryPoint): string {
  const u = pt.utilization
  switch (u.unit) {
    case 'fraction':
      return `${Math.min(100, Math.max(0, u.value * 100)).toFixed(1)}%`
    case 'percent':
      return `${Math.min(100, Math.max(0, u.value)).toFixed(0)}%`
    case 'usd':
      return u.limit !== null ? `${formatUsd(u.value)} / ${formatUsd(u.limit)}` : formatUsd(u.value)
    case 'credit_balance':
      return formatCreditBalance(u.remaining, u.total, u.currency)
    case 'credit_unlimited':
      return '무제한 크레딧'
    case 'credit_overage':
      return u.in_use ? '추가 크레딧 사용 중' : '추가 크레딧 대기'
  }
}

export interface AccountHistoryRead {
  readonly history: ScopeHistorySummary | null
  /** Why the history is missing or short of what was reported. */
  readonly note: string | null
}

export interface AccountDrawerContext {
  readonly nowUnix: number
  readonly canManageProviders: boolean
  /** The account's past use as it is known now; the drawer asks again whenever the read behind it changes. */
  readonly readHistory: (scope: ProviderUsageScope) => AccountHistoryRead
  /** Where this session manages the credentials of an account. */
  readonly credentialsHref: (scope: ProviderUsageScope) => string
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
  readonly onNavigate: (path: string) => void
}

function AccountHistory({ scope, read, nowUnix }: {
  readonly scope: ProviderUsageScope
  readonly read: AccountDrawerContext['readHistory']
  readonly nowUnix: number
}) {
  const { history, note } = read(scope)
  return html`
    <section className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
      <h4 style=${{ margin: 0, fontSize: 'var(--fs-13)', color: 'var(--fg-1)' }}>
        지난 사용량${history ? ` (${history.days}일)` : ''}
      </h4>
      ${note !== null && html`<div className="dtable-absent" role="status">${note}</div>`}
      ${history !== null && (history.points.length === 0
        ? html`<div className="dtable-absent">이 동안 이 계정이 알려 준 사용량이 없습니다.</div>`
        : html`
            <div className="mono tnum" style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)', display: 'flex', gap: 'var(--sp-3)', flexWrap: 'wrap' }}>
              <span>관측 일수 ${history.observedDays}일</span>
              <span style=${{ color: history.exhaustedDays > 0 ? 'var(--err-fg)' : 'var(--ok-fg)', fontWeight: 600 }}>
                소진 일수 ${history.exhaustedDays}일
              </span>
              ${history.peakPct !== null && html`<span>최고 사용률 ${history.peakPct.toFixed(1)}%</span>`}
            </div>
            <div style=${{ overflowX: 'auto' }}>
              <table className="dtable" style=${{ width: '100%', fontSize: 'var(--fs-11)' }}>
                <thead>
                  <tr>
                    <th>관측 시각</th>
                    <th>창</th>
                    <th>사용량</th>
                    <th>리셋</th>
                  </tr>
                </thead>
                <tbody>
                  ${history.points.slice(0, 14).map((pt, pIdx) => {
                    const ptPct = utilizationToPct(pt.utilization)
                    const labels = windowLabels(pt, history.points)
                    return html`
                      <tr key=${pIdx}>
                        <td className="mono tnum" style=${{ whiteSpace: 'nowrap' }} title=${formatPastInstant(pt.observed_at, nowUnix)}>${formatPastClock(pt.observed_at, nowUnix)}</td>
                        <td className="mono" title=${labels.label}>${labels.displayLabel}</td>
                        <td className="mono tnum" style=${{ color: ptPct !== null && ptPct >= 100 ? 'var(--err-fg)' : 'var(--fg-1)' }}>
                          ${historyPointValueLabel(pt)}
                        </td>
                        <td className="mono tnum" style=${{ whiteSpace: 'nowrap' }} title=${formatQuotaInstant(pt.resets_at, nowUnix)}>${formatQuotaClock(pt.resets_at, nowUnix)}</td>
                      </tr>
                    `
                  })}
                </tbody>
              </table>
            </div>
          `)}
    </section>
  `
}

export function openAccountDrawer(item: EnrichedQuotaScope, ctx: AccountDrawerContext): void {
  const { nowUnix, canManageProviders } = ctx
  const { scope, classification, windowBurns, impact, scopeRuntimes } = item
  const badge = scopeBadgeSpec(item)
  const pid = item.primaryProviderId
  // The account's standing as the server gave it. An account no runtime uses
  // has none.
  const accountStanding = scope.standing === null
    ? null
    : standingSentence(
      scope.standing,
      {
        lastSuccessAt: latestSuccessAt(scopeRuntimes),
        failedAt: latestFailureAt(scope.standing.cause, scopeRuntimes),
        accountFactAt: scope.account_fact_noted_at,
      },
      nowUnix,
    )
  const capabilities = scopeRuntimes.map(resolveRuntimeMediaCapabilities)
  const scopeVision = capabilities.some((caps) => caps.visionInput)
  const scopeImageGen = capabilities.some((caps) => caps.imageOutput)

  ctx.onInspect({
    title: `한도 상세 · ${item.displayName}`,
    subtitle: `${item.credentialSourceLabel} · ${badge.label}`,
    kind: 'quota_scope_detail',
    data: {
      scope: scope.scope,
      scope_id: scope.scope_id,
      credential_source: scope.credential_source,
      usability: item.usability,
      classification,
      creditHighlights: item.creditHighlights,
      windowBurns,
      history: ctx.readHistory(scope).history,
      impact,
    },
    render: () => html`
      <div data-testid="quota-scope-detail" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)' }}>
        <section className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
          <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
            <div>
              <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-1)', flexWrap: 'wrap', fontWeight: 600, fontSize: 'var(--fs-14)', color: 'var(--fg-1)' }}>
                <span>${item.displayName}</span>
                ${scopeVision && html`<span className="mono rt-cap-chip" data-testid=${`scope-${pid}-cap-vision`}>이미지 읽기</span>`}
                ${scopeImageGen && html`<span className="mono rt-cap-chip rt-cap-chip--gen" data-testid=${`scope-${pid}-cap-image-gen`}>이미지 만들기</span>`}
              </div>
              <div className="mono" data-testid="quota-detail-credential-source" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>${item.credentialSourceLabel}</div>
            </div>
            <span
              className="mono tnum"
              style=${{
                ...badge.style,
                padding: 'var(--sp-0) var(--sp-2)',
                borderRadius: 'var(--radius-pill)',
                fontSize: 'var(--fs-11)',
                fontWeight: 600,
              }}
            >
              ${badge.label}
            </span>
          </div>
          ${item.creditBalances.length > 0 && html`
            <div className="mono tnum" style=${{ fontSize: 'var(--fs-12)', color: 'var(--info-fg)', fontWeight: 600 }}>
              잔액: ${item.creditBalances.map((b) => b.label).join(' · ')}
            </div>
          `}
          ${item.creditFlags.length > 0 && html`
            <div className="mono" style=${{ fontSize: 'var(--fs-12)', color: 'var(--ok-fg)', fontWeight: 600 }}>
              ${item.creditFlags.join(' · ')}
            </div>
          `}
          ${item.apiUnreportedKind !== null && html`
            <div style=${{ fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
              ${apiUnreportedDescription(item.apiUnreportedKind)}
            </div>
          `}
          ${item.accountLines.length > 0 && html`
            <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-0)' }}>
              ${item.accountLines.map((line, index) => html`
                <div key=${index} className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>${line}</div>
              `)}
            </div>
          `}
          ${accountStanding !== null && html`
            <div>
              <span
                className="rt-status-label"
                data-tone=${standingTone(scope.standing)}
                data-testid="quota-detail-standing"
              >
                ${accountStanding}
              </span>
            </div>
          `}
          ${canManageProviders && html`
            <div data-testid="quota-detail-actions" style=${{ display: 'flex', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
              <button
                type="button"
                className="btn-ghost"
                onClick=${() => ctx.onNavigate(ctx.credentialsHref(scope))}
              >
                자격 증명 관리
              </button>
            </div>
          `}
          ${scopeRuntimes.length > 0 && html`
            <div
              data-testid="quota-detail-runtimes"
              className="rt-info-grid"
              style=${{ paddingTop: 'var(--sp-2)', borderTop: '1px solid var(--line-quiet)' }}
            >
              <div style=${{ fontSize: 'var(--fs-11)', fontWeight: 600, color: 'var(--fg-2)' }}>모델 상태</div>
              ${scopeRuntimes.map((rt) => {
                const identity = runtimeIdentityParts(rt.id, rt)
                const caps = resolveRuntimeMediaCapabilities(rt)
                const ctxLabel = contextWindowLabel(rt.effective_max_context, rt.max_output_tokens)
                const cred = shouldHighlightCredentialState(rt.credential_state)
                  ? credentialStateLabel(rt.credential_state)
                  : null
                const rtStandingText = standingSentence(
                  rt.standing,
                  {
                    lastSuccessAt: rt.last_success?.at ?? null,
                    failedAt: rt.failed_attempt?.noted_at ?? null,
                    accountFactAt: rt.account_fact_noted_at,
                  },
                  nowUnix,
                )
                return html`
                  <div key=${rt.id} className="rt-info-row">
                    <div className="rt-info-main">
                      <span className="rt-info-title">${identity.primaryModel}</span>
                      <span className="rt-info-sub mono">
                        ${identity.providerLabel !== null ? `${identity.providerLabel} · ${rt.id}` : rt.id}
                      </span>
                      ${(ctxLabel !== null || caps.visionInput || caps.imageOutput || identity.isLocal || cred !== null) && html`
                        <div className="rt-info-chips">
                          ${ctxLabel !== null && html`<span className="rt-meta-chip">${ctxLabel}</span>`}
                          ${caps.visionInput && html`<span className="mono rt-cap-chip">이미지 읽기</span>`}
                          ${caps.imageOutput && html`<span className="mono rt-cap-chip rt-cap-chip--gen">이미지 만들기</span>`}
                          ${identity.isLocal && html`<span className="rt-meta-chip" data-tone="info">로컬</span>`}
                          ${cred !== null && html`<span className="rt-meta-chip" data-tone=${cred.tone}>${cred.label}</span>`}
                        </div>
                      `}
                      ${rt.failed_attempt && html`
                        <span className="rt-info-alert tnum">
                          최근 실패: ${failedAttemptReasonLabel(rt.failed_attempt.failure)} (${formatPastInstant(rt.failed_attempt.noted_at, nowUnix)})
                        </span>
                      `}
                    </div>
                    <div className="rt-info-side">
                      <span className="rt-status-label" data-tone=${standingTone(rt.standing)}>
                        ${rtStandingText}
                      </span>
                    </div>
                  </div>
                `
              })}
            </div>
          `}
        </section>

        <section className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
          <h4 style=${{ margin: 0, fontSize: 'var(--fs-13)', color: 'var(--fg-1)' }}>창별 잔액 · 소진 · 지속 시간 분석</h4>
          ${windowBurns.length === 0
            ? html`<div className="dtable-absent">${item.apiUnreportedKind !== null ? apiUnreportedDescription(item.apiUnreportedKind) : '보고된 한도 기간이 없습니다.'}</div>`
            : html`
                <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
                  ${windowBurns.map((burn, bIdx) => {
                    const rawWindow = scope.windows[bIdx]
                    const u = rawWindow?.utilization
                    const auxTag =
                      burn.role === 'counts_other_use'
                      && (u?.unit === 'fraction' || u?.unit === 'percent')
                        ? ' (보조)'
                        : ''
                    const text = drawerWindowText(rawWindow, burn, nowUnix)
                    const labels = rawWindow === undefined ? null : windowLabels(rawWindow, scope.windows)
                    return html`
                      <div
                        key=${bIdx}
                        style=${{
                          padding: 'var(--sp-2)',
                          borderRadius: 'var(--radius-sm)',
                          background: 'var(--bg-2)',
                          border: `1px solid ${burn.spent ? 'var(--err-border)' : 'var(--line-quiet)'}`,
                          display: 'flex',
                          flexDirection: 'column',
                          gap: 'var(--sp-1)',
                        }}
                      >
                        <div style=${{ display: 'flex', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap', fontSize: 'var(--fs-12)' }}>
                          <span className="mono" style=${{ fontWeight: 600 }} title=${labels?.label}>
                            ${labels?.displayLabel}${auxTag}
                          </span>
                          <span className="mono tnum" style=${{ color: burn.spent ? 'var(--err-fg)' : 'var(--fg-2)', fontWeight: 600 }}>
                            ${text.value}${text.reset}
                          </span>
                        </div>
                        ${text.resetElapsed
                          ? null
                          : burn.spent && burn.elapsedSinceStartSec !== null
                            ? html`
                                <div className="mono tnum" style=${{ fontSize: 'var(--fs-12)', color: 'var(--err-fg)', fontWeight: 600 }}>
                                  ⏱ 창 시작 후 ${formatDurationKo(burn.elapsedSinceStartSec)} 시점에 마지막 소진 관측
                                </div>
                              `
                            : burn.elapsedSinceStartSec !== null
                              ? html`
                                  <div className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>
                                    창 경과 ${formatDurationKo(burn.elapsedSinceStartSec)}${burn.projectedTotalSec !== null
                                      ? ` · 현재 페이스 기준 약 ${formatDurationKo(burn.projectedTotalSec)} 지속 예상`
                                      : ''}
                                  </div>
                                `
                              : (u?.unit === 'credit_balance' || u?.unit === 'credit_unlimited' || u?.unit === 'credit_overage')
                                ? null
                                : html`
                                    <div className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                                      창 길이 또는 리셋 시각 미보고 — 소진 경과 계산 불가
                                    </div>
                                  `}
                        <div className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)', display: 'flex', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
                          ${burn.windowStartSec !== null && !text.resetElapsed && html`<span>추정 시작 ${formatPastInstant(burn.windowStartSec, nowUnix)}</span>`}
                          <span>마지막 관측 ${formatPastInstant(burn.observedAtSec, nowUnix)}</span>
                          <span>출처 ${burn.source}</span>
                        </div>
                      </div>
                    `
                  })}
                  <div style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                    ※ 소진 경과는 창 추정 시작 시각(리셋 시각 − 창 길이)부터 마지막 소진 관측 시각 기준입니다.
                  </div>
                </div>
              `}
        </section>

        <${AccountHistory} scope=${scope} read=${ctx.readHistory} nowUnix=${nowUnix} />

        <section className="wka-card" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-2)' }}>
          <h4 style=${{ margin: 0, fontSize: 'var(--fs-13)', color: 'var(--fg-1)' }}>이 계정을 쓰는 모델 · 순서 · Keeper</h4>
          <div className="rt-info-grid">
            <div className="rt-impact-group">
              <span className="rt-impact-label">모델 (${impact.runtimeIds.length})</span>
              <div className="rt-impact-chips">
                ${impact.runtimeIds.length > 0
                  ? impact.runtimeIds.map((runtimeId) => html`<span key=${runtimeId} className="rt-meta-chip">${runtimeId}</span>`)
                  : html`<span className="rt-impact-empty">없음</span>`}
              </div>
            </div>
            <div className="rt-impact-group">
              <span className="rt-impact-label">순서 (${impact.laneIds.length})</span>
              <div className="rt-impact-chips">
                ${impact.laneIds.length > 0
                  ? impact.laneIds.map((laneId) => html`<span key=${laneId} className="rt-meta-chip" data-tone="info">${laneId}</span>`)
                  : html`<span className="rt-impact-empty">없음</span>`}
              </div>
            </div>
            <div className="rt-impact-group">
              <span className="rt-impact-label">Keeper (${impact.keepers.length})</span>
              <div className="rt-impact-chips">
                ${impact.keepers.length > 0
                  ? impact.keepers.map((keeper) => html`<${KeeperBadge} key=${keeper} id=${keeper} name=${keeper} />`)
                  : html`<span className="rt-impact-empty">직접 연결 없음</span>`}
              </div>
            </div>
          </div>
        </section>
      </div>
    `,
  })
}
