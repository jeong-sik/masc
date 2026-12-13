// Reusable Step 2 trigger policy editor paired side-by-side with live Slack/Discord previews.
// Writes `<connector>.trigger_policy` via setRuntimeParam (immediate hot-apply + .masc/runtime_params.json persistence).

import { useEffect, useId, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import { setRuntimeParam } from '../../api/dashboard-runtime'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { pushShellToast } from '../../shell/shell-state'
import { DiscordPolicyPreview, SlackPolicyPreview } from './connector-previews'
import {
  formatTriggerPolicy,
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
  userIdLabel: '관리자 Slack ID',
  userIdPlaceholder: 'U0123ABCDEF',
  userIdHelp: 'Slack 프로필 → ⋮ → 멤버 ID 복사',
  missingUserIdError: '관리자 Slack ID를 입력하세요. (예: U0123ABCDEF)',
  options: [
    {
      mode: 'mention_or_thread',
      title: '@멘션하거나 참여 중인 스레드 (추천)',
      description: '@봇을 부르거나, 이미 대화 중인 스레드에 답글이 달릴 때 응답합니다.',
    },
    {
      mode: 'mention_only',
      title: '@멘션했을 때만 응답',
      description: '스레드 안에서도 꼭 @봇이름을 불러야만 답장합니다.',
    },
    {
      mode: 'all',
      title: '연결된 채널의 모든 글에 응답',
      description: '멘션 없이 올라온 모든 메시지에 바로 답장합니다.',
    },
    {
      mode: 'user_only',
      title: '지정한 관리자 1명만 응답 (+ Slack 버튼 승인)',
      description: '지정한 1명의 메시지만 받고, 위험한 도구 전 Slack에 [승인] [거절] 버튼이 뜹니다.',
    },
  ],
}

const DISCORD_COPY: ConnectorPolicyCopy = {
  heading: '2. Discord 기본 응답 조건',
  liveHint: '왼쪽 옵션을 누르면 오른쪽 Discord 미리보기가 바로 바뀝니다.',
  radioGroupLabel: 'Discord 기본 응답 조건',
  displayName: 'Discord',
  userIdLabel: '관리자 Discord ID',
  userIdPlaceholder: '123456789012345678',
  userIdHelp: 'Discord 설정 → 고급 → 개발자 모드 → 프로필 우클릭 → 사용자 ID 복사',
  missingUserIdError: '관리자 Discord ID를 입력하세요. (예: 123456789012345678)',
  options: [
    {
      mode: 'mention_or_thread',
      title: '@멘션하거나 참여 중인 스레드 (추천)',
      description: '@봇을 부르거나, 이미 대화 중인 스레드에 답글이 달릴 때 응답합니다.',
    },
    {
      mode: 'mention_only',
      title: '@멘션했을 때만 응답',
      description: '스레드 안에서도 꼭 @봇이름을 불러야만 답장합니다.',
    },
    {
      mode: 'all',
      title: '연결된 채널의 모든 글에 응답',
      description: '멘션 없이 올라온 모든 메시지에 바로 답장합니다.',
    },
    {
      mode: 'user_only',
      title: '지정한 관리자 1명만 응답',
      description: '지정한 1명의 Discord 사용자 ID가 보낸 메시지에만 응답합니다.',
    },
  ],
}

export function ConnectorPolicyEditor({
  connector,
  currentPolicy,
  canAdmin,
  onSaved,
}: {
  readonly connector: 'slack' | 'discord'
  readonly currentPolicy: string
  readonly canAdmin: boolean
  readonly onSaved: () => void
}): ReactElement {
  const copy = connector === 'slack' ? SLACK_COPY : DISCORD_COPY
  const parsedCurrent = parseTriggerPolicy(currentPolicy)
  const knownCurrent = isKnownTriggerPolicy(currentPolicy)
  const trimmedCurrent = currentPolicy.trim()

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
  const savingRef = useRef(false)
  const saveSeqRef = useRef(0)
  // Tracks whether the admin has made an unsubmitted edit since the last server sync/save.
  // Kept independent of render-time `isDirty` so incoming SSE updates to `currentPolicy`
  // can synchronize a clean editor instead of flipping `isDirty` before the effect runs.
  const hasLocalEditRef = useRef(false)

  const formattedDraft = formatTriggerPolicy(mode, userId)
  const isDirty = formattedDraft === null
    ? true
    : !knownCurrent || formattedDraft !== trimmedCurrent

  const lastSyncedRef = useRef<{
    readonly connector: 'slack' | 'discord'
    readonly policy: string
    readonly epoch: number
    readonly canAdmin: boolean
  }>({ connector, policy: currentPolicy, epoch, canAdmin })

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
    const policyChanged = prev.policy !== currentPolicy
    const lostAdmin = prev.canAdmin && !canAdmin
    lastSyncedRef.current = { connector, policy: currentPolicy, epoch, canAdmin }
    if (!epochChanged && !connectorChanged && !policyChanged && !lostAdmin) return

    if (epochChanged || connectorChanged || lostAdmin) {
      saveSeqRef.current += 1
      savingRef.current = false
      hasLocalEditRef.current = false
      const next = parseTriggerPolicy(currentPolicy)
      setMode(next.mode)
      setUserId(next.userId)
      setError(null)
      setSaving(false)
      return
    }

    // Sync clean editors to background SSE updates while preserving unsaved local admin edits.
    if (policyChanged && !hasLocalEditRef.current) {
      const next = parseTriggerPolicy(currentPolicy)
      setMode(next.mode)
      setUserId(next.userId)
      setError(null)
    }
  }, [connector, currentPolicy, epoch, canAdmin])

  const handleSave = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!canAdmin || saving || savingRef.current) return

    const wireValue = formatTriggerPolicy(mode, userId)
    if (wireValue === null) {
      setError(copy.missingUserIdError)
      return
    }

    const startEpoch = currentSessionEpoch()
    const startConnector = connector
    const reqSeq = ++saveSeqRef.current
    savingRef.current = true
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
      hasLocalEditRef.current = false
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
        savingRef.current = false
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

      ${trimmedCurrent !== '' && !knownCurrent && html`
        <div role="status" className="conn-muted" data-testid="connector-policy-unknown-notice">
          현재 서버에 기본 목록 외 정책(<code className="mono">${trimmedCurrent}</code>)이 설정되어 있습니다.
        </div>
      `}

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
                  const nextFormatted = formatTriggerPolicy(opt.mode, userId)
                  hasLocalEditRef.current =
                    nextFormatted === null || !knownCurrent || nextFormatted !== trimmedCurrent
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
                placeholder=${copy.userIdPlaceholder}
                value=${userId}
                disabled=${!canAdmin || saving}
                onChange=${(ev: SyntheticEvent) => {
                  const nextUserId = (ev.currentTarget as HTMLInputElement).value
                  const nextFormatted = formatTriggerPolicy(mode, nextUserId)
                  hasLocalEditRef.current =
                    nextFormatted === null || !knownCurrent || nextFormatted !== trimmedCurrent
                  setUserId(nextUserId)
                  setError(null)
                }}
              />
              <span className="conn-muted">${copy.userIdHelp}</span>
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
            disabled=${saving || !isDirty}
          >
            ${saving ? '저장 중…' : '저장 · 즉시 적용'}
          </button>
        `}
      </div>
    </form>
  `
}
