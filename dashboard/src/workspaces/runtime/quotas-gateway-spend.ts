/**
 * What the OpenCode Go gateway said each Keeper's requests spent (RFC
 * the-ledger-keeps-what-a-gateway-says-a-request-spent). The usage window of
 * an account (`opencode_go.usage`) says how much of the plan is gone; this
 * says which Keeper's requests counted against it, over the last days.
 *
 * The table lists the billing labels the gateway sent as it sent them. It does
 * not say which label should carry an allowance: the column of requests
 * without one is a count, and the reader decides what it means.
 */

import { html } from '../../lib/html'
import { DataTable, type DataTableColumn } from '../../components/primitives/data-table'
import type { ProviderPoolRow } from './quotas-overview-model'
import {
  OPENCODE_GO_USAGE_SOURCE,
  type KeeperGatewaySpendPayload,
  type ProviderUsageScope,
} from './types'

/** Whether the account reports the OpenCode Go usage window. The table is
 *  read and drawn only for an install that does. */
export function scopeReportsOpencodeGoUsage(scope: ProviderUsageScope): boolean {
  return scope.windows.some((window) => window.source === OPENCODE_GO_USAGE_SOURCE)
}

/** Whether one of the pool's accounts reports the OpenCode Go usage window. */
export function poolReportsOpencodeGoUsage(pool: ProviderPoolRow): boolean {
  return pool.accounts.some((account) => scopeReportsOpencodeGoUsage(account.enriched.scope))
}

/** What the tab read of the spend window: the days it asked for, and the
 *  payload or the reason it has none. */
export interface GatewaySpendRead {
  readonly days: number
  readonly payload: KeeperGatewaySpendPayload | null
  readonly error: string | null
}

export interface GatewaySpendLine {
  readonly keeperName: string
  readonly billingSource: string | null
  readonly requests: number
  /** Requests among `requests` that carried no allowance. */
  readonly requestsWithoutAllowance: number
  readonly allowanceUsd: number
}

/** The table's lines: the largest allowance first, then by Keeper and label,
 *  so a refresh that changes no number leaves the lines where they were. */
export function gatewaySpendLines(payload: KeeperGatewaySpendPayload): readonly GatewaySpendLine[] {
  return payload.rows
    .map((row) => ({
      keeperName: row.keeper_name,
      billingSource: row.billing_source,
      requests: row.requests,
      requestsWithoutAllowance: row.requests - row.requests_with_allowance,
      allowanceUsd: row.allowance_usd,
    }))
    .sort(
      (a, b) =>
        b.allowanceUsd - a.allowanceUsd ||
        a.keeperName.localeCompare(b.keeperName) ||
        (a.billingSource ?? '').localeCompare(b.billingSource ?? ''),
    )
}

const USD_DIGITS = 4
const USD_STEP = 10 ** -USD_DIGITS

const columns: readonly DataTableColumn<GatewaySpendLine>[] = [
  { id: 'keeper', header: 'Keeper', accessor: (line) => line.keeperName, sortable: true },
  { id: 'label', header: '게이트웨이 표기', accessor: (line) => line.billingSource ?? '—', sortable: true },
  { id: 'requests', header: '요청', accessor: (line) => line.requests, numeric: true, sortable: true },
  {
    id: 'without',
    header: '한도 값 없는 요청',
    accessor: (line) => line.requestsWithoutAllowance,
    numeric: true,
    sortable: true,
  },
  {
    id: 'allowance',
    header: '한도 사용(USD)',
    accessor: (line) => line.allowanceUsd,
    formatValue: (value) => {
      if (typeof value !== 'number') return '—'
      return value > 0 && value < USD_STEP ? `<${USD_STEP.toFixed(USD_DIGITS)}` : value.toFixed(USD_DIGITS)
    },
    numeric: true,
    sortable: true,
  },
]

export function OpencodeGoGatewaySpend(props: { readonly read: GatewaySpendRead }) {
  const { payload: spend, error, days } = props.read
  const title = `OpenCode Go · Keeper별 한도 사용(최근 ${days}일)`
  if (spend === null) {
    return html`
      <section className="qo-card" data-testid="qo-gateway-spend" aria-label=${title}>
        <div className="qo-card-head"><span className="qo-card-kicker">${title}</span></div>
        <p className="qo-note">
          ${error !== null ? `조회 실패: ${error}` : '불러오는 중'}
        </p>
      </section>
    `
  }
  const lines = gatewaySpendLines(spend)
  return html`
    <section className="qo-card" data-testid="qo-gateway-spend" aria-label=${title}>
      <div className="qo-card-head"><span className="qo-card-kicker">${title}</span></div>
      ${lines.length === 0
        ? html`<p className="qo-note">이 기간에 게이트웨이가 사용액을 알려 준 요청이 없습니다.</p>`
        : html`
            <${DataTable}
              caption=${title}
              data=${lines}
              getRowId=${(line: GatewaySpendLine) => `${line.keeperName}\u0000${line.billingSource ?? ''}`}
              columns=${columns}
              initialSort=${{ id: 'allowance', desc: true }}
            />
          `}
      <p className="qo-card-foot">
        ${spend.first_day} ~ ${spend.last_day} (UTC) · ${days}일 중 ${spend.days_with_rows}일에 기록이 있습니다 · 합계는 정산 금액이 아니라 게이트웨이가 요청마다 알려 준 값의 합입니다.
      </p>
    </section>
  `
}
