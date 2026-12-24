// Slack connector section for Settings → 외부 연결.
// Step 1: Connection status + Manifest copy + owner setup
// Step 2: Each Keeper's own bot as a read-only list. Slack reaches a Keeper
//         only through that Keeper's own app; each Keeper's config tab
//         registers, replaces and removes it, so the list leads there. An
//         admin can also clean up verified app files for Keepers that no
//         longer exist.
// Step 3: Live trigger policy editor (ConnectorPolicyEditor)

import {
  configInvalidReason as slackConfigInvalidReason, everySlackAppListed, isConnectorDisabled as isSlackDisabled, slackConnectionSummary,
} from './connector-status'
import { useEffect, useMemo, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import { copyToClipboard } from '../../components/common/copyable-code'
import { sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { pushShellToast } from '../../shell/shell-state'
import { ConnectorPolicyEditor } from './connector-policy-editor'
import { SlackOrphanCleanup } from './connector-slack-orphans'
import { useConnectorSwitch } from './connector-switch'
import {
  MANIFEST_COPY_NOTICE_MS,
  SLACK_AGENT_MANIFEST_JSON,
} from '../runtime/slack-agent-manifest'
import { SLACK_SIGN_IN_SETUP, slackAppMeta, slackAppMissingScopesNote, slackAppPhaseView } from '../runtime/slack-app-meta'
import { SLACK_LINK_CALLBACK_PATH } from '../account/slack-links-wire'
import { keeperSlackBotPath, ROUTE } from '../../routes/paths'
import { type ConnectorSectionProps } from './connectors-shared'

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
  keeperNames,
  preselectedKeeper,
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
  const [pickedKeeper, setPickedKeeper] = useState<string | null>(null)

  const slackDisabled = isSlackDisabled(row)
  const configInvalidReason = slackConfigInvalidReason(row)
  const connectorUnavailable = slackDisabled || configInvalidReason !== null
  const everyAppListed = everySlackAppListed(row)
  const keepersWithoutBot = keeperNames.filter((name) => !keeperApps.some((app) => app.keeper_name === name))
  const botKeeper = keepersWithoutBot.find((name) => name === (pickedKeeper ?? preselectedKeeper?.trim())) ?? ''
  const power = useConnectorSwitch({ row, canAdmin, testPrefix: 'slack', onMutated })

  const epoch = sessionEpoch.value
  const mountedRef = useRef(true)
  const copyTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      if (copyTimerRef.current !== null) {
        clearTimeout(copyTimerRef.current)
        copyTimerRef.current = null
      }
    }
  }, [])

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

  const connectionStatus = slackConnectionSummary(row, keeperApps)
  let copyButtonLabel = '앱 설정 템플릿 복사'
  if (copyState === 'copied') copyButtonLabel = '템플릿 복사됨'
  else if (copyState === 'failed') copyButtonLabel = '복사 실패'

  let dedicatedCountBadge: string | null = null
  if (!connectorUnavailable && activeDedicatedCount > 0) dedicatedCountBadge = `전용 봇 ${activeDedicatedCount}개 동작 중`
  else if (keeperApps.length > 0) dedicatedCountBadge = `전용 봇 ${keeperApps.length}개 등록됨`

  const rawRowErrorText = row.error.trim()
  const extraRowErrorText =
    configInvalidReason !== null && rawRowErrorText === configInvalidReason ? '' : rawRowErrorText

  return html`
    <div className="set-inspector" data-testid="slack-connector-section" style=${{ padding: 0, border: 0, background: 'transparent' }}>
      <!-- Step 1: Slack connection status + manifest copy + owner setup -->
      <div className="conn-block" data-testid="slack-step-status">
        <div className="conn-block-title">
          <div className="kp-pill-row">
            <h3>1. Slack 연결</h3>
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
            ${!(everyAppListed && keeperApps.length === 0) && power.offButton}
          </div>
        </div>

        ${power.notice}

        ${extraRowErrorText !== '' && html`
          <div role="alert" className="ap-error" data-testid="slack-connector-error">${extraRowErrorText}</div>
        `}

        <details className="ap-disclosure" data-testid="slack-setup-guide" open=${canAdmin && everyAppListed && keeperApps.length === 0}>
          <summary className="ap-disclosure-trigger">
            <span>Slack 앱 만들고 연결하는 방법</span>
          </summary>
          <div className="ap-disclosure-body">
            <ol className="conn-step-list">
              <li>
                <strong>앱 설정 템플릿 복사</strong>를 누르고 <code>api.slack.com/apps</code> →
                <strong> Create New App → From a manifest</strong>에 붙여넣으세요.
              </li>
              <li>
                <strong>Socket Mode</strong>에서 <code>connections:write</code> 권한으로 <strong>앱 연결 토큰(<code>xapp-...</code>)</strong>을 만들고,
                워크스페이스에 설치해 <strong>봇 토큰(<code>xoxb-...</code>)</strong>을 복사하세요.
              </li>
              <li>
                아래 <strong>2. Keeper별 전용 봇</strong>에서 Keeper를 골라 두 토큰을 넣으세요. 같은 앱에서 만든 토큰이어야 합니다.
              </li>
              <li>
                <strong>개인 Keeper는 소유자</strong>가, <strong>운영 Keeper는 관리 권한이 있는 Admin</strong>이
                ${' '}Keeper 설정 → 외부 연결 · 시크릿 → 「Slack에서 말 걸 수 있는 사람」에서 주인을 등록합니다.
                ${' '}처음 등록한 주인은 앱을 바꿔도 유지됩니다.
              </li>
            </ol>
            <p className="conn-muted">
              손님이 요청한 작업의 도구 승인은 등록된 주인이 대시보드나 TUI에서 처리합니다.
              ${' '}Slack 승인 버튼은 주인이 운영 Keeper에 직접 보낸 DM에만 표시될 수 있습니다.
            </p>
          </div>
        </details>

        <details className="ap-disclosure" data-testid="slack-sign-in-guide">
          <summary className="ap-disclosure-trigger">
            <span>${SLACK_SIGN_IN_SETUP}</span>
          </summary>
          <div className="ap-disclosure-body">
            <ol className="conn-step-list">
              <li className="kp-wrap-text">
                Slack 앱의 <strong>Redirect URLs</strong>에 이 주소를 넣으세요. HTTPS 포트가 443이 아니면 포트도 붙입니다.
                <code className="block text-xs">${`https://<MASC에 접속하는 주소>${SLACK_LINK_CALLBACK_PATH}`}</code>
              </li>
              <li className="kp-wrap-text">
                계정 서버의 <code>slack_apps</code>에 이 앱의 OAuth 설정을 추가하고, <code>redirect_uri</code>에 같은 주소를 적으세요.
                ${' '}<code>transport.http_base_url</code>을 설정했다면 같은 호스트와 포트를 씁니다.
              </li>
              <li>서버를 다시 시작하세요.</li>
            </ol>
          </div>
        </details>
      </div>

      <!-- Step 2: Each Keeper's own Slack bot -->
      <div className="conn-block" data-testid="slack-step-keepers">
        <div className="conn-block-title">
          <h3>2. Keeper별 전용 봇${everyAppListed || keeperApps.length > 0 ? ` (${keeperApps.length})` : ''}</h3>
        </div>
        <div style=${KEEPER_LIST_STYLE} data-testid="slack-keeper-apps">
          <p className="conn-desc" data-testid="slack-mode-desc">
            Keeper마다 별도 Slack 앱을 하나씩 연결합니다. 주인 인증을 마친 뒤 주인과 초대 코드를 사용한 사람에게 답합니다.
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
            ${canAdmin && slackApps.folder_error === null && html`
              <${SlackOrphanCleanup}
                key=${JSON.stringify([epoch, refreshNonce, slackApps.stray_files, keeperApps.map(app => app.keeper_name)])}
                status=${slackApps} onMutated=${onMutated} />
            `}
          `}

          <div className="conn-row-list">
            ${keeperApps.length === 0
              ? html`<p className="conn-muted">${everyAppListed ? '아직 봇이 있는 Keeper가 없습니다.' : 'Slack 연결을 읽을 수 있을 때 봇이 나옵니다.'}</p>`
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

          ${canAdmin && everyAppListed && keeperNames.length === 0 && html`
            <div className="conn-row-actions">
              <a className="btn-ghost btn-sm" data-testid="slack-add-bot-keepers" href=${`#${ROUTE.keepers}`}>Keeper 목록에서 고르기 →</a>
            </div>
          `}
          ${canAdmin && everyAppListed && keepersWithoutBot.length > 0 && html`
            <div className="conn-row-actions" data-testid="slack-add-bot">
              <label className="conn-muted" htmlFor="slack-add-bot-keeper">봇을 붙일 Keeper</label>
              <select
                id="slack-add-bot-keeper"
                className="ap-select"
                value=${botKeeper}
                onChange=${(event: SyntheticEvent) => setPickedKeeper((event.currentTarget as HTMLSelectElement).value)}
              >
                <option value="">Keeper 선택…</option>
                ${keepersWithoutBot.map((name) => html`<option key=${name} value=${name}>${name}</option>`)}
              </select>
              ${botKeeper !== '' && html`
                <a className="btn-primary btn-sm" data-testid="slack-add-bot-link" href=${`#${keeperSlackBotPath(botKeeper)}`}>토큰 넣기 →</a>
              `}
            </div>
          `}
        </div>
      </div>

      <!-- Step 3: Live trigger policy editor -->
      <${ConnectorPolicyEditor}
        connector="slack"
        currentPolicy=${row.gateway?.trigger_policy ?? 'mention_or_thread'}
        canAdmin=${canAdmin}
        refreshNonce=${refreshNonce}
        onSaved=${onMutated}
      />
    </div>
  `
}
