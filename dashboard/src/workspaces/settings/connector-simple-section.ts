import {
  useEffect,
  useMemo,
  useRef,
  useState,
  type KeyboardEvent as ReactKeyboardEvent,
  type ReactElement,
  type SyntheticEvent,
} from 'react'
import type { GateConnectorBinding, GateConnectorRow } from '../../api/schemas/gate-connectors'
import { copyToClipboard } from '../../components/common/copyable-code'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
import { focusNavigationControl } from '../../lib/keyboard'
import { pushShellToast } from '../../shell/shell-state'
import {
  bindRequestBody,
  canSubmitBind,
  unbindRequestBody,
  type BindForm,
} from '../runtime/connector-bindings'
import { formatIsoTime } from '../runtime/types'
import {
  useConnectorAudit,
  type ConnectorAuditEntry,
  type ConnectorSectionProps,
} from './connectors-shared'

type SimpleConnectorKind = 'telegram' | 'imessage' | 'generic'
type SimpleSubTab = 'bindings' | 'audit'
type PillTone = 'ok' | 'warn' | 'bad' | 'info'

interface StatusBadge {
  readonly label: string
  readonly tone?: PillTone
}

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
// values without contending with Messages.app's live WAL locks on macOS Sequoia/Tahoe.
export const IMESSAGE_CHAT_LOOKUP_CMD =
  'sqlite3 -readonly "file:$HOME/Library/Messages/chat.db?mode=ro&immutable=1" "SELECT chat_identifier, display_name FROM chat ORDER BY ROWID DESC LIMIT 20;"'

// Detects when an admin pastes a full Messages.app `chat_guid` (e.g. `iMessage;-;+821012345678`
// or `any;+;chat42`) instead of the backend's exact-match `chat_identifier` (`+821012345678` / `chat42`).
export function extractIMessageChatIdentifier(raw: string): string | null {
  const match = /^(?:iMessage|SMS|any);[+-];(.+)$/i.exec(raw.trim())
  const extracted = match?.[1]?.trim() ?? ''
  return extracted.length > 0 ? extracted : null
}

function simpleStatusBadgeOf(row: GateConnectorRow, kind: SimpleConnectorKind): StatusBadge {
  switch (row.status) {
    case 'connected':
      return { label: '연결됨', tone: 'ok' }
    case 'stale':
      return { label: '응답 지연', tone: 'warn' }
    case 'disconnected':
      return { label: '끊김', tone: 'warn' }
    case 'offline': {
      // Backend `Connected_unavailable`: transport/poll is open (`connected: true`) while
      // availability checks fail (e.g. iMessage missing `self_chat_guid` or unreadable store).
      if (row.connected) {
        return { label: '응답 불가 · 확인 필요', tone: 'warn' }
      }
      const trimmedError = row.error.trim()
      const hasError = !row.binding_store_read_ok || trimmedError !== ''
      const isMissingTelegramToken =
        row.binding_store_read_ok
        && (trimmedError === '' || /TELEGRAM_BOT_TOKEN.*not configured/i.test(trimmedError))
      switch (kind) {
        case 'telegram':
          return isMissingTelegramToken
            ? { label: '봇 토큰 미설정', tone: 'warn' }
            : { label: '설정·저장소 확인 필요', tone: 'warn' }
        case 'imessage':
          return hasError
            ? { label: '권한·설정 확인 필요', tone: 'warn' }
            : { label: '꺼짐 (macOS 전용)' }
        case 'generic':
          return hasError ? { label: '확인 필요', tone: 'warn' } : { label: '꺼짐' }
      }
    }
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

function auditActionLabelKo(action: string): string {
  switch (action) {
    case 'bind':
      return '연결'
    case 'unbind':
      return '연결 해제'
    default:
      return action
  }
}

function renderSetupGuide(
  kind: SimpleConnectorKind,
  displayName: string,
  onCopyIMessageLookup: () => void,
  lookupCopyState: 'idle' | 'copied' | 'failed',
): ReactElement {
  switch (kind) {
    case 'telegram':
      return html`
        <p className="conn-desc">
          Telegram의 <code>@BotFather</code>에서 받은 토큰을 <code>TELEGRAM_BOT_TOKEN</code>에 설정하면 1:1·그룹 대화방을 Keeper와 연결할 수 있어요.
        </p>
        <details className="ap-disclosure" data-testid="simple-setup-guide">
          <summary className="ap-disclosure-trigger">
            <span>처음 연결하시나요? Telegram 봇 3단계 설정 가이드</span>
            <span className="conn-muted" aria-hidden="true">펼치기 ▾</span>
          </summary>
          <div className="ap-disclosure-body">
            <ol className="conn-step-list">
              <li>
                Telegram에서 <code>@BotFather</code>를 열고 <code>/newbot</code> 명령으로 봇을 만들어 Bot Token을 발급받으세요.
                (그룹방 모든 메시지를 받으려면 <code>/setprivacy → Disable</code> 설정 필요)
              </li>
              <li>
                MASC 서버 환경 변수(또는 <code>runtime.toml</code>)에 <code>TELEGRAM_BOT_TOKEN</code>을 설정한 뒤 서버를 재시작하세요.
              </li>
              <li>
                봇과 1:1 대화를 시작하거나 그룹방에 초대한 뒤, 아래 <strong>2. 연결된 대화방 · Keeper 관리</strong>에서 숫자 채팅 ID(그룹은 음수, 예: <code>-100...</code>)와 Keeper를 연결하세요.
              </li>
            </ol>
          </div>
        </details>
      `
    case 'imessage':
      return html`
        <p className="conn-desc">
          macOS 전용 로컬 게이트웨이입니다. 별도 토큰 없이 <strong>전체 디스크 접근 권한</strong>과 <strong>메시지 앱 자동화 권한</strong>만으로 동작하며, 바인딩되지 않은 개인 대화는 로그에 남기지 않고 무시합니다.
        </p>
        <details className="ap-disclosure" data-testid="simple-setup-guide">
          <summary className="ap-disclosure-trigger">
            <span>macOS iMessage 연결·안전 응답 가이드 (Sequoia / Tahoe)</span>
            <span className="conn-muted" aria-hidden="true">펼치기 ▾</span>
          </summary>
          <div className="ap-disclosure-body">
            <ol className="conn-step-list">
              <li>
                macOS <strong>시스템 설정 → 개인정보 보호 및 보안 → 전체 디스크 접근 권한</strong>에서 MASC 서버를 실행하는 <strong>터미널/런처 앱</strong>을 허용하세요. (Sequoia/Tahoe에서 권한이 반영되지 않으면 토글을 껐다 켜세요.)
              </li>
              <li>
                답장 전송을 위해 <strong>개인정보 보호 및 보안 → 자동화</strong>에서 <strong>메시지(Messages.app)</strong> 제어를 허용하고, 이 Mac의 메시지 앱을 Apple 계정에 로그인된 상태로 유지하세요.
              </li>
              <li>
                <strong>안전 기본값(<code>self-chat</code>):</strong> 실수로 타인이나 그룹방에 답장하지 않도록 기본값은 <strong>나와의 채팅</strong>에만 응답합니다. 원래 대화방에 직접 답장하려면 서버 환경 변수에 <code>MASC_IMESSAGE_REPLY_MODE=source-chat</code>을 설정하세요.
              </li>
              <li>
                아래 <strong>대화방(채팅) ID</strong>에는 <code>iMessage;-;</code> 접두사 없는 <strong><code>chat_identifier</code></strong>(예: <code>+821012345678</code>, Apple ID 이메일, 그룹은 <code>chat42</code>)를 입력하세요.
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
          ${displayName} 대화방을 Keeper와 연결해 채팅방에서 바로 대화할 수 있어요.
        </p>
        <details className="ap-disclosure" data-testid="simple-setup-guide">
          <summary className="ap-disclosure-trigger">
            <span>${displayName} 연결 안내</span>
            <span className="conn-muted" aria-hidden="true">펼치기 ▾</span>
          </summary>
          <div className="ap-disclosure-body">
            <ol className="conn-step-list">
              <li>
                서버에서 ${displayName} 커넥터 설정을 완료해 상태가 <strong>연결됨</strong>으로 바뀌는지 확인하세요.
              </li>
              <li>
                아래 <strong>2. 연결된 대화방 · Keeper 관리</strong>에서 대화방 ID와 담당 Keeper를 연결하세요.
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

  const [subTab, setSubTab] = useState<SimpleSubTab>('bindings')
  const [lookupCopyState, setLookupCopyState] = useState<'idle' | 'copied' | 'failed'>('idle')
  const [channelId, setChannelId] = useState('')
  const [keeperName, setKeeperName] = useState(preselectedKeeper?.trim() ?? '')
  const [customKeeper, setCustomKeeper] = useState(false)
  const [submitting, setSubmitting] = useState(false)
  const [unbindingKey, setUnbindingKey] = useState<string | null>(null)
  const [mutationError, setMutationError] = useState<string | null>(null)

  const lastConnectorIdRef = useRef(row.connector_id)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      mutationSeqRef.current += 1
      inFlightRef.current = false
      if (copyTimerRef.current !== null) {
        clearTimeout(copyTimerRef.current)
        copyTimerRef.current = null
      }
    }
  }, [])

  // Reset form/busy state cleanly when switching between simple connectors (e.g. Telegram <-> iMessage).
  useEffect(() => {
    if (lastConnectorIdRef.current === row.connector_id) return
    lastConnectorIdRef.current = row.connector_id
    mutationSeqRef.current += 1
    inFlightRef.current = false
    setSubTab('bindings')
    setChannelId('')
    setSubmitting(false)
    setUnbindingKey(null)
    setMutationError(null)
    setKeeperName(preselectedKeeper?.trim() ?? '')
    setCustomKeeper(false)
  }, [row.connector_id, preselectedKeeper])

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
      setChannelId('')
      setKeeperName(preselectedKeeper?.trim() ?? '')
      setCustomKeeper(false)
    }
  }, [canAdmin, epoch, preselectedKeeper])

  const audit = useConnectorAudit(row.connector_id, refreshNonce)
  const kind = simpleConnectorKindOf(row.connector_id)
  const statusBadge = simpleStatusBadgeOf(row, kind)
  const bindingRows: readonly GateConnectorBinding[] =
    row.bindings.kind === 'read' ? row.bindings.rows : []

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
    workspaceId: null,
    targetKind: 'channel',
    targetId: channelId,
    keeperName: effectiveKeeperName,
    trigger: '',
    triggerUserId: '',
    unmentioned: 'passive',
  }
  const busy = submitting || unbindingKey !== null
  const canSubmit = canAdmin && !busy && canSubmitBind(bindForm)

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
            <h3>1. ${row.display_name} 연결 상태</h3>
            <span className="kp-pill" data-tone=${statusBadge.tone} data-testid="simple-status-pill">
              ${statusBadge.label}
            </span>
            ${kind === 'imessage' && row.imessage && html`
              <span
                className="kp-pill"
                data-tone=${row.imessage.chat_db_readable ? 'ok' : 'warn'}
                data-testid="imessage-chatdb-pill"
              >
                ${row.imessage.chat_db_readable ? 'chat.db 읽기 가능' : '전체 디스크 접근 권한 필요'}
              </span>
              <span
                className="kp-pill"
                data-tone=${row.imessage.reply_mode === 'self-chat' ? 'info' : 'warn'}
                data-testid="imessage-reply-mode-pill"
              >
                ${row.imessage.reply_mode === 'self-chat'
                  ? '응답: 나와의 채팅 (self-chat)'
                  : '응답: 원래 대화방 직접 답장 (source-chat)'}
              </span>
              ${row.imessage.reply_mode === 'self-chat' && row.imessage.self_chat_guid.trim() === '' && html`
                <span className="kp-pill" data-tone="warn" data-testid="imessage-selfchat-missing-pill">
                  나와의 채팅 미감지
                </span>
              `}
            `}
          </div>
        </div>

        ${row.error.trim() !== '' && html`
          <div role="alert" className="ap-error" data-testid="simple-status-error">
            ${row.error}
          </div>
        `}

        ${renderSetupGuide(kind, row.display_name, handleCopyIMessageLookup, lookupCopyState)}
      </div>

      <!-- Step 2: Bound Chats & Keeper Management -->
      <div className="conn-block" data-testid="simple-step-bindings">
        <div className="conn-block-title">
          <h3>2. 연결된 대화방 · Keeper 관리</h3>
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
              ${row.bindings.kind === 'unreadable'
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

          ${row.bindings.kind === 'unreadable' && html`
            <div role="alert" className="ap-error" data-testid="simple-store-error">
              바인딩 저장소를 읽지 못했습니다: ${row.bindings.error}
            </div>
          `}

          ${row.bindings.kind === 'read' && bindingRows.length === 0 && html`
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

              <div style=${{ display: 'flex', justifyContent: 'flex-end' }}>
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
