import { useId, type KeyboardEvent as ReactKeyboardEvent } from 'react'
import { Link2, RefreshCw } from 'lucide-react'
import { IdentityMark } from '../../components/common/identity-mark'
import { html } from '../../lib/html'
import { GOOGLE_WORKSPACE_SERVICES } from '../../lib/google-workspace'
import { focusNavigationControl } from '../../lib/keyboard'
import { DEFAULT_ACCOUNT } from '../../lib/oauth-account'
import { isRecord } from '../../lib/type-guards'
import { connectorTimelinePath, keeperToolsPath } from '../../routes/paths'
import { formatVolumeBytes } from '../shared-storage'

const GOOGLE_WORKSPACE_SIBLING_ORDER = GOOGLE_WORKSPACE_SERVICES.filter(id => id !== 'googledrive')

const GOOGLE_WORKSPACE_SIBLING_SET: ReadonlySet<string> = new Set(GOOGLE_WORKSPACE_SIBLING_ORDER)

const QUOTA_WARN_PERCENT = 80
const QUOTA_BAD_PERCENT = 90
const OAUTH_ACCOUNT_MAX_LENGTH = 24
const OAUTH_ACCOUNT_PATTERN = /^[a-z0-9][a-z0-9-]{0,23}$/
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
  readonly attachedAccounts: readonly string[]
  readonly accountToolCounts: Readonly<Record<string, number>>
  readonly accountProblems: Readonly<Record<string, string>>
  readonly accountsProblem: string | null
  readonly filedAppAccounts: readonly string[]
  readonly appProblems: Readonly<Record<string, string>>
  readonly appsProblem: string | null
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

/** Matches server [Keeper_oauth_account.of_string] rules for secondary account names. */
export function validateSecondaryAccountName(raw: string):
  | { readonly ok: true; readonly value: string }
  | { readonly ok: false; readonly message: string } {
  const value = raw.trim().toLowerCase()
  if (value.length === 0) {
    return { ok: false, message: '계정 별칭을 입력하세요 (예: yhhjsjmk, kidsnote).' }
  }
  if (value === DEFAULT_ACCOUNT) {
    return { ok: false, message: 'default는 기본 계정 이름입니다. 다른 별칭을 입력하세요.' }
  }
  if (value.length > OAUTH_ACCOUNT_MAX_LENGTH) {
    return { ok: false, message: `계정 별칭은 최대 ${OAUTH_ACCOUNT_MAX_LENGTH}자까지 가능합니다.` }
  }
  if (!OAUTH_ACCOUNT_PATTERN.test(value)) {
    return { ok: false, message: '영문 소문자, 숫자, 하이픈(-)만 사용할 수 있고 영문 소문자·숫자로 시작해야 합니다.' }
  }
  return { ok: true, value }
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
    const accountToolCounts: Record<string, number> = {}
    const accountProblems: Record<string, string> = {}
    const attachedAccounts: string[] = []
    const itemProblem = asStr(item.problem)
    if (itemProblem) {
      accountProblems[DEFAULT_ACCOUNT] = itemProblem
    }
    if (item.attached === true && !itemProblem) {
      attachedAccounts.push(DEFAULT_ACCOUNT)
      accountToolCounts[DEFAULT_ACCOUNT] = tools.length
    }
    const otherAccounts: string[] = []
    if (Array.isArray(item.accounts)) {
      for (const entry of item.accounts) {
        if (!isRecord(entry)) continue
        const name = asStr(entry.account)
        if (!name) continue
        const entryProblem = asStr(entry.problem)
        if (entryProblem) {
          accountProblems[name] = entryProblem
          continue
        }
        if (name === DEFAULT_ACCOUNT && itemProblem) continue
        if (typeof entry.tool_count === 'number' && Number.isFinite(entry.tool_count) && entry.tool_count >= 0) {
          accountToolCounts[name] = entry.tool_count
        }
        if (!attachedAccounts.includes(name)) attachedAccounts.push(name)
        if (name !== DEFAULT_ACCOUNT && !otherAccounts.includes(name)) otherAccounts.push(name)
      }
    }
    const filedAppAccounts: string[] = []
    const appProblems: Record<string, string> = {}
    if (Array.isArray(item.apps)) {
      for (const entry of item.apps) {
        if (!isRecord(entry)) continue
        const name = asStr(entry.account)
        if (!name || !isRecord(entry.app_state)) continue
        if (entry.app_state.kind === 'on_file' && !filedAppAccounts.includes(name)) {
          filedAppAccounts.push(name)
        } else if (entry.app_state.kind === 'problem') {
          appProblems[name] = asStr(entry.app_state.problem) ?? 'OAuth 앱 설정을 읽을 수 없습니다.'
        }
      }
    }
    const rowCbProblem = isRecord(item.callback) ? asStr(item.callback.problem) : topCbProblem
    const appOnFile = isRecord(item.app_state) && item.app_state.kind === 'on_file'
    if (appOnFile && !filedAppAccounts.includes(DEFAULT_ACCOUNT)) {
      filedAppAccounts.unshift(DEFAULT_ACCOUNT)
    }
    const appProblem = isRecord(item.app_state) && item.app_state.kind === 'problem'
      ? (asStr(item.app_state.problem) ?? 'OAuth 앱 설정을 읽을 수 없습니다.')
      : null
    if (appProblem && !appProblems[DEFAULT_ACCOUNT]) {
      appProblems[DEFAULT_ACCOUNT] = appProblem
    }
    byId.set(id, {
      id,
      label: asStr(item.provider_label) ?? id,
      attached: item.attached === true && !itemProblem,
      enabled: typeof item.enabled === 'boolean' ? item.enabled : null,
      toolCount: tools.length,
      alsoOn,
      otherAccounts,
      attachedAccounts,
      accountToolCounts,
      accountProblems,
      accountsProblem: asStr(item.accounts_problem),
      filedAppAccounts,
      appProblems,
      appsProblem: asStr(item.apps_problem),
      appOnFile,
      appProblem,
      callbackProblem: rowCbProblem,
      problem: itemProblem,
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
  account,
  showAccountBadge = false,
  previewKeeper,
  onSelectKeeper,
  selectKeeperDisabled = false,
  onDisconnectAccount,
  disconnectDisabled = false,
}: {
  readonly state: GoogleDriveQuotaState
  readonly refreshing: boolean
  readonly onRefresh: () => void
  readonly account?: string
  readonly showAccountBadge?: boolean
  readonly previewKeeper?: string
  readonly onSelectKeeper?: (keeper: string) => void
  readonly selectKeeperDisabled?: boolean
  readonly onDisconnectAccount?: (account: string) => void
  readonly disconnectDisabled?: boolean
}) {
  const accountLabel = account ?? DEFAULT_ACCOUNT
  const isPreview = previewKeeper !== undefined

  if (state.kind === 'idle') return null
  if (state.kind === 'loading') {
    if (isPreview) return null
    return html`
      <div className="storage-drive-quota" aria-busy="true">
        <p className="storage-volume-note" role="status">
          ${showAccountBadge ? `[${accountLabel}] ` : ''}Google Drive 클라우드 용량을 확인하는 중입니다…
        </p>
      </div>
    `
  }

  const { quota } = state
  if (quota.kind === 'not_attached') return null

  if (quota.kind === 'error') {
    return html`
      <div className="storage-drive-quota storage-quota-error" role="alert">
        <span className="storage-warning">
          ${isPreview ? `[${previewKeeper}] ` : showAccountBadge ? `[${accountLabel}] ` : ''}클라우드 용량을 불러오지 못했습니다: ${quota.reason}
        </span>
        <span className="storage-actions">
          ${isPreview && onSelectKeeper && html`
            <button type="button" className="btn-ghost storage-quota-refresh"
              disabled=${selectKeeperDisabled}
              onClick=${() => onSelectKeeper(previewKeeper)}>
              ${previewKeeper} 관리하기
            </button>
          `}
          <button type="button" className="btn-ghost storage-quota-refresh"
            disabled=${refreshing}
            aria-label=${showAccountBadge ? `${accountLabel} Google Drive 용량 다시 확인` : 'Google Drive 용량 다시 확인'}
            onClick=${onRefresh}>
            <${RefreshCw} size=${13} aria-hidden="true" />
            다시 확인
          </button>
          ${!isPreview && onDisconnectAccount && accountLabel !== DEFAULT_ACCOUNT && html`
            <button type="button" className="btn-ghost storage-quota-refresh"
              disabled=${disconnectDisabled}
              aria-label=${`${accountLabel} Google Drive 해제`}
              onClick=${() => onDisconnectAccount(accountLabel)}>해제</button>
          `}
        </span>
      </div>
    `
  }

  const details: string[] = []
  if (quota.email) details.push(quota.email)
  if (quota.usageInDriveBytes !== null) details.push(`드라이브 ${formatVolumeBytes(quota.usageInDriveBytes)}`)
  if (quota.usageInTrashBytes !== null) details.push(`휴지통 ${formatVolumeBytes(quota.usageInTrashBytes)}`)

  const badgeRow = (showAccountBadge || isPreview) && html`
    <div className="storage-quota-meta-bar">
      <span className="storage-quota-meta-left">
        ${showAccountBadge && html`<code className="storage-account-pill">${accountLabel}</code>`}
        ${isPreview && html`
          <span className="storage-volume-note">${previewKeeper} 연결 계정 기준</span>
        `}
      </span>
      <span className="storage-actions">
        ${isPreview && onSelectKeeper && html`
          <button type="button" className="btn-ghost storage-quota-refresh"
            disabled=${selectKeeperDisabled}
            onClick=${() => onSelectKeeper(previewKeeper)}>
            ${previewKeeper} 관리하기
          </button>
        `}
        ${!isPreview && onDisconnectAccount && accountLabel !== DEFAULT_ACCOUNT && html`
          <button type="button" className="btn-ghost storage-quota-refresh"
            disabled=${disconnectDisabled}
            aria-label=${`${accountLabel} Google Drive 해제`}
            onClick=${() => onDisconnectAccount(accountLabel)}>
            해제
          </button>
        `}
      </span>
    </div>
  `

  const refreshAria = showAccountBadge
    ? `${accountLabel} Google Drive 용량 새로고침`
    : 'Google Drive 용량 새로고침'
  const meterAria = showAccountBadge
    ? `${accountLabel} Google Drive 클라우드 용량 사용률`
    : isPreview
      ? `${previewKeeper} Google Drive 클라우드 용량 사용률`
      : 'Google Drive 클라우드 용량 사용률'

  if (quota.unlimited || quota.limitBytes === null) {
    return html`
      <div className="storage-drive-quota storage-volume"
        data-testid=${accountLabel === DEFAULT_ACCOUNT ? 'google-drive-quota-meter' : `google-drive-quota-meter-${accountLabel}`}
        title=${`${exactBytes.format(quota.usageBytes)} 바이트 사용 중`}>
        ${badgeRow}
        <div className="storage-volume-top">
          <span className="tnum">
            <strong>${formatVolumeBytes(quota.usageBytes)} 사용 중</strong>
            <span className="storage-volume-total"> · 무제한 요금제</span>
          </span>
          <button type="button" className="btn-ghost storage-quota-refresh"
            disabled=${refreshing}
            aria-label=${refreshAria}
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
      data-testid=${accountLabel === DEFAULT_ACCOUNT ? 'google-drive-quota-meter' : `google-drive-quota-meter-${accountLabel}`}
      title=${`${exactBytes.format(quota.usageBytes)} 바이트 사용 중 · ${exactBytes.format(availableBytes)} 바이트 남음 · ${exactBytes.format(quota.limitBytes)} 바이트 전체`}>
      ${badgeRow}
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
            aria-label=${refreshAria}
            onClick=${onRefresh}>
            <${RefreshCw} size=${13} aria-hidden="true" />
            새로고침
          </button>
        </span>
      </div>
      <div className="storage-volume-track" role="meter" aria-label=${meterAria}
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
  driveAccounts,
  availableAccounts,
  activeAccount,
  onSelectAccount,
  busy,
  onConnect,
}: {
  readonly keeper: string
  readonly services: readonly GoogleWorkspaceServiceRow[]
  readonly driveAccounts: readonly string[]
  readonly availableAccounts: readonly string[]
  readonly activeAccount: string
  readonly onSelectAccount: (account: string) => void
  readonly busy: boolean
  readonly onConnect: (providerId: string, label: string, account: string) => void
}) {
  const tabIdPrefix = useId()
  if (services.length === 0) return null
  const driveHasActive = driveAccounts.includes(activeAccount)
  const attachedTotal = services.filter(svc => {
    const catalogProblem = svc.accountsProblem ?? svc.accountProblems[activeAccount] ?? (activeAccount === DEFAULT_ACCOUNT ? svc.problem : null)
    return !catalogProblem && svc.attachedAccounts.includes(activeAccount)
  }).length + (driveHasActive ? 1 : 0)
  const totalCount = services.length + 1
  const multiAccount = availableAccounts.length > 1
  const activeTabId = `${tabIdPrefix}-tab-${activeAccount}`
  const panelId = `${tabIdPrefix}-panel`

  return html`
    <section className="storage-gws-suite" data-testid="google-workspace-suite" aria-label="Google Workspace 연동 현황">
      <div className="storage-gws-head">
        <span>
          <strong>Google Workspace 연동</strong>
          <span className="storage-note">
            ${' '}· ${multiAccount ? `${activeAccount} 계정` : '같은 Google OAuth 앱으로 연결'} (${attachedTotal}/${totalCount})
          </span>
        </span>
        <span className="storage-gws-head-right">
          ${multiAccount && html`
            <span className="storage-account-tabs" role="tablist" aria-label="Google Workspace 대상 계정"
              onKeyDown=${(event: ReactKeyboardEvent) => focusNavigationControl(event, '[role="tab"]', 'horizontal')}>
              ${availableAccounts.map(acct => {
                const isSelected = acct === activeAccount
                return html`
                  <button key=${acct} id=${`${tabIdPrefix}-tab-${acct}`} type="button" role="tab"
                    className=${isSelected ? 'storage-account-tab is-active' : 'storage-account-tab'}
                    aria-selected=${isSelected ? 'true' : 'false'}
                    aria-controls=${panelId}
                    tabIndex=${isSelected ? 0 : -1}
                    onClick=${() => onSelectAccount(acct)}>
                    ${acct}
                  </button>
                `
              })}
            </span>
          `}
          <a className="storage-gws-link" href=${'#' + connectorTimelinePath({ kind: 'tools', keeper })}>
            커넥터 타임라인 ↗
          </a>
        </span>
      </div>
      <div className="storage-gws-grid"
        id=${multiAccount ? panelId : undefined}
        role=${multiAccount ? 'tabpanel' : undefined}
        aria-labelledby=${multiAccount ? activeTabId : undefined}>
        ${services.map(svc => {
          const activeCatalogProblem = svc.accountsProblem
            ?? svc.accountProblems[activeAccount]
            ?? (activeAccount === DEFAULT_ACCOUNT ? svc.problem : null)
          const activeAppProblem = (activeAccount !== DEFAULT_ACCOUNT ? svc.appsProblem : null)
            ?? svc.appProblems[activeAccount]
            ?? null
          const attachedForActive = !activeCatalogProblem && svc.attachedAccounts.includes(activeAccount)
          const connectedAnyAccount = svc.attachedAccounts.length > 0
          const hasAppForActive = svc.filedAppAccounts.includes(activeAccount)
            || (activeAccount === DEFAULT_ACCOUNT && svc.appOnFile)
          const canConnect = !attachedForActive && hasAppForActive && !activeCatalogProblem && !activeAppProblem && !svc.callbackProblem
          const activeTools = svc.accountToolCounts[activeAccount] ?? (activeAccount === DEFAULT_ACCOUNT ? svc.toolCount : 0)
          const statusText = activeCatalogProblem
            ? '설정 확인'
            : activeAppProblem
              ? '앱 오류'
              : attachedForActive
                ? svc.switchProblem
                  ? '스위치 확인'
                  : svc.enabled === false
                    ? '일시 중지'
                    : multiAccount
                      ? `연결됨${activeTools > 0 ? ` · 도구 ${activeTools}개` : ''}`
                      : svc.otherAccounts.length > 0
                        ? `연결됨 · 계정 ${svc.attachedAccounts.length}개`
                        : `연결됨 · 도구 ${activeTools}개`
                : connectedAnyAccount && !multiAccount
                  ? `연결됨 · 계정 ${svc.attachedAccounts.length}개`
                  : '미연결'
          const statusClass = activeCatalogProblem || activeAppProblem || (attachedForActive && svc.switchProblem)
            ? 'storage-warning'
            : attachedForActive || (connectedAnyAccount && !multiAccount)
              ? svc.enabled === false ? 'storage-warning' : 'storage-verified'
              : 'storage-note'
          const connectAria = activeAccount === DEFAULT_ACCOUNT
            ? `${svc.label} OAuth로 바로 연결`
            : `${svc.label} (${activeAccount}) OAuth로 바로 연결`
          return html`
            <div key=${svc.id} className="storage-gws-item" data-gws-provider=${svc.id}>
              <div className="storage-gws-item-top">
                <span className="identity-named">
                  <${IdentityMark} providerId=${svc.id} providerLabel=${svc.label} />
                  <strong>${svc.label}</strong>
                </span>
                <span className=${statusClass} title=${activeAppProblem ?? activeCatalogProblem ?? svc.switchProblem ?? undefined}>${statusText}</span>
              </div>
              <div className="storage-gws-item-foot">
                ${svc.alsoOn.length > 0
                  ? html`<span className="storage-note" title=${svc.alsoOn.join(', ')}>외 ${svc.alsoOn.length}명 연결</span>`
                  : html`<span />`}
                <span className="storage-gws-actions">
                  ${canConnect && html`
                    <button type="button" className="btn-ghost storage-gws-connect"
                      disabled=${busy}
                      aria-label=${connectAria}
                      onClick=${() => onConnect(svc.id, svc.label, activeAccount)}>
                      <${Link2} size=${12} aria-hidden="true" />
                      연결
                    </button>
                  `}
                  ${(attachedForActive || connectedAnyAccount) && html`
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
    </section>
  `
}
