import { Link2, RefreshCw } from 'lucide-react'
import { IdentityMark } from '../../components/common/identity-mark'
import { html } from '../../lib/html'
import { DEFAULT_ACCOUNT } from '../../lib/oauth-account'
import { isRecord } from '../../lib/type-guards'
import { connectorTimelinePath, keeperToolsPath } from '../../routes/paths'
import { formatVolumeBytes } from '../shared-storage'

const GOOGLE_WORKSPACE_SIBLING_ORDER = [
  'googledocs',
  'googlesheets',
  'googleslides',
  'gmail',
  'googlecalendar',
  'googlecontacts',
  'googlechat',
] as const

const GOOGLE_WORKSPACE_SIBLING_SET: ReadonlySet<string> = new Set(GOOGLE_WORKSPACE_SIBLING_ORDER)

const QUOTA_WARN_PERCENT = 80
const QUOTA_BAD_PERCENT = 90
const exactBytes = new Intl.NumberFormat('ko-KR')

export type GoogleDriveQuota =
  | {
    readonly kind: 'ok'
    readonly usageBytes: number
    readonly limitBytes: number | null
    readonly usageInDriveBytes: number | null
    readonly usageInTrashBytes: number | null
    readonly unlimited: boolean
    readonly email: string | null
    readonly displayName: string | null
  }
  | { readonly kind: 'not_attached' }
  | { readonly kind: 'error'; readonly reason: string }

export type GoogleDriveQuotaState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'loaded'; readonly quota: GoogleDriveQuota }

export interface GoogleWorkspaceServiceRow {
  readonly id: string
  readonly label: string
  readonly attached: boolean
  readonly enabled: boolean | null
  readonly toolCount: number
  readonly alsoOn: readonly string[]
  readonly otherAccounts: readonly string[]
  readonly appOnFile: boolean
  readonly appProblem: string | null
  readonly callbackProblem: string | null
  readonly problem: string | null
  readonly switchProblem: string | null
}

function asStr(v: unknown): string | null {
  return typeof v === 'string' && v.trim().length > 0 ? v.trim() : null
}

function parseNonNegativeBytes(raw: unknown): number | null {
  if (typeof raw === 'number') {
    return Number.isSafeInteger(raw) && raw >= 0 ? raw : null
  }
  if (typeof raw === 'string') {
    const trimmed = raw.trim()
    if (!/^\d+$/.test(trimmed)) return null
    const parsed = Number(trimmed)
    return Number.isSafeInteger(parsed) && parsed >= 0 ? parsed : null
  }
  return null
}

export function decodeGoogleDriveQuota(raw: unknown): GoogleDriveQuota {
  if (!isRecord(raw)) {
    return { kind: 'error', reason: '클라우드 용량 응답 형식이 올바르지 않습니다.' }
  }
  if (raw.status === 'not_attached') {
    return { kind: 'not_attached' }
  }
  if (raw.status === 'error') {
    return { kind: 'error', reason: asStr(raw.reason) ?? 'Google Drive 용량을 조회하지 못했습니다.' }
  }
  if (raw.status === 'ok') {
    const usageBytes = parseNonNegativeBytes(raw.usage_bytes)
    if (usageBytes === null) {
      return { kind: 'error', reason: 'Google Drive 사용량 바이트 값을 해석하지 못했습니다.' }
    }
    if (typeof raw.unlimited !== 'boolean') {
      return { kind: 'error', reason: 'Google Drive 요금제 한도 구분 값이 올바르지 않습니다.' }
    }
    const unlimited = raw.unlimited
    const limitBytes = raw.limit_bytes === null || raw.limit_bytes === undefined
      ? null
      : parseNonNegativeBytes(raw.limit_bytes)
    if (!unlimited && limitBytes === null) {
      return { kind: 'error', reason: 'Google Drive 전체 용량 바이트 값을 해석하지 못했습니다.' }
    }
    return {
      kind: 'ok',
      usageBytes,
      limitBytes: unlimited ? null : limitBytes,
      usageInDriveBytes: parseNonNegativeBytes(raw.usage_in_drive_bytes),
      usageInTrashBytes: parseNonNegativeBytes(raw.usage_in_trash_bytes),
      unlimited,
      email: asStr(raw.email),
      displayName: asStr(raw.display_name),
    }
  }
  return { kind: 'error', reason: '알 수 없는 클라우드 용량 응답 상태입니다.' }
}

export function decodeGoogleWorkspaceSuiteRows(raw: unknown): readonly GoogleWorkspaceServiceRow[] {
  if (!isRecord(raw) || !Array.isArray(raw.providers)) return []
  const topCbProblem = isRecord(raw.callback) ? asStr(raw.callback.problem) : null
  const byId = new Map<string, GoogleWorkspaceServiceRow>()
  for (const item of raw.providers) {
    if (!isRecord(item)) continue
    const id = asStr(item.provider)
    if (!id) continue
    const isGoogleSibling = id !== 'googledrive'
      && (item.client_group === 'google' || GOOGLE_WORKSPACE_SIBLING_SET.has(id))
    if (!isGoogleSibling) continue
    const tools = Array.isArray(item.tools) ? item.tools.filter(x => typeof x === 'string') : []
    const alsoOn = Array.isArray(item.also_on)
      ? item.also_on.filter((x): x is string => typeof x === 'string' && x.trim().length > 0)
      : []
    const otherAccounts = Array.isArray(item.accounts)
      ? item.accounts.flatMap(entry => {
        const name = isRecord(entry) ? asStr(entry.account) : null
        return name && name !== DEFAULT_ACCOUNT ? [name] : []
      })
      : []
    const rowCbProblem = isRecord(item.callback) ? asStr(item.callback.problem) : topCbProblem
    const appOnFile = isRecord(item.app_state) && item.app_state.kind === 'on_file'
    const appProblem = isRecord(item.app_state) && item.app_state.kind === 'problem'
      ? (asStr(item.app_state.problem) ?? 'OAuth 앱 설정을 읽을 수 없습니다.')
      : null
    byId.set(id, {
      id,
      label: asStr(item.provider_label) ?? id,
      attached: item.attached === true,
      enabled: typeof item.enabled === 'boolean' ? item.enabled : null,
      toolCount: tools.length,
      alsoOn,
      otherAccounts,
      appOnFile,
      appProblem,
      callbackProblem: rowCbProblem,
      problem: asStr(item.problem),
      switchProblem: asStr(item.switch_problem),
    })
  }
  const ordered: GoogleWorkspaceServiceRow[] = []
  for (const id of GOOGLE_WORKSPACE_SIBLING_ORDER) {
    const row = byId.get(id)
    if (row) {
      ordered.push(row)
      byId.delete(id)
    }
  }
  for (const extra of byId.values()) {
    ordered.push(extra)
  }
  return ordered
}

function quotaTone(usedPercent: number): 'ok' | 'warn' | 'bad' {
  if (usedPercent >= QUOTA_BAD_PERCENT) return 'bad'
  if (usedPercent >= QUOTA_WARN_PERCENT) return 'warn'
  return 'ok'
}

export function GoogleDriveQuotaMeter({
  state,
  refreshing,
  onRefresh,
}: {
  readonly state: GoogleDriveQuotaState
  readonly refreshing: boolean
  readonly onRefresh: () => void
}) {
  if (state.kind === 'idle') return null
  if (state.kind === 'loading') {
    return html`
      <div className="storage-drive-quota" aria-busy="true">
        <p className="storage-volume-note" role="status">Google Drive 클라우드 용량을 확인하는 중입니다…</p>
      </div>
    `
  }

  const { quota } = state
  if (quota.kind === 'not_attached') return null

  if (quota.kind === 'error') {
    return html`
      <div className="storage-drive-quota storage-quota-error" role="alert">
        <span className="storage-warning">클라우드 용량을 불러오지 못했습니다: ${quota.reason}</span>
        <button type="button" className="btn-ghost storage-quota-refresh"
          disabled=${refreshing}
          aria-label="Google Drive 용량 다시 확인"
          onClick=${onRefresh}>
          <${RefreshCw} size=${13} aria-hidden="true" />
          다시 확인
        </button>
      </div>
    `
  }

  const details: string[] = []
  if (quota.email) details.push(quota.email)
  if (quota.usageInDriveBytes !== null) details.push(`드라이브 ${formatVolumeBytes(quota.usageInDriveBytes)}`)
  if (quota.usageInTrashBytes !== null) details.push(`휴지통 ${formatVolumeBytes(quota.usageInTrashBytes)}`)

  if (quota.unlimited || quota.limitBytes === null) {
    return html`
      <div className="storage-drive-quota storage-volume"
        title=${`${exactBytes.format(quota.usageBytes)} 바이트 사용 중`}>
        <div className="storage-volume-top">
          <span className="tnum">
            <strong>${formatVolumeBytes(quota.usageBytes)} 사용 중</strong>
            <span className="storage-volume-total"> · 무제한 요금제</span>
          </span>
          <button type="button" className="btn-ghost storage-quota-refresh"
            disabled=${refreshing}
            aria-label="Google Drive 용량 새로고침"
            onClick=${onRefresh}>
            <${RefreshCw} size=${13} aria-hidden="true" />
            새로고침
          </button>
        </div>
        ${details.length > 0 && html`<p className="storage-volume-note">${details.join(' · ')}</p>`}
      </div>
    `
  }

  const availableBytes = Math.max(0, quota.limitBytes - quota.usageBytes)
  const usedPercent = quota.limitBytes === 0
    ? (quota.usageBytes > 0 ? 100 : 0)
    : Math.max(0, Math.min(100, (quota.usageBytes / quota.limitBytes) * 100))
  const usedText = usedPercent.toFixed(1)
  const tone = quotaTone(usedPercent)

  return html`
    <div className="storage-drive-quota storage-volume"
      data-testid="google-drive-quota-meter"
      title=${`${exactBytes.format(quota.usageBytes)} 바이트 사용 중 · ${exactBytes.format(availableBytes)} 바이트 남음 · ${exactBytes.format(quota.limitBytes)} 바이트 전체`}>
      <div className="storage-volume-top">
        <span className="tnum">
          <strong>${formatVolumeBytes(quota.usageBytes)} 사용 중</strong>
          <span className="storage-volume-total">
            ${' '}/ ${formatVolumeBytes(quota.limitBytes)} 전체 (${formatVolumeBytes(availableBytes)} 남음)
          </span>
        </span>
        <span className="storage-quota-top-right">
          <span className="storage-volume-pct tnum" data-tone=${tone}>사용률 ${usedText}%</span>
          <button type="button" className="btn-ghost storage-quota-refresh"
            disabled=${refreshing}
            aria-label="Google Drive 용량 새로고침"
            onClick=${onRefresh}>
            <${RefreshCw} size=${13} aria-hidden="true" />
            새로고침
          </button>
        </span>
      </div>
      <div className="storage-volume-track" role="meter" aria-label="Google Drive 클라우드 용량 사용률"
        aria-valuemin=${0} aria-valuemax=${100} aria-valuenow=${usedPercent} aria-valuetext=${`${usedText}%`}>
        <div className="storage-volume-fill" data-tone=${tone} style=${{ width: `${usedPercent}%` }} />
      </div>
      ${details.length > 0 && html`<p className="storage-volume-note">${details.join(' · ')}</p>`}
    </div>
  `
}

export function GoogleWorkspaceSuiteStrip({
  keeper,
  services,
  driveAttached,
  busy,
  onConnect,
}: {
  readonly keeper: string
  readonly services: readonly GoogleWorkspaceServiceRow[]
  readonly driveAttached: boolean
  readonly busy: boolean
  readonly onConnect: (providerId: string, label: string) => void
}) {
  if (services.length === 0) return null
  const attachedTotal = services.filter(s => s.attached || s.otherAccounts.length > 0).length + (driveAttached ? 1 : 0)
  const totalCount = services.length + 1

  return html`
    <div className="storage-gws-suite" data-testid="google-workspace-suite" aria-label="Google Workspace 연동 현황">
      <div className="storage-gws-head">
        <span>
          <strong>Google Workspace 연동</strong>
          <span className="storage-note"> · 같은 Google OAuth 앱으로 연결 (${attachedTotal}/${totalCount})</span>
        </span>
        <a className="storage-gws-link" href=${'#' + connectorTimelinePath({ kind: 'tools', keeper })}>
          커넥터 타임라인 ↗
        </a>
      </div>
      <div className="storage-gws-grid">
        ${services.map(svc => {
          const connectedAnyAccount = svc.attached || svc.otherAccounts.length > 0
          const accountCount = (svc.attached ? 1 : 0) + svc.otherAccounts.length
          const canConnect = !svc.attached && svc.appOnFile && !svc.problem && !svc.appProblem && !svc.callbackProblem
          const statusText = svc.problem
            ? '설정 확인'
            : svc.appProblem
              ? '앱 오류'
              : connectedAnyAccount
                ? svc.switchProblem
                  ? '스위치 확인'
                  : svc.enabled === false
                    ? '일시 중지'
                    : svc.otherAccounts.length > 0
                      ? `연결됨 · 계정 ${accountCount}개`
                      : `연결됨 · 도구 ${svc.toolCount}개`
                : '미연결'
          const statusClass = svc.problem || svc.appProblem || svc.switchProblem
            ? 'storage-warning'
            : connectedAnyAccount
              ? svc.enabled === false ? 'storage-warning' : 'storage-verified'
              : 'storage-note'
          return html`
            <div key=${svc.id} className="storage-gws-item" data-gws-provider=${svc.id}>
              <div className="storage-gws-item-top">
                <span className="identity-named">
                  <${IdentityMark} providerId=${svc.id} providerLabel=${svc.label} />
                  <strong>${svc.label}</strong>
                </span>
                <span className=${statusClass} title=${svc.appProblem ?? svc.problem ?? undefined}>${statusText}</span>
              </div>
              <div className="storage-gws-item-foot">
                ${svc.alsoOn.length > 0
                  ? html`<span className="storage-note" title=${svc.alsoOn.join(', ')}>외 ${svc.alsoOn.length}명 연결</span>`
                  : html`<span />`}
                <span className="storage-gws-actions">
                  ${canConnect && html`
                    <button type="button" className="btn-ghost storage-gws-connect"
                      disabled=${busy}
                      aria-label=${`${svc.label} OAuth로 바로 연결`}
                      onClick=${() => onConnect(svc.id, svc.label)}>
                      <${Link2} size=${12} aria-hidden="true" />
                      연결
                    </button>
                  `}
                  ${connectedAnyAccount && html`
                    <a className="storage-gws-link"
                      href=${'#' + connectorTimelinePath({ kind: 'service', service: svc.id, keeper })}>활동</a>
                  `}
                  <a className="storage-gws-link"
                    href=${'#' + keeperToolsPath(keeper, svc.id)}>설정</a>
                </span>
              </div>
            </div>
          `
        })}
      </div>
    </div>
  `
}
