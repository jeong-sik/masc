// Slack connector section for Settings → 메신저 · 웹훅.
// Step 1: Each Keeper's own bot, and the form that gives a Keeper one. Slack
//         reaches a Keeper only through that Keeper's own app. The Keeper's
//         config tab replaces or removes it, so each row leads there. An
//         admin can also clean up verified app files for Keepers that no
//         longer exist.
// Step 2: Live trigger policy editor (ConnectorPolicyEditor)

import '../../styles/features/settings-surface.css'
import {
  configInvalidReason as slackConfigInvalidReason, everySlackAppListed, isConnectorDisabled as isSlackDisabled, slackConnectionSummary,
} from './connector-status'
import { useLayoutEffect, useMemo, useRef, useState, type ReactElement, type SyntheticEvent } from 'react'
import { sessionEpoch } from '../../core/auth'
import { html } from '../../lib/html'
import { ConnectorPolicyEditor } from './connector-policy-editor'
import { SlackOrphanCleanup } from './connector-slack-orphans'
import { useConnectorSwitch } from './connector-switch'
import { SLACK_SIGN_IN_SETUP, slackAppMeta, slackAppMissingScopesNote, slackAppPhaseView } from '../runtime/slack-app-meta'
import { SLACK_LINK_CALLBACK_PATH } from '../account/slack-links-wire'
import { KeeperSlackBotForm } from '../keepers/keeper-slack-bot-form'
import { keeperSlackBotPath, ROUTE } from '../../routes/paths'
import { type ConnectorSectionProps } from './connectors-shared'

export { isSlackDisabled }

/** When a bot answers while nobody has chosen a rule. */
const DEFAULT_POLICY = 'mention_or_thread'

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

  const [formOpen, setFormOpen] = useState(false)
  const [addedKeeper, setAddedKeeper] = useState<string | null>(null)
  const [pickedKeeper, setPickedKeeper] = useState<string | null>(null)
  const openButton = useRef<HTMLButtonElement>(null)
  const picker = useRef<HTMLSelectElement>(null)
  const addedNotice = useRef<HTMLDivElement>(null)
  // The pressed button leaves with what it did, so the focus goes to what took its place, before that is painted.
  const nextFocus = useRef<{ readonly current: HTMLElement | null } | null>(null)
  useLayoutEffect(() => {
    nextFocus.current?.current?.focus()
    nextFocus.current = null
  }, [formOpen, addedKeeper])

  const slackDisabled = isSlackDisabled(row)
  const configInvalidReason = slackConfigInvalidReason(row)
  const connectorUnavailable = slackDisabled || configInvalidReason !== null
  const everyAppListed = everySlackAppListed(row)
  const keepersWithoutBot = keeperNames.filter((name) => !keeperApps.some((app) => app.keeper_name === name))
  const selected = pickedKeeper ?? preselectedKeeper?.trim() ?? ''
  const botKeeper = keepersWithoutBot.includes(selected) ? selected : ''
  const power = useConnectorSwitch({ row, canAdmin, testPrefix: 'slack', onMutated })

  const epoch = sessionEpoch.value
  // The first bot is what the page is for, so its form stands open. After that a button opens it.
  const canAddBot = canAdmin && everyAppListed && keepersWithoutBot.length > 0
  const firstBot = keeperApps.length === 0
  // A form that was opened stays while the bots are listed, also when no Keeper is left to pick:
  // a save the server refused can have written the app, and the form says why it was refused.
  const showForm = canAdmin && everyAppListed && (formOpen || (firstBot && canAddBot))

  const policy = row.gateway?.trigger_policy ?? DEFAULT_POLICY

  const connectionStatus = slackConnectionSummary(row, keeperApps)
  let dedicatedCountBadge: string | null = null
  if (!connectorUnavailable && activeDedicatedCount > 0) dedicatedCountBadge = `전용 봇 ${activeDedicatedCount}개 동작 중`
  else if (keeperApps.length > 0) dedicatedCountBadge = `전용 봇 ${keeperApps.length}개 등록됨`

  const rawRowErrorText = row.error.trim()
  const extraRowErrorText =
    configInvalidReason !== null && rawRowErrorText === configInvalidReason ? '' : rawRowErrorText

  return html`
    <div className="set-inspector" data-testid="slack-connector-section" style=${{ padding: 0, border: 0, background: 'transparent' }}>
      <!-- Step 1: Each Keeper's own Slack bot, and the form that gives a Keeper one -->
      <div className="conn-block" data-testid="slack-step-bots">
        <div className="conn-block-title">
          <div className="kp-pill-row">
            <h3>Keeper 전용 봇</h3>
            <!-- Without a bot the tile above says so, and the form below is what to do about it. -->
            ${(connectorUnavailable || !everyAppListed || !firstBot) && html`
              <span className="kp-pill" data-testid="slack-status-pill" data-tone=${connectionStatus.tone ?? undefined}>
                ${connectionStatus.label}
              </span>
            `}
            ${dedicatedCountBadge !== null && html`<span className="kp-pill">${dedicatedCountBadge}</span>`}
          </div>
          <div className="conn-row-actions">
            ${canAddBot && !firstBot && !formOpen && html`
              <button ref=${openButton} type="button" className="btn-primary btn-sm" data-testid="slack-add-bot-open"
                onClick=${() => {
                  nextFocus.current = picker
                  setFormOpen(true)
                  setAddedKeeper(null)
                }}>봇 붙이기</button>
            `}
            ${!(everyAppListed && firstBot) && power.offButton}
          </div>
        </div>

        ${power.notice}

        ${extraRowErrorText !== '' && html`
          <div role="alert" className="ap-error" data-testid="slack-connector-error">${extraRowErrorText}</div>
        `}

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

        ${firstBot
          ? !canAddBot && html`
              <p className="conn-muted" data-testid="slack-no-bots">
                ${everyAppListed ? '아직 봇이 있는 Keeper가 없습니다.' : 'Slack 연결을 읽을 수 있을 때 봇이 나옵니다.'}
              </p>
            `
          : html`
              <div className="conn-row-list" data-testid="slack-keeper-apps">
                ${keeperApps.map((app) => {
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
            `}

        ${addedKeeper !== null && html`
          <div ref=${addedNotice} tabIndex=${-1} role="status" className="conn-row-actions" data-testid="slack-bot-added">
            <span>${addedKeeper} 봇 설정을 저장했습니다. 연결 상태를 확인하고 주인을 등록하세요.</span>
            <a className="btn-primary btn-sm" href=${`#${keeperSlackBotPath(addedKeeper)}`}>Keeper 설정에서 이어 하기 →</a>
          </div>
        `}

        ${showForm && html`
          <div className="conn-form" data-testid="slack-add-bot">
            <${KeeperSlackBotForm}
              key=${epoch}
              keeperName=${botKeeper}
              unavailableKeeper=${botKeeper ? '' : selected}
              noKeeperLeft=${keepersWithoutBot.length === 0}
              keeperPicker=${(isSaving: boolean) => html`
                <div className="conn-row-actions">
                  <label className="conn-desc" htmlFor="slack-add-bot-keeper">봇을 붙일 Keeper</label>
                  <select
                    id="slack-add-bot-keeper"
                    ref=${picker}
                    className="ap-select"
                    disabled=${isSaving}
                    value=${botKeeper}
                    onChange=${(event: SyntheticEvent) => setPickedKeeper((event.currentTarget as HTMLSelectElement).value)}
                  >
                    <option value="">Keeper 선택…</option>
                    ${keepersWithoutBot.map((name) => html`<option key=${name} value=${name}>${name}</option>`)}
                  </select>
                  <span className="conn-muted">Slack 앱은 Keeper마다 하나씩 만듭니다.</span>
                </div>
              `}
              replacing=${false}
              onSaveStarted=${() => {
                setAddedKeeper(null)
                setFormOpen(true)
              }}
              onRecheck=${onMutated}
              onSaved=${() => {
                nextFocus.current = addedNotice
                setAddedKeeper(botKeeper)
                setPickedKeeper(null)
                setFormOpen(false)
              }}
              onClose=${firstBot ? null : () => {
                nextFocus.current = openButton
                setFormOpen(false)
              }}
            />
          </div>
        `}
        ${canAdmin && everyAppListed && keeperNames.length === 0 && html`
          <div className="conn-row-actions">
            <a className="btn-ghost btn-sm" data-testid="slack-add-bot-keepers" href=${`#${ROUTE.keepers}`}>Keeper 목록에서 고르기 →</a>
          </div>
        `}

        <details className="ap-disclosure" data-testid="slack-sign-in-guide">
          <summary className="ap-disclosure-trigger">
            <span>${SLACK_SIGN_IN_SETUP}</span>
          </summary>
          <div className="ap-disclosure-body">
            <p className="kp-wrap-text">
              주인은 Slack에서 그 Keeper에게 일을 시키는 사람입니다. 이 설정이 없어도 Keeper 화면에서 만든 코드로 등록할 수 있습니다.
            </p>
            <ol className="conn-step-list">
              <li className="kp-wrap-text">
                Slack 앱의 <strong>Redirect URLs</strong>에 이 주소를 넣으세요. HTTPS 포트가 443이 아니면 포트도 붙입니다.
                <code className="set-code-block">${`https://<MASC에 접속하는 주소>${SLACK_LINK_CALLBACK_PATH}`}</code>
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

      <!-- Step 2: Live trigger policy editor, once there is a bot it applies to or a rule somebody chose -->
      ${(!(everyAppListed && firstBot) || policy !== DEFAULT_POLICY) && html`
        <${ConnectorPolicyEditor}
          connector="slack"
          currentPolicy=${policy}
          canAdmin=${canAdmin}
          refreshNonce=${refreshNonce}
          onSaved=${onMutated}
        />
      `}
    </div>
  `
}
