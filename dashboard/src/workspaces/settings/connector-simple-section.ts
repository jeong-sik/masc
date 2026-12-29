import { botTokenPresent, configInvalidReason, isConnectorDisabled as isSimpleConnectorDisabled, simpleConnectionSummary } from './connector-status'
import {
  useEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactElement,
  type SyntheticEvent,
} from 'react'
import type { GateConnectorBinding, GateConnectorRow, ImessageConfig } from '../../api/schemas/gate-connectors'
import { copyToClipboard } from '../../components/common/copyable-code'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
import { focusNavigationControl, isDismissEscape } from '../../lib/keyboard'
import { pushShellToast } from '../../shell/shell-state'
import {
  bindRequestBody,
  canSubmitBind,
  unbindRequestBody,
  type BindForm,
} from '../runtime/connector-bindings'
import { formatIsoTime } from '../runtime/types'
import { useConnectorSwitch } from './connector-switch'
import {
  useConnectorAudit,
  type ConnectorAuditEntry,
  type ConnectorSectionProps,
} from './connectors-shared'
import { auditActionLabelKo, hasWhitespace } from './connector-discord-section'

type SimpleConnectorKind = 'telegram' | 'imessage' | 'generic'
type SimpleSubTab = 'bindings' | 'audit'
type PillTone = 'ok' | 'warn' | 'bad' | 'info'
type FeedbackBanner = { readonly kind: 'ok' | 'err'; readonly text: string }

interface StatusBadge {
  readonly label: string
  readonly tone?: PillTone
}

const IMESSAGE_MIN_POLL_SEC = 0.5
const IMESSAGE_MAX_POLL_SEC = 300
const IMESSAGE_DEFAULT_POLL_SEC = 2

const IMESSAGE_REPLY_MODE_OPTIONS: readonly { readonly value: string; readonly label: string }[] = [
  { value: '', label: '기본값 (서버 기본 · self-chat)' },
  { value: 'self-chat', label: 'self-chat — 나와의 채팅에 답장' },
  { value: 'source-chat', label: 'source-chat — 같은 대화방에 답장' },
]

function simpleConnectorKindOf(connectorId: string): SimpleConnectorKind {
  switch (connectorId) {
    case 'telegram':
      return 'telegram'
    case 'imessage':
      return 'imessage'
    default:
      return 'generic'
  }
}

// Safe read-only immutable SQLite command to discover opaque iMessage group `chat_identifier`
// values without contending with Messages.app's live WAL locks.
export const IMESSAGE_CHAT_LOOKUP_CMD =
  'sqlite3 -readonly "file:$HOME/Library/Messages/chat.db?mode=ro&immutable=1" "SELECT chat_identifier, display_name FROM chat ORDER BY ROWID DESC LIMIT 20;"'

// Detects when an admin pastes a full Messages.app `chat_guid` (e.g. `iMessage;-;+821012345678`
// or `any;+;chat42`) instead of the backend's exact-match `chat_identifier` (`+821012345678` / `chat42`).
// Any service name counts, because Apple adds new ones (`SMS`, `RCS`, `any`).
export function extractIMessageChatIdentifier(raw: string): string | null {
  const match = /^[^;]+;[+-];(.+)$/.exec(raw.trim())
  const extracted = match?.[1]?.trim() ?? ''
  return extracted.length > 0 ? extracted : null
}

export { isSimpleConnectorDisabled }

function telegramCredentialBadgeOf(row: GateConnectorRow): StatusBadge {
  switch (row.credential_source) {
    case 'file':
      return { label: '파일 저장됨', tone: 'ok' }
    case 'env':
      return { label: '환경변수', tone: 'info' }
    case 'none':
      return { label: '미설정', tone: 'warn' }
    case undefined:
      return row.bot_token_present
        ? { label: '토큰 설정됨', tone: 'ok' }
        : { label: '미설정', tone: 'warn' }
  }
}

function channelPlaceholderOf(kind: SimpleConnectorKind): string {
  switch (kind) {
    case 'telegram':
      return '예: -1001234567890 또는 사용자 채팅 ID'
    case 'imessage':
      return '예: +821012345678 또는 friend@icloud.com (그룹은 chat42)'
    case 'generic':
      return '대화방(채널) ID'
  }
}

/** What the card says of the chat with oneself, which self-chat mode answers in, and what to do about it. The
 *  server looks for that chat only while the connector is on. */
function selfChatNoteOf(row: GateConnectorRow): { readonly warn: boolean; readonly text: string } | null {
  if (!row.enabled || row.imessage?.reply_mode !== 'self-chat') return null
  const selfChat = row.imessage.self_chat
  switch (selfChat.state) {
    case 'known':
      return null
    case 'not_looked_up':
      return {
        warn: false,
        text: '답장을 보낼 나와의 채팅을 아직 찾아보지 않았습니다. iMessage 연결이 시작되면 찾습니다.',
      }
    case 'absent':
      return {
        warn: true,
        text: '메시지 앱에 나와의 채팅이 없어 답장을 보낼 수 없습니다. 메시지 앱에서 나에게 메시지를 하나 보내면 자동으로 찾습니다. 그래도 찾지 못하면 고급 경로 설정에 나와의 채팅 GUID를 적으세요.',
      }
    case 'unreadable':
      return {
        warn: true,
        text: `나와의 채팅이 있는지 확인하지 못해 답장을 보낼 수 없습니다. 전체 디스크 접근 권한과 메시지 DB 경로를 확인하세요. 이유: ${selfChat.reason}`,
      }
  }
}

function normalizedImessageConfig(raw: ImessageConfig | undefined): ImessageConfig {
  const selfChatGuid = raw?.self_chat_guid ?? ''
  return {
    reply_mode: raw?.reply_mode ?? '',
    poll_interval_sec: raw?.poll_interval_sec ?? null,
    chat_db_path: raw?.chat_db_path ?? '',
    self_chat_guid: selfChatGuid,
    self_chat_guid_configured: raw?.self_chat_guid_configured ?? selfChatGuid.trim() !== '',
    cursor_path: raw?.cursor_path ?? '',
  }
}

// The server sends no interval while the setting is refused.
function pollIntervalDraft(cfg: ImessageConfig): string {
  return cfg.poll_interval_sec === null ? '' : String(cfg.poll_interval_sec)
}

function replyModeLabelKo(value: string): string {
  const found = IMESSAGE_REPLY_MODE_OPTIONS.find((opt) => opt.value === value)
  if (found) return found.label
  return value || '기본값 (서버 기본 · self-chat)'
}

function renderSetupGuide(
  kind: SimpleConnectorKind,
  displayName: string,
  unset: boolean,
  onCopyIMessageLookup: () => void,
  lookupCopyState: 'idle' | 'copied' | 'failed',
): ReactElement {
  switch (kind) {
    case 'telegram':
      return html`
        <details className="ap-disclosure" data-testid="simple-setup-guide" open=${unset}>
          <summary className="ap-disclosure-trigger">
            <span>Telegram 봇 만들기와 대화방 연결</span>
          </summary>
          <div className="ap-disclosure-body">
            <ol className="conn-step-list">
              <li>
                Telegram에서 <code>@BotFather</code>를 열고 <code>/newbot</code> 명령으로 봇 이름과 사용자명을 정해 Bot Token을 발급받으세요.
                (그룹방 모든 메시지를 받으려면 <code>/setprivacy → Disable</code> 설정 필요)
              </li>
              <li>
                발급받은 토큰을 위 입력창에 등록한 뒤, 봇과 1:1 대화를 시작하거나 그룹방에 초대한 뒤 아래 <strong>연결된 대화방 · Keeper 관리</strong>에서 숫자 채팅 ID(그룹은 음수, 예: <code>-100...</code>)와 Keeper를 연결하세요.
              </li>
            </ol>
          </div>
        </details>
      `
    case 'imessage':
      return html`
        <p className="conn-desc">
          MASC 서버가 도는 Mac의 메시지 앱을 씁니다. 연결하지 않은 대화는 무시하고 로그에도 남기지 않습니다.
        </p>
        <details className="ap-disclosure" data-testid="simple-setup-guide" open=${unset}>
          <summary className="ap-disclosure-trigger">
            <span>Mac에서 권한 허용하기</span>
          </summary>
          <div className="ap-disclosure-body">
            <ol className="conn-step-list">
              <li>
                macOS <strong>시스템 설정 → 개인정보 보호 및 보안 → 전체 디스크 접근 권한</strong>에서 MASC 서버를 실행하는 <strong>터미널/런처 앱</strong>을 허용하세요. (권한이 반영되지 않으면 토글을 껐다 켜세요.)
              </li>
              <li>
                답장 전송을 위해 <strong>개인정보 보호 및 보안 → 자동화</strong>에서 <strong>메시지(Messages.app)</strong> 제어를 허용하고, 이 Mac의 메시지 앱을 Apple 계정에 로그인된 상태로 유지하세요.
              </li>
              <li>
                <strong>안전 기본값(<code>self-chat</code>):</strong> 실수로 타인이나 그룹방에 답장하지 않도록 기본값은 <strong>나와의 채팅</strong>에만 응답합니다. 원래 대화방에 직접 답장하려면 아래 <strong>iMessage 설정</strong>에서 <code>source-chat</code>으로 바로 전환할 수 있습니다.
              </li>
              <li>
                아래 <strong>연결된 대화방 · Keeper 관리</strong>의 대화방 ID에는 <code>iMessage;-;</code> 접두사 없는 <strong><code>chat_identifier</code></strong>(예: <code>+821012345678</code>, Apple ID 이메일, 그룹은 <code>chat42</code>)를 입력하세요.
              </li>
              <li>
                <strong>문자(SMS·MMS·RCS)도 받으려면</strong> iPhone에서 <strong>설정 → 앱 → 메시지 → 문자 메시지 전달</strong>을 열고 이 Mac을 켜세요. iPhone과 Mac은 같은 Apple 계정이어야 합니다. 연결한 번호의 문자는 이 Mac의 메시지 앱에 들어오면 Keeper에게도 전해집니다. iCloud의 메시지를 쓰면 전달을 켜지 않아도 들어옵니다. 문자에 보이는 번호는 보낸 사람을 증명하지 않습니다. 보낸 사람에게 문자로 답하려면 <code>source-chat</code>으로 바꾸세요. 답장은 내 번호로 나가는 문자라서 통신사 요금이 붙을 수 있습니다.
              </li>
            </ol>
            <div className="conn-row-actions" style=${{ marginTop: 'var(--sp-2)' }}>
              <button
                type="button"
                className="btn-ghost btn-sm"
                data-testid="imessage-copy-lookup-cmd"
                onClick=${onCopyIMessageLookup}
              >
                ${lookupCopyState === 'copied'
                  ? 'chat_identifier 조회 명령 복사됨'
                  : lookupCopyState === 'failed'
                    ? '복사 실패'
                    : '안전한 읽기 전용 chat_identifier 조회 명령 복사'}
              </button>
            </div>
          </div>
        </details>
      `
    case 'generic':
      return html`
        <p className="conn-desc">
          ${displayName} 대화방을 Keeper와 연결해 채팅방에서 바로 대화할 수 있습니다.
        </p>
        <details className="ap-disclosure" data-testid="simple-setup-guide">
          <summary className="ap-disclosure-trigger">
            <span>${displayName} 연결 안내</span>
          </summary>
          <div className="ap-disclosure-body">
            <ol className="conn-step-list">
              <li>
                서버에서 ${displayName} 커넥터 설정을 완료해 상태가 <strong>연결됨</strong>으로 바뀌는지 확인하세요.
              </li>
              <li>
                아래 <strong>연결된 대화방 · Keeper 관리</strong>에서 대화방 ID와 담당 Keeper를 연결하세요.
              </li>
            </ol>
          </div>
        </details>
      `
  }
}

function renderAuditList(audit: ReturnType<typeof useConnectorAudit>) {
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
    <div className="conn-row-list" data-testid="simple-audit-list">
      ${audit.entries.map((entry: ConnectorAuditEntry, idx: number) => html`
        <div
          key=${`${entry.timestamp}:${entry.action}:${entry.targetId}:${idx}`}
          className="conn-row"
          data-testid="simple-audit-row"
        >
          <div className="conn-row-main">
            <div className="conn-row-head">
              <span className="kp-pill">${auditActionLabelKo(entry.action)}</span>
              <strong className="mono">${entry.targetId}</strong>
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
      `)}
    </div>
  `
}

export function SimpleConnectorSection({
  row,
  canAdmin,
  keeperNames,
  preselectedKeeper,
  refreshNonce,
  onMutated,
}: ConnectorSectionProps): ReactElement {
  const epoch = sessionEpoch.value
  const mountedRef = useRef(true)
  const inFlightRef = useRef(false)
  const mutationSeqRef = useRef(0)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const lastEpochRef = useRef(epoch)
  const activeConnectorRef = useRef(row.connector_id)
  activeConnectorRef.current = row.connector_id

  const tokenBusyRef = useRef(false)
  const tokenFlightRef = useRef(0)
  const imessageBusyRef = useRef(false)
  const imessageFlightRef = useRef(0)

  const kind = simpleConnectorKindOf(row.connector_id)
  const disabled = isSimpleConnectorDisabled(row)
  const invalidReason = configInvalidReason(row)
  const supportsToggle = invalidReason === null && (kind === 'telegram' || kind === 'imessage')
  const power = useConnectorSwitch({ row, canAdmin, testPrefix: 'simple', onMutated })

  const serverImessageConfig = useMemo(
    () => normalizedImessageConfig(row.imessage_config),
    [row.imessage_config],
  )
  const serverImessageConfigKey = useMemo(
    () => JSON.stringify(serverImessageConfig),
    [serverImessageConfig],
  )

  const [subTab, setSubTab] = useState<SimpleSubTab>('bindings')
  const [lookupCopyState, setLookupCopyState] = useState<'idle' | 'copied' | 'failed'>('idle')
  const [channelId, setChannelId] = useState('')
  const [keeperName, setKeeperName] = useState(preselectedKeeper?.trim() ?? '')
  const [customKeeper, setCustomKeeper] = useState(false)
  const [submitting, setSubmitting] = useState(false)
  const [unbindingKey, setUnbindingKey] = useState<string | null>(null)
  const [mutationError, setMutationError] = useState<string | null>(null)

  // Telegram bot token state
  const [telegramTokenInput, setTelegramTokenInput] = useState('')
  const [showTelegramTokenForm, setShowTelegramTokenForm] = useState(false)
  const [confirmDeleteTelegramToken, setConfirmDeleteTelegramToken] = useState(false)
  const [telegramTokenSaving, setTelegramTokenSaving] = useState(false)
  const [telegramTokenDeleting, setTelegramTokenDeleting] = useState(false)
  const [telegramTokenFeedback, setTelegramTokenFeedback] = useState<FeedbackBanner | null>(null)
  const telegramDeleteBtnRef = useRef<HTMLButtonElement>(null)
  const restoreTelegramDeleteFocusRef = useRef(false)

  useEffect(() => {
    if (confirmDeleteTelegramToken || !restoreTelegramDeleteFocusRef.current) return
    restoreTelegramDeleteFocusRef.current = false
    if (telegramDeleteBtnRef.current?.isConnected) {
      telegramDeleteBtnRef.current.focus()
    }
  }, [confirmDeleteTelegramToken])

  const cancelTelegramDeleteConfirm = () => {
    restoreTelegramDeleteFocusRef.current = true
    setConfirmDeleteTelegramToken(false)
    setTelegramTokenFeedback(null)
  }

  // iMessage config form state (`imessageSelfChatGuid` is write-only so masked/env PII never round-trips)
  const [imessageReplyMode, setImessageReplyMode] = useState(serverImessageConfig.reply_mode)
  const [imessagePollInterval, setImessagePollInterval] = useState(
    pollIntervalDraft(serverImessageConfig),
  )
  const [imessageChatDbPath, setImessageChatDbPath] = useState(serverImessageConfig.chat_db_path)
  const [imessageSelfChatGuid, setImessageSelfChatGuid] = useState('')
  const [clearImessageSelfChatGuid, setClearImessageSelfChatGuid] = useState(false)
  const [imessageCursorPath, setImessageCursorPath] = useState(serverImessageConfig.cursor_path)
  const [imessageSaving, setImessageSaving] = useState(false)
  const [imessageFeedback, setImessageFeedback] = useState<FeedbackBanner | null>(null)

  const lastConnectorIdRef = useRef(row.connector_id)
  const lastImessageConfigKeyRef = useRef(serverImessageConfigKey)
  const imessageBaseline = useRef(serverImessageConfig)
  const serverImessageConfigRef = useRef(serverImessageConfig)
  serverImessageConfigRef.current = serverImessageConfig

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      mutationSeqRef.current += 1
      inFlightRef.current = false
      tokenFlightRef.current += 1
      tokenBusyRef.current = false
      imessageFlightRef.current += 1
      imessageBusyRef.current = false
      if (copyTimerRef.current !== null) {
        clearTimeout(copyTimerRef.current)
        copyTimerRef.current = null
      }
    }
  }, [])

  // A poll can refresh a single setting while another field is being edited.
  useEffect(() => {
    if (lastImessageConfigKeyRef.current === serverImessageConfigKey) return
    lastImessageConfigKeyRef.current = serverImessageConfigKey
    const previous = imessageBaseline.current
    const cfg = serverImessageConfigRef.current
    imessageBaseline.current = cfg
    const sync = (key: keyof ImessageConfig) => (draft: string) =>
      draft === String(previous[key]) ? String(cfg[key]) : draft
    setImessageReplyMode(sync('reply_mode'))
    setImessagePollInterval(draft =>
      draft === pollIntervalDraft(previous) || Number(draft) === previous.poll_interval_sec
        ? pollIntervalDraft(cfg)
        : draft,
    )
    setImessageChatDbPath(sync('chat_db_path'))
    setImessageCursorPath(sync('cursor_path'))
    if (!cfg.self_chat_guid_configured) setClearImessageSelfChatGuid(false)
  }, [serverImessageConfigKey])

  // Reset form/busy state cleanly when switching between simple connectors (e.g. Telegram <-> iMessage).
  useEffect(() => {
    if (lastConnectorIdRef.current === row.connector_id) return
    lastConnectorIdRef.current = row.connector_id
    const cfg = serverImessageConfigRef.current
    mutationSeqRef.current += 1
    inFlightRef.current = false
    tokenFlightRef.current += 1
    tokenBusyRef.current = false
    imessageFlightRef.current += 1
    imessageBusyRef.current = false
    setSubTab('bindings')
    setChannelId('')
    setSubmitting(false)
    setUnbindingKey(null)
    setMutationError(null)
    setTelegramTokenInput('')
    setShowTelegramTokenForm(false)
    setConfirmDeleteTelegramToken(false)
    setTelegramTokenSaving(false)
    setTelegramTokenDeleting(false)
    setTelegramTokenFeedback(null)
    setImessageReplyMode(cfg.reply_mode)
    setImessagePollInterval(pollIntervalDraft(cfg))
    setImessageChatDbPath(cfg.chat_db_path)
    setImessageSelfChatGuid('')
    setClearImessageSelfChatGuid(false)
    setImessageCursorPath(cfg.cursor_path)
    setImessageSaving(false)
    setImessageFeedback(null)
    setKeeperName(preselectedKeeper?.trim() ?? '')
    setCustomKeeper(false)
  }, [row.connector_id, preselectedKeeper, serverImessageConfigKey])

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
    tokenFlightRef.current += 1
    tokenBusyRef.current = false
    imessageFlightRef.current += 1
    imessageBusyRef.current = false
    setSubmitting(false)
    setUnbindingKey(null)
    setMutationError(null)
    setTelegramTokenInput('')
    setShowTelegramTokenForm(false)
    setConfirmDeleteTelegramToken(false)
    setTelegramTokenSaving(false)
    setTelegramTokenDeleting(false)
    setTelegramTokenFeedback(null)
    setImessageSaving(false)
    setImessageFeedback(null)
    if (epochChanged) {
      const cfg = serverImessageConfigRef.current
      setChannelId('')
      setKeeperName(preselectedKeeper?.trim() ?? '')
      setCustomKeeper(false)
      setImessageReplyMode(cfg.reply_mode)
      setImessagePollInterval(pollIntervalDraft(cfg))
      setImessageChatDbPath(cfg.chat_db_path)
      setImessageSelfChatGuid('')
      setClearImessageSelfChatGuid(false)
      setImessageCursorPath(cfg.cursor_path)
    }
  }, [canAdmin, epoch, preselectedKeeper, serverImessageConfigKey])

  useEffect(() => {
    if (row.credential_source !== 'file') {
      setConfirmDeleteTelegramToken(false)
    }
  }, [row.credential_source])

  const audit = useConnectorAudit(row.connector_id, refreshNonce)
  const statusBadge = simpleConnectionSummary(row)
  const visibleError = invalidReason ?? row.error.trim()
  const selfChatNote = selfChatNoteOf(row)
  const telegramTokenPresent = botTokenPresent(row)
  const telegramCredBadge = telegramCredentialBadgeOf(row)
  const telegramTokenBusy = telegramTokenSaving || telegramTokenDeleting
  const bindingRows: readonly GateConnectorBinding[] =
    row.bindings?.kind === 'read' ? row.bindings.rows : []

  const availableKeepers = useMemo(() => {
    const names = new Set<string>()
    for (const name of keeperNames) {
      const trimmed = name.trim()
      if (trimmed) names.add(trimmed)
    }
    const pre = preselectedKeeper?.trim()
    if (pre) names.add(pre)
    return [...names].sort((a, b) => a.localeCompare(b))
  }, [keeperNames, preselectedKeeper])

  const effectiveKeeperName =
    availableKeepers.length > 0 && !customKeeper
      ? availableKeepers.includes(keeperName)
        ? keeperName
        : ''
      : keeperName

  const extractedIMessageId = kind === 'imessage' ? extractIMessageChatIdentifier(channelId) : null

  const handleCopyIMessageLookup = () => {
    void copyToClipboard(IMESSAGE_CHAT_LOOKUP_CMD).then((ok) => {
      if (!mountedRef.current) return
      if (copyTimerRef.current !== null) clearTimeout(copyTimerRef.current)
      setLookupCopyState(ok ? 'copied' : 'failed')
      if (ok) {
        pushShellToast('읽기 전용 iMessage chat_identifier 조회 명령을 복사했습니다.', 'success')
      } else {
        pushShellToast('클립보드 복사 권한이 거부되었습니다.', 'error')
      }
      copyTimerRef.current = setTimeout(() => {
        copyTimerRef.current = null
        if (!mountedRef.current) return
        setLookupCopyState('idle')
      }, 2000)
    })
  }

  const bindForm: BindForm = {
    connectorId: row.connector_id,
    shape: 'channel_only',
    targetKind: 'channel',
    targetId: channelId,
    keeperName: effectiveKeeperName,
    trigger: '',
    triggerUserId: '',
    unmentioned: 'passive',
  }
  const busy = submitting || unbindingKey !== null
  const canSubmit = canAdmin && !busy && canSubmitBind(bindForm)

  const handleTelegramTokenSubmit = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!canAdmin || kind !== 'telegram' || tokenBusyRef.current) return
    const trimmed = telegramTokenInput.trim()
    if (!trimmed || hasWhitespace(trimmed)) {
      setTelegramTokenFeedback({ kind: 'err', text: 'Telegram 봇 토큰은 공백 없이 입력해 주세요.' })
      return
    }
    const startEpoch = currentSessionEpoch()
    const startConnectorId = row.connector_id
    const flightId = ++tokenFlightRef.current
    tokenBusyRef.current = true
    setTelegramTokenSaving(true)
    setTelegramTokenFeedback(null)
    try {
      const res = await apiMutate<{ readonly ok?: boolean; readonly error?: string }>(
        'POST',
        '/api/v1/gate/connector/telegram/credentials',
        { bot_token: trimmed },
      )
      if (!isEpochCurrent(startEpoch)) return
      const active =
        mountedRef.current
        && activeConnectorRef.current === startConnectorId
        && tokenFlightRef.current === flightId
      if (!res.ok) {
        if (res.error.status === 503) {
          onMutated()
        }
        if (!active) return
        if (res.error.status === 503) {
          setTelegramTokenInput('')
        }
        setTelegramTokenFeedback({ kind: 'err', text: `Telegram 봇 토큰 저장 실패: ${res.error.message}` })
        return
      }
      if (res.value && typeof res.value === 'object' && res.value.ok === false) {
        if (!active) return
        const detail = typeof res.value.error === 'string' && res.value.error.trim()
          ? res.value.error.trim()
          : '서버가 요청을 완료하지 못했습니다.'
        setTelegramTokenFeedback({ kind: 'err', text: `Telegram 봇 토큰 저장 실패: ${detail}` })
        return
      }
      onMutated()
      if (!active) return
      setTelegramTokenInput('')
      setShowTelegramTokenForm(false)
      setConfirmDeleteTelegramToken(false)
      setTelegramTokenFeedback({
        kind: 'ok',
        text: 'Telegram 봇 토큰을 저장했습니다.',
      })
      pushShellToast('Telegram 봇 토큰을 저장하고 바로 연결을 갱신했습니다.', 'success')
    } finally {
      if (
        mountedRef.current
        && isEpochCurrent(startEpoch)
        && activeConnectorRef.current === startConnectorId
        && tokenFlightRef.current === flightId
      ) {
        tokenBusyRef.current = false
        setTelegramTokenSaving(false)
      }
    }
  }

  const handleTelegramTokenDelete = async () => {
    if (!canAdmin || kind !== 'telegram' || tokenBusyRef.current) return
    const startEpoch = currentSessionEpoch()
    const startConnectorId = row.connector_id
    const flightId = ++tokenFlightRef.current
    tokenBusyRef.current = true
    setTelegramTokenDeleting(true)
    setTelegramTokenFeedback(null)
    try {
      const res = await apiMutate<{ readonly ok?: boolean; readonly error?: string }>(
        'DELETE',
        '/api/v1/gate/connector/telegram/credentials',
        {},
      )
      if (!isEpochCurrent(startEpoch)) return
      const active =
        mountedRef.current
        && activeConnectorRef.current === startConnectorId
        && tokenFlightRef.current === flightId
      if (!res.ok) {
        if (!active) return
        setConfirmDeleteTelegramToken(false)
        setTelegramTokenFeedback({ kind: 'err', text: `저장된 토큰 삭제 실패: ${res.error.message}` })
        return
      }
      if (res.value && typeof res.value === 'object' && res.value.ok === false) {
        if (!active) return
        setConfirmDeleteTelegramToken(false)
        const detail = typeof res.value.error === 'string' && res.value.error.trim()
          ? res.value.error.trim()
          : '서버가 요청을 완료하지 못했습니다.'
        setTelegramTokenFeedback({ kind: 'err', text: `저장된 토큰 삭제 실패: ${detail}` })
        return
      }
      onMutated()
      if (!active) return
      setConfirmDeleteTelegramToken(false)
      setTelegramTokenInput('')
      setShowTelegramTokenForm(false)
      setTelegramTokenFeedback({ kind: 'ok', text: '저장된 Telegram 봇 토큰 파일을 삭제했습니다.' })
      pushShellToast('저장된 Telegram 봇 토큰을 삭제했습니다.', 'success')
    } finally {
      if (
        mountedRef.current
        && isEpochCurrent(startEpoch)
        && activeConnectorRef.current === startConnectorId
        && tokenFlightRef.current === flightId
      ) {
        tokenBusyRef.current = false
        setTelegramTokenDeleting(false)
      }
    }
  }

  const handleImessageConfigSubmit = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!canAdmin || kind !== 'imessage' || imessageBusyRef.current) return
    const trimmedReplyMode = imessageReplyMode.trim()
    const trimmedPoll = imessagePollInterval.trim()
    const parsedPoll = Number(trimmedPoll)
    const pollChanged = trimmedPoll !== pollIntervalDraft(serverImessageConfig)
    if (
      pollChanged && (
        trimmedPoll === ''
        || !Number.isFinite(parsedPoll)
        || parsedPoll < IMESSAGE_MIN_POLL_SEC
        || parsedPoll > IMESSAGE_MAX_POLL_SEC
      )
    ) {
      setImessageFeedback({
        kind: 'err',
        text: `새 메시지 확인 주기는 ${IMESSAGE_MIN_POLL_SEC}초에서 ${IMESSAGE_MAX_POLL_SEC}초 사이의 숫자여야 합니다.`,
      })
      return
    }
    const trimmedChatDbPath = imessageChatDbPath.trim()
    const trimmedSelfChatGuid = imessageSelfChatGuid.trim()
    const trimmedCursorPath = imessageCursorPath.trim()

    // Send only fields actually modified by the operator so untouched env-backed
    // paths and masked self_chat_guid values are never overwritten into runtime.toml.
    const payload: Record<string, string | number> = {}
    if (trimmedReplyMode !== serverImessageConfig.reply_mode) {
      payload.reply_mode = trimmedReplyMode
    }
    if (pollChanged && parsedPoll !== serverImessageConfig.poll_interval_sec) {
      payload.poll_interval_sec = parsedPoll
    }
    if (trimmedChatDbPath !== serverImessageConfig.chat_db_path) {
      payload.chat_db_path = trimmedChatDbPath
    }
    if (clearImessageSelfChatGuid) {
      payload.self_chat_guid = ''
    } else if (trimmedSelfChatGuid !== '') {
      payload.self_chat_guid = trimmedSelfChatGuid
    }
    if (trimmedCursorPath !== serverImessageConfig.cursor_path) {
      payload.cursor_path = trimmedCursorPath
    }

    if (Object.keys(payload).length === 0) {
      setImessageFeedback({ kind: 'ok', text: '변경된 iMessage 설정이 없습니다.' })
      return
    }

    const startEpoch = currentSessionEpoch()
    const startConnectorId = row.connector_id
    const flightId = ++imessageFlightRef.current
    imessageBusyRef.current = true
    setImessageSaving(true)
    setImessageFeedback(null)
    try {
      const res = await apiMutate<{ readonly ok?: boolean; readonly error?: string }>(
        'POST',
        '/api/v1/gate/connector/imessage/config',
        payload,
      )
      if (!isEpochCurrent(startEpoch)) return
      const active =
        mountedRef.current
        && activeConnectorRef.current === startConnectorId
        && imessageFlightRef.current === flightId
      if (!res.ok) {
        if (res.error.status === 503) {
          onMutated()
        }
        if (!active) return
        setImessageFeedback({ kind: 'err', text: `iMessage 설정 저장 실패: ${res.error.message}` })
        return
      }
      if (res.value && typeof res.value === 'object' && res.value.ok === false) {
        if (!active) return
        const detail = typeof res.value.error === 'string' && res.value.error.trim()
          ? res.value.error.trim()
          : '서버가 요청을 완료하지 못했습니다.'
        setImessageFeedback({ kind: 'err', text: `iMessage 설정 저장 실패: ${detail}` })
        return
      }
      if (active) {
        // A saved value can be normalized or replaced by the next server snapshot.
        const saved = { ...serverImessageConfigRef.current }
        if ('reply_mode' in payload) saved.reply_mode = imessageReplyMode
        if ('poll_interval_sec' in payload) saved.poll_interval_sec = parsedPoll
        if ('chat_db_path' in payload) saved.chat_db_path = imessageChatDbPath
        if ('cursor_path' in payload) saved.cursor_path = imessageCursorPath
        imessageBaseline.current = saved
      }
      onMutated()
      if (!active) return
      setImessageSelfChatGuid('')
      setClearImessageSelfChatGuid(false)
      setImessageFeedback({
        kind: 'ok',
        text: 'iMessage 설정을 저장했습니다.',
      })
      pushShellToast('iMessage 설정을 저장했습니다.', 'success')
    } finally {
      if (
        mountedRef.current
        && isEpochCurrent(startEpoch)
        && activeConnectorRef.current === startConnectorId
        && imessageFlightRef.current === flightId
      ) {
        imessageBusyRef.current = false
        setImessageSaving(false)
      }
    }
  }

  const handleBindSubmit = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!canSubmit || inFlightRef.current) return
    const startEpoch = currentSessionEpoch()
    const startConnectorId = row.connector_id
    const startDisplayName = row.display_name
    const reqSeq = ++mutationSeqRef.current
    const submittedChannel = channelId.trim()
    const submittedKeeper = effectiveKeeperName.trim()
    const body = bindRequestBody(bindForm)
    inFlightRef.current = true
    setSubmitting(true)
    setMutationError(null)
    try {
      const res = await apiMutate<unknown>(
        'POST',
        `/api/v1/gate/connector/bind?name=${encodeURIComponent(startConnectorId)}`,
        body,
      )
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) onMutated()
      if (
        !mountedRef.current
        || activeConnectorRef.current !== startConnectorId
        || mutationSeqRef.current !== reqSeq
      ) {
        return
      }
      if (!res.ok) {
        setMutationError(`${startDisplayName} 대화방 연결 실패: ${res.error.message}`)
        return
      }
      setChannelId('')
      pushShellToast(
        `${startDisplayName} 대화방 ${submittedChannel} → ${submittedKeeper} 연결을 추가했습니다.`,
        'success',
      )
    } finally {
      if (
        mountedRef.current
        && isEpochCurrent(startEpoch)
        && activeConnectorRef.current === startConnectorId
        && mutationSeqRef.current === reqSeq
      ) {
        inFlightRef.current = false
        setSubmitting(false)
      }
    }
  }

  const handleUnbind = async (binding: GateConnectorBinding) => {
    if (!canAdmin || busy || inFlightRef.current) return
    const rowKey = `${binding.channel_id}:${binding.keeper_name}`
    const startEpoch = currentSessionEpoch()
    const startConnectorId = row.connector_id
    const startDisplayName = row.display_name
    const reqSeq = ++mutationSeqRef.current
    inFlightRef.current = true
    setUnbindingKey(rowKey)
    setMutationError(null)
    try {
      const res = await apiMutate<unknown>(
        'POST',
        `/api/v1/gate/connector/unbind?name=${encodeURIComponent(startConnectorId)}`,
        unbindRequestBody(binding),
      )
      if (!isEpochCurrent(startEpoch)) return
      if (res.ok) onMutated()
      if (
        !mountedRef.current
        || activeConnectorRef.current !== startConnectorId
        || mutationSeqRef.current !== reqSeq
      ) {
        return
      }
      if (!res.ok) {
        setMutationError(`${startDisplayName} 연결 해제 실패: ${res.error.message}`)
        return
      }
      pushShellToast(
        `${startDisplayName} 대화방 ${binding.channel_id} 연결을 해제했습니다.`,
        'success',
      )
    } finally {
      if (
        mountedRef.current
        && isEpochCurrent(startEpoch)
        && activeConnectorRef.current === startConnectorId
        && mutationSeqRef.current === reqSeq
      ) {
        inFlightRef.current = false
        setUnbindingKey(null)
      }
    }
  }

  let telegramSourceDesc = '설정된 Telegram 봇 토큰을 사용 중입니다.'
  if (row.credential_source === 'file') {
    telegramSourceDesc = '서버만 읽는 파일에 저장된 토큰을 씁니다.'
  } else if (row.credential_source === 'env') {
    telegramSourceDesc = '환경변수의 토큰을 씁니다. 여기서 토큰을 등록하면 등록한 것을 먼저 씁니다.'
  }

  let telegramSubmitLabel = '봇 토큰 등록'
  if (telegramTokenSaving) telegramSubmitLabel = '저장 중…'
  else if (telegramTokenPresent) telegramSubmitLabel = '토큰 교체'

  // The steps stay open for the person who can take them, until the last of them is done.
  const unset = canAdmin && !disabled && invalidReason === null
    && (kind === 'telegram' ? !telegramTokenPresent || (row.bindings?.kind === 'read' && bindingRows.length === 0) : row.imessage?.chat_db_readable === false)
  const knownReplyMode = IMESSAGE_REPLY_MODE_OPTIONS.some((opt) => opt.value === imessageReplyMode)

  return html`
    <div
      data-testid="simple-connector-section"
      data-connector-id=${row.connector_id}
      style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-3)', minWidth: 0 }}
    >
      <!-- Step 1: Connector Status & Setup Guide -->
      <div className="conn-block" data-testid="simple-step-status">
        <div className="conn-block-title">
          <div className="kp-pill-row">
            <h3>${row.display_name} 연결</h3>
            <span className="kp-pill" data-tone=${statusBadge.tone} data-testid="simple-status-pill">
              ${statusBadge.label}
            </span>
            ${kind === 'telegram' && telegramTokenPresent && html`
              <span className="kp-pill" data-tone=${telegramCredBadge.tone} data-testid="telegram-credential-pill">
                ${telegramCredBadge.label}
              </span>
            `}
          </div>
          ${supportsToggle && power.offButton !== null && html`<div className="conn-row-actions">${power.offButton}</div>`}
        </div>

        ${supportsToggle && power.notice}

        ${visibleError !== '' && html`
          <div role="alert" className="ap-error" data-testid="simple-status-error">
            ${visibleError}
          </div>
        `}

        ${selfChatNote !== null && html`
          <div
            role=${selfChatNote.warn ? 'alert' : 'status'}
            className=${selfChatNote.warn ? 'ap-error sev-warn' : 'conn-muted'}
            data-testid="imessage-selfchat-note"
          >
            ${selfChatNote.text}
          </div>
        `}

        ${kind === 'telegram' && canAdmin && html`
          ${telegramTokenPresent && html`
            <div className="conn-row" data-testid="telegram-credential-card">
              <div className="conn-row-main">
                <div className="conn-row-head">
                  <strong>@BotFather 봇 토큰</strong>
                  <span className="kp-pill" data-tone=${telegramCredBadge.tone}>
                    ${telegramCredBadge.label}
                  </span>
                </div>
                <span className="conn-muted">${telegramSourceDesc}</span>
              </div>
              <div className="conn-row-actions">
                <button
                  type="button"
                  className="btn-ghost btn-sm"
                  data-testid="telegram-token-rotate-toggle"
                  aria-expanded=${showTelegramTokenForm}
                  disabled=${telegramTokenBusy}
                  onClick=${() => {
                    setShowTelegramTokenForm((prev) => {
                      if (prev) setTelegramTokenInput('')
                      return !prev
                    })
                    setConfirmDeleteTelegramToken(false)
                    setTelegramTokenFeedback(null)
                  }}
                >
                  ${showTelegramTokenForm ? '닫기' : '토큰 교체'}
                </button>
                ${row.credential_source === 'file' && html`
                  <button
                    ref=${telegramDeleteBtnRef}
                    type="button"
                    className="btn-danger btn-sm"
                    data-testid="telegram-token-delete-btn"
                    disabled=${telegramTokenBusy}
                    onClick=${() => {
                      setConfirmDeleteTelegramToken(true)
                      setShowTelegramTokenForm(false)
                      setTelegramTokenInput('')
                      setTelegramTokenFeedback(null)
                    }}
                  >
                    저장된 토큰 삭제
                  </button>
                `}
              </div>
            </div>
          `}

          ${telegramTokenPresent && row.credential_source === 'file' && confirmDeleteTelegramToken && html`
            <div
              className="conn-confirm-bar"
              role="region"
              aria-label="저장된 Telegram 봇 토큰 삭제 확인"
              data-testid="telegram-token-delete-confirm-bar"
              onKeyDown=${(e: ReactKeyboardEvent) => {
                if (!isDismissEscape(e) || telegramTokenBusy) return
                e.preventDefault()
                e.stopPropagation()
                e.nativeEvent.stopPropagation()
                cancelTelegramDeleteConfirm()
              }}
            >
              <span className="conn-confirm-text">
                저장된 Telegram 봇 토큰을 지웁니다. 환경변수에 토큰이 없으면 Telegram 연결이 끊깁니다.
              </span>
              <div className="conn-row-actions">
                <button
                  type="button"
                  className="btn-danger btn-sm"
                  data-testid="telegram-token-delete-confirm"
                  disabled=${telegramTokenBusy}
                  aria-busy=${telegramTokenDeleting}
                  onClick=${() => void handleTelegramTokenDelete()}
                >
                  ${telegramTokenDeleting ? '삭제 중…' : '삭제 확인'}
                </button>
                <button
                  type="button"
                  className="btn-ghost btn-sm"
                  data-testid="telegram-token-delete-cancel"
                  autoFocus=${true}
                  disabled=${telegramTokenBusy}
                  onClick=${cancelTelegramDeleteConfirm}
                >
                  취소
                </button>
              </div>
            </div>
          `}

          ${telegramTokenFeedback !== null && html`
            <div
              role=${telegramTokenFeedback.kind === 'err' ? 'alert' : 'status'}
              className=${telegramTokenFeedback.kind === 'err' ? 'ap-error' : 'conn-muted'}
              data-testid="telegram-token-feedback"
            >
              ${telegramTokenFeedback.text}
            </div>
          `}

          ${(!telegramTokenPresent || showTelegramTokenForm) && html`
            <form
              className="conn-form"
              data-testid="telegram-token-form"
              onSubmit=${(ev: SyntheticEvent) => void handleTelegramTokenSubmit(ev)}
            >
              <strong style=${{ fontSize: 'var(--fs-12)' }}>
                ${telegramTokenPresent ? '@BotFather 봇 토큰 교체' : '+ @BotFather 봇 토큰 등록'}
              </strong>
              <p className="conn-muted">
                Telegram의 <code>@BotFather</code>에서 발급한 봇 토큰을 넣으세요.
              </p>
              <div className="conn-field">
                <label htmlFor="telegram-bot-token-input">Telegram 봇 토큰</label>
                <input
                  id="telegram-bot-token-input"
                  type="password"
                  autoComplete="new-password"
                  spellCheck=${false}
                  autoCapitalize="off"
                  className="ap-input mono"
                  aria-label="Telegram 봇 토큰"
                  data-testid="telegram-bot-token-input"
                  placeholder="123456789:AA..."
                  value=${telegramTokenInput}
                  disabled=${telegramTokenBusy}
                  onChange=${(e: SyntheticEvent) =>
                    setTelegramTokenInput((e.currentTarget as HTMLInputElement).value)
                  }
                />
              </div>
              <div className="conn-form-foot">
                <button
                  type="submit"
                  className="btn-primary btn-sm"
                  data-testid="telegram-token-submit"
                  disabled=${telegramTokenBusy || telegramTokenInput.trim() === ''}
                >
                  ${telegramSubmitLabel}
                </button>
              </div>
            </form>
          `}
        `}

        ${renderSetupGuide(kind, row.display_name, unset, handleCopyIMessageLookup, lookupCopyState)}
      </div>

      ${kind === 'imessage' && html`
        <!-- Step 2: iMessage runtime.toml settings (hot-reload) -->
        <div className="conn-block" data-testid="imessage-config-block">
          <div className="conn-block-title">
            <div className="kp-pill-row">
              <h3>iMessage 설정</h3>
            </div>
          </div>

          ${imessageFeedback !== null && html`
            <div
              role=${imessageFeedback.kind === 'err' ? 'alert' : 'status'}
              className=${imessageFeedback.kind === 'err' ? 'ap-error' : 'conn-muted'}
              data-testid="imessage-config-feedback"
            >
              ${imessageFeedback.text}
            </div>
          `}

          ${canAdmin
            ? html`
                <form
                  className="conn-form"
                  data-testid="imessage-config-form"
                  onSubmit=${(ev: SyntheticEvent) => void handleImessageConfigSubmit(ev)}
                >
                  <div className="conn-form-grid">
                    <div className="conn-field">
                      <label htmlFor="imessage-reply-mode-select">답장 방식 (reply_mode)</label>
                      <select
                        id="imessage-reply-mode-select"
                        className="ap-select"
                        aria-label="답장 방식"
                        data-testid="imessage-reply-mode-select"
                        value=${imessageReplyMode}
                        disabled=${imessageSaving}
                        onChange=${(e: SyntheticEvent) =>
                          setImessageReplyMode((e.currentTarget as HTMLSelectElement).value)
                        }
                      >
                        ${!knownReplyMode && html`
                          <option value=${imessageReplyMode}>현재 값 (${imessageReplyMode})</option>
                        `}
                        ${IMESSAGE_REPLY_MODE_OPTIONS.map((opt) => html`
                          <option key=${opt.value || 'default'} value=${opt.value}>${opt.label}</option>
                        `)}
                      </select>
                    </div>

                    <div className="conn-field">
                      <label htmlFor="imessage-poll-interval-input">새 메시지 확인 주기 (초)</label>
                      <input
                        id="imessage-poll-interval-input"
                        type="number"
                        min=${IMESSAGE_MIN_POLL_SEC}
                        max=${IMESSAGE_MAX_POLL_SEC}
                        step="any"
                        className="ap-input mono"
                        aria-label="새 메시지 확인 주기"
                        data-testid="imessage-poll-interval-input"
                        value=${imessagePollInterval}
                        disabled=${imessageSaving}
                        onChange=${(e: SyntheticEvent) =>
                          setImessagePollInterval((e.currentTarget as HTMLInputElement).value)
                        }
                      />
                      <small>${IMESSAGE_MIN_POLL_SEC} ~ ${IMESSAGE_MAX_POLL_SEC}초 (기본 ${IMESSAGE_DEFAULT_POLL_SEC}초)</small>
                    </div>
                  </div>

                  <details className="ap-disclosure" data-testid="imessage-advanced-paths">
                    <summary className="ap-disclosure-trigger">
                      <span>고급 경로 설정</span>
                      <span className="conn-muted">선택 항목</span>
                    </summary>
                    <div className="ap-disclosure-body conn-kv-stack">
                      <p className="conn-muted">
                        수정한 항목만 <code>runtime.toml</code>에 저장됩니다. 값을 비워 저장하면 <code>runtime.toml</code> 재정의가 제거되며(해당 <code>MASC_IMESSAGE_*</code> 환경변수가 설정된 경우 환경변수가 적용됨), 별도 설정이 없으면 서버 기본값을 사용합니다.
                      </p>
                      <div className="conn-field">
                        <label htmlFor="imessage-chat-db-path-input">메시지 DB 경로 (<code>chat_db_path</code>)</label>
                        <input
                          id="imessage-chat-db-path-input"
                          type="text"
                          className="ap-input mono"
                          aria-label="메시지 DB 경로"
                          data-testid="imessage-chat-db-path-input"
                          placeholder="~/Library/Messages/chat.db (기본값)"
                          value=${imessageChatDbPath}
                          disabled=${imessageSaving}
                          onChange=${(e: SyntheticEvent) =>
                            setImessageChatDbPath((e.currentTarget as HTMLInputElement).value)
                          }
                        />
                      </div>
                      <div className="conn-field">
                        <label htmlFor="imessage-self-chat-guid-input">
                          나와의 채팅 GUID (<code>self_chat_guid</code>)
                          ${serverImessageConfig.self_chat_guid_configured && html`
                            <span className="kp-pill" data-tone="info" style=${{ marginLeft: 'var(--sp-2)' }}>설정됨</span>
                          `}
                        </label>
                        <input
                          id="imessage-self-chat-guid-input"
                          type="text"
                          className="ap-input mono"
                          aria-label="나와의 채팅 GUID"
                          data-testid="imessage-self-chat-guid-input"
                          placeholder=${serverImessageConfig.self_chat_guid_configured
                            ? '변경할 때만 새 값 입력 (현재 값은 보안상 마스킹됨)'
                            : '비워 두면 자동 탐지'}
                          value=${imessageSelfChatGuid}
                          disabled=${imessageSaving || clearImessageSelfChatGuid}
                          onChange=${(e: SyntheticEvent) =>
                            setImessageSelfChatGuid((e.currentTarget as HTMLInputElement).value)
                          }
                        />
                        ${serverImessageConfig.self_chat_guid_configured && html`
                          <label className="conn-muted" style=${{ display: 'inline-flex', alignItems: 'center', gap: 'var(--sp-2)', marginTop: 'var(--sp-1)' }}>
                            <input
                              type="checkbox"
                              data-testid="imessage-self-chat-guid-clear"
                              checked=${clearImessageSelfChatGuid}
                              disabled=${imessageSaving}
                              onChange=${(e: SyntheticEvent) => {
                                const checked = (e.currentTarget as HTMLInputElement).checked
                                setClearImessageSelfChatGuid(checked)
                                if (checked) setImessageSelfChatGuid('')
                              }}
                            />
                            <span>저장된 <code>runtime.toml</code> <code>self_chat_guid</code> 비우기</span>
                          </label>
                        `}
                      </div>
                      <div className="conn-field">
                        <label htmlFor="imessage-cursor-path-input">읽은 위치 커서 경로 (<code>cursor_path</code>)</label>
                        <input
                          id="imessage-cursor-path-input"
                          type="text"
                          className="ap-input mono"
                          aria-label="읽은 위치 커서 경로"
                          data-testid="imessage-cursor-path-input"
                          placeholder="비워 두면 기본 커서 파일 사용"
                          value=${imessageCursorPath}
                          disabled=${imessageSaving}
                          onChange=${(e: SyntheticEvent) =>
                            setImessageCursorPath((e.currentTarget as HTMLInputElement).value)
                          }
                        />
                      </div>
                    </div>
                  </details>

                  <div className="conn-form-foot">
                    <button
                      type="submit"
                      className="btn-primary btn-sm"
                      data-testid="imessage-config-submit"
                      disabled=${imessageSaving}
                    >
                      ${imessageSaving ? '저장 중…' : '저장'}
                    </button>
                  </div>
                </form>
              `
            : html`
                <div className="conn-kv-grid" data-testid="imessage-config-readonly">
                  <div className="conn-kv-item">
                    <span className="conn-muted">답장 방식 (reply_mode)</span>
                    <strong>${replyModeLabelKo(serverImessageConfig.reply_mode)}</strong>
                  </div>
                  <div className="conn-kv-item">
                    <span className="conn-muted">새 메시지 확인 주기</span>
                    <strong className="mono">
                      ${serverImessageConfig.poll_interval_sec === null ? '설정값 오류' : `${serverImessageConfig.poll_interval_sec}초`}
                    </strong>
                  </div>
                  ${serverImessageConfig.chat_db_path !== '' && html`
                    <div className="conn-kv-item">
                      <span className="conn-muted">chat_db_path</span>
                      <strong className="mono">${serverImessageConfig.chat_db_path}</strong>
                    </div>
                  `}
                  ${serverImessageConfig.self_chat_guid_configured && html`
                    <div className="conn-kv-item" data-testid="imessage-readonly-selfchat">
                      <span className="conn-muted">self_chat_guid</span>
                      <span className="kp-pill" data-tone="info" data-testid="imessage-readonly-selfchat-pill">설정됨</span>
                    </div>
                  `}
                  ${serverImessageConfig.cursor_path !== '' && html`
                    <div className="conn-kv-item">
                      <span className="conn-muted">cursor_path</span>
                      <strong className="mono">${serverImessageConfig.cursor_path}</strong>
                    </div>
                  `}
                </div>
              `}
        </div>
      `}

      <!-- Bindings Step: Bound Chats & Keeper Management -->
      <div className="conn-block" data-testid="simple-step-bindings">
        <div className="conn-block-title">
          <h3>연결된 대화방 · Keeper 관리</h3>
          <div
            className="ap-seg"
            role="radiogroup"
            aria-label=${`${row.display_name} 연결 보기`}
            onKeyDown=${(event: ReactKeyboardEvent) => focusNavigationControl(event, '[role="radio"]', 'horizontal')}
          >
            <button
              type="button"
              role="radio"
              className="ap-seg-btn"
              data-testid="simple-subtab-bindings"
              aria-checked=${subTab === 'bindings'}
              tabIndex=${subTab === 'bindings' ? 0 : -1}
              onClick=${() => setSubTab('bindings')}
            >
              ${row.bindings?.kind === 'unreadable'
                ? '연결 목록 (확인 필요)'
                : `연결 목록 (${bindingRows.length})`}
            </button>
            <button
              type="button"
              role="radio"
              className="ap-seg-btn"
              data-testid="simple-subtab-audit"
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
            <div role="alert" className="ap-error" data-testid="simple-mutation-error">
              ${mutationError}
            </div>
          `}

          ${row.bindings?.kind === 'unreadable' && html`
            <div role="alert" className="ap-error" data-testid="simple-store-error">
              바인딩 저장소를 읽지 못했습니다: ${row.bindings.error}
            </div>
          `}

          ${row.bindings?.kind === 'read' && bindingRows.length === 0 && html`
            <div className="conn-muted" data-testid="simple-bindings-empty">
              아직 연결된 대화방이 없습니다.
            </div>
          `}

          ${bindingRows.length > 0 && html`
            <div className="conn-row-list" data-testid="simple-bindings-list">
              ${bindingRows.map((binding) => {
                const rowKey = `${binding.channel_id}:${binding.keeper_name}`
                const isUnbinding = unbindingKey === rowKey
                return html`
                  <div key=${rowKey} className="conn-row" data-testid="simple-binding-row">
                    <div className="conn-row-main">
                      <div className="conn-row-head">
                        <strong className="mono">${binding.channel_id}</strong>
                        <span>→ <strong>${binding.keeper_name}</strong></span>
                      </div>
                    </div>
                    ${canAdmin && html`
                      <div className="conn-row-actions">
                        <button
                          type="button"
                          className="btn-danger btn-sm"
                          data-testid="simple-unbind-btn"
                          aria-label=${`대화방 ${binding.channel_id} (${binding.keeper_name}) 연결 해제`}
                          disabled=${busy}
                          onClick=${() => void handleUnbind(binding)}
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

          ${canAdmin && html`
            <form
              className="conn-form"
              data-testid="simple-bind-form"
              onSubmit=${(ev: SyntheticEvent) => void handleBindSubmit(ev)}
            >
              <strong style=${{ fontSize: 'var(--fs-12)' }}>+ 대화방 연결 추가</strong>
              <div className="conn-form-grid">
                <div className="conn-field">
                  <label htmlFor="simple-channel-id-input">대화방(채팅) ID</label>
                  <input
                    id="simple-channel-id-input"
                    type="text"
                    className="ap-input mono"
                    aria-label="대화방 ID"
                    data-testid="simple-channel-id-input"
                    spellCheck=${false}
                    autoCapitalize="off"
                    placeholder=${channelPlaceholderOf(kind)}
                    value=${channelId}
                    disabled=${busy}
                    onChange=${(e: SyntheticEvent) =>
                      setChannelId((e.currentTarget as HTMLInputElement).value)
                    }
                  />
                  ${extractedIMessageId !== null && html`
                    <div role="alert" className="ap-error sev-warn" data-testid="imessage-guid-warning">
                      <span>
                        <code>chat_guid</code> 접두사(<code>iMessage;-;</code> 등)가 포함되면 수신 메시지가 매칭되지 않습니다.
                        <code>chat_identifier</code>(<code className="mono">${extractedIMessageId}</code>)만 입력하세요.
                      </span>
                      <button
                        type="button"
                        className="btn-ghost btn-sm"
                        data-testid="imessage-extract-identifier-btn"
                        disabled=${busy}
                        onClick=${() => setChannelId(extractedIMessageId)}
                      >
                        ${extractedIMessageId}만 추출
                      </button>
                    </div>
                  `}
                </div>

                <div className="conn-field">
                  <div className="wka-h">
                    <label htmlFor="simple-keeper-field">담당 Keeper</label>
                    ${availableKeepers.length > 0 && html`
                      <button
                        type="button"
                        className="btn-ghost btn-sm"
                        data-testid="simple-keeper-custom-toggle"
                        disabled=${busy}
                        onClick=${() => {
                          setCustomKeeper((prev) => {
                            const next = !prev
                            if (!next && !availableKeepers.includes(keeperName)) {
                              setKeeperName('')
                            }
                            return next
                          })
                        }}
                      >
                        ${customKeeper ? '목록에서 선택' : '직접 입력'}
                      </button>
                    `}
                  </div>
                  ${availableKeepers.length > 0 && !customKeeper
                    ? html`
                        <select
                          id="simple-keeper-field"
                          className="ap-select"
                          aria-label="담당 Keeper"
                          data-testid="simple-keeper-select"
                          value=${availableKeepers.includes(keeperName) ? keeperName : ''}
                          disabled=${busy}
                          onChange=${(e: SyntheticEvent) =>
                            setKeeperName((e.currentTarget as HTMLSelectElement).value)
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
                          id="simple-keeper-field"
                          type="text"
                          className="ap-input"
                          aria-label="담당 Keeper"
                          data-testid="simple-keeper-input"
                          placeholder="Keeper 이름 입력"
                          value=${keeperName}
                          disabled=${busy}
                          onChange=${(e: SyntheticEvent) =>
                            setKeeperName((e.currentTarget as HTMLInputElement).value)
                          }
                        />
                      `}
                </div>
              </div>

              <div className="conn-form-foot">
                <button
                  type="submit"
                  className="btn-primary btn-sm"
                  data-testid="simple-bind-submit"
                  disabled=${!canSubmit}
                >
                  ${submitting ? '연결 추가 중…' : '대화방 연결'}
                </button>
              </div>
            </form>
          `}
        `}

        ${subTab === 'audit' && renderAuditList(audit)}
      </div>
    </div>
  `
}
