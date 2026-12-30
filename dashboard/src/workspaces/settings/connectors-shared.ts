import { useCallback, useEffect, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import { DEFAULT_GET_TIMEOUT_MS } from '../../config/constants'
import { fetchConfiguredKeeperGroups } from '../../api/dashboard-shell-groups'
import { fetchKeeperRosterRowsGql, mapRelayKeeperRosterNames } from '../../api/keeper-roster-names'
import {
  fetchGateConnectorNamesPageGql,
  fetchGateConnectorsGql,
  type GateConnectorNameMapping,
} from '../../api/gate-connectors-read'
import type { GateConnectorRow } from '../../api/schemas/gate-connectors'
import {
  authSession,
  canAccessAdmin,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import { apiGet, type ApiError } from '../../core/transport'
import { isDiscordSnowflake } from '../../lib/discord-wire'
import { html } from '../../lib/html'
import type { Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'
import { formatIsoTime } from '../runtime/types'

// Slack names no person here: each Keeper's app has its own owner and invited guests.
export type SlackTriggerPolicyMode = 'mention_or_thread' | 'mention_only' | 'all'
export type TriggerPolicyMode = SlackTriggerPolicyMode | 'user_only'

export interface ParsedTriggerPolicy {
  readonly mode: TriggerPolicyMode
  readonly userId: string
}

const USER_ONLY_PREFIX = 'user_only:'

// Validate the exact suffix Discord compares to the author, before parsing a
// normalized draft. A stored policy can be readable but match no user.
export function invalidStoredDiscordUser(raw: string): boolean {
  return raw.startsWith(USER_ONLY_PREFIX) && !isDiscordSnowflake(raw.slice(USER_ONLY_PREFIX.length))
}

/** Null for a policy this screen does not know. A stored `user_only` can name nobody: its user is then blank. */
export function parseTriggerPolicy(raw: string): ParsedTriggerPolicy | null {
  const trimmed = raw.trim()
  if (trimmed === 'mention_or_thread' || trimmed === 'mention_only' || trimmed === 'all') {
    return { mode: trimmed, userId: '' }
  }
  if (trimmed.startsWith(USER_ONLY_PREFIX)) {
    return { mode: 'user_only', userId: trimmed.slice(USER_ONLY_PREFIX.length).trim() }
  }
  return null
}

export function formatTriggerPolicy(mode: TriggerPolicyMode, userId: string): string | null {
  switch (mode) {
    case 'mention_or_thread':
    case 'mention_only':
    case 'all':
      return mode
    case 'user_only': {
      const trimmed = userId.trim()
      return trimmed.length > 0 ? `${USER_ONLY_PREFIX}${trimmed}` : null
    }
  }
}

export function triggerPolicyLabelKo(raw: string): string {
  const parsed = parseTriggerPolicy(raw)
  if (parsed === null) return raw
  switch (parsed.mode) {
    case 'mention_or_thread':
      return '@멘션 + 스레드'
    case 'mention_only':
      return '@멘션만'
    case 'all':
      return '모든 글'
    case 'user_only':
      return `지정 사용자만 (${parsed.userId})`
  }
}

export interface ConnectorAuditEntry {
  readonly timestamp: string
  readonly action: string
  readonly targetId: string
  readonly keeperName: string
  readonly actorName: string
  readonly previousKeeper: string
}

export interface ConnectorSectionProps {
  readonly row: GateConnectorRow
  readonly canAdmin: boolean
  readonly keeperNames: readonly string[]
  readonly preselectedKeeper?: string
  readonly refreshNonce: number
  readonly onMutated: () => void
  readonly onBindingCommitted?: (change: import('./connector-binding-write').CommittedBinding) => void
}

export async function fetchGateConnectorsApi(
  signal: AbortSignal,
): Promise<Result<readonly GateConnectorRow[], ApiError>> {
  return fetchGateConnectorsGql({ signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS })
}

function firstNonEmptyString(mode: 'verbatim' | 'trim', ...values: readonly unknown[]): string {
  for (const value of values) {
    if (typeof value === 'string') {
      const text = mode === 'verbatim' ? value : value.trim()
      if (text.length > 0) return text
    }
  }
  return ''
}

function decodeConnectorAuditResponse(raw: unknown, connectorId: string): readonly ConnectorAuditEntry[] {
  if (!isRecord(raw) || !Array.isArray(raw.recent_audit)) {
    throw new Error('커넥터 상태 응답에 recent_audit 배열이 없습니다.')
  }
  // Discord writes the exact target key into the audit and leaves the other
  // field empty. Trimming a key can resolve a different channel's name.
  const targetMode = connectorId === 'discord' ? 'verbatim' : 'trim'
  const entries: ConnectorAuditEntry[] = []
  for (const item of raw.recent_audit) {
    if (!isRecord(item)) continue
    entries.push({
      timestamp: typeof item.timestamp === 'string' ? item.timestamp : '',
      action: typeof item.action === 'string' ? item.action : '',
      targetId: firstNonEmptyString(targetMode, item.target_id, item.channel_id, item.guild_id, item.team_id),
      keeperName: typeof item.keeper_name === 'string' ? item.keeper_name : '',
      actorName: firstNonEmptyString('trim', item.actor_name, item.actor_id),
      previousKeeper: typeof item.previous_keeper === 'string' ? item.previous_keeper : '',
    })
  }
  return entries
}

export async function fetchConnectorAuditApi(
  connectorId: string,
  signal: AbortSignal,
  limit = 20,
): Promise<Result<readonly ConnectorAuditEntry[], ApiError>> {
  const normalizedLimit = Number.isFinite(limit)
    ? Math.max(1, Math.min(50, Math.trunc(limit)))
    : 20
  const query = new URLSearchParams({
    name: connectorId,
    audit_limit: String(normalizedLimit),
  })
  return apiGet<readonly ConnectorAuditEntry[]>(`/api/v1/gate/connector/status?${query}`, {
    signal,
    cache: 'no-store',
    decode: raw => decodeConnectorAuditResponse(raw, connectorId),
  })
}

interface ConnectorAuditState {
  readonly key: string
  readonly status: 'loading' | 'ready' | 'error'
  readonly entries: readonly ConnectorAuditEntry[]
  readonly error: string | null
}

export function useConnectorAudit(
  connectorId: string,
  refreshNonce: number,
): {
  readonly status: 'loading' | 'ready' | 'error'
  readonly entries: readonly ConnectorAuditEntry[]
  readonly error: string | null
} {
  const session = authSession.value
  const epoch = sessionEpoch.value
  // Audit history comes from /api/v1/gate/connector/status (CanAdmin).
  const canRead = canAccessAdmin(session)
  const scopeKey = `${epoch}:${connectorId}`

  const [state, setState] = useState<ConnectorAuditState>({
    key: scopeKey,
    status: 'loading',
    entries: [],
    error: null,
  })
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    if (!canRead || !connectorId.trim()) {
      setState({ key: scopeKey, status: 'ready', entries: [], error: null })
      return undefined
    }
    const startEpoch = currentSessionEpoch()
    const controller = new AbortController()
    setState((prev) => ({
      key: scopeKey,
      status: 'loading',
      entries: prev.key === scopeKey ? prev.entries : [],
      error: null,
    }))

    void fetchConnectorAuditApi(connectorId, controller.signal).then((res) => {
      if (!mountedRef.current || controller.signal.aborted || !isEpochCurrent(startEpoch)) return
      if (res.ok) {
        setState({ key: scopeKey, status: 'ready', entries: res.value, error: null })
      } else {
        setState((prev) => ({
          key: scopeKey,
          status: 'error',
          entries: prev.key === scopeKey ? prev.entries : [],
          error: res.error.message,
        }))
      }
    })

    return () => {
      controller.abort()
    }
  }, [canRead, connectorId, epoch, refreshNonce, scopeKey])

  if (state.key !== scopeKey) {
    return { status: 'loading', entries: [], error: null }
  }
  return {
    status: state.status,
    entries: state.entries,
    error: state.error,
  }
}

interface DirectoryPage {
  readonly mappings: readonly GateConnectorNameMapping[]
  readonly next: string | null
}

interface DirectoryState {
  readonly key: string
  readonly status: 'idle' | 'loading' | 'ready' | 'error'
  readonly page: DirectoryPage | null
  readonly error: string | null
}

export function useConnectorNameDirectory(
  connectorId: string,
  scope: 'channel' | 'server',
  enabled: boolean,
  refreshNonce = 0,
  directoryRevision = '',
): {
  readonly status: 'idle' | 'loading' | 'ready' | 'error'
  readonly mappings: readonly GateConnectorNameMapping[]
  readonly hasMore: boolean
  readonly error: string | null
  readonly loadMore: () => void
  readonly reload: () => void
} {
  const session = authSession.value
  const epoch = sessionEpoch.value
  // The list holds every Keeper's learned names, private channels included,
  // with no record of who saw them, so the server answers it to the operator
  // only (RFC the-whole-connector-name-list-is-the-operators-and-a-shared-app-keeper-names-only-its-own-channels
  // D1, D2). Anyone else sends no request and reads the ids.
  const canRead = canAccessAdmin(session)
  const active = enabled && canRead && connectorId.trim().length > 0
  const scopeKey = `${epoch}:${connectorId}:${scope}:${active ? '1' : '0'}`

  const [state, setState] = useState<DirectoryState>({
    key: scopeKey,
    status: active ? 'loading' : 'idle',
    page: null,
    error: null,
  })
  const requestRef = useRef<AbortController | null>(null)
  const pageRef = useRef<{ readonly key: string; readonly page: DirectoryPage | null }>({
    key: scopeKey,
    page: null,
  })
  const mountedRef = useRef(true)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      requestRef.current?.abort()
      requestRef.current = null
    }
  }, [])

  const readPage = useCallback(
    async (
      previous: DirectoryPage | null,
      abortExisting = false,
      keepVisibleOnRefresh = false,
    ) => {
      if (!active || !isEpochCurrent(epoch) || !canAccessAdmin(authSession.peek())) return
      if (requestRef.current) {
        if (!abortExisting) return
        requestRef.current.abort()
        requestRef.current = null
      }
      const controller = new AbortController()
      requestRef.current = controller
      const startEpoch = epoch
      const retainedPage =
        previous !== null
          ? previous
          : keepVisibleOnRefresh && pageRef.current.key === scopeKey
            ? pageRef.current.page
            : null
      setState({ key: scopeKey, status: 'loading', page: retainedPage, error: null })

      const after = previous?.next ?? null
      const result = await fetchGateConnectorNamesPageGql(
        {
          connectorId,
          scope,
          afterId: after,
          previousMappings: previous?.mappings,
        },
        { signal: controller.signal },
      )

      if (requestRef.current !== controller || controller.signal.aborted) return
      requestRef.current = null
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || !canAccessAdmin(authSession.peek())) {
        return
      }

      if (result.ok) {
        pageRef.current = { key: scopeKey, page: result.value }
        setState({ key: scopeKey, status: 'ready', page: result.value, error: null })
      } else {
        pageRef.current = { key: scopeKey, page: retainedPage }
        setState({ key: scopeKey, status: 'error', page: retainedPage, error: result.error.message })
      }
    },
    [active, connectorId, epoch, scope, scopeKey],
  )

  const lastRefreshRef = useRef<{
    readonly scopeKey: string
    readonly refreshNonce: number
    readonly directoryRevision: string
  }>({ scopeKey, refreshNonce, directoryRevision })

  useEffect(() => {
    requestRef.current?.abort()
    requestRef.current = null
    pageRef.current = { key: scopeKey, page: null }
    lastRefreshRef.current = { scopeKey, refreshNonce, directoryRevision }
    if (!active) {
      setState({ key: scopeKey, status: 'idle', page: null, error: null })
      return undefined
    }
    void readPage(null, true)
    return () => {
      requestRef.current?.abort()
      requestRef.current = null
    }
  }, [active, readPage, scopeKey])

  // Re-read directory when caller bumps refreshNonce or backend directoryRevision advances,
  // keeping existing mappings visible until the fresh page arrives (and on transient error).
  useEffect(() => {
    const prev = lastRefreshRef.current
    if (prev.scopeKey !== scopeKey) return
    if (prev.refreshNonce === refreshNonce && prev.directoryRevision === directoryRevision) return
    lastRefreshRef.current = { scopeKey, refreshNonce, directoryRevision }
    if (!active) return
    void readPage(null, true, true)
  }, [active, directoryRevision, readPage, refreshNonce, scopeKey])

  const loadMore = useCallback(() => {
    if (!active) return
    const current = pageRef.current.key === scopeKey ? pageRef.current.page : null
    if (!current || current.next === null) return
    void readPage(current, false)
  }, [active, readPage, scopeKey])

  const reload = useCallback(() => {
    if (!active) return
    void readPage(null, true, true)
  }, [active, readPage, scopeKey])

  if (!active) {
    return {
      status: 'idle',
      mappings: [],
      hasMore: false,
      error: null,
      loadMore,
      reload,
    }
  }
  if (state.key !== scopeKey) {
    return {
      status: 'loading',
      mappings: [],
      hasMore: false,
      error: null,
      loadMore,
      reload,
    }
  }
  return {
    status: state.status,
    mappings: state.page?.mappings ?? [],
    hasMore: state.page?.next !== null && state.page !== null,
    error: state.error,
    loadMore,
    reload,
  }
}

// Binding targets may include a declaration or a shared Person Keeper.
// `null` when no Keeper list could be read, which is not an empty list.
export async function fetchConnectorRosterApi(signal: AbortSignal): Promise<readonly string[] | null> {
  const page = await fetchKeeperRosterRowsGql({ signal })
  if (page.ok && !signal.aborted) {
    const names = mapRelayKeeperRosterNames(page.value.keepers)
    if (names.ok && names.value.length) {
      return [...names.value].sort((a, b) => a.localeCompare(b))
    }
  }
  if (signal.aborted) return null
  const configured = await fetchConfiguredKeeperGroups(signal)
  if (!configured.ok) return null
  return [...new Set(configured.value.configuredKeeperNames.map(name => name.trim()).filter(Boolean))].sort((a, b) => a.localeCompare(b))
}

export function auditActionLabelKo(action: string): string {
  switch (action) {
    case 'bind':
      return '연결'
    case 'unbind':
      return '연결 해제'
    default:
      return action
  }
}

export interface ConnectorAuditListProps {
  readonly audit: {
    readonly status: 'loading' | 'ready' | 'error'
    readonly entries: readonly ConnectorAuditEntry[]
    readonly error: string | null
  }
  readonly testIdPrefix: 'discord' | 'simple'
  readonly resolveTargetName?: (id: string) => string | undefined
  readonly formatTargetId?: (id: string) => string
}

export function ConnectorAuditList({
  audit,
  testIdPrefix,
  resolveTargetName,
  formatTargetId,
}: ConnectorAuditListProps): ReactElement {
  if (audit.status === 'loading') {
    return html`<div role="status" className="conn-muted">최근 변경 기록을 불러오는 중…</div>`
  }
  if (audit.status === 'error') {
    return html`
      <div role="alert" className="ap-error">
        최근 변경 기록을 불러오지 못했습니다: ${audit.error ?? '알 수 없는 오류'}
      </div>
    `
  }
  if (audit.entries.length === 0) {
    return html`<div className="conn-muted">기록된 변경 이력이 없습니다.</div>`
  }
  return html`
    <div className="conn-row-list" data-testid=${`${testIdPrefix}-audit-list`}>
      ${audit.entries.map((entry: ConnectorAuditEntry, idx: number) => {
        const resolved = resolveTargetName?.(entry.targetId)
        const idLabel = formatTargetId ? formatTargetId(entry.targetId) : entry.targetId
        return html`
          <div
            key=${`${entry.timestamp}:${entry.action}:${entry.targetId}:${idx}`}
            className="conn-row"
            data-testid=${`${testIdPrefix}-audit-row`}
          >
            <div className="conn-row-main">
              <div className="conn-row-head">
                <span className="kp-pill">${auditActionLabelKo(entry.action)}</span>
                ${resolved
                  ? html`<strong>${resolved}</strong><span className="conn-muted mono">${idLabel}</span>`
                  : html`<strong className="mono">${idLabel}</strong>`}
                <span>→ <strong>${entry.keeperName}</strong></span>
                ${Boolean(entry.previousKeeper) && entry.previousKeeper !== entry.keeperName && html`
                  <span className="conn-muted">(이전: ${entry.previousKeeper})</span>
                `}
              </div>
            </div>
            <span className="conn-muted mono">
              ${formatIsoTime(entry.timestamp)}${entry.actorName ? ` · ${entry.actorName}` : ''}
            </span>
          </div>
        `
      })}
    </div>
  `
}

export function collectAvailableKeepers(
  keeperNames: readonly string[],
  preselectedKeeper?: string,
): readonly string[] {
  const names = new Set<string>()
  for (const name of keeperNames) {
    const trimmed = name.trim()
    if (trimmed) names.add(trimmed)
  }
  const pre = preselectedKeeper?.trim()
  if (pre) names.add(pre)
  return [...names].sort((a, b) => a.localeCompare(b))
}

export function effectivePickedKeeper(
  availableKeepers: readonly string[],
  keeperName: string,
  customKeeper: boolean,
): string {
  if (availableKeepers.length > 0 && !customKeeper) {
    return availableKeepers.includes(keeperName) ? keeperName : ''
  }
  return keeperName
}

export interface ConnectorKeeperPickerProps {
  readonly testIdPrefix: 'discord' | 'simple'
  readonly availableKeepers: readonly string[]
  readonly keeperName: string
  readonly customKeeper: boolean
  readonly disabled: boolean
  readonly onKeeperNameChange: (next: string) => void
  readonly onCustomKeeperChange: (next: boolean) => void
}

export function ConnectorKeeperPicker({
  testIdPrefix,
  availableKeepers,
  keeperName,
  customKeeper,
  disabled,
  onKeeperNameChange,
  onCustomKeeperChange,
}: ConnectorKeeperPickerProps): ReactElement {
  const fieldId = `${testIdPrefix}-keeper-field`
  return html`
    <div className="conn-field">
      <div className="wka-h">
        <label htmlFor=${fieldId}>담당 Keeper</label>
        ${availableKeepers.length > 0 && html`
          <button
            type="button"
            className="btn-ghost btn-sm"
            data-testid=${`${testIdPrefix}-keeper-custom-toggle`}
            disabled=${disabled}
            onClick=${() => {
              const next = !customKeeper
              if (!next && !availableKeepers.includes(keeperName)) {
                onKeeperNameChange('')
              }
              onCustomKeeperChange(next)
            }}
          >
            ${customKeeper ? '목록에서 선택' : '직접 입력'}
          </button>
        `}
      </div>
      ${availableKeepers.length > 0 && !customKeeper
        ? html`
            <select
              id=${fieldId}
              className="ap-select"
              aria-label="담당 Keeper"
              data-testid=${`${testIdPrefix}-keeper-select`}
              value=${availableKeepers.includes(keeperName) ? keeperName : ''}
              disabled=${disabled}
              onChange=${(e: SyntheticEvent) =>
                onKeeperNameChange((e.currentTarget as HTMLSelectElement).value)
              }
            >
              <option value="">Keeper 선택…</option>
              ${availableKeepers.map((name) => html`
                <option key=${name} value=${name}>${name}</option>
              `)}
            </select>
          `
        : html`
            <input
              id=${fieldId}
              type="text"
              className="ap-input"
              aria-label="담당 Keeper"
              data-testid=${`${testIdPrefix}-keeper-input`}
              placeholder="Keeper 이름 입력"
              value=${keeperName}
              disabled=${disabled}
              onChange=${(e: SyntheticEvent) =>
                onKeeperNameChange((e.currentTarget as HTMLInputElement).value)
              }
            />
          `}
    </div>
  `
}
