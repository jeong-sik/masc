import { useEffect, useState } from 'react'
import { ScanLine, Search } from 'lucide-react'
import { IdentityMark } from '../../components/common/identity-mark'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { authSession } from '../../core/auth'
import { RETAINED_VALUE_NOTE, type Observed } from '../../core/resource-cache'
import { html } from '../../lib/html'
import { GOOGLE_WORKSPACE_SERVICES } from '../../lib/google-workspace'
import { readFailureMessage } from '../../lib/read-failure'
import { connectorTimelinePath, keeperToolsPath } from '../../routes/paths'
import {
  identityConnectionsFailure,
  identityConnectionsOf,
  loadKeeperIdentityConnections,
  readKeeperIdentityConnections,
  useKeeperIdentityConnections,
  useLastIdentityConnections,
  type KeeperIdentityConnections,
} from '../keepers/keeper-identity-connections'
import { timelinePreferenceKey } from '../keepers/connector-timeline-preferences'
import { ConnectorCatalog } from './connector-catalog'
import './connectors-panel.css'

const GOOGLE_ORDER_INDEX: ReadonlyMap<string, number> = new Map(
  GOOGLE_WORKSPACE_SERVICES.map((id, index) => [id, index]),
)

interface ServiceAggregate {
  readonly providerId: string
  readonly providerLabel: string
  readonly isGoogleWorkspace: boolean
  readonly onKeepers: readonly string[]
  readonly offKeepers: readonly string[]
  readonly unreadableKeepers: readonly string[]
  readonly inspectableKeepers: readonly string[]
}

function aggregateConnections(
  read: Observed<KeeperIdentityConnections>, keepers: readonly string[],
): readonly ServiceAggregate[] {
  const map = new Map<
    string,
    {
      label: string
      on: Set<string>
      off: Set<string>
      unreadable: Set<string>
    }
  >()
  for (const keeper of keepers) {
    for (const conn of identityConnectionsOf(read, keeper)) {
      let bucket = map.get(conn.providerId)
      if (!bucket) {
        bucket = {
          label: conn.providerLabel || conn.providerId,
          on: new Set(),
          off: new Set(),
          unreadable: new Set(),
        }
        map.set(conn.providerId, bucket)
      }
      if (conn.state.kind === 'on') bucket.on.add(keeper)
      else if (conn.state.kind === 'off') bucket.off.add(keeper)
      else bucket.unreadable.add(keeper)
    }
  }

  const list: ServiceAggregate[] = []
  for (const [providerId, bucket] of map) {
    const onKeepers = [...bucket.on].sort()
    const unreadableKeepers = [...bucket.unreadable].sort()
    list.push({
      providerId,
      providerLabel: bucket.label,
      isGoogleWorkspace: GOOGLE_ORDER_INDEX.has(providerId),
      onKeepers,
      offKeepers: [...bucket.off].sort(),
      unreadableKeepers,
      // A single unreadable sibling masks a service in the roster. Only
      // the per-account read can show which other catalogs are usable.
      inspectableKeepers: [...onKeepers, ...unreadableKeepers],
    })
  }
  list.sort((a, b) => {
    const ai = GOOGLE_ORDER_INDEX.get(a.providerId)
    const bi = GOOGLE_ORDER_INDEX.get(b.providerId)
    if (ai !== undefined && bi !== undefined) return ai - bi
    if (ai !== undefined) return -1
    if (bi !== undefined) return 1
    return a.providerLabel.localeCompare(b.providerLabel)
  })
  return list
}

function rememberedKeeper(key: string | null): string {
  try { return key ? window.localStorage.getItem(key) ?? '' : '' } catch { return '' }
}

/**
 * The services the listed Keepers are attached to, service by service. The answer is the one the roster
 * draws its marks from, and nothing of it is kept here. It is about every Keeper on the roster: only the
 * ones in `keeperNames` are offered.
 */
export function ConnectorOAuthSummary({
  keeperNames,
  canAdmin,
  canManage,
  preferred,
}: {
  readonly keeperNames: readonly string[]
  readonly canAdmin: boolean
  readonly canManage: boolean
  readonly preferred?: string
}) {
  useKeeperIdentityConnections(true)
  const read = useLastIdentityConnections(readKeeperIdentityConnections())
  // The roster can have read them a moment ago. Opening the list asks again: a switch made elsewhere is not announced.
  // An older answer is already being read again by now, which its mark tells.
  useEffect(() => {
    const last = readKeeperIdentityConnections()
    if (last.kind === 'value' && !last.stale) void loadKeeperIdentityConnections('manual')
  }, [])
  const failure = identityConnectionsFailure(read)
  const preference = timelinePreferenceKey(authSession.value)
  const key = preference && preference + '.settings.keeper'
  const [filter, setFilter] = useState(() => preferred || rememberedKeeper(key))
  const [opened, inspect] = useState<{ readonly service: string; readonly keeper: string } | null>(null)
  const [query, search] = useState('')
  if (keeperNames.length === 0) return null

  // The server gives a Keeper this session may not read no row, so a listed name can be missing here.
  const options = read.kind === 'value' ? keeperNames.filter(name => read.data.byKeeper.has(name)).sort() : []
  const missing = !!filter && !options.includes(filter)
  const services = aggregateConnections(read, filter ? options.filter(name => name === filter) : options)
  function chooseKeeper(name: string) {
    if (name && !options.includes(name)) return
    inspect(null)
    setFilter(name)
    // Persist only an explicit choice, never typed search or account data.
    try {
      if (key && name) window.localStorage.setItem(key, name)
      else if (key) window.localStorage.removeItem(key)
    } catch { /* Storage can be disabled. The current view still works. */ }
  }

  const needle = query.trim().toLowerCase()
  const visible = needle ? services.filter(svc =>
    [svc.providerId, svc.providerLabel].some(name => name.toLowerCase().includes(needle))) : services
  const canInspect = canAdmin && canManage
  const active = canInspect && opened
    ? visible.find(svc => svc.providerId === opened.service && svc.inspectableKeepers.includes(opened.keeper)) : undefined
  // An opened account stays open while the services are read again. Once a read ends without its service it
  // is forgotten while rendering, so that it does not open by itself when the service is back.
  if (opened && read.kind !== 'loading' && !active) inspect(null)
  // The first read is out, or a service or the roster changed and the list stays while a newer one is read.
  const reading = read.kind === 'loading' || (read.kind === 'value' && read.stale && !failure)
  const refresh = () => loadKeeperIdentityConnections('manual')
  const googleCount = services.filter(s => s.isGoogleWorkspace).length
  const totalKeeperBindings = services.reduce(
    (sum, s) => sum + s.onKeepers.length + s.offKeepers.length + s.unreadableKeepers.length,
    0,
  )

  return html`
    <div className="conn-block conn-oauth-summary" role="region" aria-label="MCP 서비스 현황"
      data-testid="connector-oauth-summary">
      <div className="conn-block-title">
        <div className="kp-pill-row">
          <h3>MCP 서비스</h3>
          ${read.kind === 'value' && html`
            <span className="kp-pill">
              서비스 ${services.length}개 · 등록 ${totalKeeperBindings}건
            </span>
          `}
          ${read.kind === 'value' && googleCount > 0 && html`
            <span className="kp-pill" data-tone="brass">
              Google Workspace ${googleCount}/${GOOGLE_WORKSPACE_SERVICES.length}
            </span>
          `}
        </div>
        <div className="conn-oauth-head-links">
          <${RefreshButton} label="새로고침" reading=${reading} onRefresh=${refresh} />
        </div>
      </div>

      <p className="conn-desc">
        켜짐은 Keeper에서 사용하도록 설정했다는 뜻입니다.${canManage && ' 계정별 점검에서 서버 응답과 실제 호출 기록을 확인하세요.'}
      </p>

      ${read.kind === 'loading' && html`
        <p className="conn-desc" role="status">등록된 서비스를 불러오는 중…</p>
      `}

      ${(failure || read.kind === 'absent') && html`
        <div className="conn-oauth-fallback" role="status">
          <span>${read.kind === 'value' ? RETAINED_VALUE_NOTE : '등록된 서비스를 불러오지 못했습니다'}${
            failure ? `: ${readFailureMessage(failure)}` : '.'}</span>
          <${RefreshButton} label="다시 불러오기" onRefresh=${refresh} />
        </div>
      `}

      ${read.kind === 'value' && html`
        <div className="conn-oauth-filters">
          <label className="conn-oauth-search">
            <${Search} size=${15} aria-hidden="true" />
            <input type="search" aria-label="MCP 서비스 검색" placeholder="서비스 검색"
              value=${query} onChange=${(e: Event) => search((e.currentTarget as HTMLInputElement).value)} />
            <span role="status">${visible.length}/${services.length}</span>
          </label>
          <select aria-label="MCP 서비스의 Keeper" value=${missing ? '!' : filter}
            onChange=${(e: Event) => chooseKeeper((e.currentTarget as HTMLSelectElement).value)}>
            ${missing && html`<option disabled value="!">Keeper를 다시 선택하세요</option>`}
            <option value="">모든 Keeper</option>
            ${options.map(name => html`<option key=${name} value=${name}>${name}</option>`)}
          </select>
        </div>
        ${visible.length === 0 && html`<p className="conn-desc">${missing
          ? '선택한 Keeper를 확인할 수 없습니다. 조회할 Keeper를 다시 선택하세요.'
          : services.length ? '일치하는 서비스가 없습니다.'
          : html`이 범위에 표시할 서비스가 없습니다. Keeper의 ${filter
            ? html`<a className="conn-oauth-link" href=${'#' + keeperToolsPath(filter)}>외부 도구 설정</a>` : '외부 도구 설정'}에서 등록하세요.`}</p>`}
        <div className="conn-oauth-grid">
          ${visible.map(svc => {
            const allKeepers = [...svc.onKeepers, ...svc.offKeepers, ...svc.unreadableKeepers]
            return html`
              <div key=${svc.providerId} className="conn-oauth-card" data-oauth-service=${svc.providerId}>
                <div className="conn-oauth-card-top">
                  <span className="identity-named">
                    <${IdentityMark} providerId=${svc.providerId} providerLabel=${svc.providerLabel} />
                    <strong>${svc.providerLabel}</strong>
                  </span>
                  <div className="kp-pill-row">
                    ${svc.onKeepers.length > 0 && html`
                      <span className="kp-pill">켜짐 ${svc.onKeepers.length}명</span>
                    `}
                    ${svc.offKeepers.length > 0 && html`
                      <span className="kp-pill" data-tone="warn">일시 중지 ${svc.offKeepers.length}</span>
                    `}
                    ${svc.unreadableKeepers.length > 0 && html`
                      <span className="kp-pill" data-tone="warn">확인 필요 ${svc.unreadableKeepers.length}</span>
                    `}
                  </div>
                </div>
                <div className="conn-oauth-keepers">
                  ${allKeepers.map(keeper => {
                    const isOff = svc.offKeepers.includes(keeper)
                    const isUnreadable = svc.unreadableKeepers.includes(keeper)
                    return html`
                      <a key=${keeper}
                        className="conn-oauth-keeper-chip"
                        data-state=${isUnreadable ? 'warn' : isOff ? 'off' : 'on'}
                        href=${'#' + keeperToolsPath(keeper, svc.providerId)}>
                        ${keeper}${isUnreadable ? ' ⚠' : isOff ? ' (꺼짐)' : ''}
                      </a>
                    `
                  })}
                </div>
                <div className="conn-oauth-card-foot">
                  ${canInspect && svc.inspectableKeepers.length > 0 && html`
                    <button type="button" className="catalog-test" aria-haspopup="dialog"
                      aria-label=${svc.providerLabel + ' 계정별 점검'}
                      onClick=${() => inspect({ service: svc.providerId, keeper: svc.inspectableKeepers[0]! })}>
                      <${ScanLine} size=${15} aria-hidden="true" />계정별 점검
                    </button>`}
                  ${canAdmin && html`
                    <a className="conn-oauth-link"
                      href=${'#' + connectorTimelinePath({ kind: 'service', service: svc.providerId, keeper: filter || undefined })}>
                      활동 보기
                    </a>
                  `}
                </div>
              </div>
            `
          })}
        </div>
        ${opened && active && html`<${ConnectorCatalog} service=${active} keeper=${opened.keeper} byKeeper=${read.data.byKeeper}
          onKeeper=${(keeper: string) => inspect({ service: active.providerId, keeper })}
          onClose=${() => inspect(null)} />`}
      `}
    </div>
  `
}
