import { useCallback, useEffect, useRef, useState } from 'react'
import { fetchConfiguredKeeperGroups } from '../../api/dashboard-shell-groups'
import {
  parseGateConnectorNamesResponse,
  type GateConnectorNameMapping,
} from '../../api/schemas/gate-connector-names'
import {
  parseGateConnectorsResponse,
  type GateConnectorRow,
  type GateConnectorsResponse,
} from '../../api/schemas/gate-connectors'
import {
  authSession,
  canAccessMemberWorkspace,
  currentSessionEpoch,
  isEpochCurrent,
  sessionEpoch,
} from '../../core/auth'
import { apiGet, type ApiError } from '../../core/transport'
import { ok, type Result } from '../../lib/result'
import { isRecord } from '../../lib/type-guards'

export type TriggerPolicyMode = 'mention_or_thread' | 'mention_only' | 'all' | 'user_only'

export interface ParsedTriggerPolicy {
  readonly mode: TriggerPolicyMode
  readonly userId: string
}

const USER_ONLY_PREFIX = 'user_only:'

export function isKnownTriggerPolicy(raw: string | null | undefined): boolean {
  const trimmed = (raw ?? '').trim()
  if (trimmed === 'mention_or_thread' || trimmed === 'mention_only' || trimmed === 'all') {
    return true
  }
  if (trimmed.startsWith(USER_ONLY_PREFIX)) {
    return trimmed.slice(USER_ONLY_PREFIX.length).trim().length > 0
  }
  return false
}

export function parseTriggerPolicy(raw: string | null | undefined): ParsedTriggerPolicy {
  const trimmed = (raw ?? '').trim()
  if (trimmed === 'mention_or_thread') return { mode: 'mention_or_thread', userId: '' }
  if (trimmed === 'mention_only') return { mode: 'mention_only', userId: '' }
  if (trimmed === 'all') return { mode: 'all', userId: '' }
  if (trimmed.startsWith(USER_ONLY_PREFIX)) {
    const userId = trimmed.slice(USER_ONLY_PREFIX.length).trim()
    if (userId.length > 0) return { mode: 'user_only', userId }
  }
  return { mode: 'mention_or_thread', userId: '' }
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

export function triggerPolicyLabelKo(raw: string | null | undefined): string {
  const trimmed = (raw ?? '').trim()
  if (!trimmed) return '미설정'
  if (!isKnownTriggerPolicy(trimmed)) return trimmed
  const parsed = parseTriggerPolicy(trimmed)
  switch (parsed.mode) {
    case 'mention_or_thread':
      return '@멘션 + 스레드'
    case 'mention_only':
      return '@멘션만'
    case 'all':
      return '모든 글'
    case 'user_only':
      return `지정 관리자만 (${parsed.userId})`
  }
}

// WORKAROUND: the server joins a connector's problems into one `error` string
// with "; ", and a switched-off connector's part is the sentence
// `<Name> connector disabled by [<connector_id>] enabled=false`. The settings
// sections already show the connector is off, so this drops that part by its
// text and keeps the rest. Root fix: GraphQL and the TUI read the row
// `enabled` (today the sentence is the TUI's only sign), then the server stops
// writing the sentence into `error` and this function goes.
export function visibleConnectorRowError(row: GateConnectorRow, disabled: boolean): string {
  const trimmed = row.error.trim()
  if (!trimmed || !disabled) return trimmed
  const disabledSentence = `[${row.connector_id}] enabled=false`
  return trimmed
    .split(';')
    .map((part) => part.trim())
    .filter((part) => part !== '' && !part.includes(disabledSentence))
    .join('; ')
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
}

export async function fetchGateConnectorsApi(
  signal: AbortSignal,
): Promise<Result<readonly GateConnectorRow[], ApiError>> {
  const res = await apiGet<GateConnectorsResponse>('/api/v1/gate/connectors', {
    signal,
    cache: 'no-store',
    decode: parseGateConnectorsResponse,
  })
  return res.ok ? ok(res.value.connectors) : res
}

function firstNonEmptyString(...values: readonly unknown[]): string {
  for (const value of values) {
    if (typeof value === 'string') {
      const trimmed = value.trim()
      if (trimmed.length > 0) return trimmed
    }
  }
  return ''
}

function decodeConnectorAuditResponse(raw: unknown): readonly ConnectorAuditEntry[] {
  if (!isRecord(raw) || !Array.isArray(raw.recent_audit)) {
    throw new Error('커넥터 상태 응답에 recent_audit 배열이 없습니다.')
  }
  const entries: ConnectorAuditEntry[] = []
  for (const item of raw.recent_audit) {
    if (!isRecord(item)) continue
    entries.push({
      timestamp: typeof item.timestamp === 'string' ? item.timestamp : '',
      action: typeof item.action === 'string' ? item.action : '',
      targetId: firstNonEmptyString(item.target_id, item.channel_id, item.guild_id, item.team_id),
      keeperName: typeof item.keeper_name === 'string' ? item.keeper_name : '',
      actorName: firstNonEmptyString(item.actor_name, item.actor_id),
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
    decode: decodeConnectorAuditResponse,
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
  const canRead = canAccessMemberWorkspace(session)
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
  const canRead = canAccessMemberWorkspace(session)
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
      if (!active || !isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek())) return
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
      const query = new URLSearchParams({ name: connectorId, scope })
      if (after !== null) query.set('after_id', after)

      const result = await apiGet<DirectoryPage>(`/api/v1/gate/connector/names?${query}`, {
        signal: controller.signal,
        cache: 'no-store',
        decode: (raw): DirectoryPage => {
          const page = parseGateConnectorNamesResponse(raw)
          if (page.connector_id !== connectorId || page.kind !== scope || page.after_id !== after) {
            throw new Error('서버가 요청한 범위의 대상 목록을 반환하지 않았습니다.')
          }
          let lastId = after
          for (const { id } of page.mappings) {
            if (lastId !== null && id <= lastId) {
              throw new Error('대상 목록의 ID 순서가 올바르지 않습니다.')
            }
            lastId = id
          }
          const next = page.has_more ? page.next_after_id : null
          if (page.has_more && (next === null || next !== page.mappings.at(-1)?.id)) {
            throw new Error('대상 목록의 다음 페이지를 확인할 수 없습니다.')
          }
          return {
            mappings: [...(previous?.mappings ?? []), ...page.mappings],
            next,
          }
        },
      })

      if (requestRef.current !== controller || controller.signal.aborted) return
      requestRef.current = null
      if (!mountedRef.current || !isEpochCurrent(startEpoch) || !canAccessMemberWorkspace(authSession.peek())) {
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

export async function fetchKeeperRosterNamesApi(signal: AbortSignal): Promise<readonly string[]> {
  const seen = new Set<string>()
  const names: string[] = []
  const addName = (raw: unknown) => {
    if (typeof raw !== 'string') return
    const trimmed = raw.trim()
    if (trimmed && !seen.has(trimmed)) {
      seen.add(trimmed)
      names.push(trimmed)
    }
  }

  const gateRes = await apiGet<{ readonly keepers?: readonly { readonly name?: string }[] }>(
    '/api/v1/gate/keepers',
    { signal, cache: 'no-store' },
  )
  if (signal.aborted) return []
  if (gateRes.ok && Array.isArray(gateRes.value?.keepers)) {
    for (const keeper of gateRes.value.keepers) addName(keeper?.name)
  }

  if (names.length === 0) {
    const configured = await fetchConfiguredKeeperGroups(signal)
    if (signal.aborted) return []
    if (configured.ok) {
      for (const name of configured.value.configuredKeeperNames) addName(name)
    }
  }

  return names.sort((a, b) => a.localeCompare(b))
}
