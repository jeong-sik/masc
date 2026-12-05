/**
 * The top of Runtime · Quotas (RFC runtime-and-infra-screens-lead-with-counts-and-spend
 * D4), in four parts: how many runtimes can answer, how much each limiting
 * window has left, the tokens of the last 24 hours, and the requests running
 * now. Each chart has a table beside it; paths, emails and buttons live in
 * the drawers. The tokens part lives in quotas-tokens.ts.
 */

import { html } from 'htm/preact'
import { useState } from 'preact/hooks'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import { formatTimestampKo } from '../../lib/format-time'
import type { WorkspaceInspectPayload } from '../types'
import { formatLocalReleaseTime, formatReleaseSummary, quotaRestCauseMeta } from './quota-rest-groups'
import type { RuntimeMetrics24hSnapshot } from './quota-scope-view'
import {
  keeperRuntimeIds,
  limitView,
  poolView,
  RUNTIME_STANDINGS,
  runtimeStanding,
  splitStandings,
  type LimitBar,
  type PoolRow,
  type RuntimeStanding,
  type StandingSegment,
  type StandingSplit,
} from './quotas-overview-model'
import { readNotice, Section, TableToggle, type OverviewRead } from './quotas-overview-parts'
import { TokensSection } from './quotas-tokens'
import { runtimeLivenessBlock } from './runtime-liveness'
import {
  type ProviderUsageScope,
  type RuntimeResolution,
  type RuntimeResolvedPayload,
} from './types'
import './quotas-overview.css'

export interface QuotasOverviewProps {
  readonly resolved: OverviewRead<RuntimeResolvedPayload>
  readonly accounts: OverviewRead<readonly ProviderUsageScope[]>
  /** The accounts shown are an older read: why the last one failed. */
  readonly accountsRefreshNote: string | null
  readonly metrics: OverviewRead<RuntimeMetrics24hSnapshot>
  readonly nowUnix: number
  readonly onInspect: (payload: WorkspaceInspectPayload) => void
  readonly onOpenAccount: (scopeId: string) => void
}

const STANDING_LABEL: Record<RuntimeStanding, string> = {
  usable: '쓸 수 있음',
  resting: '쉼',
  rate_limited: '속도 제한',
  credential_refused: '인증 거부',
  no_key: '키 없음',
}

// ── 지금 쓸 수 있는 런타임 ──

function standingDetail(rt: RuntimeResolution, standing: RuntimeStanding, nowUnix: number): string {
  switch (standing) {
    case 'usable':
      return `${rt.provider_id} · ${rt.model}`
    case 'resting': {
      if (rt.quota_rest === null) return ''
      const release = formatReleaseSummary(rt.quota_rest.until, rt.quota_rest.reset_stated, nowUnix)
      const cause = quotaRestCauseMeta(rt.quota_rest.cause).label
      const estimated = release.isEstimated ? ' (추정)' : ''
      return release.localTime === null
        ? `${cause} · ${release.countdown}${estimated}`
        : `${cause} · ${release.countdown} · ${release.localTime}${estimated}`
    }
    case 'rate_limited': {
      const block = runtimeLivenessBlock(rt, nowUnix)
      if (block?.kind !== 'rate_limited' || block.resetsAt === null) return '풀리는 시각을 알려 주지 않았어요'
      return `${formatReleaseSummary(block.resetsAt, true, nowUnix).countdown} 풀려요`
    }
    case 'credential_refused': {
      const block = runtimeLivenessBlock(rt, nowUnix)
      return block?.kind === 'credential_refused' ? `${formatTimestampKo(block.since)}부터 거부` : '제공사가 키를 거부했어요'
    }
    case 'no_key':
      return rt.credential_state === 'unconfigured' ? '자격 증명을 설정하지 않았어요' : '자격 증명이 없어요'
  }
}

function openStandingDrawer(
  props: QuotasOverviewProps,
  runtimes: readonly RuntimeResolution[],
  population: string,
  segment: StandingSegment,
): void {
  const byId = new Map(runtimes.map((rt) => [rt.id, rt]))
  const nowUnix = props.nowUnix
  props.onInspect({
    title: `${STANDING_LABEL[segment.standing]} · 런타임 ${segment.runtimeIds.length}개`,
    subtitle: population,
    kind: 'runtime_standing',
    data: { standing: segment.standing, runtime_ids: segment.runtimeIds },
    render: () => html`
      <ul class="qo-drawer-list" data-testid="qo-standing-drawer">
        ${segment.runtimeIds.map((id) => {
          const rt = byId.get(id)
          return html`
            <li key=${id}>
              <span class="mono">${id}</span>
              ${rt !== undefined && html`<span class="qo-drawer-detail">${standingDetail(rt, segment.standing, nowUnix)}</span>`}
            </li>
          `
        })}
      </ul>
    `,
  })
}

function StandingRow(props: {
  readonly label: string
  readonly population: 'keeper' | 'all'
  readonly split: StandingSplit
  readonly onOpen: (segment: StandingSegment) => void
}) {
  const usable = props.split.segments.find((s) => s.standing === 'usable')?.runtimeIds.length ?? 0
  const others = props.split.segments.filter((s) => s.standing !== 'usable' && s.runtimeIds.length > 0)
  return html`
    <div class="qo-standing" data-testid=${`qo-standing-${props.population}`}>
      <span class="qo-standing-label">${props.label}</span>
      <div class="qo-stack" role="group" aria-label=${props.label}>
        ${props.split.total === 0
          ? html`<span class="qo-stack-empty"></span>`
          : props.split.segments.filter((s) => s.runtimeIds.length > 0).map((segment) => html`
              <button
                type="button"
                key=${segment.standing}
                class=${`qo-seg qo-seg-${segment.standing}`}
                style=${{ flexGrow: segment.runtimeIds.length }}
                title=${`${STANDING_LABEL[segment.standing]} ${segment.runtimeIds.length}개`}
                aria-label=${`${STANDING_LABEL[segment.standing]} ${segment.runtimeIds.length}개, 목록 열기`}
                data-testid=${`qo-seg-${props.population}-${segment.standing}`}
                onClick=${() => props.onOpen(segment)}
              ></button>
            `)}
      </div>
      <span class="qo-standing-count mono tnum">${usable} / ${props.split.total}</span>
      <span class="qo-standing-rest">
        ${others.map((segment) => html`
          <button type="button" key=${segment.standing} class="qo-key" onClick=${() => props.onOpen(segment)}>
            <i class=${`qo-swatch qo-seg-${segment.standing}`} aria-hidden="true"></i>
            ${STANDING_LABEL[segment.standing]} <span class="mono tnum">${segment.runtimeIds.length}</span>
          </button>
        `)}
      </span>
    </div>
  `
}

function StandingSection(props: QuotasOverviewProps) {
  const [table, setTable] = useState(false)
  const read = props.resolved
  if (read.kind !== 'ready') {
    // An admin-only read never gates the runtime list: any other state is
    // said once, by the tab's alert or this line.
    return html`<${Section} title="지금 쓸 수 있는 런타임" testId="qo-standings">${readNotice(read)}<//>`
  }
  const runtimes = read.data.runtimes
  const keeperIds = keeperRuntimeIds(read.data.lanes, read.data.assignments)
  const all = splitStandings(runtimes, props.nowUnix)
  const keeper = splitStandings(runtimes.filter((rt) => keeperIds.has(rt.id)), props.nowUnix)
  return html`
    <${Section} title="지금 쓸 수 있는 런타임" testId="qo-standings"
      aside=${html`<${TableToggle} open=${table} onToggle=${() => setTable(!table)} testId="qo-standings-table-toggle" />`}>
      <${StandingRow} label="Keeper 가 쓰는 런타임" population="keeper" split=${keeper}
        onOpen=${(segment: StandingSegment) => openStandingDrawer(props, runtimes, 'Keeper 가 쓰는 런타임', segment)} />
      <${StandingRow} label="전체 런타임" population="all" split=${all}
        onOpen=${(segment: StandingSegment) => openStandingDrawer(props, runtimes, '전체 런타임', segment)} />
      ${table && html`
        <${DataTable}
          caption="런타임 상태"
          data=${runtimes}
          getRowId=${(rt: RuntimeResolution) => rt.id}
          columns=${standingColumns(keeperIds, props.nowUnix)}
          initialSort=${{ id: 'standing' }}
        />
      `}
    <//>
  `
}

function standingColumns(keeperIds: ReadonlySet<string>, nowUnix: number): readonly DataTableColumn<RuntimeResolution>[] {
  const order = (rt: RuntimeResolution) => RUNTIME_STANDINGS.indexOf(runtimeStanding(rt, nowUnix))
  return [
    { id: 'runtime', header: '런타임', accessor: (rt) => rt.id, sortable: true },
    {
      id: 'standing',
      header: '상태',
      accessor: (rt) => STANDING_LABEL[runtimeStanding(rt, nowUnix)],
      sortable: true,
      sortValue: order,
    },
    { id: 'detail', header: '자세히', accessor: (rt) => standingDetail(rt, runtimeStanding(rt, nowUnix), nowUnix) },
    { id: 'keeper', header: 'Keeper', accessor: (rt) => (keeperIds.has(rt.id) ? '씀' : ''), sortable: true },
  ]
}

// ── 남은 한도 ──

function resetText(resetsAt: number | null, nowUnix: number): string {
  if (resetsAt === null) return '리셋 시각 없음'
  return formatReleaseSummary(resetsAt, true, nowUnix).countdown
}

function LimitsSection(props: QuotasOverviewProps) {
  const [table, setTable] = useState(false)
  const read = props.accounts
  const refreshNote = props.accountsRefreshNote !== null && html`
    <p class="qo-note" role="status" data-testid="quota-accounts-refresh-failed">${props.accountsRefreshNote}</p>
  `
  if (read.kind !== 'ready') {
    return html`<${Section} title="남은 한도" testId="qo-limits">${readNotice(read)}${refreshNote}<//>`
  }
  const view = limitView(read.data, props.nowUnix)
  const account = (scopeId: string, name: string) => html`
    <button type="button" class="qo-account" data-testid=${`qo-account-${scopeId}`}
      onClick=${() => props.onOpenAccount(scopeId)}>${name}</button>
  `
  return html`
    <${Section} title="남은 한도" testId="qo-limits"
      aside=${view.bars.length > 0 && html`<${TableToggle} open=${table} onToggle=${() => setTable(!table)} testId="qo-limits-table-toggle" />`}>
      ${refreshNote}
      ${view.bars.length === 0 && view.notes.length === 0 && view.silent.length === 0
        && html`<p class="qo-note">사용량을 보고하는 계정이 없어요.</p>`}
      ${view.bars.length > 0 && html`
        <div class="qo-limit-grid" role="list">
          ${view.bars.map((bar, index) => html`
            <div class="qo-limit" role="listitem" key=${`${bar.scopeId}-${index}`} data-testid="qo-limit-row">
              ${account(bar.scopeId, bar.account)}
              <span class="qo-limit-window" title=${bar.window}>${bar.window}</span>
              <span class="qo-meter" aria-hidden="true">
                <span class="qo-meter-fill" style=${{ width: `${Math.max(0, Math.min(100, bar.remainingPct))}%` }}></span>
              </span>
              <span class="qo-limit-left mono tnum">${Math.round(bar.remainingPct)}% 남음</span>
              <span class="qo-limit-reset" title=${formatLocalReleaseTime(bar.resetsAt, props.nowUnix) ?? ''}>
                ${resetText(bar.resetsAt, props.nowUnix)}
              </span>
            </div>
          `)}
        </div>
      `}
      ${table && html`
        <${DataTable}
          caption="남은 한도"
          data=${view.bars}
          getRowId=${(bar: LimitBar, index: number) => `${bar.scopeId}-${index}`}
          columns=${limitColumns(props.nowUnix)}
          initialSort=${{ id: 'left' }}
        />
      `}
      ${view.notes.length > 0 && html`
        <ul class="qo-notes" data-testid="qo-limit-notes">
          ${view.notes.map((note, index) => html`
            <li key=${`${note.scopeId}-${index}`}>
              ${account(note.scopeId, note.account)}
              <span class="qo-limit-window">${note.window}</span>
              <span>${note.text}</span>
            </li>
          `)}
        </ul>
      `}
      ${view.silent.length > 0 && html`
        <details class="qo-fold" data-testid="qo-limits-silent">
          <summary>한도를 알려 주지 않은 계정 ${view.silent.length}개</summary>
          <ul class="qo-notes">
            ${view.silent.map((entry) => html`<li key=${entry.scopeId}>${account(entry.scopeId, entry.account)}</li>`)}
          </ul>
        </details>
      `}
    <//>
  `
}

function limitColumns(nowUnix: number): readonly DataTableColumn<LimitBar>[] {
  return [
    { id: 'account', header: '계정', accessor: (bar) => bar.account, sortable: true },
    { id: 'window', header: '창', accessor: (bar) => bar.window },
    {
      id: 'left',
      header: '남음',
      accessor: (bar) => `${Math.round(bar.remainingPct)}%`,
      numeric: true,
      sortable: true,
      sortValue: (bar) => bar.remainingPct,
    },
    {
      id: 'reset',
      header: '리셋',
      accessor: (bar) => (bar.resetsAt === null ? '없음' : formatTimestampKo(bar.resetsAt)),
      sortable: true,
      sortValue: (bar) => bar.resetsAt ?? Number.POSITIVE_INFINITY,
    },
    { id: 'in', header: '남은 시간', accessor: (bar) => resetText(bar.resetsAt, nowUnix) },
  ]
}

// ── 지금 도는 요청 ──

function poolName(row: PoolRow): string {
  return row.runtimeIds.join(' · ')
}

function PoolRowView(props: { readonly row: PoolRow }) {
  const { row } = props
  return html`
    <div class="qo-pool" role="listitem" data-testid=${`qo-pool-${row.pool}`}>
      <span class="qo-pool-name mono" title=${poolName(row)}>${poolName(row)}</span>
      ${row.kind === 'read'
        ? html`
            <span class="qo-meter" aria-hidden="true">
              <span class="qo-meter-fill" style=${{ width: `${row.max > 0 ? Math.min(100, (row.active / row.max) * 100) : 0}%` }}></span>
            </span>
            <span class="mono tnum">${row.active} / ${row.max} · 대기 ${row.queue}</span>
          `
        : html`<span class="qo-note">읽지 못함</span><span></span>`}
    </div>
  `
}

/** Pools running or queueing a request show at once; pools with nothing to
 *  do fold behind one line, so the few that work are not lost among them. */
function PoolsSection(props: QuotasOverviewProps) {
  const [idleOpen, setIdleOpen] = useState(false)
  const read = props.resolved
  if (read.kind !== 'ready') {
    return html`<${Section} title="지금 도는 요청" testId="qo-pools">${readNotice(read)}<//>`
  }
  const pools = read.data.provider_admission_pools
  if (pools === undefined) {
    return html`<${Section} title="지금 도는 요청" testId="qo-pools"><p class="qo-note">이 서버는 슬롯 풀을 보내지 않아요.</p><//>`
  }
  const view = poolView(pools)
  return html`
    <${Section} title="지금 도는 요청" testId="qo-pools"
      aside=${view.rows.length > 0 && html`
        <span class="qo-totals mono tnum">${view.active} / ${view.max} · 대기 ${view.queue}${view.unread > 0 ? ` · 읽지 못한 풀 ${view.unread}` : ''}</span>
      `}>
      ${view.rows.length === 0
        ? html`<p class="qo-note">동시 요청 수를 정한 런타임이 없어요.</p>`
        : html`
            ${view.busy.length === 0 && html`<p class="qo-note">도는 요청도 기다리는 요청도 없어요.</p>`}
            ${(view.busy.length > 0 || idleOpen) && html`
              <div class="qo-pool-grid" role="list">
                ${view.busy.map((row) => html`<${PoolRowView} key=${row.pool} row=${row} />`)}
                ${idleOpen && view.idle.map((row) => html`<${PoolRowView} key=${row.pool} row=${row} />`)}
              </div>
            `}
            ${view.idle.length > 0 && html`
              <button type="button" class="qo-table-toggle" aria-expanded=${idleOpen} data-testid="qo-pools-idle"
                onClick=${() => setIdleOpen(!idleOpen)}>${idleOpen ? '접기' : `쉬는 풀 ${view.idle.length}개`}</button>
            `}
          `}
    <//>
  `
}

export function QuotasOverview(props: QuotasOverviewProps) {
  return html`
    <div class="qo" data-testid="quotas-overview">
      <${StandingSection} ...${props} />
      <${LimitsSection} ...${props} />
      <${TokensSection} metrics=${props.metrics} />
      <${PoolsSection} ...${props} />
    </div>
  `
}
