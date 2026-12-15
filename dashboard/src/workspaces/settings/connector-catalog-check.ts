import { CircleAlert, CircleCheck, ScanLine } from 'lucide-react'
import { html } from '../../lib/html'
import { DEFAULT_ACCOUNT } from '../../lib/oauth-account'
import { isRecord } from '../../lib/type-guards'
import type { KeeperAttachedAccount } from '../keepers/types'
import { ActivityTime } from './connector-activity'
import { commonCheckIssues, useConnectionCheck } from './use-connection-check'

const issues = {
  ...commonCheckIssues,
  expired: '이 계정의 인증이 만료됐습니다. Keeper 설정에서 로그인 상태를 확인하세요.',
  not_attached: '등록된 목록이 없습니다. Keeper 설정에서 계정을 다시 확인하세요.',
  unreadable: '저장한 목록이나 설정을 읽을 수 없습니다. Keeper 설정을 확인하세요.',
  credential_unavailable: '이 계정으로 인증할 수 없습니다. Keeper 설정에서 로그인을 확인하세요.',
  unauthorized: '서비스에서 인증을 거부했습니다. Keeper 설정에서 다시 로그인하세요.',
  forbidden: '목록 조회가 거부됐습니다. 이 계정의 서비스 권한을 확인하세요.',
  refused: '서버가 목록 요청을 거부했습니다. MCP 서버 설정을 확인하세요.',
  input_required: '추가 입력이 필요해 점검을 중단했습니다. 서비스 로그인을 확인하세요.',
  invalid_response: 'MCP 응답을 읽을 수 없습니다. 서버의 프로토콜 버전을 확인하세요.',
  timeout: '서버 응답 시간이 초과됐습니다. 잠시 뒤 다시 점검하세요.',
} as const

type Target = { keeper: string; provider: string; account: string }
type Listing = { status: 'listed'; date: Date; protocol: string; stored: number; live: number; added: number; removed: number }
type Result = Listing | { status: keyof typeof issues; date: Date }

function isCount(value: unknown): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0
}

export function decodeCatalogCheck(raw: unknown, target: Target): Result {
  if (isRecord(raw) && raw.schema === 'masc.mcp_catalog_check.v1'
    && raw.keeper === target.keeper && raw.provider === target.provider && raw.account === target.account
    && typeof raw.checked_at === 'string' && Number.isFinite(Date.parse(raw.checked_at))) {
    const date = new Date(raw.checked_at)
    const { status, protocol, stored, live, added, removed } = raw
    if (status === 'listed' && typeof protocol === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(protocol)
      && isCount(stored) && isCount(live) && isCount(added) && isCount(removed)
      && added <= live && removed <= stored && stored - removed === live - added) {
      return { status, date, protocol, stored, live, added, removed }
    }
    if (typeof status === 'string' && Object.prototype.hasOwnProperty.call(issues, status)) {
      return { status: status as keyof typeof issues, date }
    }
  }
  throw new Error('점검한 계정과 응답이 일치하지 않습니다.')
}

function report(result: Result, openingCount: number) {
  const listed = result.status === 'listed'
  const Icon = listed && result.live > 0 ? CircleCheck : CircleAlert
  return html`<div className="catalog-result" data-tone=${listed && result.live > 0 ? 'ok' : 'warn'}>
    <${Icon} size=${16} aria-hidden="true" />
    <div>
      ${listed ? html`
        <strong>목록 응답 · 서버 ${result.live}개 · 점검 시 저장본 ${result.stored}개</strong>
        ${result.added || result.removed
          ? html`<p>서버에만 ${result.added}개 · 저장본에만 ${result.removed}개</p>`
          : result.live > 0 && html`<p>점검 시점의 저장본과 도구 이름이 일치합니다.</p>`}
        ${result.live === 0 && html`<p>서버가 제공한 도구가 없습니다.</p>`}
        ${result.stored !== openingCount && html`<p data-tone="warn">처음 읽은 수와 다릅니다. 창을 다시 열어 확인하세요.</p>`}
        <small>MCP ${result.protocol} · <${ActivityTime} date=${result.date} /></small>
      ` : html`<span>${issues[result.status]}</span><small><${ActivityTime} date=${result.date} /></small>`}
    </div>
  </div>`
}

export function AccountCheck({ entry, keeper, provider }: {
  entry: KeeperAttachedAccount; keeper: string; provider: string
}) {
  const { account } = entry
  const target = { keeper, provider, account }
  const { progress, run } = useConnectionCheck('/api/v1/keepers/oauth/check-tools',
    target, raw => decodeCatalogCheck(raw, target))
  const checking = progress.kind === 'checking'
  const label = account === DEFAULT_ACCOUNT ? '기본 계정' : account
  return html`<li className="catalog-account">
    <div className="catalog-row">
      <div>
        <strong>${label}</strong>
        ${entry.kind === 'held' ? html`
          <small>조회 시 저장본 ${entry.toolCount}개${entry.discoveredAt
            ? html` · <${ActivityTime} date=${new Date(entry.discoveredAt * 1000)} />` : ''}</small>
        ` : html`<small data-tone="warn">저장한 목록을 읽을 수 없습니다.</small>`}
      </div>
      ${entry.kind === 'held' && html`
        <button type="button" className="catalog-test" aria-label=${label + ' 목록 점검'}
          aria-busy=${checking} disabled=${checking} onClick=${run}>
          <${ScanLine} size=${15} aria-hidden="true" />${checking ? '점검 중…' : '목록 점검'}
        </button>`}
    </div>
    <div role="status" aria-live="polite">
      ${entry.kind === 'held' && progress.kind === 'done' && report(progress.value, entry.toolCount)}
      ${progress.kind === 'error' && html`
        <div className="catalog-result" data-tone="warn">
          <${CircleAlert} size=${16} aria-hidden="true" />
          점검 결과를 받지 못했습니다. 권한과 로그인 상태를 확인하고 다시 시도하세요.
        </div>`}
    </div>
  </li>`
}
