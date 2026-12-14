// Full 3-step Slack connector section for Settings → 메신저 커넥터.
// Step 1: Connection status + Manifest copy + 3-step setup guide
// Step 2: Live trigger policy editor (ConnectorPolicyEditor)
// Step 3: Dedicated keeper bots (hot-reload CRUD + rows_remain 1-click overlap resolution),
//         shared bot channel/DM bindings (with channel name directory picker), and audit log.

import {
  useEffect,
  useId,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactElement,
  type SyntheticEvent,
} from 'react'
import type {
  GateConnectorBinding,
  GateConnectorDirectMessagesRow,
  GateConnectorRow,
  SlackAppPhase,
  SlackAppRow,
} from '../../api/schemas/gate-connectors'
import { copyToClipboard } from '../../components/common/copyable-code'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
import { focusNavigationControl } from '../../lib/keyboard'
import { pushShellToast } from '../../shell/shell-state'
import { bindRequestBody, unbindRequestBody } from '../runtime/connector-bindings'
import { formatIsoTime } from '../runtime/types'
import { ConnectorPolicyEditor } from './connector-policy-editor'
import { slackTokenCheckMessage } from '../runtime/gate-slack-token-check'
import {
  useConnectorAudit,
  useConnectorNameDirectory,
  type ConnectorAuditEntry,
  type ConnectorSectionProps,
} from './connectors-shared'

export const SLACK_AGENT_MANIFEST_JSON = JSON.stringify(
  {
    display_information: { name: 'MASC Keeper' },
    features: {
      agent_view: {
        agent_description: 'MASC Keeper agent',
        suggested_prompts: [
          { title: '현재 상태 요약', message: '지금 진행 중인 작업을 요약해줘' },
        ],
      },
      app_home: {
        home_tab_enabled: false,
        messages_tab_enabled: true,
        messages_tab_read_only_enabled: false,
        agent_tasks_enabled: true,
      },
      bot_user: { display_name: 'masc-keeper', always_online: true },
    },
    oauth_config: {
      scopes: {
        bot: [
          'assistant:write',
          'chat:write',
          'app_mentions:read',
          'im:history',
          'im:read',
          'channels:history',
          'channels:read',
          'groups:history',
          'groups:read',
          'reactions:read',
          'reactions:write',
          'users:read',
          'files:read',
          'files:write',
        ],
      },
    },
    settings: {
      socket_mode_enabled: true,
      interactivity: { is_enabled: true },
      event_subscriptions: {
        bot_events: [
          'app_mention',
          'message.im',
          'message.channels',
          'message.groups',
          'reaction_added',
          'agent_session_stopped',
          'app_home_opened',
          'app_context_changed',
          'agent_session_title_changed',
        ],
      },
    },
  },
  null,
  2,
)

type PillTone = 'ok' | 'warn' | 'bad' | 'info' | 'brass' | null
type SlackSubTab = 'apps' | 'shared' | 'audit'
type SlackBindKind = 'channel' | 'direct_messages'
type CopyState = 'idle' | 'copied' | 'failed'
type FeedbackBanner = { readonly kind: 'ok' | 'err'; readonly text: string }

interface PhaseView {
  readonly label: string
  readonly tone: PillTone
  readonly warnRow: boolean
}

const SLACK_APP_PHASE_VIEW: Readonly<Record<SlackAppPhase, PhaseView>> = {
  not_configured: { label: '미설정', tone: null, warnRow: false },
  verifying: { label: '확인 중', tone: 'warn', warnRow: false },
  open: { label: '재연결 중', tone: 'warn', warnRow: true },
  closed: { label: '닫힘', tone: 'bad', warnRow: true },
  rows_remain: { label: '공용 봇과 겹침', tone: 'warn', warnRow: true },
  refused: { label: '거절됨', tone: 'bad', warnRow: true },
}

function slackAppPhaseView(app: SlackAppRow): PhaseView {
  if (app.phase === 'open' && app.connected) {
    return { label: '연결됨', tone: 'ok', warnRow: false }
  }
  return SLACK_APP_PHASE_VIEW[app.phase]
}

const SLACK_DISABLED_LEGACY_ERROR = '[slack] enabled=false'

export function isSlackDisabled(row: GateConnectorRow): boolean {
  if (row.gateway?.config_state !== undefined) {
    return row.gateway.config_state.state === 'disabled'
  }
  if (row.enabled === false || row.gateway?.enabled === false) return true
  if (row.enabled === true || row.gateway?.enabled === true) return false
  return row.status === 'offline' && row.error.includes(SLACK_DISABLED_LEGACY_ERROR)
}

export function slackConfigInvalidReason(row: GateConnectorRow): string | null {
  const cs = row.gateway?.config_state
  return cs?.state === 'invalid' ? cs.reason : null
}

function isPartialEnvSharedToken(row: GateConnectorRow): boolean {
  if (
    row.credential_source !== 'env'
    || isSlackDisabled(row)
    || slackConfigInvalidReason(row) !== null
    || row.gateway === null
  ) {
    return false
  }
  const hasApp = Boolean(row.gateway.app_token_present)
  const hasBot = Boolean(row.gateway.bot_token_present)
  return hasApp !== hasBot
}

function slackSharedCredentialBadgeOf(row: GateConnectorRow): {
  readonly label: string
  readonly tone: PillTone
} {
  switch (row.credential_source) {
    case 'file':
      return { label: '공용 토큰 설정됨 (파일)', tone: 'ok' }
    case 'env':
      return isPartialEnvSharedToken(row)
        ? { label: '공용 토큰 일부 설정됨 (환경변수)', tone: 'warn' }
        : { label: '공용 토큰 설정됨 (환경변수)', tone: 'info' }
    case 'none':
      return { label: '공용 토큰 미설정', tone: null }
    case undefined: {
      const hasApp = Boolean(row.gateway?.app_token_present)
      const hasBot = Boolean(row.gateway?.bot_token_present)
      if (hasApp && hasBot) return { label: '공용 토큰 설정됨', tone: 'ok' }
      if (hasApp || hasBot) return { label: '공용 토큰 일부 설정됨', tone: 'warn' }
      return { label: '공용 토큰 미설정', tone: null }
    }
  }
}

function isSharedTokenConfigured(row: GateConnectorRow): boolean {
  if (row.credential_source === 'file') return true
  if (row.credential_source === 'env') return !isPartialEnvSharedToken(row)
  if (row.credential_source === 'none') return false
  return Boolean(row.gateway?.app_token_present && row.gateway?.bot_token_present)
}

function visibleSlackRowError(error: string, slackDisabled: boolean): string {
  const trimmed = error.trim()
  if (!trimmed) return ''
  if (!slackDisabled) return trimmed
  return trimmed
    .split(';')
    .map((part) => part.trim())
    .filter((part) => part !== '' && !part.includes(SLACK_DISABLED_LEGACY_ERROR))
    .join('; ')
}

function slackConnectionSummary(
  row: GateConnectorRow,
  keeperApps: readonly SlackAppRow[],
): { readonly label: string; readonly tone: PillTone } {
  if (isSlackDisabled(row)) {
    return { label: '꺼짐 (설정에서 비활성화됨)', tone: 'warn' }
  }
  if (slackConfigInvalidReason(row) !== null) {
    return { label: '설정 오류', tone: 'warn' }
  }
  const connectedDedicated = keeperApps.some((app) => app.phase === 'open' && app.connected)
  const bindingsUnreadable =
    row.bindings.kind === 'unreadable' || row.directMessages?.rows.kind === 'unreadable'
  const sharedHealthy = row.status === 'connected' && !bindingsUnreadable
  if (connectedDedicated || sharedHealthy) {
    return { label: '연결됨', tone: 'ok' }
  }
  if (row.status === 'stale') {
    return { label: '응답 지연', tone: 'warn' }
  }
  if (row.connected || row.gateway?.gateway_state === 'connected' || bindingsUnreadable) {
    return { label: '확인 필요', tone: 'warn' }
  }
  const sharedConfigured = Boolean(
    row.gateway && (row.gateway.bot_token_present || row.gateway.app_token_present),
  )
  if (!sharedConfigured && keeperApps.length === 0) {
    return { label: '미설정', tone: null }
  }
  return { label: '끊김', tone: 'warn' }
}

function formatChannelHash(name: string): string {
  return name.startsWith('#') ? name : `#${name}`
}

function auditActionLabelKo(action: string): { readonly label: string; readonly tone: PillTone } {
  switch (action) {
    case 'bind':
      return { label: '연결', tone: 'ok' }
    case 'unbind':
      return { label: '연결 해제', tone: 'warn' }
    default:
      return { label: action || '변경', tone: null }
  }
}

function formatAuditTimestamp(timestamp: string): string {
  const formatted = formatIsoTime(timestamp)
  return formatted === '미보고' ? timestamp : formatted
}

function isValidSlackToken(value: string, prefix: 'xapp-' | 'xoxb-'): boolean {
  return value.startsWith(prefix) && value.length > prefix.length && /^[\x21-\x7e]+$/.test(value)
}

const SUBTAB_STACK_STYLE = {
  display: 'flex',
  flexDirection: 'column',
  gap: 'var(--sp-2)',
} as const

const FORM_SUBMIT_ROW_STYLE = {
  display: 'flex',
  justifyContent: 'flex-end',
  gap: 'var(--sp-2)',
} as const

const CHECKBOX_LABEL_STYLE = {
  display: 'flex',
  alignItems: 'center',
  gap: '6px',
  cursor: 'pointer',
  fontWeight: 400,
} as const

const FIELD_ALIGN_END_STYLE = {
  justifyContent: 'flex-end',
} as const

export function SlackConnectorSection({
  row,
  canAdmin,
  keeperNames,
  preselectedKeeper,
  refreshNonce,
  onMutated,
}: ConnectorSectionProps): ReactElement {
  const idPrefix = useId()
  const slackApps = row.gateway?.slackApps ?? null
  const keeperApps = useMemo(
    () => slackApps?.apps.filter((app) => app.kind === 'keeper') ?? [],
    [slackApps],
  )
  const activeDedicatedCount = useMemo(
    () => keeperApps.filter((app) => app.phase === 'open' && app.connected).length,
    [keeperApps],
  )
  const hasRemainingChannels = useMemo(
    () => keeperApps.some((app) => app.remaining_channels.length > 0),
    [keeperApps],
  )

  const channelRows: readonly GateConnectorBinding[] =
    row.bindings.kind === 'read' ? row.bindings.rows : []
  const dmRows: readonly GateConnectorDirectMessagesRow[] =
    row.directMessages?.rows.kind === 'read' ? row.directMessages.rows.rows : []
  const sharedBindingCount = channelRows.length + dmRows.length

  const normalizedPreselected = preselectedKeeper?.trim() ?? ''

  const [activeTab, setActiveTab] = useState<SlackSubTab>('apps')
  const [copyState, setCopyState] = useState<CopyState>('idle')
  const [toggleBusy, setToggleBusy] = useState(false)
  const [confirmDisableSlack, setConfirmDisableSlack] = useState(false)
  const [toggleError, setToggleError] = useState<string | null>(null)

  const slackDisabled = isSlackDisabled(row)
  const configInvalidReason = slackConfigInvalidReason(row)
  const connectorUnavailable = slackDisabled || configInvalidReason !== null
  const configDisabledFlag = row.enabled === false || row.gateway?.enabled === false

  // Dedicated app form & row action states
  const [appKeeper, setAppKeeper] = useState(normalizedPreselected)
  const [customAppKeeper, setCustomAppKeeper] = useState(false)
  const [appToken, setAppToken] = useState('')
  const [botToken, setBotToken] = useState('')
  const [unbindShared, setUnbindShared] = useState(true)
  const [appSubmitting, setAppSubmitting] = useState(false)
  const [confirmDeleteKeeper, setConfirmDeleteKeeper] = useState<string | null>(null)
  const [deletingKeeper, setDeletingKeeper] = useState<string | null>(null)
  const [resolvingOverlapKeeper, setResolvingOverlapKeeper] = useState<string | null>(null)
  const [appFeedback, setAppFeedback] = useState<FeedbackBanner | null>(null)

  // Shared binding form & row action states
  const [bindKind, setBindKind] = useState<SlackBindKind>('channel')
  const [bindTargetId, setBindTargetId] = useState('')
  const [manualChannelInput, setManualChannelInput] = useState(false)
  const [bindKeeper, setBindKeeper] = useState(normalizedPreselected)
  const [customBindKeeper, setCustomBindKeeper] = useState(false)
  const [bindSubmitting, setBindSubmitting] = useState(false)
  const [unbindingKey, setUnbindingKey] = useState<string | null>(null)
  const [sharedFeedback, setSharedFeedback] = useState<FeedbackBanner | null>(null)

  // Shared bot credentials card state
  const [sharedAppToken, setSharedAppToken] = useState('')
  const [sharedBotToken, setSharedBotToken] = useState('')
  const [showSharedCredForm, setShowSharedCredForm] = useState(false)
  const [confirmDeleteSharedCred, setConfirmDeleteSharedCred] = useState(false)
  const [sharedCredSaving, setSharedCredSaving] = useState(false)
  const [sharedCredDeleting, setSharedCredDeleting] = useState(false)
  const [sharedCredFeedback, setSharedCredFeedback] = useState<FeedbackBanner | null>(null)

  // Always call shared hooks unconditionally (Rules of Hooks).
  const channelDirectory = useConnectorNameDirectory(
    'slack',
    'channel',
    activeTab === 'shared' || activeTab === 'audit' || hasRemainingChannels,
    refreshNonce,
  )
  const audit = useConnectorAudit('slack', refreshNonce)

  const channelNameById = useMemo(() => {
    const map = new Map<string, string>()
    for (const mapping of channelDirectory.mappings) {
      map.set(mapping.id, mapping.name)
    }
    return map
  }, [channelDirectory.mappings])

  const dedicatedKeeperSet = useMemo(() => {
    const set = new Set<string>()
    for (const app of keeperApps) {
      if (app.keeper_name) set.add(app.keeper_name)
    }
    return set
  }, [keeperApps])

  const availableKeepers = useMemo(() => {
    const names = new Set<string>()
    for (const name of keeperNames) {
      const trimmed = name.trim()
      if (trimmed) names.add(trimmed)
    }
    for (const app of keeperApps) {
      if (app.keeper_name) names.add(app.keeper_name)
    }
    if (normalizedPreselected) {
      names.add(normalizedPreselected)
    }
    return [...names].sort((a, b) => a.localeCompare(b))
  }, [keeperNames, keeperApps, normalizedPreselected])

  // Read signal during render so htm's managed signal wrapper tracks sessionEpoch transitions.
  const epoch = sessionEpoch.value
  const mountedRef = useRef(true)
  const inFlightRef = useRef(false)
  const mutationSeqRef = useRef(0)
  const toggleBusyRef = useRef(false)
  const toggleFlightRef = useRef(0)
  const sharedCredBusyRef = useRef(false)
  const sharedCredFlightRef = useRef(0)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const lastEpochRef = useRef(epoch)
  const lastPreselectedRef = useRef(normalizedPreselected)
  const appFormRef = useRef<HTMLFormElement | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      mutationSeqRef.current += 1
      inFlightRef.current = false
      toggleFlightRef.current += 1
      toggleBusyRef.current = false
      sharedCredFlightRef.current += 1
      sharedCredBusyRef.current = false
      if (copyTimerRef.current !== null) {
        clearTimeout(copyTimerRef.current)
        copyTimerRef.current = null
      }
    }
  }, [])

  // Security & lifecycle fence: wipe tokens and unlock busy states on epoch change or admin downgrade.
  useEffect(() => {
    const epochChanged = lastEpochRef.current !== epoch
    lastEpochRef.current = epoch
    if (canAdmin && !epochChanged) return
    if (epochChanged) {
      setAppKeeper(normalizedPreselected)
      setCustomAppKeeper(false)
      setBindKeeper(normalizedPreselected)
      setCustomBindKeeper(false)
      setBindTargetId('')
      setBindKind('channel')
      setManualChannelInput(false)
    }
    toggleFlightRef.current += 1
    toggleBusyRef.current = false
    sharedCredFlightRef.current += 1
    sharedCredBusyRef.current = false
    setToggleBusy(false)
    setConfirmDisableSlack(false)
    setToggleError(null)
    setAppToken('')
    setBotToken('')
    setUnbindShared(true)
    mutationSeqRef.current += 1
    inFlightRef.current = false
    setAppSubmitting(false)
    setConfirmDeleteKeeper(null)
    setDeletingKeeper(null)
    setResolvingOverlapKeeper(null)
    setAppFeedback(null)
    setBindSubmitting(false)
    setUnbindingKey(null)
    setSharedFeedback(null)
    setSharedAppToken('')
    setSharedBotToken('')
    setShowSharedCredForm(false)
    setConfirmDeleteSharedCred(false)
    setSharedCredSaving(false)
    setSharedCredDeleting(false)
    setSharedCredFeedback(null)
  }, [canAdmin, epoch, normalizedPreselected])

  // Clear stale confirmation/error UI when the connector's enabled state transitions externally.
  useEffect(() => {
    setConfirmDisableSlack(false)
    setToggleError(null)
  }, [slackDisabled])

  useEffect(() => {
    if (row.credential_source !== 'file') {
      setConfirmDeleteSharedCred(false)
    }
  }, [row.credential_source])

  // Sync deep-link ?keeper=... when it changes without leaking entered tokens across targets.
  useEffect(() => {
    if (lastPreselectedRef.current === normalizedPreselected) return
    lastPreselectedRef.current = normalizedPreselected
    if (!normalizedPreselected) return
    setAppToken('')
    setBotToken('')
    setAppKeeper(normalizedPreselected)
    setCustomAppKeeper(false)
    setBindKeeper(normalizedPreselected)
    setCustomBindKeeper(false)
  }, [normalizedPreselected])

  const selectAppKeeperTarget = (nextKeeper: string, nextCustom?: boolean) => {
    if (nextKeeper !== appKeeper) {
      setAppToken('')
      setBotToken('')
    }
    setAppKeeper(nextKeeper)
    if (nextCustom !== undefined) {
      setCustomAppKeeper(nextCustom)
    }
  }

  // Secret hygiene: clear entered raw tokens whenever leaving the dedicated app tab.
  const handleSwitchTab = (nextTab: SlackSubTab) => {
    if (nextTab !== 'apps') {
      setAppToken('')
      setBotToken('')
      setConfirmDeleteKeeper(null)
    }
    if (nextTab !== 'shared') {
      setSharedAppToken('')
      setSharedBotToken('')
      setShowSharedCredForm(false)
      setConfirmDeleteSharedCred(false)
    }
    setActiveTab(nextTab)
  }

  // Cross-reference boot-time `rows_remain` lists against live bindings/DM stores so already
  // unbound rows are neither displayed as still remaining nor re-dispatched (avoiding 404 aborts).
  const liveRemainingOverlap = (app: SlackAppRow): {
    readonly channels: readonly string[]
    readonly directMessages: readonly string[]
  } => {
    const owner = app.keeper_name
    if (!owner) {
      return { channels: app.remaining_channels, directMessages: app.remaining_direct_messages }
    }
    const channels = row.bindings.kind === 'read'
      ? app.remaining_channels.filter((chId) =>
          channelRows.some((b) => b.channel_id === chId && b.keeper_name === owner),
        )
      : app.remaining_channels
    const directMessages = row.directMessages?.rows.kind === 'read'
      ? app.remaining_direct_messages.filter((teamId) =>
          dmRows.some((d) => d.team_id === teamId && d.keeper_name === owner),
        )
      : app.remaining_direct_messages
    return { channels, directMessages }
  }

  const handleCopyManifest = () => {
    void copyToClipboard(SLACK_AGENT_MANIFEST_JSON).then((ok) => {
      if (!mountedRef.current) return
      if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
      setCopyState(ok ? 'copied' : 'failed')
      if (ok) {
        pushShellToast('Slack 앱 설정 템플릿(Manifest JSON)을 복사했습니다.', 'success')
      } else {
        pushShellToast('클립보드 복사 권한이 거부되었습니다.', 'error')
      }
      copyTimerRef.current = setTimeout(() => {
        copyTimerRef.current = null
        if (!mountedRef.current) return
        setCopyState('idle')
      }, 2000)
    })
  }

  const handleSetSlackEnabled = async (nextEnabled: boolean) => {
    if (!canAdmin || toggleBusyRef.current) return
    const startEpoch = currentSessionEpoch()
    const flightId = ++toggleFlightRef.current
    toggleBusyRef.current = true
    setToggleBusy(true)
    setToggleError(null)
    try {
      const res = await apiMutate<{ readonly ok?: boolean; readonly error?: string }>(
        'POST',
        '/api/v1/gate/connector/slack/enabled',
        { enabled: nextEnabled },
      )
      if (!isEpochCurrent(startEpoch)) return
      const active = mountedRef.current && toggleFlightRef.current === flightId
      if (!res.ok) {
        if (!active) return
        setToggleError(
          nextEnabled
            ? `Slack 켜기 실패: ${res.error.message}`
            : `Slack 끄기 실패: ${res.error.message}`,
        )
        return
      }
      if (res.value && typeof res.value === 'object' && res.value.ok === false) {
        if (!active) return
        const detail = typeof res.value.error === 'string' && res.value.error.trim()
          ? res.value.error.trim()
          : '서버가 요청을 완료하지 못했습니다.'
        setToggleError(
          nextEnabled
            ? `Slack 켜기 실패: ${detail}`
            : `Slack 끄기 실패: ${detail}`,
        )
        return
      }
      // A successful toggle may outlive its tab. The parent still owns the shared list.
      onMutated()
      if (!active) return
      setConfirmDisableSlack(false)
      setToggleError(null)
      pushShellToast(
        nextEnabled ? 'Slack 커넥터를 켜고 즉시 적용했습니다.' : 'Slack 커넥터를 껐습니다.',
        'success',
      )
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch) && toggleFlightRef.current === flightId) {
        toggleBusyRef.current = false
        setToggleBusy(false)
      }
    }
  }

  const anyBusy =
    appSubmitting
    || deletingKeeper !== null
    || resolvingOverlapKeeper !== null
    || bindSubmitting
    || unbindingKey !== null
  const appBusy = anyBusy
  const sharedBusy = anyBusy

  const effectiveAppKeeper =
    availableKeepers.length > 0 && !customAppKeeper
      ? availableKeepers.includes(appKeeper)
        ? appKeeper
        : ''
      : appKeeper
  const effectiveBindKeeper =
    availableKeepers.length > 0 && !customBindKeeper
      ? availableKeepers.includes(bindKeeper)
        ? bindKeeper
        : ''
      : bindKeeper

  const handleAppUpsert = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!canAdmin || appBusy || inFlightRef.current || connectorUnavailable) return

    const targetKeeper = effectiveAppKeeper.trim()
    const trimmedApp = appToken.trim()
    const trimmedBot = botToken.trim()

    if (!targetKeeper) {
      setAppFeedback({ kind: 'err', text: '연결할 Keeper를 선택하거나 입력하세요.' })
      return
    }
    if (!isValidSlackToken(trimmedApp, 'xapp-')) {
      setAppFeedback({ kind: 'err', text: '앱 연결 토큰은 공백·제어문자 없이 xapp- 뒤에 실제 값이 있어야 합니다.' })
      return
    }
    if (!isValidSlackToken(trimmedBot, 'xoxb-')) {
      setAppFeedback({ kind: 'err', text: '봇 토큰은 공백·제어문자 없이 xoxb- 뒤에 실제 값이 있어야 합니다.' })
      return
    }

    const startEpoch = currentSessionEpoch()
    const reqSeq = ++mutationSeqRef.current
    inFlightRef.current = true
    setAppSubmitting(true)
    setAppFeedback(null)
    try {
      const res = await apiMutate<unknown>(
        'POST',
        '/api/v1/gate/connector/slack/apps',
        {
          keeper_name: targetKeeper,
          app_token: trimmedApp,
          bot_token: trimmedBot,
          unbind_shared: unbindShared,
        },
      )
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) onMutated()
      if (!mountedRef.current || mutationSeqRef.current !== reqSeq) return
      if (!res.ok) {
        setAppFeedback({
          kind: 'err',
          text: slackTokenCheckMessage(res.error.body) ?? `전용 봇 적용 실패: ${res.error.message}`,
        })
        return
      }
      setAppToken('')
      setBotToken('')
      setAppFeedback({
        kind: 'ok',
        text: `${targetKeeper} 전용 Slack 봇을 저장했습니다. Slack 이 두 토큰을 확인했고 연결을 시작했습니다.`,
      })
      pushShellToast(`${targetKeeper} 전용 Slack 봇을 저장하고 연결을 시작했습니다.`, 'success')
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch) && mutationSeqRef.current === reqSeq) {
        inFlightRef.current = false
        setAppSubmitting(false)
      }
    }
  }

  const handleAppDelete = async (targetKeeper: string) => {
    if (!canAdmin || appBusy || inFlightRef.current) return
    const startEpoch = currentSessionEpoch()
    const reqSeq = ++mutationSeqRef.current
    inFlightRef.current = true
    setDeletingKeeper(targetKeeper)
    setAppFeedback(null)
    try {
      const res = await apiMutate<unknown>(
        'DELETE',
        '/api/v1/gate/connector/slack/apps',
        { keeper_name: targetKeeper },
      )
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) onMutated()
      if (!mountedRef.current || mutationSeqRef.current !== reqSeq) return
      setConfirmDeleteKeeper(null)
      if (!res.ok) {
        setAppFeedback({ kind: 'err', text: `전용 봇 제거 실패: ${res.error.message}` })
        return
      }
      setAppFeedback({
        kind: 'ok',
        text: `${targetKeeper} 전용 Slack 봇을 제거했습니다.`,
      })
      pushShellToast(`${targetKeeper} 전용 Slack 봇을 제거했습니다.`, 'success')
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch) && mutationSeqRef.current === reqSeq) {
        inFlightRef.current = false
        setDeletingKeeper(null)
      }
    }
  }

  const handleResolveOverlap = async (app: SlackAppRow) => {
    const targetKeeper = app.keeper_name
    if (!canAdmin || !targetKeeper || appBusy || inFlightRef.current) return

    const live = liveRemainingOverlap(app)
    const unbindQueue: { readonly label: string; readonly body: Record<string, string> }[] = [
      ...live.channels.map((channelId) => ({
        label: channelNameById.get(channelId) ? formatChannelHash(channelNameById.get(channelId)!) : channelId,
        body: { channel_id: channelId, keeper_name: targetKeeper },
      })),
      ...live.directMessages.map((teamId) => ({
        label: `DM ${teamId}`,
        body: { target_kind: 'direct_messages', target_id: teamId, keeper_name: targetKeeper },
      })),
    ]

    if (unbindQueue.length === 0) {
      selectAppKeeperTarget(targetKeeper, false)
      setUnbindShared(true)
      setAppFeedback({
        kind: 'ok',
        text: `${targetKeeper}의 공용 연결은 이미 해제되었습니다. 아래에서 토큰을 다시 적용하면 재시작 없이 전용 봇이 즉시 켜집니다.`,
      })
      appFormRef.current?.scrollIntoView?.({ behavior: 'smooth', block: 'nearest' })
      return
    }

    const startEpoch = currentSessionEpoch()
    const reqSeq = ++mutationSeqRef.current
    inFlightRef.current = true
    setResolvingOverlapKeeper(targetKeeper)
    setConfirmDeleteKeeper(null)
    setAppFeedback(null)
    let unboundCount = 0
    let alreadyGoneCount = 0
    try {
      for (const item of unbindQueue) {
        const res = await apiMutate<unknown>(
          'POST',
          '/api/v1/gate/connector/unbind?name=slack',
          item.body,
        )
        if (!isEpochCurrent(startEpoch)) return
        if (!res.ok) {
          if (res.error.status === 404) {
            alreadyGoneCount += 1
            if (!mountedRef.current || mutationSeqRef.current !== reqSeq) {
              if (unboundCount > 0) onMutated()
              return
            }
            continue
          }
          if (unboundCount > 0) onMutated()
          if (!mountedRef.current || mutationSeqRef.current !== reqSeq) return
          setAppFeedback({
            kind: 'err',
            text: `${targetKeeper}의 공용 연결(${item.label}) 해제 실패: ${res.error.message}`,
          })
          return
        }
        unboundCount += 1
        if (!mountedRef.current || mutationSeqRef.current !== reqSeq) {
          onMutated()
          return
        }
      }
      onMutated()
      if (!mountedRef.current || mutationSeqRef.current !== reqSeq) return
      selectAppKeeperTarget(targetKeeper, false)
      setUnbindShared(true)
      const summary = unboundCount > 0
        ? `${targetKeeper}의 겹치는 공용 연결 ${unboundCount}건을 해제했습니다.`
        : `${targetKeeper}의 겹치는 공용 연결 ${alreadyGoneCount}건이 이미 해제되어 있었습니다.`
      setAppFeedback({
        kind: 'ok',
        text: `${summary} 전용 봇의 연결 상태를 다시 확인합니다.`,
      })
      pushShellToast(summary, 'success')
      appFormRef.current?.scrollIntoView?.({ behavior: 'smooth', block: 'nearest' })
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch) && mutationSeqRef.current === reqSeq) {
        inFlightRef.current = false
        setResolvingOverlapKeeper(null)
      }
    }
  }

  const handleSharedBind = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!canAdmin || sharedBusy || inFlightRef.current) return

    const trimmedTarget = bindTargetId.trim()
    const trimmedKeeper = effectiveBindKeeper.trim()
    if (!trimmedTarget) {
      setSharedFeedback({
        kind: 'err',
        text: bindKind === 'direct_messages' ? '워크스페이스(팀) ID를 입력하세요.' : '연결할 Slack 채널을 선택하거나 ID를 입력하세요.',
      })
      return
    }
    if (!trimmedKeeper) {
      setSharedFeedback({ kind: 'err', text: '담당 Keeper를 선택하거나 입력하세요.' })
      return
    }

    const body = bindRequestBody({
      connectorId: 'slack',
      shape: 'slack',
      workspaceId: row.directMessages?.workspaceId ?? null,
      targetKind: bindKind,
      targetId: trimmedTarget,
      keeperName: trimmedKeeper,
      trigger: '',
      triggerUserId: '',
      unmentioned: 'passive',
    })

    const startEpoch = currentSessionEpoch()
    const reqSeq = ++mutationSeqRef.current
    inFlightRef.current = true
    setBindSubmitting(true)
    setSharedFeedback(null)
    try {
      const res = await apiMutate<unknown>('POST', '/api/v1/gate/connector/bind?name=slack', body)
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) onMutated()
      if (!mountedRef.current || mutationSeqRef.current !== reqSeq) return
      if (!res.ok) {
        setSharedFeedback({ kind: 'err', text: `공용 연결 추가 실패: ${res.error.message}` })
        return
      }
      setBindTargetId(bindKind === 'direct_messages' ? (row.directMessages?.workspaceId ?? '') : '')
      const resolvedTargetName = channelNameById.get(trimmedTarget)
      let targetDisplay = trimmedTarget
      if (bindKind === 'direct_messages') {
        targetDisplay = `DM 전체 (${trimmedTarget})`
      } else if (resolvedTargetName) {
        targetDisplay = `${formatChannelHash(resolvedTargetName)} (${trimmedTarget})`
      }
      setSharedFeedback({ kind: 'ok', text: `${targetDisplay} → ${trimmedKeeper} 연결을 추가했습니다.` })
      pushShellToast(`Slack 공용 연결(${targetDisplay} → ${trimmedKeeper})을 추가했습니다.`, 'success')
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch) && mutationSeqRef.current === reqSeq) {
        inFlightRef.current = false
        setBindSubmitting(false)
      }
    }
  }

  const handleSharedUnbind = async (
    rowKey: string,
    label: string,
    target: GateConnectorBinding | GateConnectorDirectMessagesRow,
  ) => {
    if (!canAdmin || sharedBusy || inFlightRef.current) return
    const startEpoch = currentSessionEpoch()
    const reqSeq = ++mutationSeqRef.current
    inFlightRef.current = true
    setUnbindingKey(rowKey)
    setSharedFeedback(null)
    try {
      const res = await apiMutate<unknown>(
        'POST',
        '/api/v1/gate/connector/unbind?name=slack',
        unbindRequestBody(target),
      )
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) onMutated()
      if (!mountedRef.current || mutationSeqRef.current !== reqSeq) return
      if (!res.ok) {
        setSharedFeedback({ kind: 'err', text: `공용 연결 해제 실패: ${res.error.message}` })
        return
      }
      setSharedFeedback({ kind: 'ok', text: `${label} 연결을 해제했습니다.` })
      pushShellToast(`Slack ${label} 연결을 해제했습니다.`, 'success')
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch) && mutationSeqRef.current === reqSeq) {
        inFlightRef.current = false
        setUnbindingKey(null)
      }
    }
  }

  const handleSharedCredentialsUpsert = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!canAdmin || sharedCredBusyRef.current) return
    const trimmedApp = sharedAppToken.trim()
    const trimmedBot = sharedBotToken.trim()
    if (!isValidSlackToken(trimmedApp, 'xapp-')) {
      setSharedCredFeedback({ kind: 'err', text: '앱 연결 토큰은 공백·제어문자 없이 xapp- 뒤에 실제 값이 있어야 합니다.' })
      return
    }
    if (!isValidSlackToken(trimmedBot, 'xoxb-')) {
      setSharedCredFeedback({ kind: 'err', text: '봇 토큰은 공백·제어문자 없이 xoxb- 뒤에 실제 값이 있어야 합니다.' })
      return
    }
    const startEpoch = currentSessionEpoch()
    const flightId = ++sharedCredFlightRef.current
    sharedCredBusyRef.current = true
    setSharedCredSaving(true)
    setSharedCredFeedback(null)
    try {
      const res = await apiMutate<{ readonly ok?: boolean; readonly error?: string }>(
        'POST',
        '/api/v1/gate/connector/slack/shared-credentials',
        { app_token: trimmedApp, bot_token: trimmedBot },
      )
      if (!isEpochCurrent(startEpoch)) return
      const active = mountedRef.current && sharedCredFlightRef.current === flightId
      if (!res.ok) {
        // Slack stopped the save before anything was written: the typed
        // tokens stay so the same save can be tried again.
        const tokenCheck = slackTokenCheckMessage(res.error.body)
        if (tokenCheck !== null) {
          if (active) setSharedCredFeedback({ kind: 'err', text: tokenCheck })
          return
        }
        if (res.error.status === 503) {
          onMutated()
        }
        if (!active) return
        if (res.error.status === 503) {
          setSharedAppToken('')
          setSharedBotToken('')
        }
        setSharedCredFeedback({ kind: 'err', text: `공용 봇 토큰 저장 실패: ${res.error.message}` })
        return
      }
      if (res.value && typeof res.value === 'object' && res.value.ok === false) {
        if (!active) return
        const detail = typeof res.value.error === 'string' && res.value.error.trim()
          ? res.value.error.trim()
          : '서버가 요청을 완료하지 못했습니다.'
        setSharedCredFeedback({ kind: 'err', text: `공용 봇 토큰 저장 실패: ${detail}` })
        return
      }
      onMutated()
      if (!active) return
      setSharedAppToken('')
      setSharedBotToken('')
      setShowSharedCredForm(false)
      setConfirmDeleteSharedCred(false)
      setSharedCredFeedback({
        kind: 'ok',
        text: '공용 Slack 봇 토큰을 보호 파일(0600)에 저장하고 즉시 적용했습니다.',
      })
      pushShellToast('공용 Slack 봇 토큰을 저장하고 바로 연결을 갱신했습니다.', 'success')
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch) && sharedCredFlightRef.current === flightId) {
        sharedCredBusyRef.current = false
        setSharedCredSaving(false)
      }
    }
  }

  const handleSharedCredentialsDelete = async () => {
    if (!canAdmin || sharedCredBusyRef.current) return
    const startEpoch = currentSessionEpoch()
    const flightId = ++sharedCredFlightRef.current
    sharedCredBusyRef.current = true
    setSharedCredDeleting(true)
    setSharedCredFeedback(null)
    try {
      const res = await apiMutate<{ readonly ok?: boolean; readonly error?: string }>(
        'DELETE',
        '/api/v1/gate/connector/slack/shared-credentials',
        {},
      )
      if (!isEpochCurrent(startEpoch)) return
      const active = mountedRef.current && sharedCredFlightRef.current === flightId
      if (!res.ok) {
        if (!active) return
        setConfirmDeleteSharedCred(false)
        setSharedCredFeedback({ kind: 'err', text: `저장된 공용 토큰 삭제 실패: ${res.error.message}` })
        return
      }
      if (res.value && typeof res.value === 'object' && res.value.ok === false) {
        if (!active) return
        setConfirmDeleteSharedCred(false)
        const detail = typeof res.value.error === 'string' && res.value.error.trim()
          ? res.value.error.trim()
          : '서버가 요청을 완료하지 못했습니다.'
        setSharedCredFeedback({ kind: 'err', text: `저장된 공용 토큰 삭제 실패: ${detail}` })
        return
      }
      onMutated()
      if (!active) return
      setConfirmDeleteSharedCred(false)
      setSharedAppToken('')
      setSharedBotToken('')
      setShowSharedCredForm(false)
      setSharedCredFeedback({ kind: 'ok', text: '저장된 공용 Slack 봇 토큰 파일을 삭제했습니다.' })
      pushShellToast('저장된 공용 Slack 봇 토큰을 삭제했습니다.', 'success')
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch) && sharedCredFlightRef.current === flightId) {
        sharedCredBusyRef.current = false
        setSharedCredDeleting(false)
      }
    }
  }

  const connectionStatus = slackConnectionSummary(row, keeperApps)
  const sharedCredBadge = slackSharedCredentialBadgeOf(row)
  const sharedTokenConfigured = isSharedTokenConfigured(row)
  const sharedCredBusy = sharedCredSaving || sharedCredDeleting
  const canSubmitSharedCred = !sharedCredBusy && sharedAppToken.trim() !== '' && sharedBotToken.trim() !== ''
  let sharedSourceDesc = '공용 Slack 봇 토큰이 아직 등록되지 않았습니다.'
  if (row.credential_source === 'file') {
    sharedSourceDesc = '서버 전용 보호 파일(0600)에 저장된 공용 토큰을 사용 중입니다.'
  } else if (row.credential_source === 'env') {
    sharedSourceDesc = isPartialEnvSharedToken(row)
      ? '환경변수에 xapp- 또는 xoxb- 중 하나만 설정되어 있습니다. 두 토큰을 모두 등록하면 보호 파일(0600)이 우선 적용됩니다.'
      : '환경변수 공용 토큰을 사용 중입니다. 새 토큰을 등록하면 보호 파일(0600)이 우선 적용됩니다.'
  } else if (sharedTokenConfigured) {
    sharedSourceDesc = '설정된 공용 Slack 봇 토큰을 사용 중입니다.'
  }
  let sharedCredSubmitLabel = '공용 토큰 등록 · 즉시 적용'
  if (sharedCredSaving) sharedCredSubmitLabel = '저장 중…'
  else if (sharedTokenConfigured) sharedCredSubmitLabel = '공용 토큰 교체 · 즉시 적용'
  let copyButtonLabel = '앱 설정 템플릿 복사'
  if (copyState === 'copied') copyButtonLabel = '템플릿 복사됨'
  else if (copyState === 'failed') copyButtonLabel = '복사 실패'

  let dedicatedCountBadge: string | null = null
  if (!connectorUnavailable && activeDedicatedCount > 0) dedicatedCountBadge = `전용 봇 ${activeDedicatedCount}개 동작 중`
  else if (keeperApps.length > 0) dedicatedCountBadge = `전용 봇 ${keeperApps.length}개 등록됨`

  const showChannelPicker = bindKind === 'channel' && channelDirectory.mappings.length > 0 && !manualChannelInput
  const canSubmitApp = !connectorUnavailable && !appBusy && effectiveAppKeeper.trim() !== '' && appToken.trim() !== '' && botToken.trim() !== ''
  const canSubmitSharedBind = !sharedBusy && bindTargetId.trim() !== '' && effectiveBindKeeper.trim() !== ''
  const rawRowErrorText = visibleSlackRowError(row.error, slackDisabled)
  const extraRowErrorText =
    configInvalidReason !== null && rawRowErrorText === configInvalidReason ? '' : rawRowErrorText

  const formatRemainingOverlap = (
    channels: readonly string[],
    directMessages: readonly string[],
  ): string => {
    const parts: string[] = []
    if (channels.length > 0) {
      const names = channels.map((id) => {
        const name = channelNameById.get(id)
        return name ? `${formatChannelHash(name)} (${id})` : id
      })
      parts.push(`채널 ${names.join(', ')}`)
    }
    if (directMessages.length > 0) {
      parts.push(`DM ${directMessages.join(', ')}`)
    }
    return parts.join(' · ')
  }

  const renderAuditRow = (entry: ConnectorAuditEntry, idx: number): ReactElement => {
    const actionMeta = auditActionLabelKo(entry.action)
    const channelName = channelNameById.get(entry.targetId)
    const targetDisplay = channelName ? `${formatChannelHash(channelName)} (${entry.targetId})` : entry.targetId
    const showPreviousKeeper =
      Boolean(entry.previousKeeper) && entry.previousKeeper !== entry.keeperName
    return html`
      <div key=${`${entry.timestamp}-${entry.targetId}-${idx}`} className="conn-row" data-testid="slack-audit-row">
        <div className="conn-row-head">
          <span className="kp-pill" data-tone=${actionMeta.tone ?? undefined}>${actionMeta.label}</span>
          <strong className="mono">${targetDisplay}</strong>
          ${entry.keeperName && html`<span>→ <strong>${entry.keeperName}</strong></span>`}
          ${showPreviousKeeper && html`<span className="conn-muted">(이전: ${entry.previousKeeper})</span>`}
        </div>
        <span className="conn-muted mono">
          ${formatAuditTimestamp(entry.timestamp)} · ${entry.actorName || 'system'}
        </span>
      </div>
    `
  }

  return html`
    <div className="set-inspector" data-testid="slack-connector-section" style=${{ padding: 0, border: 0, background: 'transparent' }}>
      <!-- Step 1: Slack connection status + manifest copy + 3-step guide -->
      <div className="conn-block" data-testid="slack-step-status">
        <div className="conn-block-title">
          <div className="kp-pill-row">
            <h3>1. Slack 연결 상태</h3>
            <span className="kp-pill" data-testid="slack-status-pill" data-tone=${connectionStatus.tone ?? undefined}>
              ${connectionStatus.label}
            </span>
            ${dedicatedCountBadge !== null && html`<span className="kp-pill">${dedicatedCountBadge}</span>`}
            ${row.gateway?.last_ready_at
              ? html`<span className="conn-muted mono">최근 연결 ${formatIsoTime(row.gateway.last_ready_at)}</span>`
              : null}
          </div>
          <div className="conn-row-actions">
            <button
              type="button"
              className="btn-ghost btn-sm"
              data-testid="slack-copy-manifest-btn"
              onClick=${handleCopyManifest}
            >
              ${copyButtonLabel}
            </button>
            ${!slackDisabled && !configDisabledFlag && canAdmin && html`
              <button
                type="button"
                className="btn-ghost btn-sm"
                data-testid="slack-disable-btn"
                aria-expanded=${confirmDisableSlack}
                disabled=${toggleBusy}
                onClick=${() => {
                  setConfirmDisableSlack(true)
                  setToggleError(null)
                }}
              >
                Slack 끄기
              </button>
            `}
          </div>
        </div>

        ${!slackDisabled && !configDisabledFlag && canAdmin && confirmDisableSlack && html`
          <div className="conn-confirm-bar" role="region" aria-label="Slack 끄기 확인" data-testid="slack-disable-confirm-bar">
            <span className="conn-confirm-text">
              Slack 커넥터를 끄면 연결된 모든 Slack 봇이 즉시 중단됩니다.
            </span>
            <div className="conn-row-actions">
              <button
                type="button"
                className="btn-danger btn-sm"
                data-testid="slack-disable-confirm-btn"
                disabled=${toggleBusy}
                onClick=${() => void handleSetSlackEnabled(false)}
              >
                ${toggleBusy ? '끄는 중…' : '끄기 확인'}
              </button>
              <button
                type="button"
                className="btn-ghost btn-sm"
                data-testid="slack-disable-cancel-btn"
                disabled=${toggleBusy}
                onClick=${() => {
                  setConfirmDisableSlack(false)
                  setToggleError(null)
                }}
              >
                취소
              </button>
            </div>
          </div>
        `}

        ${slackDisabled && html`
          <div className="conn-disabled-callout" data-testid="slack-disabled-callout">
            <div className="conn-disabled-callout-body">
              <strong className="conn-disabled-callout-title">Slack 커넥터가 꺼져 있습니다</strong>
              <p className="conn-disabled-callout-desc">
                서버 설정(<code>[slack] enabled = false</code>)에서 Slack 연동이 꺼져 있어 전용 봇을 등록하거나 대화방을 연결할 수 없습니다. 아래 버튼으로 바로 켤 수 있으며 서버를 재시작할 필요는 없습니다.
              </p>
            </div>
            ${canAdmin
              ? html`
                  <div className="conn-row-actions">
                    <button
                      type="button"
                      className="btn-primary btn-sm"
                      data-testid="slack-enable-btn"
                      disabled=${toggleBusy}
                      onClick=${() => void handleSetSlackEnabled(true)}
                    >
                      ${toggleBusy ? '켜는 중…' : 'Slack 커넥터 켜기 (즉시 적용)'}
                    </button>
                  </div>
                `
              : html`
                  <p className="conn-muted" data-testid="slack-disabled-readonly-note">
                    관리자가 이 화면 또는 Settings → 워크스페이스 설정에서 Slack 커넥터를 켤 수 있습니다.
                  </p>
                `}
          </div>
        `}

        ${configInvalidReason !== null && html`
          <div className="conn-disabled-callout" role="alert" data-testid="slack-config-invalid-callout">
            <div className="conn-disabled-callout-body">
              <strong className="conn-disabled-callout-title">Slack 커넥터 설정 오류</strong>
              <p className="conn-disabled-callout-desc">${configInvalidReason}</p>
            </div>
            ${canAdmin && configDisabledFlag && html`
              <div className="conn-row-actions">
                <button
                  type="button"
                  className="btn-primary btn-sm"
                  data-testid="slack-enable-btn"
                  disabled=${toggleBusy}
                  onClick=${() => void handleSetSlackEnabled(true)}
                >
                  ${toggleBusy ? '켜는 중…' : 'Slack 커넥터 켜기 (즉시 적용)'}
                </button>
              </div>
            `}
          </div>
        `}

        ${toggleError !== null && html`
          <div role="alert" className="ap-error" data-testid="slack-toggle-error">${toggleError}</div>
        `}

        ${extraRowErrorText !== '' && html`
          <div role="alert" className="ap-error" data-testid="slack-connector-error">${extraRowErrorText}</div>
        `}

        <details className="ap-disclosure" data-testid="slack-setup-guide">
          <summary className="ap-disclosure-trigger">
            <span>처음 연결하시나요? Slack Agent 앱(<code>agent_view</code>) 3단계 만들기 가이드</span>
            <span className="conn-muted" aria-hidden="true">펼치기 ▾</span>
          </summary>
          <div className="ap-disclosure-body">
            <ol className="conn-step-list">
              <li>
                위 <strong>[앱 설정 템플릿 복사]</strong>를 누른 뒤 <code>api.slack.com/apps</code> →
                <strong> Create New App → From a manifest</strong>에 그대로 붙여넣으세요.
                (구형 <code>assistant_view</code> 대신 최신 <code>features.agent_view</code> + <code>agent_tasks_enabled</code>·Socket Mode·14개 Bot Scope·9개 이벤트를 자동 설정합니다.)
              </li>
              <li>
                <strong>Socket Mode</strong>에서 <code>connections:write</code> 권한으로 <strong>앱 연결 토큰(<code>xapp-...</code>)</strong>을 만들고,
                워크스페이스에 설치해 <strong>봇 토큰(<code>xoxb-...</code>)</strong>을 복사하세요. (공인 URL·OAuth 콜백 불필요)
              </li>
              <li>
                아래 <strong>3. 연결된 Keeper 관리 → [+ Keeper 전용 Slack 봇 추가]</strong>에 붙여넣고 저장하면
                재시작 없이 바로 연결됩니다.
              </li>
            </ol>
            <p className="conn-muted" data-testid="slack-agent-features-note">
              <strong>자동 지원 Agent 기능:</strong> 실시간 스트리밍(<code>chat.startStream</code>) · 도구 실행 계획 카드(<code>plan</code>) ·
              진행 중 Stop 버튼 중단(<code>agent_session_stopped</code>) · 보고 있는 채널 문맥(<code>app_context_changed</code>) ·
              맞춤 추천 프롬프트 4개 · 이미지 입력/파일 업로드(<code>files:read/write</code>) ·
              Operator Keeper의 Slack 내 도구 승인 버튼(Slack 계정을 이은 Admin이 누릅니다).
            </p>
          </div>
        </details>
      </div>

      <!-- Step 2: Live trigger policy editor -->
      <${ConnectorPolicyEditor}
        connector="slack"
        currentPolicy=${row.gateway?.trigger_policy ?? 'mention_or_thread'}
        canAdmin=${canAdmin}
        refreshNonce=${refreshNonce}
        onSaved=${onMutated}
      />

      <!-- Step 3: Connected Keepers (Dedicated Apps / Shared Bindings / Audit) -->
      <div className="conn-block" data-testid="slack-step-keepers">
        <div className="conn-block-title">
          <h3>3. 연결된 Keeper 관리</h3>
          <div
            className="ap-seg"
            role="radiogroup"
            aria-label="Slack 연결 방식"
            onKeyDown=${(event: ReactKeyboardEvent) => focusNavigationControl(event, '[role="radio"]', 'horizontal')}
          >
            <button
              type="button"
              role="radio"
              className="ap-seg-btn"
              data-testid="slack-tab-apps"
              aria-checked=${activeTab === 'apps'}
              tabIndex=${activeTab === 'apps' ? 0 : -1}
              onClick=${() => handleSwitchTab('apps')}
            >
              Keeper별 전용 봇 (${keeperApps.length})
            </button>
            <button
              type="button"
              role="radio"
              className="ap-seg-btn"
              data-testid="slack-tab-shared"
              aria-checked=${activeTab === 'shared'}
              tabIndex=${activeTab === 'shared' ? 0 : -1}
              onClick=${() => handleSwitchTab('shared')}
            >
              ${row.bindings.kind === 'unreadable' || row.directMessages?.rows.kind === 'unreadable'
                ? '공용 봇 채널 연결 (확인 필요)'
                : `공용 봇 채널 연결 (${sharedBindingCount})`}
            </button>
            <button
              type="button"
              role="radio"
              className="ap-seg-btn"
              data-testid="slack-tab-audit"
              aria-checked=${activeTab === 'audit'}
              tabIndex=${activeTab === 'audit' ? 0 : -1}
              onClick=${() => handleSwitchTab('audit')}
            >
              최근 변경 기록
            </button>
          </div>
        </div>

        ${activeTab === 'apps' && html`
          <div style=${SUBTAB_STACK_STYLE} data-testid="slack-subtab-apps">
            <p className="conn-desc" data-testid="slack-mode-desc">
              각 Keeper가 자기 이름의 별도 Slack 앱으로 활동하며 DM, 실시간 스트리밍, 파일, 버튼 승인을 지원합니다.
            </p>

            ${slackApps?.folder_error && html`
              <div role="alert" className="ap-error" data-testid="slack-apps-folder-error">
                전용 봇 설정 폴더 읽기 실패: ${slackApps.folder_error}
              </div>
            `}

            ${slackApps && slackApps.stray_files.length > 0 && html`
              <div role="status" className="conn-muted" data-testid="slack-apps-stray-files">
                Keeper와 맞지 않는 설정 파일: <span className="mono">${slackApps.stray_files.join(', ')}</span>
              </div>
            `}

            <div className="conn-row-list">
              ${keeperApps.length === 0
                ? html`<p className="conn-muted">등록된 Keeper 전용 Slack 봇이 없습니다. 아래에서 바로 추가할 수 있습니다.</p>`
                : keeperApps.map((app) => {
                    const rowKeeper = app.keeper_name ?? '(unknown)'
                    const phase = slackAppPhaseView(app)
                    const metaParts = [
                      app.workspace_id ? `팀 ${app.workspace_id}` : null,
                      app.bot_user_id ? `봇 ${app.bot_user_id}` : null,
                    ].filter((part): part is string => part !== null)
                    const liveOverlap = app.phase === 'rows_remain'
                      ? liveRemainingOverlap(app)
                      : { channels: [], directMessages: [] }
                    const hasLiveOverlap =
                      liveOverlap.channels.length > 0 || liveOverlap.directMessages.length > 0
                    const overlapSummary = hasLiveOverlap
                      ? formatRemainingOverlap(liveOverlap.channels, liveOverlap.directMessages)
                      : ''
                    const confirming = app.keeper_name !== null && confirmDeleteKeeper === app.keeper_name
                    return html`
                      <div
                        key=${`keeper:${rowKeeper}`}
                        className=${phase.warnRow ? 'conn-row is-warn' : 'conn-row'}
                        data-testid="slack-dedicated-app-row"
                        data-keeper=${rowKeeper}
                        data-phase=${app.phase}
                      >
                        <div className="conn-row-main">
                          <div className="conn-row-head">
                            <strong>${rowKeeper}</strong>
                            <span className="kp-pill" data-tone=${phase.tone ?? undefined}>${phase.label}</span>
                            ${metaParts.length > 0 && html`
                              <span className="conn-muted mono">${metaParts.join(' · ')}</span>
                            `}
                          </div>
                          ${app.phase === 'rows_remain' && html`
                            <span className="conn-muted" data-testid="slack-overlap-hint">
                              ${hasLiveOverlap
                                ? `공용 연결(${overlapSummary})을 먼저 풀어야 전용 봇이 켜집니다. 해제 후 아래에서 토큰을 다시 적용하거나 서버를 재시작하세요.`
                                : '공용 연결은 모두 해제되었습니다. 아래에서 토큰을 다시 적용하면 재시작 없이 바로 켜집니다.'}
                            </span>
                          `}
                          ${app.error && app.phase !== 'rows_remain' && html`
                            <span className=${app.phase === 'not_configured' ? 'conn-muted' : 'ap-error'}>
                              ${app.error}
                            </span>
                          `}
                        </div>

                        ${canAdmin && app.keeper_name !== null && html`
                          <div className="conn-row-actions">
                            ${confirming
                              ? html`
                                  <span className="conn-muted">제거할까요?</span>
                                  <button
                                    type="button"
                                    className="btn-danger btn-sm"
                                    data-testid="slack-app-delete-confirm"
                                    disabled=${appBusy}
                                    onClick=${() => void handleAppDelete(app.keeper_name!)}
                                  >
                                    ${deletingKeeper === app.keeper_name ? '제거 중…' : '제거 확인'}
                                  </button>
                                  <button
                                    type="button"
                                    className="btn-ghost btn-sm"
                                    data-testid="slack-app-delete-cancel"
                                    disabled=${appBusy}
                                    onClick=${() => setConfirmDeleteKeeper(null)}
                                  >
                                    취소
                                  </button>
                                `
                              : html`
                                  ${app.phase === 'rows_remain' && html`
                                    <button
                                      type="button"
                                      className="btn-primary btn-sm"
                                      data-testid="slack-app-resolve-overlap-btn"
                                      disabled=${appBusy}
                                      onClick=${() => void handleResolveOverlap(app)}
                                    >
                                      ${resolvingOverlapKeeper === app.keeper_name
                                        ? '해제 중…'
                                        : hasLiveOverlap
                                          ? '겹치는 공용 연결 해제'
                                          : '토큰 다시 적용해 지금 시작'}
                                    </button>
                                  `}
                                  <button
                                    type="button"
                                    className="btn-ghost btn-sm"
                                    data-testid="slack-app-rotate-btn"
                                    aria-label=${`${app.keeper_name} 토큰 교체`}
                                    disabled=${appBusy}
                                    onClick=${() => {
                                      selectAppKeeperTarget(app.keeper_name!, false)
                                      setConfirmDeleteKeeper(null)
                                      setAppFeedback(null)
                                      appFormRef.current?.scrollIntoView?.({ behavior: 'smooth', block: 'nearest' })
                                    }}
                                  >
                                    토큰 교체
                                  </button>
                                  <button
                                    type="button"
                                    className="btn-danger btn-sm"
                                    data-testid="slack-app-delete-btn"
                                    aria-label=${`${app.keeper_name} 전용 봇 제거`}
                                    disabled=${appBusy}
                                    onClick=${() => {
                                      setConfirmDeleteKeeper(app.keeper_name)
                                      setAppFeedback(null)
                                    }}
                                  >
                                    제거
                                  </button>
                                `}
                          </div>
                        `}
                      </div>
                    `
                  })}
            </div>

            ${appFeedback !== null && html`
              <div
                role=${appFeedback.kind === 'err' ? 'alert' : 'status'}
                className=${appFeedback.kind === 'err' ? 'ap-error' : 'conn-muted'}
                data-testid="slack-app-feedback"
              >
                ${appFeedback.text}
              </div>
            `}

            ${canAdmin && html`
              <form
                ref=${appFormRef}
                className="conn-form"
                data-testid="slack-app-upsert-form"
                onSubmit=${(ev: SyntheticEvent) => void handleAppUpsert(ev)}
              >
                <div className="wka-h">
                  <strong>+ Keeper 전용 Slack 봇 추가</strong>
                  <div className="conn-row-actions">
                    <span className="conn-muted">토큰은 서버에만 보호 저장(0600)되며 다시 표시되지 않습니다.</span>
                    ${availableKeepers.length > 0 && html`
                      <button
                        type="button"
                        className="btn-ghost btn-sm"
                        data-testid="slack-app-keeper-mode-toggle"
                        disabled=${appBusy}
                        onClick=${() => selectAppKeeperTarget('', !customAppKeeper)}
                      >
                        ${customAppKeeper ? '목록에서 선택' : '직접 입력'}
                      </button>
                    `}
                  </div>
                </div>

                <div className="conn-form-grid">
                  <div className="conn-field">
                    <label htmlFor=${`${idPrefix}-app-keeper`}>연결할 Keeper</label>
                    ${availableKeepers.length > 0 && !customAppKeeper
                      ? html`
                          <select
                            id=${`${idPrefix}-app-keeper`}
                            className="ap-select"
                            data-testid="slack-app-keeper-select"
                            value=${availableKeepers.includes(appKeeper) ? appKeeper : ''}
                            disabled=${appBusy}
                            onChange=${(ev: SyntheticEvent) =>
                              selectAppKeeperTarget((ev.currentTarget as HTMLSelectElement).value)
                            }
                          >
                            <option value="">Keeper 선택…</option>
                            ${availableKeepers.map((name) => html`
                              <option key=${name} value=${name}>
                                ${dedicatedKeeperSet.has(name) ? `${name} (토큰 교체)` : name}
                              </option>
                            `)}
                          </select>
                        `
                      : html`
                          <input
                            id=${`${idPrefix}-app-keeper`}
                            type="text"
                            className="ap-input"
                            data-testid="slack-app-keeper-input"
                            placeholder="keeper_name"
                            value=${appKeeper}
                            disabled=${appBusy}
                            onChange=${(ev: SyntheticEvent) =>
                              selectAppKeeperTarget((ev.currentTarget as HTMLInputElement).value)
                            }
                          />
                        `}
                  </div>

                  <div className="conn-field" style=${FIELD_ALIGN_END_STYLE}>
                    <label style=${CHECKBOX_LABEL_STYLE}>
                      <input
                        type="checkbox"
                        data-testid="slack-app-unbind-shared-checkbox"
                        checked=${unbindShared}
                        disabled=${appBusy}
                        onChange=${(ev: SyntheticEvent) =>
                          setUnbindShared((ev.currentTarget as HTMLInputElement).checked)
                        }
                      />
                      <span>기존 공용 채널 연결 자동으로 풀기</span>
                    </label>
                    <small>중복 응답 경고를 자동으로 방지합니다.</small>
                  </div>

                  <div className="conn-field">
                    <label htmlFor=${`${idPrefix}-xapp-token`}>앱 연결 토큰 (<code>xapp-...</code>)</label>
                    <input
                      id=${`${idPrefix}-xapp-token`}
                      type="password"
                      autoComplete="off"
                      className="ap-input mono"
                      data-testid="slack-app-token-input"
                      placeholder="xapp-1-..."
                      value=${appToken}
                      disabled=${appBusy}
                      onChange=${(ev: SyntheticEvent) => setAppToken((ev.currentTarget as HTMLInputElement).value)}
                    />
                    <small>Basic Information → App-Level Tokens</small>
                  </div>

                  <div className="conn-field">
                    <label htmlFor=${`${idPrefix}-xoxb-token`}>봇 토큰 (<code>xoxb-...</code>)</label>
                    <input
                      id=${`${idPrefix}-xoxb-token`}
                      type="password"
                      autoComplete="off"
                      className="ap-input mono"
                      data-testid="slack-bot-token-input"
                      placeholder="xoxb-..."
                      value=${botToken}
                      disabled=${appBusy}
                      onChange=${(ev: SyntheticEvent) => setBotToken((ev.currentTarget as HTMLInputElement).value)}
                    />
                    <small>OAuth & Permissions → Bot User OAuth Token</small>
                  </div>
                </div>

                ${slackDisabled && html`
                  <p className="conn-muted" data-testid="slack-app-disabled-note">
                    위 1단계에서 Slack 커넥터를 먼저 켜면 전용 봇을 바로 등록할 수 있어요.
                  </p>
                `}
                ${configInvalidReason !== null && html`
                  <p className="conn-muted" data-testid="slack-app-config-invalid-note">
                    위 1단계의 Slack 커넥터 설정 오류를 먼저 해결하면 전용 봇을 등록할 수 있어요.
                  </p>
                `}

                <div style=${FORM_SUBMIT_ROW_STYLE}>
                  <button
                    type="submit"
                    className="btn-primary btn-sm"
                    data-testid="slack-app-upsert-submit"
                    disabled=${!canSubmitApp}
                  >
                    ${appSubmitting ? '연결 중…' : '등록하고 바로 연결'}
                  </button>
                </div>
              </form>
            `}
          </div>
        `}

        ${activeTab === 'shared' && html`
          <div style=${SUBTAB_STACK_STYLE} data-testid="slack-subtab-shared">
            <p className="conn-desc" data-testid="slack-mode-desc">
              공용 Slack 앱 1개를 두고 채널이나 워크스페이스 DM마다 담당 Keeper를 연결하는 방식입니다.
            </p>

            <div className="conn-row" data-testid="slack-shared-credential-card">
              <div className="conn-row-main">
                <div className="conn-row-head">
                  <strong>공용 Slack 봇 토큰</strong>
                  <span
                    className="kp-pill"
                    data-testid="slack-shared-credential-pill"
                    data-tone=${sharedCredBadge.tone ?? undefined}
                  >
                    ${sharedCredBadge.label}
                  </span>
                </div>
                <span className="conn-muted">${sharedSourceDesc}</span>
              </div>
              ${canAdmin && sharedTokenConfigured && html`
                <div className="conn-row-actions">
                  <button
                    type="button"
                    className="btn-ghost btn-sm"
                    data-testid="slack-shared-cred-toggle"
                    aria-expanded=${showSharedCredForm}
                    disabled=${sharedCredBusy}
                    onClick=${() => {
                      setShowSharedCredForm((prev) => {
                        if (prev) {
                          setSharedAppToken('')
                          setSharedBotToken('')
                        }
                        return !prev
                      })
                      setConfirmDeleteSharedCred(false)
                      setSharedCredFeedback(null)
                    }}
                  >
                    ${showSharedCredForm ? '닫기' : '토큰 교체'}
                  </button>
                  ${row.credential_source === 'file' && html`
                    <button
                      type="button"
                      className="btn-danger btn-sm"
                      data-testid="slack-shared-cred-delete-btn"
                      disabled=${sharedCredBusy}
                      onClick=${() => {
                        setConfirmDeleteSharedCred(true)
                        setShowSharedCredForm(false)
                        setSharedAppToken('')
                        setSharedBotToken('')
                        setSharedCredFeedback(null)
                      }}
                    >
                      저장된 토큰 삭제
                    </button>
                  `}
                </div>
              `}
            </div>

            ${canAdmin && row.credential_source === 'file' && confirmDeleteSharedCred && html`
              <div
                className="conn-confirm-bar"
                role="region"
                aria-label="저장된 공용 Slack 봇 토큰 삭제 확인"
                data-testid="slack-shared-cred-delete-confirm-bar"
              >
                <span className="conn-confirm-text">
                  저장된 공용 Slack 봇 토큰 파일(0600)을 삭제합니다. 환경변수에 공용 토큰이 없으면 공용 봇 연결이 중단됩니다.
                </span>
                <div className="conn-row-actions">
                  <button
                    type="button"
                    className="btn-danger btn-sm"
                    data-testid="slack-shared-cred-delete-confirm"
                    disabled=${sharedCredBusy}
                    onClick=${() => void handleSharedCredentialsDelete()}
                  >
                    ${sharedCredDeleting ? '삭제 중…' : '삭제 확인'}
                  </button>
                  <button
                    type="button"
                    className="btn-ghost btn-sm"
                    data-testid="slack-shared-cred-delete-cancel"
                    disabled=${sharedCredBusy}
                    onClick=${() => {
                      setConfirmDeleteSharedCred(false)
                      setSharedCredFeedback(null)
                    }}
                  >
                    취소
                  </button>
                </div>
              </div>
            `}

            ${canAdmin && sharedCredFeedback !== null && html`
              <div
                role=${sharedCredFeedback.kind === 'err' ? 'alert' : 'status'}
                className=${sharedCredFeedback.kind === 'err' ? 'ap-error' : 'conn-muted'}
                data-testid="slack-shared-cred-feedback"
              >
                ${sharedCredFeedback.text}
              </div>
            `}

            ${canAdmin && (!sharedTokenConfigured || showSharedCredForm) && html`
              <form
                className="conn-form"
                data-testid="slack-shared-cred-form"
                onSubmit=${(ev: SyntheticEvent) => void handleSharedCredentialsUpsert(ev)}
              >
                <div className="wka-h">
                  <strong>${sharedTokenConfigured ? '공용 Slack 봇 토큰 교체' : '+ 공용 Slack 봇 토큰 등록'}</strong>
                  <span className="conn-muted">토큰은 서버 전용 보호 파일(0600)에 저장되며 다시 표시되지 않습니다.</span>
                </div>
                <div className="conn-form-grid">
                  <div className="conn-field">
                    <label htmlFor=${`${idPrefix}-shared-xapp-token`}>앱 연결 토큰 (<code>xapp-...</code>)</label>
                    <input
                      id=${`${idPrefix}-shared-xapp-token`}
                      type="password"
                      autoComplete="new-password"
                      className="ap-input mono"
                      data-testid="slack-shared-app-token-input"
                      placeholder="xapp-1-..."
                      value=${sharedAppToken}
                      disabled=${sharedCredBusy}
                      onChange=${(ev: SyntheticEvent) =>
                        setSharedAppToken((ev.currentTarget as HTMLInputElement).value)
                      }
                    />
                    <small>Basic Information → App-Level Tokens</small>
                  </div>
                  <div className="conn-field">
                    <label htmlFor=${`${idPrefix}-shared-xoxb-token`}>봇 토큰 (<code>xoxb-...</code>)</label>
                    <input
                      id=${`${idPrefix}-shared-xoxb-token`}
                      type="password"
                      autoComplete="new-password"
                      className="ap-input mono"
                      data-testid="slack-shared-bot-token-input"
                      placeholder="xoxb-..."
                      value=${sharedBotToken}
                      disabled=${sharedCredBusy}
                      onChange=${(ev: SyntheticEvent) =>
                        setSharedBotToken((ev.currentTarget as HTMLInputElement).value)
                      }
                    />
                    <small>OAuth & Permissions → Bot User OAuth Token</small>
                  </div>
                </div>
                <div style=${FORM_SUBMIT_ROW_STYLE}>
                  <button
                    type="submit"
                    className="btn-primary btn-sm"
                    data-testid="slack-shared-cred-submit"
                    disabled=${!canSubmitSharedCred}
                  >
                    ${sharedCredSubmitLabel}
                  </button>
                </div>
              </form>
            `}

            ${row.bindings.kind === 'unreadable' && html`
              <div role="alert" className="ap-error" data-testid="slack-bindings-unreadable">
                공용 채널 연결 저장소를 읽지 못했습니다: ${row.bindings.error}
              </div>
            `}

            ${row.directMessages?.rows.kind === 'unreadable' && html`
              <div role="alert" className="ap-error" data-testid="slack-dm-unreadable">
                공용 DM 연결 파일을 읽지 못했습니다: ${row.directMessages.rows.error}
              </div>
            `}

            <div className="conn-row-list">
              ${channelRows.map((binding) => {
                const rowKey = `channel:${binding.channel_id}:${binding.keeper_name}`
                const resolvedName = channelNameById.get(binding.channel_id)
                const label = resolvedName
                  ? `${formatChannelHash(resolvedName)} (${binding.channel_id})`
                  : `채널 ${binding.channel_id}`
                return html`
                  <div key=${rowKey} className="conn-row" data-testid="slack-shared-binding-row">
                    <div className="conn-row-head">
                      ${resolvedName
                        ? html`
                            <strong>${formatChannelHash(resolvedName)}</strong>
                            <span className="conn-muted mono">${binding.channel_id}</span>
                          `
                        : html`<strong className="mono">${binding.channel_id}</strong>`}
                      <span>→ <strong>${binding.keeper_name}</strong></span>
                    </div>
                    ${canAdmin && html`
                      <button
                        type="button"
                        className="btn-danger btn-sm"
                        data-testid="slack-shared-unbind-btn"
                        disabled=${sharedBusy}
                        onClick=${() => void handleSharedUnbind(rowKey, label, binding)}
                      >
                        ${unbindingKey === rowKey ? '해제 중…' : '연결 해제'}
                      </button>
                    `}
                  </div>
                `
              })}

              ${dmRows.map((dm) => {
                const rowKey = `dm:${dm.team_id}:${dm.keeper_name}`
                const label = `DM 전체 (${dm.team_id})`
                return html`
                  <div key=${rowKey} className="conn-row" data-testid="slack-shared-dm-row">
                    <div className="conn-row-head">
                      <strong>워크스페이스 DM 전체</strong>
                      <span className="conn-muted mono">${dm.team_id}</span>
                      <span>→ <strong>${dm.keeper_name}</strong></span>
                    </div>
                    ${canAdmin && html`
                      <button
                        type="button"
                        className="btn-danger btn-sm"
                        data-testid="slack-shared-unbind-btn"
                        disabled=${sharedBusy}
                        onClick=${() => void handleSharedUnbind(rowKey, label, dm)}
                      >
                        ${unbindingKey === rowKey ? '해제 중…' : '연결 해제'}
                      </button>
                    `}
                  </div>
                `
              })}

              ${row.bindings.kind === 'read' && sharedBindingCount === 0 && html`
                <p className="conn-muted">공용 봇에 연결된 채널이나 DM이 없습니다.</p>
              `}
            </div>

            ${sharedFeedback !== null && html`
              <div
                role=${sharedFeedback.kind === 'err' ? 'alert' : 'status'}
                className=${sharedFeedback.kind === 'err' ? 'ap-error' : 'conn-muted'}
                data-testid="slack-shared-feedback"
              >
                ${sharedFeedback.text}
              </div>
            `}

            ${canAdmin && html`
              <form
                className="conn-form"
                data-testid="slack-shared-bind-form"
                onSubmit=${(ev: SyntheticEvent) => void handleSharedBind(ev)}
              >
                <div className="wka-h">
                  <strong>+ 공용 봇 채널 · DM 연결</strong>
                  <div className="conn-row-actions">
                    ${bindKind === 'channel' && channelDirectory.mappings.length > 0 && html`
                      <button
                        type="button"
                        className="btn-ghost btn-sm"
                        data-testid="slack-shared-channel-mode-toggle"
                        disabled=${sharedBusy}
                        onClick=${() => setManualChannelInput((prev) => !prev)}
                      >
                        ${manualChannelInput ? '목록에서 선택' : 'ID 직접 입력'}
                      </button>
                    `}
                    ${availableKeepers.length > 0 && html`
                      <button
                        type="button"
                        className="btn-ghost btn-sm"
                        disabled=${sharedBusy}
                        onClick=${() => {
                          setBindKeeper('')
                          setCustomBindKeeper((prev) => !prev)
                        }}
                      >
                        ${customBindKeeper ? 'Keeper 목록 선택' : 'Keeper 직접 입력'}
                      </button>
                    `}
                  </div>
                </div>

                <div className="conn-form-grid">
                  <div className="conn-field">
                    <label htmlFor=${`${idPrefix}-bind-kind`}>연결 종류</label>
                    <select
                      id=${`${idPrefix}-bind-kind`}
                      className="ap-select"
                      data-testid="slack-shared-kind-select"
                      value=${bindKind}
                      disabled=${sharedBusy}
                      onChange=${(ev: SyntheticEvent) => {
                        const nextKind = (ev.currentTarget as HTMLSelectElement).value as SlackBindKind
                        setBindKind(nextKind)
                        setBindTargetId(
                          nextKind === 'direct_messages' ? (row.directMessages?.workspaceId ?? '') : '',
                        )
                        setSharedFeedback(null)
                      }}
                    >
                      <option value="channel">특정 채널</option>
                      <option value="direct_messages">워크스페이스 DM 전체</option>
                    </select>
                  </div>

                  <div className="conn-field">
                    <label htmlFor=${`${idPrefix}-bind-keeper`}>담당 Keeper</label>
                    ${availableKeepers.length > 0 && !customBindKeeper
                      ? html`
                          <select
                            id=${`${idPrefix}-bind-keeper`}
                            className="ap-select"
                            data-testid="slack-shared-keeper-select"
                            value=${availableKeepers.includes(bindKeeper) ? bindKeeper : ''}
                            disabled=${sharedBusy}
                            onChange=${(ev: SyntheticEvent) =>
                              setBindKeeper((ev.currentTarget as HTMLSelectElement).value)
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
                            id=${`${idPrefix}-bind-keeper`}
                            type="text"
                            className="ap-input"
                            data-testid="slack-shared-keeper-input"
                            placeholder="keeper_name"
                            value=${bindKeeper}
                            disabled=${sharedBusy}
                            onChange=${(ev: SyntheticEvent) =>
                              setBindKeeper((ev.currentTarget as HTMLInputElement).value)
                            }
                          />
                        `}
                  </div>

                  <div className="conn-field">
                    <label htmlFor=${`${idPrefix}-bind-target`}>
                      ${bindKind === 'direct_messages' ? '워크스페이스 ID' : 'Slack 채널'}
                    </label>
                    ${showChannelPicker
                      ? html`
                          <select
                            id=${`${idPrefix}-bind-target`}
                            className="ap-select"
                            data-testid="slack-shared-channel-select"
                            value=${channelDirectory.mappings.some((m) => m.id === bindTargetId.trim()) ? bindTargetId.trim() : ''}
                            disabled=${sharedBusy}
                            onChange=${(ev: SyntheticEvent) =>
                              setBindTargetId((ev.currentTarget as HTMLSelectElement).value)
                            }
                          >
                            <option value="">채널 선택…</option>
                            ${channelDirectory.mappings.map((m) => html`
                              <option key=${m.id} value=${m.id}>
                                ${formatChannelHash(m.name)} (${m.id})
                              </option>
                            `)}
                          </select>
                        `
                      : html`
                          <input
                            id=${`${idPrefix}-bind-target`}
                            type="text"
                            className="ap-input mono"
                            data-testid="slack-shared-target-input"
                            placeholder=${bindKind === 'direct_messages' ? 'T01234567' : 'C01234567'}
                            value=${bindTargetId}
                            disabled=${sharedBusy}
                            onChange=${(ev: SyntheticEvent) =>
                              setBindTargetId((ev.currentTarget as HTMLInputElement).value)
                            }
                          />
                        `}

                    ${bindKind === 'channel' && channelDirectory.status === 'loading' && html`
                      <small role="status">채널 이름 목록을 읽는 중입니다…</small>
                    `}
                    ${bindKind === 'channel' && channelDirectory.status === 'ready' && channelDirectory.mappings.length === 0 && html`
                      <small>기록된 채널 이름이 없습니다. Slack 채널 ID(C...)를 직접 입력하세요.</small>
                    `}
                    ${bindKind === 'channel' && channelDirectory.status === 'ready' && channelDirectory.hasMore && !manualChannelInput && html`
                      <div>
                        <button
                          type="button"
                          className="btn-ghost btn-sm"
                          data-testid="slack-channel-load-more-btn"
                          onClick=${channelDirectory.loadMore}
                        >
                          채널 더 불러오기
                        </button>
                      </div>
                    `}
                    ${bindKind === 'channel' && channelDirectory.status === 'error' && html`
                      <div className="conn-row-actions">
                        <small role="alert" className="ap-error">
                          채널 목록 조회 실패: ${channelDirectory.error ?? '알 수 없는 오류'}
                        </small>
                        <button
                          type="button"
                          className="btn-ghost btn-sm"
                          onClick=${channelDirectory.reload}
                        >
                          다시 불러오기
                        </button>
                      </div>
                    `}
                    ${bindKind === 'direct_messages' && html`
                      <small>공용 봇으로 들어오는 해당 워크스페이스의 모든 DM을 이 Keeper로 전달합니다.</small>
                    `}
                  </div>
                </div>

                <div style=${FORM_SUBMIT_ROW_STYLE}>
                  <button
                    type="submit"
                    className="btn-primary btn-sm"
                    data-testid="slack-shared-bind-submit"
                    disabled=${!canSubmitSharedBind}
                  >
                    ${bindSubmitting ? '연결 중…' : '연결 추가'}
                  </button>
                </div>
              </form>
            `}
          </div>
        `}

        ${activeTab === 'audit' && html`
          <div style=${SUBTAB_STACK_STYLE} data-testid="slack-subtab-audit">
            ${audit.status === 'loading' && audit.entries.length === 0 && html`
              <div role="status" className="conn-muted">최근 변경 기록을 불러오는 중입니다…</div>
            `}
            ${audit.status === 'error' && html`
              <div role="alert" className="ap-error" data-testid="slack-audit-error">
                변경 기록을 불러오지 못했습니다: ${audit.error ?? '알 수 없는 오류'}
              </div>
            `}
            ${audit.status === 'ready' && audit.entries.length === 0 && html`
              <p className="conn-muted">최근 Slack 연결 변경 기록이 없습니다.</p>
            `}
            ${audit.entries.length > 0 && html`
              <div className="conn-row-list">
                ${audit.entries.map((entry, idx) => renderAuditRow(entry, idx))}
              </div>
            `}
          </div>
        `}
      </div>
    </div>
  `
}
