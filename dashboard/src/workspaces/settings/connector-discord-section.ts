import { isDiscordSnowflake } from '../../lib/discord-wire'
import {
  botTokenPresent, configInvalidReason as discordConfigInvalidReason, isConnectorDisabled as isDiscordDisabled,
} from './connector-status'
import {
  useEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactElement,
  type SyntheticEvent,
} from 'react'
import type {
  DirectoryState,
  GateConnectorRow,
  GateConnectorTarget,
  GatewayState,
} from '../../api/schemas/gate-connectors'
import type { GateConnectorNameMapping } from '../../api/gate-connectors-read'
import { ChannelConnectionPill } from '../../components/common/channel-connection'
import { useCopyFeedback } from '../../components/common/use-copy-feedback'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { changeBinding, reportBindingChange } from './connector-binding-write'
import { html } from '../../lib/html'
import { focusNavigationControl, isImeComposing } from '../../lib/keyboard'
import { pushShellToast } from '../../shell/shell-state'
import {
  bindRequestBody,
  canSubmitBind,
  discordBindingIdLabel,
  unbindRequestBody,
  type BindForm,
  type TriggerChoice,
  type Unmentioned,
} from '../runtime/connector-bindings'
import {
  ConnectorBotTokenSection,
  connectorCredentialBadge,
  DISCORD_CREDENTIAL_BADGE_LABELS,
  type ConnectorBotTokenCopy,
} from './connector-bot-token-section'
import { ConnectorPolicyEditor } from './connector-policy-editor'
import { DiscordStancePreview } from './connector-previews'
import { DiscordModelPractice } from './connector-discord-model-practice'
import { useConnectorSwitch } from './connector-switch'
import {
  collectAvailableKeepers,
  ConnectorAuditList,
  ConnectorKeeperPicker,
  effectivePickedKeeper,
  invalidStoredDiscordUser,
  triggerPolicyLabelKo,
  useConnectorAudit,
  useConnectorNameDirectory,
  type ConnectorSectionProps,
} from './connectors-shared'

type DiscordScope = GateConnectorTarget['target_kind']
type DiscordSubTab = 'bindings' | 'audit'
type PillTone = 'ok' | 'warn' | 'bad' | 'info'

interface StatusBadge {
  readonly label: string
  readonly tone?: PillTone
}

const DISCORD_CONNECTOR_ID = 'discord'

const DISCORD_BOT_TOKEN_COPY: ConnectorBotTokenCopy = {
  cardTitle: 'Discord 봇 토큰',
  formTitleCreate: '+ Discord 봇 토큰 등록',
  formTitleRotate: 'Discord 봇 토큰 교체',
  formHint: 'Discord Developer Portal → Bot → Reset Token에서 발급한 토큰을 넣으세요.',
  inputLabel: 'Discord 봇 토큰',
  inputPlaceholder: 'Discord Bot Token 입력',
  whitespaceError: 'Discord 봇 토큰은 공백 없이 입력해 주세요.',
  saveFailurePrefix: 'Discord 봇 토큰 저장 실패',
  saveSuccessText: 'Discord 봇 토큰을 저장했습니다.',
  saveToast: 'Discord 봇 토큰을 저장하고 바로 연결을 갱신했습니다.',
  deleteConfirmAriaLabel: '저장된 Discord 봇 토큰 삭제 확인',
  deleteConfirmText: '저장된 Discord 봇 토큰을 지웁니다. 환경변수에 토큰이 없으면 Discord 연결이 끊깁니다.',
  deleteSuccessText: '저장된 Discord 봇 토큰 파일을 삭제했습니다.',
  deleteToast: '저장된 Discord 봇 토큰을 삭제했습니다.',
  defaultSourceDesc: '설정된 Discord 봇 토큰을 사용 중입니다.',
}

export { isDiscordDisabled }

// Required Discord Bot permissions for MASC Agent Keepers (docs/CONNECTOR-CONFIG-SCHEMA.md):
// View Channels (1024) + Send Messages (2048) + Send Messages in Threads (274877906944)
// + Embed Links (16384) + Attach Files (32768) + Read Message History (65536) + Add Reactions (64).
export const DISCORD_AGENT_PERMISSIONS_INT = '274878024768'

export function buildDiscordInviteUrl(rawClientId: string): string | null {
  const trimmed = rawClientId.trim()
  if (!isDiscordSnowflake(trimmed)) return null
  return `https://discord.com/oauth2/authorize?client_id=${trimmed}&scope=bot&permissions=${DISCORD_AGENT_PERMISSIONS_INT}`
}

const DISCORD_SCOPE_OPTIONS: readonly { readonly value: DiscordScope; readonly label: string }[] = [
  { value: 'channel', label: '특정 채널 1개' },
  { value: 'server', label: '서버 전체 (모든 채널)' },
]

const DISCORD_STANCE_META: Readonly<
  Record<
    Unmentioned,
    { readonly formLabel: string; readonly rowPillLabel: string; readonly tone?: PillTone }
  >
> = {
  passive: {
    formLabel: '대화 맥락만 기억하기 (추천)',
    rowPillLabel: '조건에 맞지 않는 글은 맥락만 기억',
    tone: 'info',
  },
  wake: {
    formLabel: '중요한 글이면 스스로 깨어나기',
    rowPillLabel: '조건에 맞지 않는 글은 중요하면 스스로 깨어남',
    tone: 'ok',
  },
  ignore: {
    formLabel: '무시하기',
    rowPillLabel: '조건에 맞지 않는 글은 무시하기',
  },
}

const DISCORD_STANCE_ORDER: readonly Unmentioned[] = ['passive', 'wake', 'ignore']

const DISCORD_TRIGGER_OVERRIDE_OPTIONS: readonly {
  readonly value: TriggerChoice
  readonly label: string
}[] = [
  { value: '', label: '기본 설정 따름 (DM은 사람이 쓴 글마다 응답)' },
  { value: 'mention_or_thread', label: '@멘션하거나 스레드' },
  { value: 'mention_only', label: '@멘션했을 때만' },
  { value: 'all', label: '모든 글' },
  { value: 'user_only', label: '지정 사용자 1명만' },
]

function parseDiscordScope(raw: string): DiscordScope | null {
  switch (raw) {
    case 'channel':
    case 'server':
      return raw
    default:
      return null
  }
}

function parseUnmentioned(raw: string): Unmentioned | null {
  switch (raw) {
    case 'passive':
    case 'wake':
    case 'ignore':
      return raw
    default:
      return null
  }
}

function parseTriggerChoice(raw: string): TriggerChoice | null {
  return DISCORD_TRIGGER_OVERRIDE_OPTIONS.find((opt) => opt.value === raw)?.value ?? null
}

/** How the bot is connected. Null without a token: the credential pill says that. */
function gatewayBadgeOf(
  discordDisabled: boolean,
  configInvalidReason: string | null,
  gatewayState: GatewayState | null,
  botTokenPresent: boolean,
  botUserName: string,
  status: GateConnectorRow['status'],
): StatusBadge | null {
  if (discordDisabled) {
    return { label: '꺼짐', tone: 'warn' }
  }
  if (configInvalidReason !== null) {
    return { label: '설정 오류', tone: 'warn' }
  }
  if (gatewayState === null) {
    if (status === 'unavailable') return { label: '응답 불가 · 확인 필요', tone: 'warn' }
    if (status === 'stale') return { label: '응답 지연', tone: 'warn' }
    if (status === 'connected') return { label: '연결됨', tone: 'ok' }
    return botTokenPresent ? { label: '끊김', tone: 'warn' } : null
  }
  if (!botTokenPresent && gatewayState === 'disconnected') return null
  switch (gatewayState) {
    case 'connected': {
      const trimmedBot = botUserName.trim()
      return {
        label: trimmedBot ? `연결됨 · @${trimmedBot}` : '연결됨',
        tone: 'ok',
      }
    }
    case 'disconnected':
      return { label: '끊김', tone: 'warn' }
    case 'awaiting_hello':
      return { label: '연결 준비 중', tone: 'warn' }
    case 'identifying':
      return { label: '봇 인증 중', tone: 'warn' }
    case 'resuming':
      return { label: '세션 복구 중', tone: 'warn' }
    case 'reconnect_pending':
      return { label: '재연결 대기', tone: 'warn' }
    case 'failed':
      return { label: '연결 실패', tone: 'bad' }
  }
}

function directoryBadgeOf(guildCount: number, state: DirectoryState): StatusBadge {
  switch (state) {
    case 'complete':
      return { label: `서버 ${guildCount}곳 · 목록 확인됨`, tone: 'ok' }
    case 'refreshing':
      return { label: `서버 ${guildCount}곳 · 읽는 중`, tone: 'info' }
    case 'partial':
      return { label: `서버 ${guildCount}곳 · 일부만 읽음`, tone: 'warn' }
    case 'not_started':
      return { label: `서버 ${guildCount}곳 · 아직 안 읽음` }
  }
}

function formatResolvedTargetName(kind: DiscordScope, name: string): string {
  if (kind === 'channel') {
    return name.startsWith('#') ? name : `#${name}`
  }
  return name
}

function scopeWordKo(scope: DiscordScope): string {
  return scope === 'server' ? '서버' : '채널'
}

function pickerPlaceholderLabel(
  scopeWord: string,
  filteredCount: number,
  searchQuery: string,
): string {
  if (filteredCount > 0) return `${scopeWord} 선택 (${filteredCount}개)…`
  if (searchQuery.trim() !== '') return '검색 결과가 없습니다'
  return `불러온 ${scopeWord} 목록이 없습니다`
}

function filterMappings(
  mappings: readonly GateConnectorNameMapping[],
  query: string,
): readonly GateConnectorNameMapping[] {
  const needle = query.trim().toLowerCase()
  if (!needle) return mappings
  return mappings.filter(
    (entry) =>
      entry.name.toLowerCase().includes(needle) || entry.id.toLowerCase().includes(needle),
  )
}

export function DiscordConnectorSection({
  row,
  canAdmin,
  keeperNames,
  preselectedKeeper,
  refreshNonce,
  onMutated,
  onBindingCommitted,
}: ConnectorSectionProps): ReactElement {
  const epoch = sessionEpoch.value
  const mountedRef = useRef(true)
  const inFlightRef = useRef(false)
  const mutationSeqRef = useRef(0)
  const lastEpochRef = useRef(epoch)

  const [subTab, setSubTab] = useState<DiscordSubTab>('bindings')
  const [inviteClientId, setInviteClientId] = useState('')
  const inviteCopy = useCopyFeedback<'invite'>({ durationMs: 2000, recordFailure: true })

  const [targetKind, setTargetKind] = useState<DiscordScope>('channel')
  const [searchQuery, setSearchQuery] = useState('')
  const [manualMode, setManualMode] = useState(false)
  const [targetId, setTargetId] = useState('')
  const [keeperName, setKeeperName] = useState(preselectedKeeper?.trim() ?? '')
  const [customKeeper, setCustomKeeper] = useState(false)
  const [unmentioned, setUnmentioned] = useState<Unmentioned>('passive')
  const [trigger, setTrigger] = useState<TriggerChoice>('')
  const [triggerUserId, setTriggerUserId] = useState('')
  const [submitting, setSubmitting] = useState(false)
  const [unbindingKey, setUnbindingKey] = useState<string | null>(null)
  const [mutationError, setMutationError] = useState<string | null>(null)

  const discordDisabled = isDiscordDisabled(row)
  const configInvalidReason = discordConfigInvalidReason(row)
  const power = useConnectorSwitch({ row, canAdmin, testPrefix: 'discord', onMutated })

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      mutationSeqRef.current += 1
      inFlightRef.current = false
    }
  }, [])

  useEffect(() => {
    const trimmed = preselectedKeeper?.trim() ?? ''
    if (trimmed) {
      setKeeperName(trimmed)
      setCustomKeeper(false)
    }
  }, [preselectedKeeper])

  useEffect(() => {
    const epochChanged = lastEpochRef.current !== epoch
    lastEpochRef.current = epoch
    if (canAdmin && !epochChanged) return
    mutationSeqRef.current += 1
    inFlightRef.current = false
    setSubmitting(false)
    setUnbindingKey(null)
    setMutationError(null)
    if (epochChanged) {
      setTargetId('')
      setSearchQuery('')
      setTrigger('')
      setTriggerUserId('')
      setUnmentioned('passive')
      setManualMode(false)
      setKeeperName(preselectedKeeper?.trim() ?? '')
      setCustomKeeper(false)
    }
  }, [canAdmin, epoch, preselectedKeeper])

  const targets: readonly GateConnectorTarget[] = row.targets ?? []

  const gateway = row.gateway
  const directory = gateway?.directory ?? null
  const directoryRevision = directory
    ? `${directory.directory_state}:${directory.guild_count}`
    : ''

  // Resolve bound target and audit IDs to human-readable names; refresh on refreshNonce or
  // backend directory completion so pickers never stay stuck on an empty boot snapshot.
  const channelDirectory = useConnectorNameDirectory(
    DISCORD_CONNECTOR_ID,
    'channel',
    true,
    refreshNonce,
    directoryRevision,
  )
  const serverDirectory = useConnectorNameDirectory(
    DISCORD_CONNECTOR_ID,
    'server',
    true,
    refreshNonce,
    directoryRevision,
  )
  const audit = useConnectorAudit(DISCORD_CONNECTOR_ID, refreshNonce)

  const channelNameById = useMemo(() => {
    const map = new Map<string, string>()
    for (const item of channelDirectory.mappings) {
      map.set(item.id, item.name)
    }
    return map
  }, [channelDirectory.mappings])

  const serverNameById = useMemo(() => {
    const map = new Map<string, string>()
    for (const item of serverDirectory.mappings) {
      map.set(item.id, item.name)
    }
    return map
  }, [serverDirectory.mappings])

  const availableKeepers = useMemo(
    () => collectAvailableKeepers(keeperNames, preselectedKeeper),
    [keeperNames, preselectedKeeper],
  )

  const activeDirectory = targetKind === 'server' ? serverDirectory : channelDirectory
  const filteredMappings = useMemo(
    () => filterMappings(activeDirectory.mappings, searchQuery),
    [activeDirectory.mappings, searchQuery],
  )

  const tokenPresent = botTokenPresent(row)
  const credentialBadge = connectorCredentialBadge(row, DISCORD_CREDENTIAL_BADGE_LABELS)
  const showAvailability = gateway != null && !discordDisabled && configInvalidReason === null
    && (row.status === 'unavailable' || row.status === 'stale')
  const gatewayBadge = gatewayBadgeOf(
    discordDisabled,
    configInvalidReason,
    gateway?.gateway_state ?? null,
    tokenPresent,
    directory?.bot_user_name ?? '',
    row.status,
  )
  const directoryBadge = !discordDisabled && configInvalidReason === null && tokenPresent && directory
    ? directoryBadgeOf(directory.guild_count, directory.directory_state)
    : null
  const visibleRowError = row.error.trim()
  const extraRowError =
    configInvalidReason !== null && visibleRowError === configInvalidReason ? '' : visibleRowError

  const inNoServer = directory?.directory_state === 'complete' && directory.guild_count === 0
  const directoryAlerts: readonly { readonly key: string; readonly text: string }[] = directory
    ? [
        ...(directory.directory_authentication_failed.length > 0
          ? [{
              key: 'auth',
              text: `디렉터리 인증 실패: ${directory.directory_authentication_failed.join(', ')}`,
            }]
          : []),
        ...(directory.directory_permission_denied.length > 0
          ? [{
              key: 'perm',
              text: `디렉터리 권한 거부: ${directory.directory_permission_denied.join(', ')}`,
            }]
          : []),
        ...(directory.directory_errors.length > 0
          ? [{
              key: 'err',
              text: `디렉터리 오류: ${directory.directory_errors.join(', ')}`,
            }]
          : []),
      ]
    : []

  const effectiveKeeperName = effectivePickedKeeper(availableKeepers, keeperName, customKeeper)

  const bindForm: BindForm = {
    connectorId: DISCORD_CONNECTOR_ID,
    shape: 'discord',
    targetKind,
    targetId,
    keeperName: effectiveKeeperName,
    trigger,
    triggerUserId,
    unmentioned,
  }
  const busy = submitting || unbindingKey !== null
  const canSubmit = canAdmin && !busy && canSubmitBind(bindForm)
  const inviteUrl = buildDiscordInviteUrl(inviteClientId)

  const handleCopyInviteUrl = () => {
    if (!inviteUrl) return
    void inviteCopy.copy('invite', inviteUrl).then((ok) => {
      if (!mountedRef.current) return
      if (ok) {
        pushShellToast('Discord Agent 봇 초대 URL을 복사했습니다.', 'success')
      } else {
        pushShellToast('클립보드 복사 권한이 거부되었습니다.', 'error')
      }
    })
  }
  const scopeWord = scopeWordKo(targetKind)
  const trimmedTargetId = targetId.trim()
  const invalidTargetId = trimmedTargetId !== '' && !isDiscordSnowflake(trimmedTargetId)
  const invalidUserId = triggerUserId.trim() !== '' && !isDiscordSnowflake(triggerUserId.trim())
  const selectedInFiltered = filteredMappings.some((m) => m.id === trimmedTargetId)
  const selectedMapping = trimmedTargetId !== ''
    ? activeDirectory.mappings.find((m) => m.id === trimmedTargetId)
    : undefined
  const selectedHiddenLabel = selectedMapping
    ? `${selectedMapping.name} (${selectedMapping.id})`
    : trimmedTargetId

  const handleScopeChange = (nextRaw: string) => {
    const next = parseDiscordScope(nextRaw)
    if (next === null || next === targetKind) return
    setTargetKind(next)
    setTargetId('')
    setSearchQuery('')
    setMutationError(null)
  }

  const handleBindSubmit = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!canSubmit || inFlightRef.current) return
    const startEpoch = currentSessionEpoch()
    const body = bindRequestBody(bindForm)
    const submittedKind = targetKind
    const submittedId = trimmedTargetId
    const submittedKeeper = effectiveKeeperName.trim()
    const reqSeq = ++mutationSeqRef.current
    inFlightRef.current = true
    setSubmitting(true)
    setMutationError(null)
    try {
      const res = await changeBinding(DISCORD_CONNECTOR_ID, 'bind', body)
      if (!isEpochCurrent(startEpoch)) return
      if (!mountedRef.current || mutationSeqRef.current !== reqSeq) {
        if (res.refresh) onMutated()
        return
      }
      if (!res.ok) {
        if (res.refresh) onMutated()
        setMutationError(`Discord 연결 · ${res.message}`)
        return
      }
      const resolved = submittedKind === 'server'
        ? serverNameById.get(submittedId)
        : channelNameById.get(submittedId)
      const label = resolved
        ? formatResolvedTargetName(submittedKind, resolved)
        : `${scopeWordKo(submittedKind)} ${submittedId}`
      setTargetId('')
      setTrigger('')
      setTriggerUserId('')
      setSearchQuery('')
      reportBindingChange({ connector: DISCORD_CONNECTOR_ID, action: 'bind', body,
        saved: `Discord ${label} → ${submittedKeeper} 연결 설정을 저장했습니다.`,
      }, res.observed, onBindingCommitted, onMutated)
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch) && mutationSeqRef.current === reqSeq) {
        inFlightRef.current = false
        setSubmitting(false)
      }
    }
  }

  const handleUnbind = async (target: GateConnectorTarget, displayLabel: string) => {
    if (!canAdmin || busy || inFlightRef.current) return
    const rowKey = `${target.target_kind}:${target.target_id}`
    const startEpoch = currentSessionEpoch()
    const reqSeq = ++mutationSeqRef.current
    inFlightRef.current = true
    setUnbindingKey(rowKey)
    setMutationError(null)
    try {
      const body = unbindRequestBody(target)
      const res = await changeBinding(DISCORD_CONNECTOR_ID, 'unbind', body)
      if (!isEpochCurrent(startEpoch)) return
      if (!mountedRef.current || mutationSeqRef.current !== reqSeq) {
        if (res.refresh) onMutated()
        return
      }
      if (!res.ok) {
        if (res.refresh) onMutated()
        setMutationError(`Discord 연결 해제 · ${res.message}`)
        return
      }
      reportBindingChange({ connector: DISCORD_CONNECTOR_ID, action: 'unbind', body,
        saved: `Discord ${displayLabel} 연결을 해제했습니다.`,
      }, res.observed, onBindingCommitted, onMutated)
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch) && mutationSeqRef.current === reqSeq) {
        inFlightRef.current = false
        setUnbindingKey(null)
      }
    }
  }

  const resolveAnyTargetName = (id: string): string | undefined => {
    const ch = channelNameById.get(id)
    if (ch) return formatResolvedTargetName('channel', ch)
    return serverNameById.get(id)
  }

  return html`
    <div
      data-testid="discord-connector-section"
      style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', minWidth: 0 }}
    >
      <!-- Step 1: Discord Connection Status -->
      <div className="conn-block" data-testid="discord-step-status">
        <div className="conn-block-title">
          <div className="kp-pill-row">
            <h3>Discord 연결</h3>
            ${showAvailability && html`<${ChannelConnectionPill} state=${row.status} />`}
            ${gatewayBadge && html`
              <span className="kp-pill" data-tone=${gatewayBadge.tone} data-testid="discord-gateway-pill">
                ${showAvailability ? '게이트웨이 ' : ''}${gatewayBadge.label}
              </span>
            `}
            <span className="kp-pill" data-tone=${credentialBadge.tone} data-testid="discord-credential-pill">
              ${credentialBadge.label}
            </span>
            ${directoryBadge && html`
              <span className="kp-pill" data-tone=${directoryBadge.tone} data-testid="discord-directory-pill">
                ${directoryBadge.label}
              </span>
            `}
          </div>
          ${power.offButton !== null && html`<div className="conn-row-actions">${power.offButton}</div>`}
        </div>

        ${power.notice}

        ${extraRowError !== '' && html`
          <div role="alert" className="ap-error" data-testid="discord-status-error">
            ${extraRowError}
          </div>
        `}

        ${directoryAlerts.map((item) => html`
          <div key=${item.key} role="alert" className="ap-error sev-warn" data-testid="discord-directory-warning">
            ${item.text}
          </div>
        `)}

        <${ConnectorBotTokenSection}
          connectorId="discord"
          row=${row}
          canAdmin=${canAdmin}
          copy=${DISCORD_BOT_TOKEN_COPY}
          testIdPrefix="discord"
          onMutated=${onMutated}
        />

        <details className="ap-disclosure" data-testid="discord-setup-checklist" open=${canAdmin && !discordDisabled && configInvalidReason === null && (!tokenPresent || inNoServer)}>
          <summary className="ap-disclosure-trigger">
            <span>Discord 봇 권한과 초대 주소</span>
          </summary>
          <div className="ap-disclosure-body">
            <ol className="conn-step-list">
              <li>
                Discord Developer Portal → <strong>Bot → Privileged Gateway Intents</strong>에서 2가지를 모두 켜세요:
                <strong> Message Content Intent</strong>(대화·스레드·이미지 본문 읽기, 1만 명 미만 앱은 심사 없이 즉시 활성) +
                <strong> Server Members Intent</strong>(서버 멤버 이름 목록 갱신 및 Keeper의 <code>keeper_surface_read mode=members</code> 필수).
              </li>
              <li>
                <strong>OAuth2 Bot 필수 권한 7종</strong>(정수 <code className="mono">${DISCORD_AGENT_PERMISSIONS_INT}</code>):
                <strong> View Channels</strong>, <strong>Send Messages</strong>, <strong>Send Messages in Threads</strong>,
                <strong> Embed Links</strong>, <strong>Attach Files</strong>(이미지·오디오·악보·음성 메시지 전송 필수),
                <strong> Read Message History</strong> + <strong>Add Reactions</strong>(텍스트 도배 대신 조용한 👀 접수 표시 필수).
              </li>
              <li>
                비공개(Private) 채널은 채널 설정 → 권한·멤버에서 봇을 직접 멤버로 초대해야 목록에 표시되고 대화를 받을 수 있습니다.
              </li>
            </ol>
            <div className="conn-row-actions" style=${{ flexWrap: 'wrap', gap: 'var(--sp-2)', marginTop: 'var(--sp-2)' }}>
              <input
                type="text"
                inputMode="numeric"
                className="ap-input mono"
                style=${{ maxWidth: '240px' }}
                aria-label="Discord Application Client ID"
                data-testid="discord-invite-client-id"
                autoComplete="off"
                spellCheck=${false}
                autoCapitalize="off"
                placeholder="Application ID"
                value=${inviteClientId}
                onChange=${(ev: SyntheticEvent) =>
                  setInviteClientId((ev.currentTarget as HTMLInputElement).value)
                }
              />
              <button
                type="button"
                className="btn-ghost btn-sm"
                data-testid="discord-copy-invite-url"
                disabled=${inviteUrl === null}
                onClick=${handleCopyInviteUrl}
              >
                ${inviteCopy.feedback?.key === 'invite'
                  ? (inviteCopy.feedback.ok ? '초대 URL 복사됨' : '복사 실패')
                  : '필수 권한 7종 초대 URL 복사'}
              </button>
            </div>
          </div>
        </details>
      </div>

      <!-- Step 2: Per-Channel / Per-Server Keeper Bindings -->
      <div className="conn-block" data-testid="discord-step-bindings">
        <div className="conn-block-title">
          <h3>채널 · 서버별 Keeper 연결</h3>
          <div
            className="ap-seg"
            role="radiogroup"
            aria-label="Discord 연결 보기"
            onKeyDown=${(event: ReactKeyboardEvent) => focusNavigationControl(event, '[role="radio"]', 'horizontal')}
          >
            <button
              type="button"
              role="radio"
              className="ap-seg-btn"
              data-testid="discord-subtab-bindings"
              aria-checked=${subTab === 'bindings'}
              tabIndex=${subTab === 'bindings' ? 0 : -1}
              onClick=${() => setSubTab('bindings')}
            >
              ${row.bindings?.kind === 'unreadable'
                ? '연결 목록 (확인 필요)'
                : `연결 목록 (${targets.length})`}
            </button>
            <button
              type="button"
              role="radio"
              className="ap-seg-btn"
              data-testid="discord-subtab-audit"
              aria-checked=${subTab === 'audit'}
              tabIndex=${subTab === 'audit' ? 0 : -1}
              onClick=${() => setSubTab('audit')}
            >
              최근 변경 기록
            </button>
          </div>
        </div>

        ${subTab === 'bindings' && html`
          ${mutationError !== null && html`
            <div role="alert" className="ap-error" data-testid="discord-mutation-error">
              ${mutationError}
            </div>
          `}

          ${row.bindings?.kind === 'unreadable' && html`
            <div role="alert" className="ap-error" data-testid="discord-store-error">
              바인딩 저장소를 읽지 못했습니다: ${row.bindings.error}
            </div>
          `}

          ${row.bindings?.kind === 'read' && targets.length === 0 && html`
            <div className="conn-muted" data-testid="discord-bindings-empty">
              ${canAdmin
                ? '아직 연결된 Discord 채널이나 서버가 없습니다. 아래에서 채널이나 서버를 골라 Keeper를 연결해 보세요.'
                : '아직 연결된 Discord 채널이나 서버가 없습니다.'}
            </div>
          `}

          ${targets.length > 0 && html`
            <div className="conn-row-list" data-testid="discord-targets-list">
              ${targets.map((target) => {
                const rowKey = `${target.target_kind}:${target.target_id}`
                const resolvedRaw = target.target_kind === 'server'
                  ? serverNameById.get(target.target_id)
                  : channelNameById.get(target.target_id)
                const idLabel = discordBindingIdLabel(target.target_id)
                const displayName = resolvedRaw
                  ? formatResolvedTargetName(target.target_kind, resolvedRaw)
                  : `${scopeWordKo(target.target_kind)} ${idLabel}`
                const stanceInfo = DISCORD_STANCE_META[target.unmentioned]
                const triggerLabel = target.trigger === null
                  ? '기본 설정 따름 (연결된 DM은 사람이 쓴 글마다 응답)'
                  : invalidStoredDiscordUser(target.trigger)
                    ? '저장된 사용자 ID 오류 · 조건에 맞는 사용자 없음'
                    : triggerPolicyLabelKo(target.trigger)
                const isUnbinding = unbindingKey === rowKey
                return html`
                  <div key=${rowKey} className="conn-row" data-testid="discord-target-row">
                    <div className="conn-row-main">
                      <div className="conn-row-head">
                        ${target.target_kind === 'server' && html`
                          <span className="kp-pill">서버 전체</span>
                        `}
                        ${resolvedRaw
                          ? html`<strong>${displayName}</strong><span className="conn-muted mono">${idLabel}</span>`
                          : html`<strong className="mono">${displayName}</strong>`}
                        <span>→ <strong>${target.keeper_name}</strong></span>
                        <span className="kp-pill" data-tone=${stanceInfo.tone}>
                          ${stanceInfo.rowPillLabel}
                        </span>
                      </div>
                      <span className="conn-muted">응답 조건: ${triggerLabel}</span>
                    </div>
                    ${canAdmin && html`
                      <div className="conn-row-actions">
                        <button
                          type="button"
                          className="btn-danger btn-sm"
                          data-testid="discord-unbind-btn"
                          aria-label=${`${displayName} (${target.keeper_name}) 연결 해제`}
                          disabled=${busy}
                          onClick=${() => void handleUnbind(target, displayName)}
                        >
                          ${isUnbinding ? '해제 중…' : '연결 해제'}
                        </button>
                      </div>
                    `}
                  </div>
                `
              })}
            </div>
          `}

          ${targets.length > 0 && row.bindings?.kind === 'read' && !discordDisabled && html`
            <${DiscordModelPractice} key=${epoch} botName=${directory?.bot_user_name} />
          `}

          ${canAdmin && html`
            <div className="policy-split">
              <form
                className="conn-form"
                data-testid="discord-bind-form"
                onSubmit=${(ev: SyntheticEvent) => void handleBindSubmit(ev)}
              >
                <strong style=${{ fontSize: 'var(--fs-12)' }}>+ Discord 채널 · 서버 연결 추가</strong>

                <div className="conn-field">
                  <label htmlFor="discord-scope-select">연결 범위</label>
                  <select
                    id="discord-scope-select"
                    className="ap-select"
                    aria-label="연결 범위"
                    data-testid="discord-scope-select"
                    value=${targetKind}
                    disabled=${busy}
                    onChange=${(e: SyntheticEvent) =>
                      handleScopeChange((e.currentTarget as HTMLSelectElement).value)
                    }
                  >
                    ${DISCORD_SCOPE_OPTIONS.map((opt) => html`
                      <option key=${opt.value} value=${opt.value}>${opt.label}</option>
                    `)}
                  </select>
                </div>

                <div className="conn-field">
                  <div className="wka-h">
                    <label htmlFor=${manualMode ? 'discord-target-id-input' : 'discord-target-select'}>
                      ${scopeWord} 선택
                    </label>
                    <button
                      type="button"
                      className="btn-ghost btn-sm"
                      data-testid="discord-manual-toggle"
                      disabled=${busy}
                      onClick=${() => {
                        setManualMode((prev) => !prev)
                        setMutationError(null)
                      }}
                    >
                      ${manualMode ? '목록에서 검색' : 'ID 직접 입력'}
                    </button>
                  </div>

                  ${manualMode
                    ? html`
                        <input
                          id="discord-target-id-input"
                          type="text"
                          className="ap-input mono"
                          aria-label=${`${scopeWord} ID 직접 입력`}
                          data-testid="discord-target-id-input"
                          aria-invalid=${invalidTargetId}
                          placeholder=${targetKind === 'server' ? 'Discord 서버(Guild) 숫자 ID' : 'Discord 채널 숫자 ID'}
                          value=${targetId}
                          disabled=${busy}
                          onChange=${(e: SyntheticEvent) =>
                            setTargetId((e.currentTarget as HTMLInputElement).value)
                          }
                        />
                        <small>Discord 개발자 모드를 켜고 ${scopeWord} 우클릭 → ID 복사로 확인할 수 있습니다.</small>
                      `
                    : html`
                        <input
                          type="search"
                          enterKeyHint="search"
                          className="ap-input"
                          aria-label="채널/서버 이름 검색"
                          data-testid="discord-target-search"
                          placeholder="채널/서버 이름 검색…"
                          value=${searchQuery}
                          disabled=${busy}
                          onKeyDown=${(e: ReactKeyboardEvent) => {
                            if (e.key === 'Enter' && !isImeComposing(e)) {
                              e.preventDefault()
                            }
                          }}
                          onChange=${(e: SyntheticEvent) =>
                            setSearchQuery((e.currentTarget as HTMLInputElement).value)
                          }
                        />
                        <select
                          id="discord-target-select"
                          className="ap-select"
                          aria-label=${`${scopeWord} 목록`}
                          data-testid="discord-target-select"
                          value=${selectedInFiltered ? trimmedTargetId : ''}
                          disabled=${busy}
                          onChange=${(e: SyntheticEvent) =>
                            setTargetId((e.currentTarget as HTMLSelectElement).value)
                          }
                        >
                          <option value="">
                            ${pickerPlaceholderLabel(scopeWord, filteredMappings.length, searchQuery)}
                          </option>
                          ${filteredMappings.map((item) => html`
                            <option key=${item.id} value=${item.id}>
                              ${item.name} (${item.id})
                            </option>
                          `)}
                        </select>

                        ${trimmedTargetId !== '' && !selectedInFiltered && html`
                          <span className="conn-muted mono" data-testid="discord-selected-hidden-note">
                            선택된 대상: ${selectedHiddenLabel}
                          </span>
                        `}

                        ${activeDirectory.status === 'loading' && html`
                          <span role="status" className="conn-muted">${scopeWord} 목록을 불러오는 중…</span>
                        `}

                        ${activeDirectory.hasMore && html`
                          <div>
                            <button
                              type="button"
                              className="btn-ghost btn-sm"
                              data-testid="discord-dir-load-more"
                              disabled=${busy || activeDirectory.status === 'loading'}
                              onClick=${activeDirectory.loadMore}
                            >
                              더 불러오기
                            </button>
                          </div>
                        `}

                        ${activeDirectory.status === 'ready' && html`
                          <div className="conn-row-actions">
                            ${activeDirectory.mappings.length === 0 && html`
                              <span className="conn-muted">
                                읽어온 ${scopeWord} 목록이 없습니다. [ID 직접 입력]으로 숫자 ID를 입력할 수 있습니다.
                              </span>
                            `}
                            <button
                              type="button"
                              className="btn-ghost btn-sm"
                              data-testid="discord-dir-reload"
                              disabled=${busy}
                              onClick=${activeDirectory.reload}
                            >
                              목록 다시 불러오기
                            </button>
                          </div>
                        `}

                        ${activeDirectory.status === 'error' && html`
                          <div role="alert" className="ap-error">
                            ${scopeWord} 목록을 불러오지 못했습니다: ${activeDirectory.error ?? '알 수 없는 오류'}
                          </div>
                          <div>
                            <button
                              type="button"
                              className="btn-ghost btn-sm"
                              data-testid="discord-dir-reload"
                              disabled=${busy}
                              onClick=${activeDirectory.reload}
                            >
                              다시 불러오기
                            </button>
                          </div>
                        `}
                      `}
                  ${invalidTargetId && html`
                    <small role="alert" className="ap-error">Discord에서 복사한 ${scopeWord} 숫자 ID를 입력하세요.</small>
                  `}
                </div>

                <${ConnectorKeeperPicker}
                  testIdPrefix="discord"
                  availableKeepers=${availableKeepers}
                  keeperName=${keeperName}
                  customKeeper=${customKeeper}
                  disabled=${busy}
                  onKeeperNameChange=${setKeeperName}
                  onCustomKeeperChange=${setCustomKeeper}
                />

                <div className="conn-field">
                  <label htmlFor="discord-stance-select">응답 조건에 맞지 않는 글 처리</label>
                  <select
                    id="discord-stance-select"
                    className="ap-select"
                    aria-label="응답 조건에 맞지 않는 글 처리"
                    data-testid="discord-stance-select"
                    value=${unmentioned}
                    disabled=${busy}
                    onChange=${(e: SyntheticEvent) => {
                      const next = parseUnmentioned((e.currentTarget as HTMLSelectElement).value)
                      if (next !== null) setUnmentioned(next)
                    }}
                  >
                    ${DISCORD_STANCE_ORDER.map((stance) => html`
                      <option key=${stance} value=${stance}>
                        ${DISCORD_STANCE_META[stance].formLabel}
                      </option>
                    `)}
                  </select>
                </div>

                <div className="conn-field">
                  <label htmlFor="discord-trigger-select">응답 조건 (선택)</label>
                  <select
                    id="discord-trigger-select"
                    className="ap-select"
                    aria-label="응답 조건 (선택)"
                    data-testid="discord-trigger-select"
                    value=${trigger}
                    disabled=${busy}
                    onChange=${(e: SyntheticEvent) => {
                      const next = parseTriggerChoice((e.currentTarget as HTMLSelectElement).value)
                      if (next !== null) {
                        setTrigger(next)
                        if (next !== 'user_only') setTriggerUserId('')
                      }
                    }}
                  >
                    ${DISCORD_TRIGGER_OVERRIDE_OPTIONS.map((opt) => html`
                      <option key=${opt.value} value=${opt.value}>${opt.label}</option>
                    `)}
                  </select>
                </div>

                ${trigger === 'user_only' && html`
                  <div className="conn-field">
                    <label htmlFor="discord-trigger-user-id">지정 Discord 사용자 ID</label>
                    <input
                      id="discord-trigger-user-id"
                      type="text"
                      inputMode="numeric"
                      className="ap-input mono"
                      aria-label="지정 Discord 사용자 ID"
                      data-testid="discord-trigger-user-id"
                      aria-invalid=${invalidUserId}
                      autoComplete="off"
                      spellCheck=${false}
                      autoCapitalize="off"
                      placeholder="Discord 숫자 사용자 ID"
                      value=${triggerUserId}
                      disabled=${busy}
                      onChange=${(e: SyntheticEvent) =>
                        setTriggerUserId((e.currentTarget as HTMLInputElement).value)
                      }
                    />
                    ${invalidUserId && html`
                      <small role="alert" className="ap-error">Discord에서 복사한 사용자 숫자 ID를 입력하세요.</small>
                    `}
                  </div>
                `}

                <div style=${{ display: 'flex', justifyContent: 'flex-end' }}>
                  <button
                    type="submit"
                    className="btn-primary btn-sm"
                    data-testid="discord-bind-submit"
                    disabled=${!canSubmit}
                  >
                    ${submitting ? '연결 추가 중…' : '연결 추가'}
                  </button>
                </div>
              </form>

              <${DiscordStancePreview} stance=${unmentioned} />
            </div>
          `}
        `}

        ${subTab === 'audit' && html`
          <${ConnectorAuditList}
            audit=${audit}
            testIdPrefix="discord"
            resolveTargetName=${resolveAnyTargetName}
            formatTargetId=${discordBindingIdLabel}
          />
        `}
      </div>

      <!-- Step 3: Default Trigger Policy Editor -->
      <${ConnectorPolicyEditor}
        connector="discord"
        currentPolicy=${gateway?.trigger_policy ?? 'mention_or_thread'}
        canAdmin=${canAdmin}
        refreshNonce=${refreshNonce}
        onSaved=${onMutated}
      />
    </div>
  `
}
