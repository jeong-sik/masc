/**
 * Quotas · 지금, the parts drawn from the server's standing (RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free):
 * - The Keeper line's 「확인된 계정 없음」 (D2): Keepers whose assigned lane
 *   holds no verified account. It reads accounts, which only an Admin may
 *   read, so only an Admin sees it.
 * - The Exact lane line under it (D12): the same count for the lanes the
 *   Librarian and the Verifier call through.
 * - The accounts by standing (D8): verified and blocked accounts open,
 *   deferred accounts folded with the earliest end, and unverified accounts
 *   with the accounts no lane uses folded on the last line. A Keeper lane and
 *   an Exact lane are both lanes. An account opens to its runtimes'
 *   standings (D4).
 */

import { html } from '../../lib/html'
import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ChangeEvent as ReactChangeEvent,
  type KeyboardEvent as ReactKeyboardEvent,
  type MouseEvent as ReactMouseEvent,
} from 'react'
import { isDismissEscape, isEditableTarget, isNonEditableKeyCode, isUnmodifiedKeyDown } from '../../lib/keyboard'
import { useShortcutSearchTarget } from '../../lib/shortcut-search'
import { ROUTE } from '../../routes/paths'
import type { WorkspaceInspectPayload } from '../types'
import type { EnrichedQuotaScope } from './quota-scope-view'
import { formatQuotaInstant } from './quotas-freshness'
import { accountTitlesByScopeId } from './quotas-overview-model'
import { readNotice, type OverviewRead } from './quotas-overview-parts'
import {
  accountStandingRead,
  exactLanesWithoutVerifiedAccount,
  groupAccountsByStanding,
  keepersWithoutVerifiedAccount,
  laneRuntimeIds,
  latestFailureAt,
  latestSuccessAt,
  NO_RUNTIME_LABEL,
  readExactLanes,
  standingDetail,
  standingSentence,
  standingStateLabel,
} from './standing-view'
import type {
  ProviderUsageScope,
  RuntimeResolution,
  RuntimeResolvedPayload,
  RuntimeStanding,
  SetupAccountEmail,
} from './types'
import { resolveRuntimeMediaCapabilities } from './types'
import { contextWindowLabel, runtimeIdentityParts, standingTone } from './runtime-info-format'
import './runtime-info-clarity.css'
import './quotas-now-accounts.css'

export interface NowStandingsProps {
  readonly resolved: OverviewRead<RuntimeResolvedPayload>
  readonly accounts: OverviewRead<readonly EnrichedQuotaScope[]>
  readonly accountEmails: ReadonlyMap<string, SetupAccountEmail>
  readonly nowUnix: number
  /** This session edits the host's provider config: a block on a missing or
   *  refused key links to that account's key (D1). */
  readonly canManageHost: boolean
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
  readonly onNavigate: (path: string) => void
}

/** The Keeper line (D2) and the Exact lane line (D12). Their turn counts come
 *  with the turns read; until then each says only how many Keepers or Exact
 *  lanes have no verified account, and only when there is one. An Exact lane
 *  registry the server could not read is said on its line. */
export function NowLaneLines(props: NowStandingsProps) {
  const { resolved, accounts } = props
  const uncovered = useMemo(() => {
    if (resolved.kind !== 'ready' || accounts.kind !== 'ready') return null
    const scopes = accounts.data.map((item) => item.scope)
    return {
      keepers: keepersWithoutVerifiedAccount(resolved.data.assignments, resolved.data.lanes, scopes),
      exactLanes: exactLanesWithoutVerifiedAccount(readExactLanes(resolved.data.exact_lanes), scopes),
      exactUnread: resolved.data.exact_lanes.state === 'unavailable' ? resolved.data.exact_lanes.reason : null,
    }
  }, [resolved, accounts])
  if (uncovered === null) return null
  const { keepers, exactLanes, exactUnread } = uncovered
  if (keepers.length === 0 && exactLanes.length === 0 && exactUnread === null) return null
  const openKeepers = () =>
    props.onInspect({
      title: `확인된 계정 없는 Keeper · ${keepers.length}`,
      subtitle: '배정 lane 에 확인된 계정이 없습니다. 뒤로 밀리거나 막힌 계정도 lane 에 다른 후보가 없으면 호출합니다.',
      kind: 'keepers_without_verified_account',
      data: { keepers },
      render: () => html`
        <ul className="qo-drawer-list" data-testid="qo-keepers-without-verified-list">
          ${keepers.map((keeper) => html`<li key=${keeper}><span className="mono">${keeper}</span></li>`)}
        </ul>
      `,
    })
  const openExactLanes = () =>
    props.onInspect({
      title: `확인된 계정 없는 Exact lane · ${exactLanes.length}`,
      subtitle: 'Librarian·Verifier 같은 Exact lane 에 확인된 계정이 없습니다. 뒤로 밀리거나 막힌 계정도 다른 후보가 없으면 호출합니다.',
      kind: 'exact_lanes_without_verified_account',
      data: { lanes: exactLanes },
      render: () => html`
        <ul className="qo-drawer-list" data-testid="qo-exact-lanes-without-verified-list">
          ${exactLanes.map((lane) => html`<li key=${lane}><span className="mono">${lane}</span></li>`)}
        </ul>
      `,
    })
  return html`
    <div className="qo-section">
      ${keepers.length > 0 && html`
        <p className="qo-keeper-line" data-testid="qo-keeper-line">
          <span className="qo-keeper-line-label">Keeper</span>
          <button type="button" className="qo-keeper-line-note" data-testid="qo-keepers-without-verified" onClick=${openKeepers}>
            확인된 계정 없음 <span className="mono tnum">${keepers.length}</span>
          </button>
        </p>
      `}
      ${(exactLanes.length > 0 || exactUnread !== null) && html`
        <p className="qo-keeper-line" data-testid="qo-exact-lane-line">
          <span className="qo-keeper-line-label">Exact lane</span>
          ${exactUnread !== null
            ? html`<span className="qo-now-note" data-testid="qo-exact-lanes-unread">읽지 못했습니다 · ${exactUnread}</span>`
            : html`
                <button
                  type="button"
                  className="qo-keeper-line-note"
                  data-testid="qo-exact-lanes-without-verified"
                  onClick=${openExactLanes}
                >
                  확인된 계정 없음 <span className="mono tnum">${exactLanes.length}</span>
                </button>
              `}
        </p>
      `}
    </div>
  `
}

/** How many of an account's runtimes the server holds back, said after a
 *  verified account (D4): 「막힘 n · 뒤로 밀림 n」, each part only when it is
 *  not zero. */
function heldRuntimesNote(runtimes: readonly RuntimeResolution[]): string | null {
  let blocked = 0
  let deferred = 0
  for (const rt of runtimes) {
    switch (rt.standing.state) {
      case 'blocked_account':
      case 'blocked':
        blocked += 1
        break
      case 'deferred':
        deferred += 1
        break
      case 'verified':
      case 'unverified':
        break
    }
  }
  const parts = [
    ...(blocked > 0 ? [`${standingStateLabel('blocked')} ${blocked}`] : []),
    ...(deferred > 0 ? [`${standingStateLabel('deferred')} ${deferred}`] : []),
  ]
  return parts.length > 0 ? parts.join(' · ') : null
}

function accountLine(scope: ProviderUsageScope, runtimes: readonly RuntimeResolution[], nowUnix: number): string {
  const { standing } = scope
  // An account no runtime uses has no standing: the server has nothing to judge.
  if (standing === null) return NO_RUNTIME_LABEL
  const detail = standingDetail(
    standing,
    {
      lastSuccessAt: latestSuccessAt(runtimes),
      failedAt: latestFailureAt(standing.cause, runtimes),
      accountFactAt: scope.account_fact_noted_at,
    },
    nowUnix,
  )
  switch (standing.state) {
    case 'verified': {
      const note = heldRuntimesNote(runtimes)
      return note === null ? detail : `${detail} · ${note}`
    }
    case 'blocked_account':
    case 'deferred':
    case 'blocked':
    case 'unverified':
      return detail
  }
}

/** A block the operator fixes in the account's settings: a missing or a
 *  refused key (D1). Other blocks have no setting to change. */
function needsAccountSettings(standing: RuntimeStanding | null): boolean {
  if (standing === null || standing.state !== 'blocked_account') return false
  switch (standing.cause) {
    case 'credential':
    case 'key_missing':
      return true
    case 'rate':
    case 'window':
    case 'payment':
    case 'provider':
    case 'connection':
    case 'request':
    case null:
      return false
  }
}

type FoldedGroupKey = 'deferred' | 'unverified' | 'noLane'

const GROUP_OPEN_NONE: Readonly<Record<FoldedGroupKey, boolean>> = {
  deferred: false,
  unverified: false,
  noLane: false,
}

const GROUP_OPEN_ALL: Readonly<Record<FoldedGroupKey, boolean>> = {
  deferred: true,
  unverified: true,
  noLane: true,
}

const EMPTY_FOLDED_SET: ReadonlySet<FoldedGroupKey> = new Set()

function visibleAccountSummaries(root: HTMLElement): HTMLElement[] {
  const out: HTMLElement[] = []
  for (const el of root.querySelectorAll<HTMLElement>('summary.qo-now-acct-line')) {
    const group = el.closest<HTMLDetailsElement>('details.qo-now-group')
    if (group !== null && !group.open) continue
    out.push(el)
  }
  return out
}

function matchesAccountQuery(
  item: EnrichedQuotaScope,
  title: string,
  groupLabels: readonly string[],
  nowUnix: number,
  normalizedQuery: string,
): boolean {
  if (normalizedQuery === '') return true
  const fields: string[] = [
    title,
    item.key,
    item.scope.scope_id,
    item.primaryProviderId,
    item.displayName,
    accountLine(item.scope, item.scopeRuntimes, nowUnix),
    ...groupLabels,
  ]
  for (const rt of item.scopeRuntimes) {
    const identity = runtimeIdentityParts(rt.id, rt)
    fields.push(
      rt.id,
      rt.model,
      rt.provider,
      rt.provider_id,
      identity.primaryModel,
      identity.providerLabel ?? '',
    )
  }
  return fields.some((field) => field.toLowerCase().includes(normalizedQuery))
}

function soonestDeferredUntil(items: readonly EnrichedQuotaScope[]): number | null {
  let soonest: number | null = null
  for (const item of items) {
    const standing = item.scope.standing
    if (standing !== null && standing.state === 'deferred' && standing.until !== null) {
      if (soonest === null || standing.until < soonest) soonest = standing.until
    }
  }
  return soonest
}

function AccountRow(props: {
  readonly item: EnrichedQuotaScope
  readonly title: string
  readonly nowUnix: number
  readonly settingsHref: string | null
  readonly isKbdActive: boolean
  readonly isOpen: boolean
  readonly onToggleOpen: () => void
  readonly onNavigate: (path: string) => void
}) {
  const { item, nowUnix, settingsHref } = props
  const runtimes = item.scopeRuntimes
  return html`
    <div
      className="qo-now-acct"
      data-testid=${`qo-now-account-${item.key}`}
      data-account-key=${item.key}
      data-kbd-active=${props.isKbdActive ? 'true' : undefined}
    >
      <details className="qo-now-acct-body" open=${props.isOpen}>
        <summary
          className="qo-now-acct-line"
          onClick=${(e: ReactMouseEvent<HTMLElement>) => {
            e.preventDefault()
            props.onToggleOpen()
          }}
          onKeyDown=${(e: ReactKeyboardEvent<HTMLElement>) => {
            if (isUnmodifiedKeyDown(e) && (e.key === 'Enter' || e.key === ' ')) {
              e.preventDefault()
              if (!e.repeat) props.onToggleOpen()
            }
          }}
        >
          <span className="qo-now-acct-name">${props.title}</span>
          <span
            className="qo-now-acct-standing"
            data-tone=${standingTone(item.scope.standing)}
            data-testid="qo-now-account-standing"
          >
            ${accountLine(item.scope, runtimes, nowUnix)}
          </span>
        </summary>
        ${runtimes.length > 0
          ? html`
              <ul className="qo-drawer-list qo-now-acct-runtimes">
                ${runtimes.map((rt) => {
                  const identity = runtimeIdentityParts(rt.id, rt)
                  const caps = resolveRuntimeMediaCapabilities(rt)
                  const ctxLabel = contextWindowLabel(rt.effective_max_context, rt.max_output_tokens)
                  return html`
                    <li key=${rt.id} className="rt-info-row">
                      <div className="rt-info-main">
                        <span className="rt-info-title">${identity.primaryModel}</span>
                        <span className="rt-info-sub mono">
                          ${identity.providerLabel !== null ? `${identity.providerLabel} · ${rt.id}` : rt.id}
                        </span>
                        ${(ctxLabel !== null || caps.visionInput || caps.imageOutput || identity.isLocal) && html`
                          <div className="rt-info-chips">
                            ${ctxLabel !== null && html`<span className="rt-meta-chip">${ctxLabel}</span>`}
                            ${caps.visionInput && html`<span className="mono rt-cap-chip">Vision</span>`}
                            ${caps.imageOutput && html`<span className="mono rt-cap-chip rt-cap-chip--gen">Image Gen</span>`}
                            ${identity.isLocal && html`<span className="rt-meta-chip" data-tone="info">로컬</span>`}
                          </div>
                        `}
                      </div>
                      <div className="rt-info-side">
                        <span className="rt-status-label" data-tone=${standingTone(rt.standing)}>
                          ${standingSentence(
                            rt.standing,
                            {
                              lastSuccessAt: rt.last_success?.at ?? null,
                              failedAt: rt.failed_attempt?.noted_at ?? null,
                              accountFactAt: rt.account_fact_noted_at,
                            },
                            nowUnix,
                          )}
                        </span>
                      </div>
                    </li>
                  `
                })}
              </ul>
            `
          : html`<p className="qo-now-note">이 계정을 쓰는 런타임이 없습니다.</p>`}
      </details>
      ${settingsHref !== null && html`
        <button
          type="button"
          className="btn-ghost qo-now-acct-settings"
          data-testid=${`qo-now-account-settings-${item.key}`}
          onClick=${() => props.onNavigate(settingsHref)}
        >계정 설정</button>
      `}
    </div>
  `
}

/** The accounts by the server's standing (D8). */
export function NowAccountStandings(props: NowStandingsProps) {
  const { accounts, accountEmails, nowUnix } = props
  const sectionRef = useRef<HTMLElement | null>(null)
  const [query, setQuery] = useState('')
  const [openAccountKeys, setOpenAccountKeys] = useState<ReadonlySet<string>>(() => new Set())
  const [groupOpen, setGroupOpen] = useState<Readonly<Record<FoldedGroupKey, boolean>>>(GROUP_OPEN_NONE)
  const [filterCollapsed, setFilterCollapsed] = useState<{
    readonly query: string
    readonly keys: ReadonlySet<FoldedGroupKey>
  }>({ query: '', keys: EMPTY_FOLDED_SET })
  const [activeAccountKey, setActiveAccountKey] = useState<string | null>(null)
  useShortcutSearchTarget(sectionRef)

  const items = accounts.kind === 'ready' ? accounts.data : null
  const titles = useMemo(
    () => (items === null ? new Map<string, string>() : accountTitlesByScopeId(items, accountEmails)),
    [items, accountEmails],
  )
  // Every lane of the runtime document, as the lane lines read them.
  const laneIds = useMemo(
    () => (props.resolved.kind === 'ready' ? laneRuntimeIds(props.resolved.data) : new Set<string>()),
    [props.resolved],
  )
  const exactLanesUnread = props.resolved.kind === 'ready' && props.resolved.data.exact_lanes.state === 'unavailable'
  const groups = useMemo(
    () =>
      groupAccountsByStanding(items ?? [], (item) => accountStandingRead(item.scope, laneIds)),
    [items, laneIds],
  )
  const normalizedQuery = query.trim().toLowerCase()
  const isFiltering = normalizedQuery !== ''
  const visibleGroups = useMemo(() => {
    const filterGroup = (groupItems: readonly EnrichedQuotaScope[], labels: readonly string[]) =>
      groupItems.filter((item) =>
        matchesAccountQuery(item, titles.get(item.key) ?? item.displayName, labels, nowUnix, normalizedQuery),
      )
    const deferred = filterGroup(groups.deferred, ['뒤로 밀림'])
    return {
      verified: filterGroup(groups.verified, ['확인됨']),
      blocked: filterGroup(groups.blocked, ['막힘']),
      deferred,
      deferredSoonestUntil: isFiltering ? soonestDeferredUntil(deferred) : groups.deferredSoonestUntil,
      unverified: filterGroup(groups.unverified, ['미확인', standingStateLabel('unverified')]),
      noLane: filterGroup(groups.noLane, ['lane에 안 넣은 계정']),
    }
  }, [groups, isFiltering, normalizedQuery, nowUnix, titles])

  const totalCount = items?.length ?? 0
  const visibleItems = useMemo(
    () => [
      ...visibleGroups.verified,
      ...visibleGroups.blocked,
      ...visibleGroups.deferred,
      ...visibleGroups.unverified,
      ...visibleGroups.noLane,
    ],
    [visibleGroups],
  )
  const matchedCount = visibleItems.length
  const allExpanded = visibleItems.length > 0 && visibleItems.every((item) => openAccountKeys.has(item.key))
  const activeFilterCollapsed = filterCollapsed.query === normalizedQuery ? filterCollapsed.keys : EMPTY_FOLDED_SET

  const toggleAccountKey = useCallback((key: string) => {
    setOpenAccountKeys((prev) => {
      const next = new Set(prev)
      if (next.has(key)) next.delete(key)
      else next.add(key)
      return next
    })
  }, [])

  const toggleAllDetails = useCallback(() => {
    const next = !allExpanded
    setOpenAccountKeys((prev) => {
      const copy = new Set(prev)
      for (const item of visibleItems) {
        if (next) copy.add(item.key)
        else copy.delete(item.key)
      }
      return copy
    })
    if (next) {
      if (isFiltering) {
        setFilterCollapsed({ query: normalizedQuery, keys: EMPTY_FOLDED_SET })
      } else {
        setGroupOpen(GROUP_OPEN_ALL)
      }
    }
  }, [allExpanded, isFiltering, normalizedQuery, visibleItems])

  const hasAccounts = accounts.kind === 'ready' && accounts.data.length > 0
  useEffect(() => {
    if (typeof window === 'undefined' || !hasAccounts) return undefined
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented) return
      if (document.querySelector('dialog[open], [role="dialog"][aria-modal="true"]') !== null) return
      if (isEditableTarget(event.target)) return
      const root = sectionRef.current
      if (root === null) return
      const isForward =
        (isUnmodifiedKeyDown(event) && (event.key === 'j' || event.key === 'ArrowDown'))
        || isNonEditableKeyCode(event, 'KeyJ')
      const isBackward =
        (isUnmodifiedKeyDown(event) && (event.key === 'k' || event.key === 'ArrowUp'))
        || isNonEditableKeyCode(event, 'KeyK')
      const isHome = isUnmodifiedKeyDown(event) && event.key === 'Home'
      const isEnd = isUnmodifiedKeyDown(event) && event.key === 'End'
      if (isForward || isBackward || isHome || isEnd) {
        const summaries = visibleAccountSummaries(root)
        if (summaries.length === 0) return
        let nextIndex: number
        if (isHome) {
          nextIndex = 0
        } else if (isEnd) {
          nextIndex = summaries.length - 1
        } else {
          const focusedIndex = summaries.indexOf(document.activeElement as HTMLElement)
          const currentIndex = focusedIndex !== -1
            ? focusedIndex
            : activeAccountKey !== null
              ? summaries.findIndex((el) => el.closest('.qo-now-acct')?.getAttribute('data-account-key') === activeAccountKey)
              : -1
          nextIndex = isForward
            ? (currentIndex === -1 ? 0 : Math.min(summaries.length - 1, currentIndex + 1))
            : (currentIndex === -1 ? summaries.length - 1 : Math.max(0, currentIndex - 1))
        }
        const target = summaries[nextIndex]
        if (target === undefined) return
        event.preventDefault()
        const key = target.closest('.qo-now-acct')?.getAttribute('data-account-key') ?? null
        setActiveAccountKey(key)
        target.focus()
        target.scrollIntoView?.({ block: 'nearest' })
        return
      }
      if (isDismissEscape(event) && activeAccountKey !== null) {
        event.preventDefault()
        setActiveAccountKey(null)
      }
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [activeAccountKey, hasAccounts])

  const handleSearchKeyDown = (event: ReactKeyboardEvent<HTMLInputElement>) => {
    if (!isDismissEscape(event)) return
    if (query !== '') {
      event.preventDefault()
      event.stopPropagation()
      setQuery('')
      return
    }
    event.currentTarget.blur()
  }

  const toggleGroup = (key: FoldedGroupKey) => (event: ReactMouseEvent<HTMLElement>) => {
    event.preventDefault()
    if (isFiltering) {
      setFilterCollapsed((prev) => {
        const base = prev.query === normalizedQuery ? prev.keys : EMPTY_FOLDED_SET
        const next = new Set(base)
        if (next.has(key)) next.delete(key)
        else next.add(key)
        return { query: normalizedQuery, keys: next }
      })
      return
    }
    setGroupOpen((prev) => ({ ...prev, [key]: !prev[key] }))
  }

  // A member reads no accounts and sees only the Keeper line (D1).
  if (accounts.kind === 'admin_only') return null

  const row = (item: EnrichedQuotaScope) => html`
    <${AccountRow}
      key=${item.key}
      item=${item}
      title=${titles.get(item.key) ?? item.displayName}
      nowUnix=${nowUnix}
      settingsHref=${props.canManageHost && needsAccountSettings(item.scope.standing)
        ? `${ROUTE.settings}?key=providers.${encodeURIComponent(item.primaryProviderId)}`
        : null}
      isKbdActive=${activeAccountKey === item.key}
      isOpen=${openAccountKeys.has(item.key)}
      onToggleOpen=${() => toggleAccountKey(item.key)}
      onNavigate=${props.onNavigate}
    />
  `
  const deferredHead = visibleGroups.deferredSoonestUntil === null
    ? `${standingStateLabel('deferred')} ${visibleGroups.deferred.length}`
    : `${standingStateLabel('deferred')} ${visibleGroups.deferred.length} · 가장 빠른 끝 ${formatQuotaInstant(visibleGroups.deferredSoonestUntil, nowUnix)}`
  return html`
    <section ref=${sectionRef} className="qo-section qo-now-accounts" data-testid="qo-now-accounts" aria-label="계정">
      <div className="qo-head"><h2>계정</h2></div>
      ${accounts.kind !== 'ready'
        ? readNotice(accounts)
        : accounts.data.length === 0
          ? html`<p className="qo-now-note">읽은 계정이 없습니다.</p>`
          : html`
              <div className="qo-now-toolbar">
                <input
                  type="search"
                  className="ap-input qo-now-search"
                  data-shortcut-search="true"
                  data-testid="qo-now-search"
                  aria-label="계정 및 런타임 검색"
                  placeholder="계정 · 이메일 · 프로바이더 · 모델 검색…"
                  value=${query}
                  onChange=${(e: ReactChangeEvent<HTMLInputElement>) => setQuery(e.currentTarget.value)}
                  onKeyDown=${handleSearchKeyDown}
                />
                <span className="qo-now-count mono tnum" data-testid="qo-now-match-count" aria-live="polite">
                  ${isFiltering ? `${matchedCount} / ${totalCount}` : `${totalCount}개 계정`}
                </span>
                <button
                  type="button"
                  className="btn-ghost btn-compact qo-now-expand-btn"
                  data-testid="qo-now-expand-all"
                  aria-pressed=${allExpanded}
                  onClick=${toggleAllDetails}
                >${allExpanded ? '런타임 모두 접기' : '런타임 모두 펼치기'}</button>
              </div>
              ${isFiltering && matchedCount === 0 && html`
                <p className="qo-now-note" data-testid="qo-now-empty-filter">검색 조건에 맞는 계정이 없습니다.</p>
              `}
              ${visibleGroups.verified.length > 0 && html`
                <div className="qo-now-group" data-testid="qo-now-verified">
                  <h5 className="qo-now-group-head" data-tone="ok">
                    ${standingStateLabel('verified')} <span className="tnum">${visibleGroups.verified.length}</span>
                  </h5>
                  ${visibleGroups.verified.map(row)}
                </div>
              `}
              ${visibleGroups.blocked.length > 0 && html`
                <div className="qo-now-group" data-testid="qo-now-blocked">
                  <h5 className="qo-now-group-head" data-tone="bad">
                    ${standingStateLabel('blocked')} <span className="tnum">${visibleGroups.blocked.length}</span>
                  </h5>
                  ${visibleGroups.blocked.map(row)}
                </div>
              `}
              ${visibleGroups.deferred.length > 0 && html`
                <details
                  className="qo-now-group"
                  data-testid="qo-now-deferred"
                  open=${isFiltering ? !activeFilterCollapsed.has('deferred') : groupOpen.deferred}
                >
                  <summary className="qo-now-group-head" data-tone="warn" onClick=${toggleGroup('deferred')}>${deferredHead}</summary>
                  <p className="qo-now-note">lane 에 다른 후보가 없으면 이 시각 전에도 호출합니다.</p>
                  ${visibleGroups.deferred.map(row)}
                </details>
              `}
              ${visibleGroups.unverified.length > 0 && html`
                <details
                  className="qo-now-group"
                  data-testid="qo-now-unverified"
                  open=${isFiltering ? !activeFilterCollapsed.has('unverified') : groupOpen.unverified}
                >
                  <summary className="qo-now-group-head" data-tone="idle" onClick=${toggleGroup('unverified')}>
                    ${standingStateLabel('unverified')} ${visibleGroups.unverified.length}
                  </summary>
                  ${visibleGroups.unverified.map(row)}
                </details>
              `}
              ${visibleGroups.noLane.length > 0 && html`
                <details
                  className="qo-now-group"
                  data-testid="qo-now-no-lane"
                  open=${isFiltering ? !activeFilterCollapsed.has('noLane') : groupOpen.noLane}
                >
                  <summary className="qo-now-group-head" data-tone="idle" onClick=${toggleGroup('noLane')}>lane에 안 넣은 계정 ${visibleGroups.noLane.length}</summary>
                  ${exactLanesUnread && html`
                    <p className="qo-now-note" data-testid="qo-now-no-lane-keeper-only">
                      Exact lane 을 읽지 못해 Keeper lane 만 비교했습니다.
                    </p>
                  `}
                  ${visibleGroups.noLane.map(row)}
                </details>
              `}
            `}
    </section>
  `
}
