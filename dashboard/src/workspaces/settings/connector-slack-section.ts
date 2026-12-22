// Slack connector section for Settings → 외부 연결.
// Step 1: Connection status + Manifest copy + 3-step setup guide
// Step 2: Live trigger policy editor (ConnectorPolicyEditor)
// Step 3: Each Keeper's own bot as a read-only list. Slack reaches a Keeper
//         only through that Keeper's own app; each Keeper's config tab
//         registers, replaces and removes it. An admin can also clean up
//         verified app files for Keepers that no longer exist.

import {
  configInvalidReason as slackConfigInvalidReason, isConnectorDisabled as isSlackDisabled, slackConnectionSummary,
} from './connector-status'
import { useEffect, useMemo, useRef, useState, type ReactElement } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
import { pushShellToast } from '../../shell/shell-state'
import { ConnectorPolicyEditor } from './connector-policy-editor'
import { SlackOrphanCleanup } from './connector-slack-orphans'
import {
  MANIFEST_COPY_NOTICE_MS,
  SLACK_AGENT_BOT_EVENT_COUNT,
  SLACK_AGENT_BOT_SCOPE_COUNT,
  SLACK_AGENT_MANIFEST_JSON,
} from '../runtime/slack-agent-manifest'
import { slackAppMeta, slackAppMissingScopesNote, slackAppPhaseView } from '../runtime/slack-app-meta'
import { keeperSlackBotPath } from '../../routes/paths'
import { visibleConnectorRowError, type ConnectorSectionProps } from './connectors-shared'

type CopyState = 'idle' | 'copied' | 'failed'

export { isSlackDisabled, slackConfigInvalidReason }

const KEEPER_LIST_STYLE = {
  display: 'flex',
  flexDirection: 'column',
  gap: 'var(--sp-2)',
} as const

export function SlackConnectorSection({
  row,
  canAdmin,
  refreshNonce,
  onMutated,
}: ConnectorSectionProps): ReactElement {
  const slackApps = row.gateway?.slackApps ?? null
  const keeperApps = useMemo(() => slackApps?.apps ?? [], [slackApps])
  const activeDedicatedCount = useMemo(
    () => keeperApps.filter((app) => app.phase === 'open' && app.connected).length,
    [keeperApps],
  )

  const [copyState, setCopyState] = useState<CopyState>('idle')
  const [toggleBusy, setToggleBusy] = useState(false)
  const [confirmDisableSlack, setConfirmDisableSlack] = useState(false)
  const [toggleError, setToggleError] = useState<string | null>(null)

  const slackDisabled = isSlackDisabled(row)
  const configInvalidReason = slackConfigInvalidReason(row)
  const connectorUnavailable = slackDisabled || configInvalidReason !== null
  // The switch itself: off or unreadable. A startup rejection leaves it on.
  const configDisabledFlag = row.gateway?.enabled === false

  // Read signal during render so htm's managed signal wrapper tracks sessionEpoch transitions.
  const epoch = sessionEpoch.value
  const mountedRef = useRef(true)
  const toggleBusyRef = useRef(false)
  const toggleFlightRef = useRef(0)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)
  const lastEpochRef = useRef(epoch)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      toggleFlightRef.current += 1
      toggleBusyRef.current = false
      if (copyTimerRef.current !== null) {
        clearTimeout(copyTimerRef.current)
        copyTimerRef.current = null
      }
    }
  }, [])

  // Lifecycle fence: unlock busy states on epoch change or admin downgrade.
  useEffect(() => {
    const epochChanged = lastEpochRef.current !== epoch
    lastEpochRef.current = epoch
    if (canAdmin && !epochChanged) return
    toggleFlightRef.current += 1
    toggleBusyRef.current = false
    setToggleBusy(false)
    setConfirmDisableSlack(false)
    setToggleError(null)
  }, [canAdmin, epoch])

  // Clear stale confirmation/error UI when the connector's enabled state transitions externally.
  useEffect(() => {
    setConfirmDisableSlack(false)
    setToggleError(null)
  }, [slackDisabled])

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
      }, MANIFEST_COPY_NOTICE_MS)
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
      // A successful toggle may outlive its tab. The parent still owns the connector list.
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

  const connectionStatus = slackConnectionSummary(row, keeperApps)
  let copyButtonLabel = '앱 설정 템플릿 복사'
  if (copyState === 'copied') copyButtonLabel = '템플릿 복사됨'
  else if (copyState === 'failed') copyButtonLabel = '복사 실패'

  let dedicatedCountBadge: string | null = null
  if (!connectorUnavailable && activeDedicatedCount > 0) dedicatedCountBadge = `전용 봇 ${activeDedicatedCount}개 동작 중`
  else if (keeperApps.length > 0) dedicatedCountBadge = `전용 봇 ${keeperApps.length}개 등록됨`

  const rawRowErrorText = visibleConnectorRowError(row, slackDisabled)
  const extraRowErrorText =
    configInvalidReason !== null && rawRowErrorText === configInvalidReason ? '' : rawRowErrorText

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
                서버 설정(<code>[slack] enabled = false</code>)에서 Slack 연동이 꺼져 있어 Keeper 전용 봇을 등록할 수 없습니다. 아래 버튼으로 바로 켤 수 있으며 서버를 재시작할 필요는 없습니다.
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
            <span>처음 연결하십니까? Slack Agent 앱(<code>agent_view</code>) 3단계 만들기 가이드</span>
            <span className="conn-muted" aria-hidden="true">펼치기 ▾</span>
          </summary>
          <div className="ap-disclosure-body">
            <ol className="conn-step-list">
              <li>
                위 <strong>[앱 설정 템플릿 복사]</strong>를 누른 뒤 <code>api.slack.com/apps</code> →
                <strong> Create New App → From a manifest</strong>에 그대로 붙여넣으세요.
                (구형 <code>assistant_view</code> 대신 최신 <code>features.agent_view</code> + <code>agent_tasks_enabled</code>·Socket Mode·${SLACK_AGENT_BOT_SCOPE_COUNT}개 Bot Scope·${SLACK_AGENT_BOT_EVENT_COUNT}개 이벤트를 자동 설정합니다.)
              </li>
              <li>
                <strong>Socket Mode</strong>에서 <code>connections:write</code> 권한으로 <strong>앱 연결 토큰(<code>xapp-...</code>)</strong>을 만들고,
                워크스페이스에 설치해 <strong>봇 토큰(<code>xoxb-...</code>)</strong>을 복사하세요. (공인 URL·OAuth 콜백 불필요)
              </li>
              <li>
                두 토큰을 그 Keeper 설정 탭의 <strong>Slack 전용 봇</strong> 칸에 붙여넣으세요.
                저장하면 재시작 없이 바로 연결됩니다. Keeper마다 앱을 하나씩 만듭니다.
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

      <!-- Step 3: Each Keeper's own Slack bot -->
      <div className="conn-block" data-testid="slack-step-keepers">
        <div className="conn-block-title">
          <h3>3. Keeper별 전용 봇 (${keeperApps.length})</h3>
        </div>
        <div style=${KEEPER_LIST_STYLE} data-testid="slack-keeper-apps">
          <p className="conn-desc" data-testid="slack-mode-desc">
            각 Keeper가 자기 이름의 별도 Slack 앱으로 활동하며 DM, 실시간 스트리밍, 파일, 버튼 승인을 지원합니다.
            전용 봇은 관리자가 각 Keeper 설정 탭의 Slack 전용 봇 칸에서 등록·교체·제거합니다.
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

          ${canAdmin && slackApps && slackApps.folder_error === null
            && slackApps.stray_files.length + keeperApps.length > 0 && html`
            <${SlackOrphanCleanup}
              key=${JSON.stringify([epoch, refreshNonce, slackApps.stray_files, keeperApps.map(app => app.keeper_name)])}
              onMutated=${onMutated} />
          `}

          <div className="conn-row-list">
            ${keeperApps.length === 0
              ? html`<p className="conn-muted">등록된 Keeper 전용 Slack 봇이 없습니다.</p>`
              : keeperApps.map((app) => {
                  const phase = slackAppPhaseView(app)
                  const meta = slackAppMeta(app)
                  return html`
                    <div
                      key=${app.keeper_name}
                      className=${phase.warnRow ? 'conn-row is-warn' : 'conn-row'}
                      data-testid="slack-dedicated-app-row"
                      data-keeper=${app.keeper_name}
                      data-phase=${app.phase}
                    >
                      <div className="conn-row-main">
                        <div className="conn-row-head">
                          <strong>${app.keeper_name}</strong>
                          <span className="kp-pill" data-tone=${phase.tone ?? undefined}>${phase.label}</span>
                          ${meta.length > 0 && html`
                            <span className="conn-muted" data-testid="slack-app-meta">${meta}</span>
                          `}
                        </div>
                        ${app.error && html`<span className="ap-error">${app.error}</span>`}
                        ${slackAppMissingScopesNote(app)}
                      </div>

                      ${canAdmin && html`
                        <div className="conn-row-actions">
                          <a
                            className="btn-ghost btn-sm"
                            data-testid="slack-app-keeper-link"
                            href=${`#${keeperSlackBotPath(app.keeper_name)}`}
                          >
                            Keeper 설정에서 관리 →
                          </a>
                        </div>
                      `}
                    </div>
                  `
                })}
          </div>
        </div>
      </div>
    </div>
  `
}
