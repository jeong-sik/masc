import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import type { KeeperIdentityConnectionsQuery } from '../../__generated__/KeeperIdentityConnectionsQuery.graphql'
import { IdentityMark } from '../../components/common/identity-mark'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import {
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import { keeperIdentityChanges } from '../../core/keeper-oauth-flow'
import { fetchRelayQuery } from '../../core/relay-environment'
import { html } from '../../lib/html'
import { connectorTimelinePath, keeperToolsPath, sharedStoragePath } from '../../routes/paths'
import {
  decodeKeeperIdentityConnections,
  keeperIdentityConnectionsQuery,
  type IdentityConnection,
} from '../keepers/keeper-identity-connections'

const GOOGLE_WORKSPACE_ORDER = [
  'googledrive',
  'googledocs',
  'googlesheets',
  'googleslides',
  'gmail',
  'googlecalendar',
  'googlecontacts',
  'googlechat',
] as const

const GOOGLE_ORDER_INDEX: ReadonlyMap<string, number> = new Map(
  GOOGLE_WORKSPACE_ORDER.map((id, index) => [id, index]),
)

interface ServiceAggregate {
  readonly providerId: string
  readonly providerLabel: string
  readonly isGoogleWorkspace: boolean
  readonly onKeepers: readonly string[]
  readonly offKeepers: readonly string[]
  readonly unreadableKeepers: readonly string[]
}

type LoadState =
  | { readonly kind: 'idle' }
  | { readonly kind: 'loading' }
  | { readonly kind: 'ready'; readonly services: readonly ServiceAggregate[] }
  | { readonly kind: 'error'; readonly message: string }

function aggregateConnections(
  byKeeper: ReadonlyMap<string, readonly IdentityConnection[]>,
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
  for (const [keeper, connections] of byKeeper) {
    for (const conn of connections) {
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
    list.push({
      providerId,
      providerLabel: bucket.label,
      isGoogleWorkspace: GOOGLE_ORDER_INDEX.has(providerId),
      onKeepers: [...bucket.on].sort(),
      offKeepers: [...bucket.off].sort(),
      unreadableKeepers: [...bucket.unreadable].sort(),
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

export function ConnectorOAuthSummary({
  keeperNames,
  canAdmin,
  canManageStorage,
  refreshNonce,
}: {
  readonly keeperNames: readonly string[]
  readonly canAdmin: boolean
  readonly canManageStorage: boolean
  readonly refreshNonce: number
}) {
  const epoch = sessionEpoch.value
  const identitySeq = keeperIdentityChanges.value
  const [state, setState] = useState<LoadState>({ kind: 'idle' })
  const abortRef = useRef<AbortController | null>(null)
  const sortedKeepers = useMemo(() => [...keeperNames].sort(), [keeperNames])
  const keepersKey = useMemo(() => sortedKeepers.join('\0'), [sortedKeepers])
  const keepersRef = useRef(sortedKeepers)
  keepersRef.current = sortedKeepers

  const load = useCallback(async (resetExisting = false) => {
    const names = keepersRef.current
    if (!canAccessMemberWorkspace(authSession.peek()) || names.length === 0) {
      abortRef.current?.abort()
      abortRef.current = null
      setState({ kind: 'idle' })
      return
    }
    abortRef.current?.abort()
    const ctrl = new AbortController()
    abortRef.current = ctrl
    const startEpoch = currentSessionEpoch()
    setState(prev => (resetExisting || prev.kind !== 'ready' ? { kind: 'loading' } : prev))
    const res = await fetchRelayQuery<KeeperIdentityConnectionsQuery>(
      keeperIdentityConnectionsQuery,
      { keepers: [...names] },
      { signal: ctrl.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
    )
    if (ctrl.signal.aborted || !isEpochCurrent(startEpoch)) return
    if (abortRef.current === ctrl) abortRef.current = null
    if (!res.ok) {
      setState({ kind: 'error', message: res.error.message })
      return
    }
    const decoded = decodeKeeperIdentityConnections(res.value.keeperIdentityConnections)
    if (!decoded.ok) {
      setState({ kind: 'error', message: decoded.error })
      return
    }
    setState({ kind: 'ready', services: aggregateConnections(decoded.value) })
  }, [])

  // Clear cross-epoch data immediately before reloading for the new session.
  useEffect(() => {
    abortRef.current?.abort()
    abortRef.current = null
    setState({ kind: 'idle' })
  }, [epoch])

  useEffect(() => {
    void load(false)
    return () => {
      abortRef.current?.abort()
      abortRef.current = null
    }
  }, [epoch, identitySeq, keepersKey, refreshNonce, load])

  if (keeperNames.length === 0 || state.kind === 'idle') return null

  const services = state.kind === 'ready' ? state.services : []
  const googleCount = services.filter(s => s.isGoogleWorkspace).length
  const totalKeeperBindings = services.reduce(
    (sum, s) => sum + s.onKeepers.length + s.offKeepers.length + s.unreadableKeepers.length,
    0,
  )

  return html`
    <div className="conn-block conn-oauth-summary" role="region" aria-label="외부 서비스 OAuth 커넥터 현황"
      data-testid="connector-oauth-summary">
      <div className="conn-block-title">
        <div className="kp-pill-row">
          <h3>외부 서비스 OAuth 커넥터 (MCP)</h3>
          ${state.kind === 'ready' && html`
            <span className="kp-pill" data-tone=${services.length > 0 ? 'ok' : 'default'}>
              서비스 ${services.length}개 · 연결 ${totalKeeperBindings}건
            </span>
          `}
          ${state.kind === 'ready' && googleCount > 0 && html`
            <span className="kp-pill" data-tone="brass">
              Google Workspace ${googleCount}/${GOOGLE_WORKSPACE_ORDER.length}
            </span>
          `}
        </div>
        <div className="conn-oauth-head-links">
          ${canManageStorage && html`
            <a className="conn-oauth-link" href=${'#' + sharedStoragePath()}>Google Drive 용량·스토리지 ↗</a>
          `}
          ${canAdmin && html`
            <a className="conn-oauth-link" href=${'#' + connectorTimelinePath()}>커넥터 타임라인 ↗</a>
          `}
        </div>
      </div>

      <p className="conn-desc">
        Keeper가 작업 중 직접 호출하는 외부 서비스(Google Drive·Docs·Sheets·Slides·Gmail·Calendar·Contacts·Chat·GitHub 등) OAuth 연결 현황입니다.
      </p>

      ${state.kind === 'loading' && html`
        <p className="conn-desc" role="status">외부 서비스 OAuth 연결 현황을 불러오는 중입니다…</p>
      `}

      ${state.kind === 'error' && html`
        <div className="conn-oauth-fallback" role="status">
          <span>외부 서비스 OAuth 연결 현황을 불러오지 못했습니다: ${state.message}</span>
          <button type="button" className="btn-ghost" onClick=${() => void load(true)}>다시 불러오기</button>
        </div>
      `}

      ${state.kind === 'ready' && services.length === 0 && html`
        <p className="conn-desc">아직 연결된 외부 서비스 OAuth 커넥터가 없습니다. Google Workspace는 스토리지 설정에서, 그 외 서비스는 각 Keeper 설정에서 연결할 수 있습니다.</p>
      `}

      ${state.kind === 'ready' && services.length > 0 && html`
        <div className="conn-oauth-grid">
          ${services.map(svc => {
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
                      <span className="kp-pill" data-tone="ok">연결 ${svc.onKeepers.length}명</span>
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
                  ${canAdmin && html`
                    <a className="conn-oauth-link"
                      href=${'#' + connectorTimelinePath({ kind: 'service', service: svc.providerId })}>
                      활동 보기
                    </a>
                  `}
                  ${svc.providerId === 'googledrive' && canManageStorage && html`
                    <a className="conn-oauth-link" href=${'#' + sharedStoragePath()}>
                      클라우드 용량 보기
                    </a>
                  `}
                </div>
              </div>
            `
          })}
        </div>
      `}
    </div>
  `
}
