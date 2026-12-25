import { useEffect, useId, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { ArrowUpRight, CircleAlert, CircleCheck, X } from 'lucide-react'
import { DialogOverlay } from '../../components/common/dialog'
import { IdentityMark } from '../../components/common/identity-mark'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { html } from '../../lib/html'
import { accountNameProblem, DEFAULT_ACCOUNT } from '../../lib/oauth-account'
import { connectorTimelinePath, keeperToolsPath } from '../../routes/paths'
import type { IdentityConnection, KeeperIdentityConnections } from '../keepers/keeper-identity-connections'
import {
  fetchKeeperOAuthAttachedToolsApi,
  type KeeperAttachedToolsSnapshot,
} from '../keepers/keeper-attached-tools-api'
import type { KeeperAttachedAccount } from '../keepers/types'
import { ActivityTime } from './connector-activity'
import { AccountCheck } from './connector-catalog-check'
import { historyLimit, readRecentCalls, type CallSummary } from './connector-health-calls'
import './connector-catalog.css'

// `last` marks the rows of an earlier read: the one after it failed.
type Accounts = { rows: readonly KeeperAttachedAccount[]; last?: true } | { issue: string }

function accountsFor(data: KeeperAttachedToolsSnapshot, keeper: string, provider: string): Accounts {
  const matches = data.providers.filter(row => row.provider === provider)
  const [row] = matches
  if (data.keeper !== keeper || matches.length !== 1 || !row) {
    return { issue: '등록된 서비스를 확인할 수 없습니다. 연결 현황을 새로고침하세요.' }
  }
  if (row.switch_problem || row.accounts_problem || row.enabled === undefined) {
    return { issue: '이 서비스의 계정 설정을 읽지 못했습니다. Keeper 설정을 확인하세요.' }
  }
  if (!row.enabled) return { issue: '이 Keeper에서 서비스 사용이 중지됐습니다.' }
  // The top-level attached flag only describes the default account.
  const rows = row.attached || row.problem
    ? row.accounts : row.accounts.filter(entry => entry.account !== DEFAULT_ACCOUNT)
  if (!rows.length) return { issue: '등록된 계정이 없습니다. Keeper 설정에서 다시 연결하세요.' }
  const names = rows.map(entry => entry.account)
  if (names.some(accountNameProblem) || new Set(names).size !== names.length) {
    return { issue: '계정 이름을 구분할 수 없습니다. Keeper 설정을 확인하세요.' }
  }
  // The server reads default again after enumerating accounts. A later
  // error invalidates only that row, even if its first read had succeeded.
  if (row.problem) {
    return { rows: [{ kind: 'unreadable', account: DEFAULT_ACCOUNT, problem: '' },
      ...rows.filter(item => item.account !== DEFAULT_ACCOUNT)] }
  }
  return { rows }
}

function History({ summary }: { summary: CallSummary | null | undefined }) {
  if (summary === undefined) return html`<p role="status">기록을 불러오는 중…</p>`
  if (!summary) return html`<p role="status">호출 기록을 읽지 못했습니다.</p>`
  return html`
    <p>최근 호출 최대 ${historyLimit}건 · 계정 구분 없음</p>
    ${summary.stale && html`<small data-tone="warn">최신 기록이 일부 빠졌을 수 있습니다.</small>`}
    <div className="catalog-history">
      ${(['success', 'failure'] as const).map(kind => {
        const call = summary[kind]
        const ok = kind === 'success'
        return html`<div key=${kind}>
          <span className="catalog-label">
            <${ok ? CircleCheck : CircleAlert} data-tone=${call ? ok ? 'ok' : 'warn' : undefined}
              size=${15} aria-hidden="true" />${ok ? '최근 성공' : '최근 실패'}
          </span>
          ${call ? html`<strong>${call.operation}</strong>
            ${call.issue && html`<small>${call.issue}</small>`}
            <small><${ActivityTime} date=${call.at} /></small>` : html`<small>해당 기록 없음</small>`}
        </div>`
      })}
    </div>`
}

function CatalogDetails({ keeper, provider, connections }: {
  keeper: string; provider: string; connections: readonly IdentityConnection[]
}) {
  const [accounts, setAccounts] = useState<Accounts>()
  const [history, setHistory] = useState<CallSummary | null>()
  useEffect(() => {
    const controller = new AbortController()
    const epoch = currentSessionEpoch()
    const current = () => !controller.signal.aborted && isEpochCurrent(epoch)
    // Each new answer about the services reads the accounts and the calls again. What was read stays through
    // a failure that may pass, and so does a check that is out or done.
    const failed = (mayPass: boolean) => {
      if (current()) setAccounts(before => mayPass && before && 'rows' in before
        ? { rows: before.rows, last: true } : { issue: '계정을 불러오지 못했습니다. 다시 열어 확인하세요.' })
    }
    void fetchKeeperOAuthAttachedToolsApi(keeper, controller.signal).then(result => {
      if (!current()) return
      if (result.ok) setAccounts(accountsFor(result.value, keeper, provider))
      else failed(result.error.retryable)
    }).catch(() => failed(false))
    const noCalls = (mayPass: boolean) => {
      if (current()) setHistory(before => mayPass && before ? { ...before, stale: true } : null)
    }
    void readRecentCalls(keeper, provider, connections, controller.signal).then(result => {
      if (!result.ok) noCalls(result.error.retryable)
      else if (current()) setHistory(result.value)
    }).catch(() => noCalls(false))
    return () => controller.abort()
  }, [keeper, provider, connections])

  return html`<div className="catalog-details">
    <section>
      <h3>계정별 도구 목록</h3>
      <p>점검을 누르면 서버에 도구 목록만 요청합니다. 도구 실행, 인증 갱신, 저장본 변경은 없습니다.</p>
      ${!accounts ? html`<p role="status">계정을 불러오는 중…</p>`
        : 'issue' in accounts ? html`<p role="status" data-tone="warn">${accounts.issue}</p>`
        : html`
          ${accounts.last && html`<p role="status" data-tone="warn">계정을 다시 불러오지 못했습니다. 마지막으로 불러온 목록입니다.</p>`}
          <ul>${accounts.rows.map(entry => html`
            <${AccountCheck} key=${entry.account} keeper=${keeper} provider=${provider} entry=${entry} />`)}
          </ul>`}
    </section>
    <section>
      <div className="catalog-row">
        <h3>실제 호출 기록</h3>
        <a href=${'#' + connectorTimelinePath({ kind: 'service', service: provider, keeper })}>
          타임라인 <${ArrowUpRight} size=${14} aria-hidden="true" />
        </a>
      </div>
      <${History} summary=${history} />
    </section>
  </div>`
}

export function ConnectorCatalog({ service, keeper, byKeeper, onKeeper, onClose }: {
  service: { providerId: string; providerLabel: string; inspectableKeepers: readonly string[] }
  keeper: string
  byKeeper: KeeperIdentityConnections['byKeeper']
  onKeeper: (keeper: string) => void
  onClose: () => void
}) {
  const { providerId, providerLabel, inspectableKeepers } = service
  const title = useId()
  const picker = useRef<HTMLSelectElement>(null)
  const connections = byKeeper.get(keeper)
  if (!connections) return null
  return createPortal(html`
    <${DialogOverlay} labelledBy=${title} initialFocusRef=${picker} onClose=${onClose}
      overlayClass="catalog-overlay" panelClass="catalog-panel">
      <header>
        <div className="catalog-row">
          <h2 id=${title}>
            <${IdentityMark} providerId=${providerId} providerLabel=${providerLabel} />
            <span>${providerLabel} 연결 점검</span>
          </h2>
          <button className="catalog-close" type="button" aria-label="닫기" onClick=${onClose}>
            <${X} size=${18} aria-hidden="true" />
          </button>
        </div>
        <div className="catalog-row">
          <label>Keeper
            <select ref=${picker} value=${keeper} aria-label="점검할 Keeper"
              onChange=${(e: Event) => onKeeper((e.currentTarget as HTMLSelectElement).value)}>
              ${inspectableKeepers.map(name => html`<option key=${name} value=${name}>${name}</option>`)}
            </select>
          </label>
          <a href=${'#' + keeperToolsPath(keeper, providerId)}>계정 설정 <${ArrowUpRight} size=${14} aria-hidden="true" /></a>
        </div>
      </header>
      <${CatalogDetails} key=${keeper} keeper=${keeper} provider=${providerId} connections=${connections} />
    <//>`, document.body)
}
