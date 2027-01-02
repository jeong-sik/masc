/**
 * Lazy-loaded Reliability Scorecard panel for Pulse Overview.
 *
 * Imports `pulse-reliability-scorecard.css` exclusively here so it stays out of
 * boot and initial Pulse bundles.
 *
 * MASC Q5 Honesty:
 * - Strictly separates `officialExternal` and `internalSmoke` (NEVER blends,
 *   sums, or averages across tiers).
 * - Renders `UNAVAILABLE`, missing tiers, and `null` rates (`—`) honestly.
 * - Emphasizes `safetyViolations > 0`.
 * - Discards stale responses across `sessionEpoch` / account switches.
 */

import './pulse-reliability-scorecard.css'
import { useCallback, useEffect, useRef, useState } from 'react'
import {
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
  type AuthSession,
} from '../../core/auth'
import { InlineSpinner } from '../../components/common/inline-spinner'
import { html } from '../../lib/html'
import {
  SCORECARD_MISSING_TIER_MESSAGE,
  SCORECARD_NULL_RATE,
  SCORECARD_UNAVAILABLE_MESSAGE,
  formatScorecardError,
  formatScorecardRate,
  formatScorecardTimestamp,
  hasSafetyViolation,
} from './pulse-reliability-scorecard-model'
import {
  fetchReliabilityScorecardRelay,
  type ReliabilityCohortData,
  type ReliabilityScorecardData,
  type ReliabilityTierData,
} from './pulse-reliability-scorecard-relay'

export interface ReliabilitySafetyObservation {
  readonly officialExternalViolations: number | null
  readonly internalSmokeViolations: number | null
}

export interface PulseReliabilityScorecardProps {
  readonly onSafetyObserved?: (observation: ReliabilitySafetyObservation | null) => void
}

function sessionIdentityKey(session: AuthSession, epoch: number): string {
  if (session.kind === 'signed_in') {
    return `${epoch}:signed_in:${session.accountId}:${session.role}:${session.workspaceId}:${session.reportedWorkspaceId ?? ''}`
  }
  return `${epoch}:${session.kind}`
}

interface ScorecardRecordState {
  readonly sessionKey: string
  readonly data: ReliabilityScorecardData
}

interface ScorecardErrorState {
  readonly sessionKey: string
  readonly message: string
}

function CohortCard({ cohort }: { readonly cohort: ReliabilityCohortData }) {
  return html`
    <li className="prs-cohort-card" data-testid="reliability-cohort-card">
      <div className="prs-cohort-head">
        <span className="prs-cohort-suite" data-testid="reliability-cohort-suite">${cohort.suiteId}</span>
        <span className="prs-chip" data-testid="reliability-cohort-k">k=${cohort.k}</span>
      </div>

      <div className="prs-cohort-meta">
        <span className="prs-chip">harness: ${cohort.harness}</span>
        <span className="prs-chip">arm: ${cohort.arm}</span>
        <span className="prs-chip">profile: ${cohort.profileKind}</span>
        <span className="prs-chip">settings: ${cohort.settingsId}</span>
      </div>

      <div className="prs-rates">
        <div className="prs-rate-cell" data-testid="reliability-cohort-pass-at-1">
          <span className="prs-rate-k">pass@1</span>
          <span className="prs-rate-v">${formatScorecardRate(cohort.passAt1)}</span>
        </div>
        <div className="prs-rate-cell" data-testid="reliability-cohort-pass-at-k">
          <span className="prs-rate-k">pass@${cohort.k}</span>
          <span className="prs-rate-v">${formatScorecardRate(cohort.passAtK)}</span>
        </div>
        <div className="prs-rate-cell" data-testid="reliability-cohort-pass-hat-k">
          <span className="prs-rate-k">pass^${cohort.k}</span>
          <span className="prs-rate-v">${formatScorecardRate(cohort.passHatK)}</span>
        </div>
        <div className="prs-rate-cell" data-testid="reliability-cohort-run-pass-rate">
          <span className="prs-rate-k">실행 통과율</span>
          <span className="prs-rate-v">${formatScorecardRate(cohort.runPassRate)}</span>
        </div>
      </div>

      <div className="prs-cohort-meta">
        <span>에피소드 ${cohort.episodes} (채점 ${cohort.scoredEpisodes} · 미채점 ${cohort.unscoredEpisodes} · 통과 ${cohort.passed})</span>
      </div>

      <div className="prs-revisions" data-testid="reliability-cohort-revisions">
        <span>데이터셋 리비전:</span>
        ${cohort.datasetRevisions.length === 0
          ? html`<span className="prs-chip">${SCORECARD_NULL_RATE}</span>`
          : cohort.datasetRevisions.map((rev) => html`
              <span key=${rev} className="prs-chip">${rev}</span>
            `)}
      </div>
    </li>
  `
}

function ReliabilityTierSection(props: {
  readonly tierKey: 'official-external' | 'internal-smoke'
  readonly title: string
  readonly badgeText: string
  readonly badgeTone: 'info' | 'warn'
  readonly tier: ReliabilityTierData | null
}) {
  const { tierKey, title, badgeText, badgeTone, tier } = props
  const violation = hasSafetyViolation(tier)

  return html`
    <section
      className="prs-tier"
      data-tier=${tierKey}
      data-has-violation=${violation ? 'true' : undefined}
      data-testid=${`reliability-tier-${tierKey}`}
      aria-label=${title}
    >
      <div className="prs-tier-head">
        <h3 className="prs-tier-title">${title}</h3>
        <span className="prs-tier-badge" data-tone=${badgeTone}>${badgeText}</span>
      </div>

      ${tier === null
        ? html`
            <div className="prs-state" role="status" data-testid="reliability-tier-empty">
              ${SCORECARD_MISSING_TIER_MESSAGE}
            </div>
          `
        : html`
            ${violation && html`
              <div className="prs-safety-alert" role="alert" data-testid="reliability-safety-violation-alert">
                안전 위반 ${tier.safetyViolations}건 (측정 ${tier.safetyMeasured}건)
              </div>
            `}

            <div className="prs-metrics">
              <div className="prs-metric" data-testid="reliability-tier-suites">
                <span className="prs-metric-label">스위트</span>
                <span className="prs-metric-value">${tier.suitesCount}</span>
              </div>
              <div className="prs-metric" data-testid="reliability-tier-pass-rate">
                <span className="prs-metric-label">실행 통과율</span>
                <span className="prs-metric-value">${formatScorecardRate(tier.runPassRate)}</span>
                <span className="prs-metric-sub">통과 ${tier.passed} / 채점 ${tier.scoredEpisodes}</span>
              </div>
              <div className="prs-metric" data-testid="reliability-tier-episodes">
                <span className="prs-metric-label">에피소드</span>
                <span className="prs-metric-value">${tier.episodes}</span>
                <span className="prs-metric-sub">채점 ${tier.scoredEpisodes} · 미채점 ${tier.unscoredEpisodes}</span>
              </div>
              <div
                className="prs-metric"
                data-tone=${violation ? 'bad' : undefined}
                data-testid="reliability-tier-safety"
              >
                <span className="prs-metric-label">안전 위반</span>
                <span className="prs-metric-value">${tier.safetyViolations}</span>
                <span className="prs-metric-sub">측정 ${tier.safetyMeasured}건</span>
              </div>
            </div>

            <div className="prs-cohorts">
              <h4 className="prs-cohorts-title">코호트 (${tier.cohorts.length})</h4>
              ${tier.cohorts.length === 0
                ? html`<div className="prs-state" role="status">코호트 기록 없음</div>`
                : html`
                    <ul className="prs-cohort-list">
                      ${tier.cohorts.map((cohort, idx) => html`
                        <${CohortCard}
                          key=${`${cohort.suiteId}:${cohort.harness}:${cohort.arm}:${cohort.settingsId}:${idx}`}
                          cohort=${cohort}
                        />
                      `)}
                    </ul>
                  `}
            </div>
          `}
    </section>
  `
}

export function PulseReliabilityScorecard(props: PulseReliabilityScorecardProps = {}) {
  const { onSafetyObserved } = props
  const session = authSession.value
  const epoch = sessionEpoch.value
  const canRead = canAccessMemberWorkspace(session)
  const sessionKey = sessionIdentityKey(session, epoch)

  const [record, setRecord] = useState<ScorecardRecordState | null>(null)
  const [error, setError] = useState<ScorecardErrorState | null>(null)
  const [loading, setLoading] = useState<boolean>(() => canRead)

  const reqSeqRef = useRef(0)
  const abortRef = useRef<AbortController | null>(null)
  const mountedRef = useRef(true)
  const activeSessionKeyRef = useRef(sessionKey)
  activeSessionKeyRef.current = sessionKey
  const onSafetyObservedRef = useRef(onSafetyObserved)
  onSafetyObservedRef.current = onSafetyObserved

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      reqSeqRef.current += 1
      abortRef.current?.abort()
      abortRef.current = null
    }
  }, [])

  const load = useCallback(async () => {
    abortRef.current?.abort()
    abortRef.current = null

    if (!canRead) {
      reqSeqRef.current += 1
      setRecord(null)
      setError(null)
      setLoading(false)
      return
    }

    const seq = ++reqSeqRef.current
    const startEpoch = currentSessionEpoch()
    const requestSessionKey = sessionKey
    const controller = new AbortController()
    abortRef.current = controller

    setError(null)
    setLoading(true)

    const res = await fetchReliabilityScorecardRelay(controller.signal)

    if (
      !mountedRef.current
      || controller.signal.aborted
      || seq !== reqSeqRef.current
      || !isEpochCurrent(startEpoch)
      || activeSessionKeyRef.current !== requestSessionKey
    ) {
      return
    }

    if (abortRef.current === controller) {
      abortRef.current = null
    }
    setLoading(false)

    if (!res.ok) {
      setRecord(null)
      setError({ sessionKey: requestSessionKey, message: formatScorecardError(res.error) })
      return
    }

    setError(null)
    setRecord({ sessionKey: requestSessionKey, data: res.value })
    if (res.value.status === 'AVAILABLE') {
      onSafetyObservedRef.current?.({
        officialExternalViolations: res.value.officialExternal?.safetyViolations ?? null,
        internalSmokeViolations: res.value.internalSmoke?.safetyViolations ?? null,
      })
    } else {
      onSafetyObservedRef.current?.(null)
    }
  }, [canRead, sessionKey])

  useEffect(() => {
    // Discard stale scorecard state immediately whenever sessionEpoch or account changes.
    setRecord(null)
    setError(null)
    void load()
    return () => {
      reqSeqRef.current += 1
      abortRef.current?.abort()
      abortRef.current = null
    }
  }, [load])

  const activeData = record !== null && record.sessionKey === sessionKey ? record.data : null
  const activeError = error !== null && error.sessionKey === sessionKey ? error.message : null
  const isUnreadPending = loading || (activeData === null && activeError === null)

  if (!canRead) {
    return html`
      <div className="prs-root" data-testid="reliability-scorecard-root">
        <div className="prs-state" data-testid="reliability-scorecard-locked" role="status">
          신뢰성 점수표 조회는 작업 공간 구성원 로그인 세션 전용입니다.
        </div>
      </div>
    `
  }

  return html`
    <div className="prs-root" data-testid="reliability-scorecard-root">
      <div className="prs-head">
        <div className="prs-meta">
          ${activeData && activeData.status === 'AVAILABLE'
            ? html`
                <span data-testid="reliability-scorecard-campaign">
                  캠페인: ${activeData.campaignId ?? SCORECARD_NULL_RATE}
                </span>
                <span data-testid="reliability-scorecard-generated-at">
                  생성 시각: ${formatScorecardTimestamp(activeData.generatedAt)}
                </span>
              `
            : html`<span>최신 벤치마크 신뢰성 보고서</span>`}
        </div>
        <button
          type="button"
          className="btn-ghost btn-compact prs-refresh-btn"
          data-testid="reliability-scorecard-refresh"
          disabled=${isUnreadPending}
          aria-busy=${isUnreadPending}
          onClick=${() => void load()}
        >
          새로고침
        </button>
      </div>

      ${activeData === null && activeError !== null
        ? html`
            <div className="ap-error" role="alert" data-testid="reliability-scorecard-error">
              ${activeError}
            </div>
          `
        : activeData === null
          ? html`
              <div className="prs-state" data-testid="reliability-scorecard-loading" role="status">
                <${InlineSpinner} />
                <span>신뢰성 점수표를 불러오는 중…</span>
              </div>
            `
          : activeData.status === 'UNAVAILABLE'
            ? html`
                <div className="prs-state" role="status" data-testid="reliability-scorecard-unavailable">
                  ${SCORECARD_UNAVAILABLE_MESSAGE}
                </div>
              `
            : html`
                <div className="prs-tiers">
                  <${ReliabilityTierSection}
                    tierKey="official-external"
                    title="공식 외부 벤치마크"
                    badgeText="Official External"
                    badgeTone="info"
                    tier=${activeData.officialExternal}
                  />
                  <${ReliabilityTierSection}
                    tierKey="internal-smoke"
                    title="내부 스모크"
                    badgeText="Internal Smoke"
                    badgeTone="warn"
                    tier=${activeData.internalSmoke}
                  />
                </div>
              `}
    </div>
  `
}
