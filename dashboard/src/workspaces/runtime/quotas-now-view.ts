/**
 * Quotas · 지금: whether Keepers can work now, the runtimes resting, how each
 * runtime last answered, and the requests running now (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free, D1).
 */

import { html } from '../../lib/html'
import { useMemo, useState } from 'react'
import { PopoverMenu, type PopoverMenuItem } from '../../components/primitives'
import {
  causeBadgeStyle,
  formatReleaseSummary,
  groupRestingRuntimes,
  quotaRestCauseMeta,
  soonestReleaseWords,
  type QuotaRestCauseFilter,
  type QuotaRestSortKey,
} from './quota-rest-groups'
import { QuotasNowOverview, type QuotasOverviewProps } from './quotas-overview'
import { RuntimeLivenessPanel } from './runtime-liveness-panel'
import type { RuntimeQuotaRest, RuntimeResolution, SetupAccountEmail } from './types'
import { ROUTE } from '../../routes/paths'

const KNOWN_CAUSE_FILTERS: readonly RuntimeQuotaRest['cause'][] = [
  'payment_refused',
  'provider_quota_refused',
  'usage_read',
]

export interface QuotasNowViewProps {
  readonly overview: QuotasOverviewProps
  readonly runtimes: readonly RuntimeResolution[]
  readonly providerDisplayNames: ReadonlyMap<string, string>
  readonly accountEmails: ReadonlyMap<string, SetupAccountEmail>
  readonly nowUnix: number
  readonly canManageProviders: boolean
  readonly adminLocked: boolean
  /** Where this session manages provider credentials. */
  readonly credentialsHref: string
  readonly onNavigate: (path: string) => void
}

export function QuotasNowView(props: QuotasNowViewProps) {
  const { runtimes, providerDisplayNames, accountEmails, nowUnix, canManageProviders, adminLocked } = props
  const [pausedPanelPref, setPausedPanelPref] = useState<boolean | null>(null)
  const [pausedSortBy, setPausedSortBy] = useState<QuotaRestSortKey>('release')
  const [pausedCauseFilter, setPausedCauseFilter] = useState<QuotaRestCauseFilter>('all')
  const [expandedGroups, setExpandedGroups] = useState<ReadonlySet<string>>(() => new Set())

  const basePausedGrouped = useMemo(
    () => groupRestingRuntimes(runtimes, {
      providerDisplayNames,
      accountEmails,
      sortBy: pausedSortBy,
      causeFilter: 'all',
    }),
    [runtimes, providerDisplayNames, accountEmails, pausedSortBy],
  )

  const effectiveCauseFilter: QuotaRestCauseFilter =
    pausedCauseFilter !== 'all' && (basePausedGrouped.summary.causeCounts[pausedCauseFilter] ?? 0) > 0
      ? pausedCauseFilter
      : 'all'

  const pausedGrouped = useMemo(
    () => (effectiveCauseFilter === 'all'
      ? basePausedGrouped
      : groupRestingRuntimes(runtimes, {
          providerDisplayNames,
          accountEmails,
          sortBy: pausedSortBy,
          causeFilter: effectiveCauseFilter,
        })),
    [basePausedGrouped, effectiveCauseFilter, runtimes, providerDisplayNames, accountEmails, pausedSortBy],
  )

  const togglePausedGroup = (provider: string) => {
    setExpandedGroups((prev) => {
      const next = new Set(prev)
      if (next.has(provider)) next.delete(provider)
      else next.add(provider)
      return next
    })
  }

  const pausedSummary = pausedGrouped.summary
  const pausedGroups = pausedGrouped.groups
  const presentCauses = KNOWN_CAUSE_FILTERS.filter((c) => (pausedSummary.causeCounts[c] ?? 0) > 0)
  const allVisibleExpanded = pausedGroups.length > 0 && pausedGroups.every((g) => expandedGroups.has(g.provider))
  const pausedPanelOpen = pausedPanelPref ?? pausedSummary.hasPaymentRefused
  const globalSoonestRelease = pausedSummary.soonestUntil !== null
    ? formatReleaseSummary(pausedSummary.soonestUntil, pausedSummary.soonestResetStated, nowUnix)
    : null
  const sortLabelMap: Readonly<Record<QuotaRestSortKey, string>> = {
    release: '해제 임박순',
    count: '런타임 많은순',
    name: '이름순',
  }
  const activeFilterSuffix = effectiveCauseFilter !== 'all'
    ? ` · ${quotaRestCauseMeta(effectiveCauseFilter).shortLabel}`
    : pausedSortBy !== 'release'
      ? ` · ${sortLabelMap[pausedSortBy]}`
      : ''
  const pausedControlItems: readonly PopoverMenuItem[] = [
    {
      id: 'sort-release',
      label: '정렬: 해제 임박순',
      active: pausedSortBy === 'release',
      testId: 'paused-sort-release',
      onSelect: () => setPausedSortBy('release'),
    },
    {
      id: 'sort-count',
      label: '정렬: 런타임 많은순',
      active: pausedSortBy === 'count',
      testId: 'paused-sort-count',
      onSelect: () => setPausedSortBy('count'),
    },
    {
      id: 'sort-name',
      label: '정렬: 이름순',
      active: pausedSortBy === 'name',
      testId: 'paused-sort-name',
      onSelect: () => setPausedSortBy('name'),
    },
    ...(presentCauses.length >= 2
      ? [
          {
            id: 'filter-all',
            label: `사유: 전체 (${pausedSummary.restingCount})`,
            active: effectiveCauseFilter === 'all',
            testId: 'paused-filter-all',
            separatorBefore: true,
            onSelect: () => setPausedCauseFilter('all'),
          },
          ...presentCauses.map((cause) => {
            const meta = quotaRestCauseMeta(cause)
            const count = pausedSummary.causeCounts[cause] ?? 0
            return {
              id: `filter-${cause}`,
              label: `사유: ${meta.shortLabel} (${count})`,
              active: effectiveCauseFilter === cause,
              testId: `paused-filter-${cause}`,
              onSelect: () => setPausedCauseFilter(cause),
            }
          }),
        ]
      : []),
    {
      id: 'toggle-expand-all',
      label: allVisibleExpanded ? '모두 접기' : '모두 펼치기',
      testId: 'paused-expand-all-toggle',
      separatorBefore: true,
      onSelect: () => {
        if (allVisibleExpanded) {
          setExpandedGroups(new Set())
        } else {
          setExpandedGroups(new Set(pausedGroups.map((g) => g.provider)))
        }
      },
    },
  ]

  return html`
    <div style=${{ display: 'contents' }} data-testid="quotas-view-now">
      <${QuotasNowOverview} ...${props.overview} />

    ${pausedSummary.restingCount > 0 && html`
      <section
        className="wka-card"
        data-testid="paused-runtimes-panel"
        aria-label="일시 중지 런타임"
        style=${{
          display: 'flex',
          flexDirection: 'column',
          gap: 'var(--sp-2)',
          borderColor: pausedSummary.hasPaymentRefused ? 'var(--err-border)' : 'var(--warn-border)',
          background: pausedSummary.hasPaymentRefused ? 'var(--err-soft)' : 'var(--warn-soft)',
        }}
      >
        <div style=${{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
          <button
            type="button"
            className="ap-disclosure-trigger"
            data-testid="paused-panel-toggle"
            aria-expanded=${pausedPanelOpen}
            onClick=${() => setPausedPanelPref(!pausedPanelOpen)}
            style=${{
              flex: '1 1 240px',
              padding: 'var(--sp-1) var(--sp-2)',
              color: 'var(--fg-1)',
            }}
          >
            <span style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', fontSize: 'var(--fs-13)', fontWeight: 600 }}>
              <span aria-hidden="true">${pausedPanelOpen ? '▾' : '▸'}</span>
              ${pausedPanelOpen
                ? html`
                    <span>일시 중지 런타임 (${pausedSummary.restingCount}/${pausedSummary.totalRegistered})</span>
                    <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', fontWeight: 500, color: 'var(--fg-2)' }}>
                      ${pausedSummary.groupCount}개 계정
                    </span>
                  `
                : html`
                    <span className="mono tnum" style=${{ fontSize: 'var(--fs-12)' }}>
                      일시 중지 ${pausedSummary.restingCount}/${pausedSummary.totalRegistered} (${pausedSummary.groupCount}개 계정)${globalSoonestRelease ? ` · ${soonestReleaseWords(globalSoonestRelease)}` : ''}
                    </span>
                  `}
            </span>
          </button>

          ${pausedPanelOpen && html`
            <div style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', flexShrink: 0 }}>
              ${globalSoonestRelease && html`
                <span className="mono tnum" style=${{ fontSize: 'var(--fs-11)', color: globalSoonestRelease.isSoon ? 'var(--ok-fg)' : 'var(--fg-2)' }}>
                  ${soonestReleaseWords(globalSoonestRelease)}
                </span>
              `}
              <${PopoverMenu}
                triggerLabel=${`정렬·필터${activeFilterSuffix} ▾`}
                triggerTestId="paused-controls-trigger"
                popoverTestId="paused-controls-menu"
                align="right"
                ariaLabel="일시 중지 런타임 정렬 및 사유 필터"
                items=${pausedControlItems}
              />
            </div>
          `}
        </div>

        ${pausedPanelOpen && html`
          <p style=${{ margin: 0, fontSize: 'var(--fs-12)', color: 'var(--fg-2)' }}>
            할당량 소진·결제 거절로 자동 우회 중인 런타임입니다. 해제 시각이 지나면 자동으로 다시 호출됩니다.
          </p>

          <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)' }}>
            ${pausedGroups.map((group) => {
              const isOpen = expandedGroups.has(group.provider)
              const rel = formatReleaseSummary(group.soonestUntil, group.soonestResetStated, nowUnix)
              const hasPayment = group.causes.includes('payment_refused')
              const showEstimated = rel.isEstimated
              return html`
                <div
                  key=${group.provider}
                  data-testid=${`paused-group-${group.provider}`}
                  style=${{
                    border: `1px solid ${hasPayment ? 'var(--err-border)' : 'var(--line-1)'}`,
                    borderRadius: 'var(--radius-sm)',
                    background: 'var(--bg-1)',
                  }}
                >
                  <button
                    type="button"
                    className="ap-disclosure-trigger"
                    aria-expanded=${isOpen}
                    onClick=${() => togglePausedGroup(group.provider)}
                    style=${{
                      flexWrap: 'wrap',
                      padding: 'var(--sp-2) var(--sp-3)',
                      borderRadius: 'var(--radius-sm)',
                      color: 'var(--fg-1)',
                    }}
                  >
                    <span style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', minWidth: 0 }}>
                      <span aria-hidden="true" style=${{ color: 'var(--fg-3)' }}>${isOpen ? '▾' : '▸'}</span>
                      <span style=${{ fontWeight: 600, fontSize: 'var(--fs-13)' }}>${group.displayName}</span>
                      ${group.displayName !== group.provider && html`
                        <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>${group.provider}</span>
                      `}
                      ${group.accountLineText && html`
                        <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-2)' }}>${group.accountLineText}</span>
                      `}
                      ${group.causes.map((cause) => {
                        const meta = quotaRestCauseMeta(cause)
                        return html`
                          <span
                            key=${cause}
                            style=${{
                              ...causeBadgeStyle(meta.tone),
                              padding: 'var(--sp-0) var(--sp-2)',
                              borderRadius: 'var(--radius-pill)',
                              fontSize: 'var(--fs-11)',
                              fontWeight: 600,
                              whiteSpace: 'nowrap',
                            }}
                          >
                            ${meta.label}
                          </span>
                        `
                      })}
                    </span>

                    <span className="mono tnum" style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', fontSize: 'var(--fs-12)' }}>
                      <span style=${{ color: 'var(--fg-2)', fontWeight: 600 }}>
                        ${group.restingCount}/${group.totalInProvider} 중지
                      </span>
                      <span style=${{ color: rel.isSoon ? 'var(--ok-fg)' : 'var(--fg-2)' }}>
                        ${rel.isSoon ? `곧 해제 · ${rel.countdown}` : rel.countdown}${rel.localTime ? ` (${rel.localTime})` : ''}
                      </span>
                      ${showEstimated && html`
                        <span
                          title="제공자가 정확한 리셋 시각을 명시하지 않아 서버 재시도 예정 시각을 표시합니다."
                          style=${{
                            padding: 'var(--sp-0) var(--sp-1)',
                            borderRadius: 'var(--radius-sm)',
                            border: '1px solid var(--line-2)',
                            background: 'var(--bg-2)',
                            color: 'var(--fg-3)',
                            fontSize: 'var(--fs-11)',
                          }}
                        >
                          예상
                        </span>
                      `}
                    </span>
                  </button>

                  ${isOpen && html`
                    <div
                      data-testid=${`paused-group-body-${group.provider}`}
                      style=${{
                        display: 'flex',
                        flexDirection: 'column',
                        gap: 'var(--sp-1)',
                        padding: 'var(--sp-2) var(--sp-3)',
                        borderTop: '1px solid var(--line-1)',
                        borderBottomLeftRadius: 'var(--radius-sm)',
                        borderBottomRightRadius: 'var(--radius-sm)',
                        background: 'var(--bg-2)',
                      }}
                    >
                      ${group.runtimes.map((rt) => {
                        const rMeta = quotaRestCauseMeta(rt.quota_rest.cause)
                        const rRel = formatReleaseSummary(rt.quota_rest.until, rt.quota_rest.reset_stated, nowUnix)
                        return html`
                          <div
                            key=${rt.id}
                            style=${{
                              display: 'flex',
                              alignItems: 'center',
                              justifyContent: 'space-between',
                              gap: 'var(--sp-2)',
                              flexWrap: 'wrap',
                              padding: 'var(--sp-1) var(--sp-2)',
                              borderRadius: 'var(--radius-sm)',
                              background: 'var(--bg-1)',
                              border: '1px solid var(--line-1)',
                            }}
                          >
                            <span style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', minWidth: 0 }}>
                              <span style=${{ fontWeight: 600, fontSize: 'var(--fs-12)' }}>${rt.model || rt.id}</span>
                              ${rt.model && rt.model !== rt.id && html`
                                <span className="mono" style=${{ fontSize: 'var(--fs-11)', color: 'var(--fg-3)' }}>
                                  ${rt.id}
                                </span>
                              `}
                              ${rt.is_default && html`
                                <span style=${{ padding: 'var(--sp-0) var(--sp-1)', borderRadius: 'var(--radius-pill)', background: 'var(--info-soft)', border: '1px solid var(--info-border)', color: 'var(--info-fg)', fontSize: 'var(--fs-11)', fontWeight: 600 }}>
                                  기본
                                </span>
                              `}
                            </span>
                            <span className="mono tnum" style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap', fontSize: 'var(--fs-11)' }}>
                              <span style=${{ ...causeBadgeStyle(rMeta.tone), padding: 'var(--sp-0) var(--sp-2)', borderRadius: 'var(--radius-pill)', fontWeight: 600 }}>
                                ${rMeta.shortLabel}
                              </span>
                              <span style=${{ color: rRel.isSoon ? 'var(--ok-fg)' : 'var(--fg-2)' }}>
                                ${rRel.countdown}${rRel.localTime ? ` (${rRel.localTime})` : ''}
                              </span>
                              ${rRel.isEstimated && html`
                                <span style=${{ padding: 'var(--sp-0) var(--sp-1)', borderRadius: 'var(--radius-sm)', border: '1px solid var(--line-2)', background: 'var(--bg-2)', color: 'var(--fg-3)' }}>
                                  예상
                                </span>
                              `}
                            </span>
                          </div>
                        `
                      })}

                      <div style=${{ display: 'flex', justifyContent: 'flex-end', gap: 'var(--sp-2)', paddingTop: 'var(--sp-1)', flexWrap: 'wrap' }}>
                        ${canManageProviders && !adminLocked && html`
                          <button
                            type="button"
                            className="btn-ghost"
                            style=${{ padding: 'var(--sp-0) var(--sp-2)', fontSize: 'var(--fs-11)' }}
                            onClick=${() => props.onNavigate(`${ROUTE.settings}?key=providers.${encodeURIComponent(group.provider)}`)}
                          >
                            설정 열기
                          </button>
                        `}
                        ${canManageProviders && hasPayment && html`
                          <button
                            type="button"
                            className="btn-primary"
                            style=${{ padding: 'var(--sp-0) var(--sp-2)', fontSize: 'var(--fs-11)' }}
                            onClick=${() => props.onNavigate(props.credentialsHref)}
                          >
                            자격 증명 관리
                          </button>
                        `}
                      </div>
                    </div>
                  `}
                </div>
              `
            })}
          </div>
        `}
      </section>
    `}

      <${RuntimeLivenessPanel} runtimes=${runtimes} nowUnix=${nowUnix} />
    </div>
  `
}
