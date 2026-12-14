// Operator status of a connector with a gateway socket (Discord, Slack).

import { useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
import type {
  DirectoryState,
  GateConnectorGateway,
  GatewayState,
  SlackAppPhase,
  SlackAppRow,
  SlackAppsStatus,
} from '../../api/schemas/gate-connectors'
import { slackTokenCheckMessage } from './gate-slack-token-check'
import { formatIsoTime } from './types'

const GATEWAY_STATE_DISPLAY: Record<GatewayState, { readonly label: string; readonly color: string }> = {
  connected: { label: '연결됨', color: 'var(--ok-fg)' },
  disconnected: { label: '끊김', color: 'var(--warn-fg)' },
  awaiting_hello: { label: 'hello 대기', color: 'var(--warn-fg)' },
  identifying: { label: '인증 중', color: 'var(--warn-fg)' },
  resuming: { label: '세션 이어받는 중', color: 'var(--warn-fg)' },
  reconnect_pending: { label: '재연결 대기', color: 'var(--warn-fg)' },
  failed: { label: '실패', color: 'var(--err-fg)' },
}

const DIRECTORY_STATE_LABEL: Record<DirectoryState, string> = {
  not_started: '아직 안 읽음',
  refreshing: '읽는 중',
  complete: '모두 읽음',
  partial: '일부만 읽음',
}

const SLACK_APP_PHASE_DISPLAY: Record<SlackAppPhase, { readonly label: string; readonly color: string }> = {
  not_configured: { label: '미설정', color: 'var(--fg-3)' },
  verifying: { label: '확인 중', color: 'var(--warn-fg)' },
  open: { label: '열림', color: 'var(--ok-fg)' },
  closed: { label: '닫힘', color: 'var(--err-fg)' },
  rows_remain: { label: '공유 행 남음', color: 'var(--warn-fg)' },
  refused: { label: '거절됨', color: 'var(--err-fg)' },
}

const SLACK_AGENT_MANIFEST_JSON = JSON.stringify(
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

function slackAppPhaseView(app: SlackAppRow): { readonly label: string; readonly color: string } {
  if (app.phase === 'open') {
    return app.connected
      ? { label: '연결됨', color: 'var(--ok-fg)' }
      : { label: '열림 · 재연결 중', color: 'var(--warn-fg)' }
  }
  return SLACK_APP_PHASE_DISPLAY[app.phase]
}

type CopyState = 'idle' | 'copied' | 'failed'
type MutationFeedback = { readonly kind: 'ok' | 'err'; readonly text: string }

const COMPACT_INPUT_STYLE = {
  padding: 'var(--sp-0) var(--sp-1)',
  background: 'var(--input-bg)',
  border: '1px solid var(--input-border)',
  borderRadius: 'var(--radius-sm)',
  fontSize: 'var(--fs-11)',
}

function SlackAppsList({
  slackApps,
  canAdmin,
  keeperNames,
  onMutated,
}: {
  readonly slackApps: SlackAppsStatus
  readonly canAdmin: boolean
  readonly keeperNames: readonly string[]
  readonly onMutated?: () => void
}) {
  const [copyState, setCopyState] = useState<CopyState>('idle')
  const [keeperName, setKeeperName] = useState('')
  const [customKeeper, setCustomKeeper] = useState(false)
  const [appToken, setAppToken] = useState('')
  const [botToken, setBotToken] = useState('')
  const [unbindShared, setUnbindShared] = useState(false)
  const [submitting, setSubmitting] = useState(false)
  const [confirmDeleteKeeper, setConfirmDeleteKeeper] = useState<string | null>(null)
  const [deletingKeeper, setDeletingKeeper] = useState<string | null>(null)
  const [feedback, setFeedback] = useState<MutationFeedback | null>(null)

  const epoch = sessionEpoch.value
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const mountedRef = useRef(true)
  const lastEpochRef = useRef(epoch)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      if (timerRef.current !== null) {
        clearTimeout(timerRef.current)
        timerRef.current = null
      }
    }
  }, [])

  useEffect(() => {
    const epochChanged = lastEpochRef.current !== epoch
    lastEpochRef.current = epoch
    if (canAdmin && !epochChanged) return
    if (epochChanged) {
      setKeeperName('')
      setCustomKeeper(false)
    }
    setAppToken('')
    setBotToken('')
    setUnbindShared(false)
    setConfirmDeleteKeeper(null)
    setDeletingKeeper(null)
    setSubmitting(false)
    setFeedback(null)
  }, [canAdmin, epoch])

  const selectKeeperTarget = (nextKeeper: string, nextCustom?: boolean) => {
    if (nextKeeper !== keeperName) {
      setAppToken('')
      setBotToken('')
      setUnbindShared(false)
    }
    setKeeperName(nextKeeper)
    if (nextCustom !== undefined) {
      setCustomKeeper(nextCustom)
    }
  }

  const availableKeepers = useMemo(() => {
    const names = new Set<string>()
    for (const name of keeperNames) {
      const trimmed = name.trim()
      if (trimmed) names.add(trimmed)
    }
    for (const app of slackApps.apps) {
      if (app.kind === 'keeper' && app.keeper_name) {
        names.add(app.keeper_name)
      }
    }
    return [...names].sort((a, b) => a.localeCompare(b))
  }, [keeperNames, slackApps.apps])

  const copyManifest = () => {
    void copyToClipboard(SLACK_AGENT_MANIFEST_JSON).then((ok) => {
      if (!mountedRef.current) return
      if (timerRef.current !== null) clearTimeout(timerRef.current)
      setCopyState(ok ? 'copied' : 'failed')
      timerRef.current = setTimeout(() => {
        timerRef.current = null
        if (!mountedRef.current) return
        setCopyState('idle')
      }, 1800)
    })
  }

  const handleUpsert = async (ev: SyntheticEvent) => {
    ev.preventDefault()
    if (!canAdmin || submitting || deletingKeeper !== null) return
    const targetKeeper = keeperName.trim()
    const trimmedApp = appToken.trim()
    const trimmedBot = botToken.trim()
    if (!targetKeeper) {
      setFeedback({ kind: 'err', text: '대상 Keeper를 선택하거나 입력하세요.' })
      return
    }
    if (!trimmedApp.startsWith('xapp-')) {
      setFeedback({ kind: 'err', text: 'App-Level Token 은 xapp- 로 시작해야 합니다.' })
      return
    }
    if (!trimmedBot.startsWith('xoxb-')) {
      setFeedback({ kind: 'err', text: 'Bot Token 은 xoxb- 로 시작해야 합니다.' })
      return
    }
    const startEpoch = currentSessionEpoch()
    setSubmitting(true)
    setFeedback(null)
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
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      if (!res.ok) {
        setFeedback({
          kind: 'err',
          text: slackTokenCheckMessage(res.error.body) ?? `전용 앱 적용 실패: ${res.error.message}`,
        })
        return
      }
      setAppToken('')
      setBotToken('')
      setUnbindShared(false)
      setFeedback({
        kind: 'ok',
        text: `${targetKeeper} 전용 Slack 앱을 저장하고 즉시 핫리로드했습니다.`,
      })
      onMutated?.()
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch)) {
        setSubmitting(false)
      }
    }
  }

  const handleDelete = async (targetKeeper: string) => {
    if (!canAdmin || submitting || deletingKeeper !== null) return
    const startEpoch = currentSessionEpoch()
    setDeletingKeeper(targetKeeper)
    setFeedback(null)
    try {
      const res = await apiMutate<unknown>(
        'DELETE',
        '/api/v1/gate/connector/slack/apps',
        { keeper_name: targetKeeper },
      )
      if (!mountedRef.current || !isEpochCurrent(startEpoch)) return
      setConfirmDeleteKeeper(null)
      if (!res.ok) {
        setFeedback({ kind: 'err', text: `전용 앱 제거 실패: ${res.error.message}` })
        return
      }
      setFeedback({
        kind: 'ok',
        text: `${targetKeeper} 전용 Slack 앱을 제거하고 공유 라우팅으로 되돌렸습니다.`,
      })
      onMutated?.()
    } finally {
      if (mountedRef.current && isEpochCurrent(startEpoch)) {
        setDeletingKeeper(null)
      }
    }
  }

  const copyLabel = copyState === 'copied' ? '복사됨' : copyState === 'failed' ? '복사 실패' : 'Manifest 복사'
  const busy = submitting || deletingKeeper !== null
  const canSubmitUpsert = !busy && keeperName.trim() !== '' && appToken.trim() !== '' && botToken.trim() !== ''

  return html`
    <div data-testid="slack-apps-status" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', marginTop: 'var(--sp-1)', paddingTop: 'var(--sp-1)', borderTop: '1px solid var(--line-1)' }}>
      <div style=${{ fontWeight: 600, color: 'var(--fg-3)' }}>Slack 앱 목록</div>
      ${slackApps.folder_error && html`
        <div role="alert" style=${{ color: 'var(--err-fg)' }}>앱 폴더 읽기 실패: ${slackApps.folder_error}</div>
      `}
      ${slackApps.apps.map((app) => {
        const key = app.kind === 'shared' ? 'shared' : `keeper:${app.keeper_name ?? ''}`
        const title = app.kind === 'shared' ? '공유 앱 (env)' : `전용 앱 · ${app.keeper_name ?? '(unknown)'}`
        const view = slackAppPhaseView(app)
        const metaParts = [
          app.workspace_id ? `팀 ${app.workspace_id}` : null,
          app.bot_user_id ? `봇 ${app.bot_user_id}` : null,
        ].filter((part): part is string => part !== null)
        const remainingParts = [
          app.remaining_channels.length > 0 ? `채널 ${app.remaining_channels.join(', ')}` : null,
          app.remaining_direct_messages.length > 0 ? `DM ${app.remaining_direct_messages.join(', ')}` : null,
        ].filter((part): part is string => part !== null)
        const rowKeeper = app.kind === 'keeper' ? app.keeper_name : null
        const confirming = rowKeeper !== null && confirmDeleteKeeper === rowKeeper
        return html`
          <div key=${key} data-testid="slack-app-row" data-app-kind=${app.kind} data-app-phase=${app.phase} style=${{ display: 'flex', flexDirection: 'column', gap: '2px' }}>
            <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
              <span className="mono">${title}</span>
              <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
                <span style=${{ color: view.color }}>${view.label}</span>
                ${canAdmin && rowKeeper !== null && (confirming
                  ? html`
                      <span style=${{ color: 'var(--warn-fg)' }}>제거할까요?</span>
                      <button
                        type="button"
                        className="btn-ghost"
                        data-testid="slack-app-delete-confirm"
                        style=${{ padding: '0 var(--sp-1)', fontSize: 'var(--fs-11)', color: 'var(--err-fg)' }}
                        disabled=${busy}
                        onClick=${() => void handleDelete(rowKeeper)}
                      >
                        ${deletingKeeper === rowKeeper ? '제거 중…' : '제거 확인'}
                      </button>
                      <button
                        type="button"
                        className="btn-ghost"
                        data-testid="slack-app-delete-cancel"
                        style=${{ padding: '0 var(--sp-1)', fontSize: 'var(--fs-11)' }}
                        disabled=${busy}
                        onClick=${() => setConfirmDeleteKeeper(null)}
                      >
                        취소
                      </button>
                    `
                  : html`
                      <button
                        type="button"
                        className="btn-ghost"
                        data-testid="slack-app-rotate-btn"
                        aria-label=${`${rowKeeper} 토큰 교체`}
                        style=${{ padding: '0 var(--sp-1)', fontSize: 'var(--fs-11)' }}
                        disabled=${busy}
                        onClick=${() => {
                          selectKeeperTarget(rowKeeper, false)
                          setConfirmDeleteKeeper(null)
                          setFeedback(null)
                        }}
                      >
                        토큰 교체
                      </button>
                      <button
                        type="button"
                        className="btn-ghost"
                        data-testid="slack-app-delete-btn"
                        aria-label=${`${rowKeeper} 전용 앱 제거`}
                        style=${{ padding: '0 var(--sp-1)', fontSize: 'var(--fs-11)', color: 'var(--err-fg)' }}
                        disabled=${busy}
                        onClick=${() => {
                          setConfirmDeleteKeeper(rowKeeper)
                          setFeedback(null)
                        }}
                      >
                        제거
                      </button>
                    `)}
              </div>
            </div>
            ${metaParts.length > 0 && html`<div className="mono" style=${{ color: 'var(--fg-3)' }}>${metaParts.join(' · ')}</div>`}
            ${remainingParts.length > 0 && html`<div style=${{ color: 'var(--warn-fg)' }}>공유 바인딩 제거 필요: ${remainingParts.join(' / ')}</div>`}
            ${app.error && html`<div style=${{ color: app.phase === 'not_configured' ? 'var(--fg-3)' : 'var(--err-fg)' }}>${app.error}</div>`}
          </div>
        `
      })}
      ${slackApps.stray_files.length > 0 && html`
        <div style=${{ color: 'var(--warn-fg)' }}>Keeper 와 맞지 않는 파일: <span className="mono">${slackApps.stray_files.join(', ')}</span></div>
      `}
      ${feedback && html`
        <div
          role=${feedback.kind === 'err' ? 'alert' : 'status'}
          data-testid="slack-app-mutation-feedback"
          style=${{ color: feedback.kind === 'err' ? 'var(--err-fg)' : 'var(--ok-fg)' }}
        >
          ${feedback.text}
        </div>
      `}
      ${canAdmin && html`
        <form
          data-testid="slack-app-upsert-form"
          onSubmit=${(ev: SyntheticEvent) => void handleUpsert(ev)}
          style=${{
            display: 'flex',
            flexDirection: 'column',
            gap: 'var(--sp-1)',
            marginTop: 'var(--sp-1)',
            padding: 'var(--sp-1)',
            border: '1px solid var(--line-1)',
            borderRadius: 'var(--radius-sm)',
            background: 'var(--bg-1)',
          }}
        >
          <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-1)' }}>
            <strong style=${{ color: 'var(--fg-2)' }}>전용 앱 추가 / 토큰 교체</strong>
            ${availableKeepers.length > 0 && html`
              <button
                type="button"
                className="btn-ghost"
                disabled=${busy}
                style=${{ padding: '0 var(--sp-1)', fontSize: 'var(--fs-11)' }}
                onClick=${() => selectKeeperTarget('', !customKeeper)}
              >
                ${customKeeper ? '목록에서 선택' : '직접 입력'}
              </button>
            `}
          </div>
          ${availableKeepers.length > 0 && !customKeeper
            ? html`
                <select
                  className="ap-select"
                  aria-label="대상 Keeper"
                  data-testid="slack-app-keeper-select"
                  value=${availableKeepers.includes(keeperName) ? keeperName : ''}
                  disabled=${busy}
                  style=${COMPACT_INPUT_STYLE}
                  onChange=${(e: SyntheticEvent) =>
                    selectKeeperTarget((e.currentTarget as HTMLSelectElement).value)
                  }
                >
                  <option value="">Keeper 선택…</option>
                  ${availableKeepers.map((name) => html`<option key=${name} value=${name}>${name}</option>`)}
                </select>
              `
            : html`
                <input
                  type="text"
                  aria-label="대상 Keeper"
                  data-testid="slack-app-keeper-input"
                  placeholder="keeper_name"
                  value=${keeperName}
                  disabled=${busy}
                  style=${COMPACT_INPUT_STYLE}
                  onChange=${(e: SyntheticEvent) =>
                    selectKeeperTarget((e.currentTarget as HTMLInputElement).value)
                  }
                />
              `}
          <input
            type="password"
            autoComplete="off"
            aria-label="App-Level Token (xapp-...)"
            data-testid="slack-app-token-input"
            placeholder="App-Level Token (xapp-...)"
            value=${appToken}
            disabled=${busy}
            style=${COMPACT_INPUT_STYLE}
            onChange=${(e: SyntheticEvent) => setAppToken((e.currentTarget as HTMLInputElement).value)}
          />
          <input
            type="password"
            autoComplete="off"
            aria-label="Bot Token (xoxb-...)"
            data-testid="slack-bot-token-input"
            placeholder="Bot Token (xoxb-...)"
            value=${botToken}
            disabled=${busy}
            style=${COMPACT_INPUT_STYLE}
            onChange=${(e: SyntheticEvent) => setBotToken((e.currentTarget as HTMLInputElement).value)}
          />
          <label style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-1)', color: 'var(--fg-2)' }}>
            <input
              type="checkbox"
              data-testid="slack-app-unbind-shared-checkbox"
              checked=${unbindShared}
              disabled=${busy}
              onChange=${(e: SyntheticEvent) => setUnbindShared((e.currentTarget as HTMLInputElement).checked)}
            />
            <span>기존 공유 바인딩 자동 해제</span>
          </label>
          <button
            type="submit"
            className="btn-primary"
            data-testid="slack-app-upsert-submit"
            disabled=${!canSubmitUpsert}
            style=${{ alignSelf: 'flex-start', padding: 'var(--sp-0) var(--sp-2)', fontSize: 'var(--fs-11)' }}
          >
            ${submitting ? '적용 중…' : '적용 (즉시 핫리로드)'}
          </button>
        </form>
      `}
      <details data-testid="slack-agent-setup-guide" style=${{ marginTop: 'var(--sp-1)' }}>
        <summary style=${{ cursor: 'pointer', color: 'var(--fg-3)' }}>Agent-Bot 설정 안내 (Slack agent_view)</summary>
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', marginTop: 'var(--sp-1)', color: 'var(--fg-3)' }}>
          <div>1. <span className="mono">공유 앱</span>: 서버 환경에 <span className="mono">SLACK_APP_TOKEN</span>·<span className="mono">SLACK_BOT_TOKEN</span> 설정 후 아래에서 <strong>DM 전체</strong> 또는 <strong>채널</strong> 바인딩</div>
          <div>2. <span className="mono">Keeper 전용 앱</span>: 위 관리자 폼에서 등록·교체하면 <span className="mono">${'.masc/connectors/slack/apps/<keeper>.toml'}</span> 에 <span className="mono">0600</span> 권한으로 저장되고 서버 재시작 없이 즉시 핫리로드됩니다</div>
          <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)' }}>
            <span>Slack App Manifest (<span className="mono">features.agent_view</span>)</span>
            <button type="button" className="btn-ghost" style=${{ padding: '0 var(--sp-1)', fontSize: 'var(--fs-11)' }} onClick=${copyManifest}>
              ${copyLabel}
            </button>
            <span role="status" aria-live="polite" style=${{ color: copyState === 'failed' ? 'var(--err-fg)' : 'var(--ok-fg)' }}>
              ${copyState === 'copied' ? '클립보드에 복사했습니다' : copyState === 'failed' ? '복사 권한이 거부되었습니다' : ''}
            </span>
          </div>
          <pre className="mono" style=${{ margin: 0, padding: 'var(--sp-1)', background: 'var(--input-bg)', borderRadius: 'var(--radius-sm)', overflowX: 'auto', maxHeight: '180px', fontSize: '10px' }}>${SLACK_AGENT_MANIFEST_JSON}</pre>
        </div>
      </details>
    </div>
  `
}

export function GateConnectorStatus({
  gateway,
  canAdmin = false,
  keeperNames = [],
  onMutated,
}: {
  readonly gateway: GateConnectorGateway
  readonly canAdmin?: boolean
  readonly keeperNames?: readonly string[]
  readonly onMutated?: () => void
}) {
  const directory = gateway.directory
  const slackApps = gateway.slackApps
  // The server's `config_state` closed sum separates operator-disabled from
  // invalid configuration (including trigger-policy and bootstrap rejections),
  // regardless of whether the shared app row is `not_configured` (stdio) or
  // `closed` (startup). Only an enabled connector falls through to the shared
  // app row (`not_configured` with no error = unused) or token flags.
  const configState = gateway.config_state
  const sharedRow = slackApps?.apps.find((app) => app.kind === 'shared') ?? null
  type ConnectorVerdict =
    | { readonly kind: 'off' }
    | { readonly kind: 'misconfigured'; readonly reason: string }
    | { readonly kind: 'unused' }
    | { readonly kind: 'judged_by_tokens' }
  const verdict: ConnectorVerdict =
    configState?.state === 'disabled'
      ? { kind: 'off' }
      : configState?.state === 'invalid'
        ? { kind: 'misconfigured', reason: configState.reason }
        : slackApps === null
          ? { kind: 'judged_by_tokens' }
          : configState === undefined && gateway.enabled === false
            ? { kind: 'off' }
            : sharedRow !== null && sharedRow.phase === 'not_configured' && sharedRow.error === null
              ? { kind: 'unused' }
              : { kind: 'judged_by_tokens' }
  const sharedUnused = verdict.kind === 'unused'
  const keeperApps = slackApps?.apps.filter((app) => app.kind === 'keeper') ?? []
  const openKeeperApps = keeperApps.filter((app) => app.phase === 'open')
  const keeperOnly = sharedUnused && keeperApps.length > 0
  const state = verdict.kind === 'off'
    ? { label: '꺼짐', color: 'var(--fg-3)' }
    : verdict.kind === 'misconfigured'
      ? { label: '설정 오류', color: 'var(--err-fg)' }
      : keeperOnly
        ? openKeeperApps.length > 0
          ? openKeeperApps.some((app) => app.connected)
            ? { label: '연결됨', color: 'var(--ok-fg)' }
            : { label: '재연결 중', color: 'var(--warn-fg)' }
          : keeperApps.some((app) => app.phase === 'verifying')
            ? { label: '확인 중', color: 'var(--warn-fg)' }
            : { label: '비활성', color: 'var(--fg-3)' }
        : sharedUnused
          ? { label: '미설정', color: 'var(--fg-3)' }
          : GATEWAY_STATE_DISPLAY[gateway.gateway_state]
  const missingToken = verdict.kind !== 'judged_by_tokens'
    ? null
    : !gateway.bot_token_present
      ? '봇 토큰 없음'
      : gateway.app_token_present === false
        ? '앱 토큰 없음'
        : null
  const failures: readonly (readonly [string, readonly string[]])[] = directory
    ? [
        ['권한 거부', directory.directory_permission_denied],
        ['인증 실패', directory.directory_authentication_failed],
        ['오류', directory.directory_errors],
      ]
    : []
  return html`
    <div data-testid="gate-connector-status" style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-0)', fontSize: 'var(--fs-11)' }}>
      <div>
        게이트웨이 <span style=${{ color: state.color }}>${state.label}</span>
        ${' · '}${missingToken
          ? html`<span style=${{ color: 'var(--err-fg)' }}>${missingToken}</span>`
          : keeperOnly
            ? openKeeperApps.length > 0
              ? '전용 앱 활성'
              : html`<span style=${{ color: 'var(--fg-3)' }}>공유 앱 미설정</span>`
            : sharedUnused
              ? html`<span style=${{ color: 'var(--fg-3)' }}>공유 앱 미설정</span>`
              : verdict.kind === 'off'
                ? html`<span style=${{ color: 'var(--fg-3)' }}>커넥터 꺼짐</span>`
                : verdict.kind === 'misconfigured'
                  ? html`<span style=${{ color: 'var(--err-fg)' }}>${verdict.reason}</span>`
                  : '토큰 있음'}
        ${(verdict.kind === 'judged_by_tokens' || gateway.last_ready_at !== '') && html`${' · '}READY ${formatIsoTime(gateway.last_ready_at)}`}
      </div>
      <div>
        트리거 <span className="mono">${gateway.trigger_policy}</span>
        ${directory && html`${' · '}봇 ${directory.bot_user_name ? `@${directory.bot_user_name}` : '미보고'} · 서버 ${directory.guild_count}`}
      </div>
      ${directory && html`<div>디렉터리 ${DIRECTORY_STATE_LABEL[directory.directory_state]}</div>`}
      ${failures
        .filter(([, scopes]) => scopes.length > 0)
        .map(([label, scopes]) => html`<div key=${label} style=${{ color: 'var(--warn-fg)' }}>${label}: ${scopes.join(', ')}</div>`)}
      ${slackApps && html`
        <${SlackAppsList}
          slackApps=${slackApps}
          canAdmin=${canAdmin}
          keeperNames=${keeperNames}
          onMutated=${onMutated}
        />
      `}
    </div>
  `
}
