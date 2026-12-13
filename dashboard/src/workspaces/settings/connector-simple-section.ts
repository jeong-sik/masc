import { useEffect, useMemo, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import type { GateConnectorBinding, GateConnectorRow } from '../../api/schemas/gate-connectors'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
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

function simpleStatusBadgeOf(row: GateConnectorRow, kind: SimpleConnectorKind): StatusBadge {
  if (row.status === 'connected') {
    return { label: '연결됨', tone: 'ok' }
  }
  switch (row.status) {
    case 'stale':
      return { label: '응답 지연', tone: 'warn' }
    case 'disconnected':
      return { label: '끊김', tone: 'warn' }
    case 'offline':
      if (row.connected || row.bindings.kind === 'unreadable') {
        return { label: '확인 필요', tone: 'warn' }
      }
      switch (kind) {
        case 'telegram':
          return { label: '봇 토큰 미설정', tone: 'warn' }
        case 'imessage':
          return { label: '꺼짐 (macOS 전용)' }
        case 'generic':
          return { label: '꺼짐' }
      }
  }
}

function channelPlaceholderOf(kind: SimpleConnectorKind): string {
  switch (kind) {
    case 'telegram':
      return '예: -1001234567890 또는 사용자 채팅 ID'
    case 'imessage':
      return '예: +821012345678 또는 friend@example.com'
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

function renderSetupGuide(kind: SimpleConnectorKind, displayName: string): ReactElement {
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
              </li>
              <li>
                MASC 서버 환경 변수에 <code>TELEGRAM_BOT_TOKEN</code>을 설정한 뒤 서버를 재시작하세요.
              </li>
              <li>
                봇과 1:1 대화를 시작하거나 그룹방에 초대한 뒤, 아래 <strong>2. 연결된 대화방 · Keeper 관리</strong>에서 채팅방 ID와 Keeper를 연결하세요.
              </li>
            </ol>
          </div>
        </details>
      `
    case 'imessage':
      return html`
        <p className="conn-desc">
          macOS 전체 디스크 접근 권한을 허용하고 커넥터를 켜면 메시지 앱 대화를 Keeper와 연결할 수 있어요.
        </p>
        <details className="ap-disclosure" data-testid="simple-setup-guide">
          <summary className="ap-disclosure-trigger">
            <span>macOS iMessage 연결 준비 가이드</span>
            <span className="conn-muted" aria-hidden="true">펼치기 ▾</span>
          </summary>
          <div className="ap-disclosure-body">
            <ol className="conn-step-list">
              <li>
                macOS <strong>시스템 설정 → 개인정보 보호 및 보안 → 전체 디스크 접근 권한</strong>에서 MASC 서버 실행 파일(또는 터미널)을 허용하세요.
              </li>
              <li>
                이 Mac의 <strong>메시지</strong> 앱이 Apple 계정에 로그인된 상태를 유지하세요.
              </li>
              <li>
                커넥터가 켜지면 아래 <strong>2. 연결된 대화방 · Keeper 관리</strong>에서 <code>chat_identifier</code>(전화번호 <code>+821012345678</code>, 이메일, 또는 그룹 <code>chat42</code> — <code>iMessage;-;</code> 접두사 제외)와 담당 Keeper를 연결하세요. 기본 응답 모드는 <code>self-chat</code>입니다.
              </li>
            </ol>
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
              ${entry.previousKeeper && html`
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
  const lastEpochRef = useRef(epoch)
  const activeConnectorRef = useRef(row.connector_id)
  activeConnectorRef.current = row.connector_id
  const mutationGenRef = useRef(0)
  const inFlightRef = useRef(false)

  const [subTab, setSubTab] = useState<SimpleSubTab>('bindings')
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
      mutationGenRef.current += 1
      inFlightRef.current = false
    }
  }, [])

  // Reset form/busy state cleanly when switching between simple connectors (e.g. Telegram <-> iMessage).
  useEffect(() => {
    if (lastConnectorIdRef.current === row.connector_id) return
    lastConnectorIdRef.current = row.connector_id
    mutationGenRef.current += 1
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
    mutationGenRef.current += 1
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

  const effectiveKeeperName = availableKeepers.length > 0 && !customKeeper
    ? (availableKeepers.includes(keeperName) ? keeperName : '')
    : keeperName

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
    const submittedChannel = channelId.trim()
    const submittedKeeper = effectiveKeeperName.trim()
    const body = bindRequestBody(bindForm)
    const gen = ++mutationGenRef.current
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
        || mutationGenRef.current !== gen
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
        && mutationGenRef.current === gen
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
    const gen = ++mutationGenRef.current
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
        || mutationGenRef.current !== gen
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
        && mutationGenRef.current === gen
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
          </div>
        </div>

        ${row.error.trim() !== '' && html`
          <div role="alert" className="ap-error" data-testid="simple-status-error">
            ${row.error}
          </div>
        `}

        ${renderSetupGuide(kind, row.display_name)}
      </div>

      <!-- Step 2: Bound Chats & Keeper Management -->
      <div className="conn-block" data-testid="simple-step-bindings">
        <div className="conn-block-title">
          <h3>2. 연결된 대화방 · Keeper 관리</h3>
          <div className="ap-seg" role="radiogroup" aria-label=${`${row.display_name} 연결 보기`}>
            <button
              type="button"
              role="radio"
              className="ap-seg-btn"
              data-testid="simple-subtab-bindings"
              aria-checked=${subTab === 'bindings'}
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
