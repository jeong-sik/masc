// Reusable Step 2 trigger policy editor paired side-by-side with live Slack/Discord previews.
// Writes `<connector>.trigger_policy` via setRuntimeParam (immediate hot-apply + .masc/runtime_params.json persistence).

import { useEffect, useId, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import { setRuntimeParam } from '../../api/dashboard-runtime'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { isDiscordSnowflake } from '../../lib/discord-wire'
import { html } from '../../lib/html'
import { pushShellToast } from '../../shell/shell-state'
import { DiscordPolicyPreview, SlackPolicyPreview } from './connector-previews'
import {
  formatTriggerPolicy,
  invalidStoredDiscordUser,
  isKnownTriggerPolicy,
  parseTriggerPolicy,
  type TriggerPolicyMode,
} from './connectors-shared'

interface PolicyOptionSpec {
  readonly mode: TriggerPolicyMode
  readonly title: string
  readonly description: string
}

interface ConnectorPolicyCopy {
  readonly heading: string
  readonly liveHint: string
  readonly radioGroupLabel: string
  readonly displayName: string
  readonly userIdLabel: string
  readonly userIdPlaceholder: string
  readonly userIdHelp: string
  readonly missingUserIdError: string
  readonly options: readonly PolicyOptionSpec[]
}

const SLACK_COPY: ConnectorPolicyCopy = {
  heading: '2. Slack에서 언제 답장할지 설정',
  liveHint: '왼쪽 옵션을 누르면 오른쪽 Slack 미리보기가 바로 바뀝니다.',
  radioGroupLabel: 'Slack 응답 조건',
  displayName: 'Slack',
  userIdLabel: '응답을 받을 Slack 멤버 ID',
  userIdPlaceholder: 'U0123ABCDEF',
  userIdHelp: 'Slack 프로필 → ⋮ → 멤버 ID 복사',
  missingUserIdError: 'Slack 프로필에서 복사한 멤버 ID를 입력하세요.',
  options: [
    {
      mode: 'mention_or_thread',
      title: '@멘션하거나 참여 중인 스레드 (추천)',
      description: '@봇을 부르거나, 이미 대화 중인 스레드에 답글이 달릴 때 응답합니다.',
    },
    {
      mode: 'mention_only',
      title: '@멘션했을 때만 응답',
      description: '채널과 스레드에서는 멘션이 필요합니다. 앱에 보낸 DM도 받습니다.',
    },
    {
      mode: 'all',
      title: '멘션 없이 응답',
      description: '앱이 참여한 채널에서도 주인과 등록된 손님의 메시지에 답합니다.',
    },
    {
      mode: 'user_only',
      title: '지정한 한 사람에게만 응답',
      description: '지정한 멤버가 쓴 글만 받습니다. 다른 사람이 멘션해도 답하지 않습니다.',
    },
  ],
}

const DISCORD_COPY: ConnectorPolicyCopy = {
  heading: '2. Discord 기본 응답 조건',
  liveHint: '왼쪽 옵션을 누르면 오른쪽 Discord 미리보기가 바로 바뀝니다.',
  radioGroupLabel: 'Discord 기본 응답 조건',
  displayName: 'Discord',
  userIdLabel: '응답을 받을 Discord 사용자 ID',
  userIdPlaceholder: '123456789012345678',
  userIdHelp: 'Discord 설정 → 고급 → 개발자 모드 → 프로필 우클릭 → 사용자 ID 복사',
  missingUserIdError: 'Discord에서 복사한 사용자 숫자 ID를 입력하세요.',
  options: [
    {
      mode: 'mention_or_thread',
      title: '@멘션 또는 스레드',
      description: '멘션하거나 봇의 글에 알림을 보내는 답글, 스레드 안의 글에 응답합니다.',
    },
    {
      mode: 'mention_only',
      title: '@멘션 또는 알림이 가는 답글',
      description: '스레드에서도 멘션 또는 봇의 글에 알림을 보내는 답글이 필요합니다.',
    },
    {
      mode: 'all',
      title: '연결된 채널의 모든 글에 응답',
      description: '연결된 채널에서 사람이 쓴 글에 멘션 없이 답합니다.',
    },
    {
      mode: 'user_only',
      title: '지정한 사용자의 글에 바로 응답',
      description: '이 ID로 보낸 글이면 멘션 없이도 응답합니다. 다른 사용자의 멘션은 조건에 맞지 않습니다.',
    },
  ],
}

export function ConnectorPolicyEditor({
  connector,
  currentPolicy,
  refreshNonce = 0,
  canAdmin,
  onSaved,
}: {
  readonly connector: 'slack' | 'discord'
  readonly currentPolicy: string
  readonly refreshNonce?: number
  readonly canAdmin: boolean
  readonly onSaved: () => void
}): ReactElement {
  const copy = connector === 'slack' ? SLACK_COPY : DISCORD_COPY
  // Compare edits with the last read or successful save, before accepting a new server value.
  const [syncedPolicy, setSyncedPolicy] = useState(currentPolicy)
  const parsedCurrent = parseTriggerPolicy(syncedPolicy)
  const knownCurrent = isKnownTriggerPolicy(syncedPolicy)
  const invalidStoredUser = connector === 'discord' && invalidStoredDiscordUser(syncedPolicy)

  const [mode, setMode] = useState<TriggerPolicyMode>(parsedCurrent.mode)
  const [userId, setUserId] = useState<string>(parsedCurrent.userId)
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState<string | null>(null)

  const idPrefix = useId()
  const radioName = `${idPrefix}-${connector}-policy`
  const userIdInputId = `${idPrefix}-${connector}-operator-id`

  // Read signal in render so htm's managed signal scope re-renders on epoch transition.
  const epoch = sessionEpoch.value
  const mountedRef = useRef(true)
  const activeConnectorRef = useRef(connector)
  activeConnectorRef.current = connector
  const pendingSaveRef = useRef<{ value: string; observed: boolean } | null>(null)
  const saveSeqRef = useRef(0)

  const formattedDraft = formatTriggerPolicy(mode, userId)
  const invalidDiscordId = connector === 'discord' && mode === 'user_only' && !isDiscordSnowflake(userId.trim())
  // A normalized draft can correct a malformed stored ID in one save.
  const isDirty = formattedDraft !== syncedPolicy
  const hasLocalEdits = formattedDraft !== formatTriggerPolicy(parsedCurrent.mode, parsedCurrent.userId)

  const lastSyncedRef = useRef<{
    readonly connector: 'slack' | 'discord'
    readonly policy: string
    readonly refreshNonce: number
    readonly epoch: number
    readonly canAdmin: boolean
  }>({ connector, policy: currentPolicy, refreshNonce, epoch, canAdmin })

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
    }
  }, [])

  useEffect(() => {
    const prev = lastSyncedRef.current
    const epochChanged = prev.epoch !== epoch
    const connectorChanged = prev.connector !== connector
    const receivedPolicy = prev.policy !== currentPolicy || prev.refreshNonce !== refreshNonce
    const lostAdmin = prev.canAdmin && !canAdmin
    lastSyncedRef.current = { connector, policy: currentPolicy, refreshNonce, epoch, canAdmin }
    if (!epochChanged && !connectorChanged && !receivedPolicy && !lostAdmin) return

    setSyncedPolicy(currentPolicy)
    if (epochChanged || connectorChanged || lostAdmin) {
      saveSeqRef.current += 1
      pendingSaveRef.current = null
      setSaving(false)
    } else {
      const pending = pendingSaveRef.current
      if (pending && currentPolicy === pending.value) pending.observed = true
      if (hasLocalEdits) return
    }

    const next = parseTriggerPolicy(currentPolicy)
    setMode(next.mode)
    setUserId(next.userId)
    setError(null)
  }, [connector, currentPolicy, refreshNonce, epoch, canAdmin, hasLocalEdits])

  const handleSave = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!canAdmin || saving || pendingSaveRef.current || invalidDiscordId) return

    const wireValue = formatTriggerPolicy(mode, userId)
    if (wireValue === null) {
      setError(copy.missingUserIdError)
      return
    }

    const startEpoch = currentSessionEpoch()
    const startConnector = connector
    const reqSeq = ++saveSeqRef.current
    const pending = { value: wireValue, observed: false }
    pendingSaveRef.current = pending
    setSaving(true)
    setError(null)
    try {
      await setRuntimeParam(`${startConnector}.trigger_policy`, wireValue)
      if (!isEpochCurrent(startEpoch)) return
      // Notify parent to invalidate shared caches / reload even if the user switched connectors
      // or closed the panel while the save was in flight.
      onSaved()
      if (
        !mountedRef.current
        || activeConnectorRef.current !== startConnector
        || saveSeqRef.current !== reqSeq
      ) {
        return
      }
      // The stream may have already confirmed this write and moved on.
      if (!pending.observed) setSyncedPolicy(wireValue)
      pushShellToast(`${copy.displayName} 응답 설정을 저장하고 즉시 적용했습니다.`, 'success')
    } catch (cause) {
      if (
        !mountedRef.current
        || !isEpochCurrent(startEpoch)
        || activeConnectorRef.current !== startConnector
        || saveSeqRef.current !== reqSeq
      ) {
        return
      }
      const detail = cause instanceof Error ? cause.message : String(cause)
      setError(`${copy.displayName} 응답 설정 저장 실패: ${detail}`)
    } finally {
      if (
        mountedRef.current
        && isEpochCurrent(startEpoch)
        && activeConnectorRef.current === startConnector
        && saveSeqRef.current === reqSeq
      ) {
        pendingSaveRef.current = null
        setSaving(false)
      }
    }
  }

  return html`
    <form
      className="conn-block"
      data-testid=${`connector-policy-editor-${connector}`}
      onSubmit=${(ev: SyntheticEvent) => void handleSave(ev)}
    >
      <div className="conn-block-title">
        <h3>${copy.heading}</h3>
        <span className="conn-muted">${copy.liveHint}</span>
      </div>

      ${invalidStoredUser && html`
        <div role="alert" className="ap-error" data-testid="connector-policy-invalid-stored-user">
          저장된 Discord 사용자 ID가 올바르지 않아 현재 응답 조건에 맞는 사용자가 없습니다.
          ${canAdmin && '아래 사용자 ID를 확인하고 저장하세요.'}
        </div>
      `}
      ${!invalidStoredUser && syncedPolicy !== '' && !knownCurrent && html`
        <div role="status" className="conn-muted" data-testid="connector-policy-unknown-notice">
          현재 서버에 기본 목록 외 정책(<code className="mono">${syncedPolicy}</code>)이 설정되어 있습니다.
        </div>
      `}

      <p className="conn-muted" data-testid="connector-policy-access">
        ${connector === 'slack'
          ? 'Keeper마다 Slack 앱 하나를 연결합니다. 주인과 초대 코드로 등록한 손님에게만 답합니다. 응답 조건을 바꿔도 손님의 도구 권한은 그대로입니다.'
          : '연결된 서버와 채널에서 바로 응답할 조건입니다. 연결별 조건이 우선하며, 별도 조건이 없는 연결된 DM에서는 사람이 쓴 글마다 응답합니다. 조건에 맞지 않는 글은 연결별로 맥락만 기억하거나, 필요하면 깨어나거나, 무시합니다. 관리 권한은 바뀌지 않습니다.'}
      </p>
      <div className="policy-split">
        <div className="policy-stack" role="radiogroup" aria-label=${copy.radioGroupLabel}>
          ${copy.options.map((opt) => html`
            <label key=${opt.mode} className="policy-opt">
              <input
                type="radio"
                name=${radioName}
                value=${opt.mode}
                checked=${mode === opt.mode}
                disabled=${!canAdmin || saving}
                data-testid=${`policy-radio-${opt.mode}`}
                onChange=${() => {
                  setMode(opt.mode)
                  setError(null)
                }}
              />
              <span>
                <strong>${opt.title}</strong>
                <small>${opt.description}</small>
              </span>
            </label>
          `)}

          ${mode === 'user_only' && html`
            <div className="user-only-box" data-testid="policy-user-only-box">
              <label htmlFor=${userIdInputId}><strong>${copy.userIdLabel}</strong></label>
              <input
                id=${userIdInputId}
                type="text"
                className="ap-input mono"
                data-testid="policy-operator-id-input"
                aria-invalid=${invalidDiscordId}
                placeholder=${copy.userIdPlaceholder}
                value=${userId}
                disabled=${!canAdmin || saving}
                onChange=${(ev: SyntheticEvent) => {
                  setUserId((ev.currentTarget as HTMLInputElement).value)
                  setError(null)
                }}
              />
              <span className="conn-muted">${copy.userIdHelp}</span>
              ${invalidDiscordId && userId.trim() !== '' && html`
                <small role="alert" className="ap-error">${copy.missingUserIdError}</small>
              `}
            </div>
          `}
        </div>

        ${connector === 'slack'
          ? html`<${SlackPolicyPreview} policyMode=${mode} operatorId=${userId} />`
          : html`<${DiscordPolicyPreview} policyMode=${mode} operatorId=${userId} />`}
      </div>

      ${error !== null && html`
        <div role="alert" className="ap-error" data-testid="connector-policy-error">${error}</div>
      `}

      <div className="wka-h">
        <span className="conn-muted">
          ${canAdmin
            ? '저장하면 지금 즉시 적용되며, 서버를 다시 시작해도 그대로 유지됩니다.'
            : '저장하면 지금 즉시 적용되며, 서버를 다시 시작해도 그대로 유지됩니다. (관리자만 변경 가능)'}
        </span>
        ${canAdmin && html`
          <button
            type="submit"
            className="btn-primary btn-sm"
            data-testid="connector-policy-save-btn"
            disabled=${saving || !isDirty || invalidDiscordId}
          >
            ${saving ? '저장 중…' : '저장 · 즉시 적용'}
          </button>
        `}
      </div>
    </form>
  `
}
