// Operator status of a connector with a gateway socket (Discord, Slack).

import { useEffect, useRef, useState } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { html } from '../../lib/html'
import { keeperSlackBotPath } from '../../routes/paths'
import type {
  DirectoryState,
  GateConnectorGateway,
  GatewayState,
  SlackAppPhase,
  SlackAppRow,
  SlackAppsStatus,
} from '../../api/schemas/gate-connectors'
import { MANIFEST_COPY_NOTICE_MS, SLACK_AGENT_MANIFEST_JSON } from './slack-agent-manifest'
import { slackAppMeta, slackAppMissingScopesNote } from './slack-app-meta'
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

function slackAppPhaseView(app: SlackAppRow): { readonly label: string; readonly color: string } {
  if (app.phase === 'open') {
    return app.connected
      ? { label: '연결됨', color: 'var(--ok-fg)' }
      : { label: '열림 · 재연결 중', color: 'var(--warn-fg)' }
  }
  return SLACK_APP_PHASE_DISPLAY[app.phase]
}

type CopyState = 'idle' | 'copied' | 'failed'

// Each Keeper's own app is registered, replaced and removed in that Keeper's
// config tab, by an Admin. This list shows the apps and links an Admin there.
function SlackAppsList({ slackApps, canAdmin }: { readonly slackApps: SlackAppsStatus; readonly canAdmin: boolean }) {
  const [copyState, setCopyState] = useState<CopyState>('idle')
  const timerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const mountedRef = useRef(true)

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

  const copyManifest = () => {
    void copyToClipboard(SLACK_AGENT_MANIFEST_JSON).then((ok) => {
      if (!mountedRef.current) return
      if (timerRef.current !== null) clearTimeout(timerRef.current)
      setCopyState(ok ? 'copied' : 'failed')
      timerRef.current = setTimeout(() => {
        timerRef.current = null
        if (!mountedRef.current) return
        setCopyState('idle')
      }, MANIFEST_COPY_NOTICE_MS)
    })
  }

  const copyLabel = copyState === 'copied' ? '복사됨' : copyState === 'failed' ? '복사 실패' : 'Manifest 복사'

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
        const meta = slackAppMeta(app)
        const remainingParts = [
          app.remaining_channels.length > 0 ? `채널 ${app.remaining_channels.join(', ')}` : null,
          app.remaining_direct_messages.length > 0 ? `DM ${app.remaining_direct_messages.join(', ')}` : null,
        ].filter((part): part is string => part !== null)
        const rowKeeper = app.kind === 'keeper' ? app.keeper_name : null
        return html`
          <div key=${key} data-testid="slack-app-row" data-app-kind=${app.kind} data-app-phase=${app.phase} style=${{ display: 'flex', flexDirection: 'column', gap: '2px' }}>
            <div style=${{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 'var(--sp-2)', flexWrap: 'wrap' }}>
              <span className="mono">${title}</span>
              <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-1)', flexWrap: 'wrap' }}>
                <span style=${{ color: view.color }}>${view.label}</span>
                ${canAdmin && rowKeeper !== null && html`
                  <a
                    className="btn-ghost"
                    data-testid="slack-app-keeper-link"
                    href=${`#${keeperSlackBotPath(rowKeeper)}`}
                    style=${{ padding: '0 var(--sp-1)', fontSize: 'var(--fs-11)' }}
                  >
                    Keeper 설정 →
                  </a>
                `}
              </div>
            </div>
            ${meta.length > 0 && html`<div style=${{ color: 'var(--fg-3)' }} data-testid="slack-app-meta">${meta}</div>`}
            ${remainingParts.length > 0 && html`<div style=${{ color: 'var(--warn-fg)' }}>공유 바인딩 제거 필요: ${remainingParts.join(' / ')}</div>`}
            ${app.error && html`<div style=${{ color: app.phase === 'not_configured' ? 'var(--fg-3)' : 'var(--err-fg)' }}>${app.error}</div>`}
            ${slackAppMissingScopesNote(app)}
          </div>
        `
      })}
      ${slackApps.stray_files.length > 0 && html`
        <div style=${{ color: 'var(--warn-fg)' }}>Keeper 와 맞지 않는 파일: <span className="mono">${slackApps.stray_files.join(', ')}</span></div>
      `}
      <details data-testid="slack-agent-setup-guide" style=${{ marginTop: 'var(--sp-1)' }}>
        <summary style=${{ cursor: 'pointer', color: 'var(--fg-3)' }}>Agent-Bot 설정 안내 (Slack agent_view)</summary>
        <div style=${{ display: 'flex', flexDirection: 'column', gap: 'var(--sp-1)', marginTop: 'var(--sp-1)', color: 'var(--fg-3)' }}>
          <div>1. <span className="mono">공유 앱</span>: 서버 환경에 <span className="mono">SLACK_APP_TOKEN</span>·<span className="mono">SLACK_BOT_TOKEN</span> 설정 후 아래에서 <strong>DM 전체</strong> 또는 <strong>채널</strong> 바인딩</div>
          <div>2. <span className="mono">Keeper 전용 앱</span>: 각 Keeper 설정 탭의 Slack 전용 봇 칸에서 등록·교체하면 <span className="mono">${'.masc/connectors/slack/apps/<keeper>.toml'}</span> 에 <span className="mono">0600</span> 권한으로 저장되고 서버 재시작 없이 즉시 핫리로드됩니다</div>
          <div style=${{ display: 'flex', alignItems: 'center', gap: 'var(--sp-2)' }}>
            <span>Slack App Manifest (<span className="mono">features.agent_view</span>)</span>
            <button type="button" className="btn-ghost" style=${{ padding: '0 var(--sp-1)', fontSize: 'var(--fs-11)' }} onClick=${copyManifest}>
              ${copyLabel}
            </button>
            <span role="status" aria-live="polite" style=${{ color: copyState === 'failed' ? 'var(--err-fg)' : 'var(--ok-fg)' }}>
              ${copyState === 'copied' ? '클립보드에 복사했습니다' : copyState === 'failed' ? '복사 권한이 거부되었습니다' : ''}
            </span>
          </div>
          <pre className="mono" style=${{ margin: 0, padding: 'var(--sp-1)', background: 'var(--input-bg)', borderRadius: 'var(--radius-sm)', overflowX: 'auto', maxHeight: '180px', fontSize: 'var(--fs-10)' }}>${SLACK_AGENT_MANIFEST_JSON}</pre>
        </div>
      </details>
    </div>
  `
}

export function GateConnectorStatus({
  gateway,
  canAdmin = false,
}: {
  readonly gateway: GateConnectorGateway
  readonly canAdmin?: boolean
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
    configState.state === 'disabled'
      ? { kind: 'off' }
      : configState.state === 'invalid'
        ? { kind: 'misconfigured', reason: configState.reason }
        : slackApps === null
          ? { kind: 'judged_by_tokens' }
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
        <${SlackAppsList} slackApps=${slackApps} canAdmin=${canAdmin} />
      `}
    </div>
  `
}
