/**
 * Keeper Config → Slack 전용 봇.
 *
 * One Keeper's own Slack app: its state, the form that registers it or
 * replaces its tokens, and the two-step removal. Every route here is Admin-only, so
 * the config tab renders this section for an Admin only (`KeeperSlackCards`).
 */

import { useEffect, useRef, useState, type ReactElement } from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { RETAINED_VALUE_NOTE } from '../../core/resource-cache'
import { apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
import { readFailureMessage } from '../../lib/read-failure'
import { connectorTimelinePath, KEEPER_SLACK_BOT_SECTION, settingsConnectorsPath } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import { slackBotAppState, slackBotUnavailableReason } from './keeper-slack-bot-app-state'
import { KeeperSlackBotForm } from './keeper-slack-bot-form'
import { changeUncertain, readSlackAppChange, SLACK_APPS_PATH } from '../runtime/gate-slack-app-change'
import {
  keeperSlackApp,
  loadKeeperSlackConnector,
  slackConnectorChanged,
  useKeeperSlackConnector,
} from './keeper-slack-bot-read'
import '../../styles/features/account-surface.css'
import './keeper-config-sections.css'

type Feedback = { readonly kind: 'ok' | 'err'; readonly text: string }
type Flight = { readonly startEpoch: number; readonly seq: number }

export interface KeeperSlackBotSectionProps {
  readonly keeperName: string
  /** The `section` named by the address the Keepers screen is drawn for. This one takes the focus. */
  readonly routeSection: string | undefined
}

export function KeeperSlackBotSection({ keeperName, routeSection }: KeeperSlackBotSectionProps): ReactElement {
  // A new session starts the section over in the same render: the open form
  // and its typed tokens go, and so does whatever was in flight.
  return html`<${SlackBotSectionBody} key=${JSON.stringify([sessionEpoch.value, keeperName])} keeperName=${keeperName} routeSection=${routeSection} />`
}

function SlackBotSectionBody({ keeperName, routeSection }: KeeperSlackBotSectionProps): ReactElement {
  const read = useKeeperSlackConnector()
  const row = read.kind === 'value' ? read.data : null
  const app = row === null ? null : keeperSlackApp(row, keeperName)

  const [formOpen, setFormOpen] = useState(false)
  const [removing, setRemoving] = useState(false)
  const [confirmingRemove, setConfirmingRemove] = useState(false)
  const [feedback, setFeedback] = useState<Feedback | null>(null)

  const mountedRef = useRef(true)
  const busyRef = useRef(false)
  const seqRef = useRef(0)
  const headingRef = useRef<HTMLHeadingElement | null>(null)

  useEffect(() => {
    mountedRef.current = true
    return () => {
      mountedRef.current = false
      seqRef.current += 1
    }
  }, [])

  useEffect(() => {
    if (routeSection !== KEEPER_SLACK_BOT_SECTION) return
    headingRef.current?.focus({ preventScroll: true })
    headingRef.current?.scrollIntoView?.({ block: 'start' })
  }, [routeSection])

  const begin = (): Flight => {
    busyRef.current = true
    setRemoving(true)
    setFeedback(null)
    return { startEpoch: currentSessionEpoch(), seq: ++seqRef.current }
  }
  const current = (flight: Flight) =>
    mountedRef.current && isEpochCurrent(flight.startEpoch) && seqRef.current === flight.seq
  const finish = (flight: Flight) => {
    if (!current(flight)) return
    busyRef.current = false
    setRemoving(false)
  }

  const remove = async () => {
    if (busyRef.current) return
    const flight = begin()
    try {
      const res = await apiMutate('DELETE', SLACK_APPS_PATH, { keeper_name: keeperName },
        { decode: readSlackAppChange(keeperName) })
      if (!isEpochCurrent(flight.startEpoch)) return
      if (res.ok || changeUncertain(res.error)) slackConnectorChanged()
      if (!current(flight)) return
      setConfirmingRemove(false)
      if (!res.ok && !changeUncertain(res.error)) {
        setFeedback({ kind: 'err', text: `전용 봇 제거 실패: ${res.error.message}` })
        return
      }
      if (!res.ok || (res.value !== 'removed' && res.value !== 'file_absent')) {
        setFeedback({ kind: 'err', text: `${keeperName} 전용 봇이 제거됐는지 확인하지 못했습니다. 봇 목록을 다시 확인하세요.` })
        return
      }
      const text = res.value === 'removed'
        ? `${keeperName} 전용 Slack 봇을 제거했습니다.`
        : `${keeperName} 전용 Slack 봇의 설정 파일이 이미 없었습니다. 봇 등록을 해제했습니다.`
      setFeedback({ kind: 'ok', text })
      pushShellToast(text, 'success')
    } finally {
      finish(flight)
    }
  }

  const saved = () => {
    setFormOpen(false)
    const text = `${keeperName} 전용 Slack 봇을 저장했습니다. Slack이 두 토큰을 확인했습니다. 연결 상태는 봇 목록에서 확인하세요.`
    setFeedback({ kind: 'ok', text })
    pushShellToast(`${keeperName} 전용 Slack 봇을 저장했습니다.`, 'success')
  }

  const unavailable = row === null ? null : slackBotUnavailableReason(row)
  const slackApps = row?.gateway?.slackApps ?? null
  const refreshError = read.kind === 'value' ? read.refreshError ?? null : null
  const readAgain = () => loadKeeperSlackConnector('manual')

  const state = (() => {
    switch (read.kind) {
      case 'loading':
        return html`<p className="kp-empty" role="status">전용 봇 상태 확인 중…</p>`
      case 'failed':
        return html`
          <div className="ap-inline-alert ap-inline-alert--err" data-testid="keeper-slack-bot-read-failed">
            <span role="alert">Slack 커넥터 조회 실패: ${readFailureMessage(read.error)}</span>
            <${RefreshButton} targetLabel="Slack 전용 봇" label="다시 시도" onRefresh=${readAgain} />
          </div>
        `
      case 'absent':
      case 'unreported':
        return html`<p className="kp-empty" role="status">${read.reason ?? '이 서버에는 Slack 커넥터가 없습니다.'}</p>`
      case 'value':
        if (app !== null) return slackBotAppState(app)
        return html`
          <p className="kp-roster-sub kp-wrap-text" data-testid="keeper-slack-bot-none">
            ${slackApps === null
              ? '서버가 전용 봇 상태를 보고하지 않았습니다.'
              : `아직 봇이 없습니다. 봇을 등록하고 일을 시킬 사람을 주인으로 정하면 ${keeperName}가 DM과 스레드에서 답합니다.`}
          </p>
        `
    }
  })()

  return html`
    <div className="kp-slack-bot" data-testid="keeper-slack-bot-section">
      <div className="kp-card-head">
        <h3 ref=${headingRef} tabIndex=${-1}>Slack 전용 봇</h3>
      </div>
      ${state}
      ${refreshError !== null && html`
        <div className="kp-roster-sub kp-wrap-text" role="status" data-testid="keeper-slack-bot-refresh-failed">
          <span>${RETAINED_VALUE_NOTE}: ${readFailureMessage(refreshError)}</span>
          <${RefreshButton} targetLabel="Slack 전용 봇" label="다시 시도" onRefresh=${readAgain} />
        </div>
      `}
      ${slackApps?.folder_error && html`
        <div className="ap-inline-alert ap-inline-alert--err" role="alert">
          전용 봇 설정 폴더 읽기 실패: ${slackApps.folder_error}
        </div>
      `}
      ${unavailable !== null && html`
        <p className="kp-roster-sub kp-wrap-text" data-testid="keeper-slack-bot-unavailable">
          ${unavailable}${' '}
          <a href=${`#${settingsConnectorsPath({ connector: 'slack', keeper: keeperName })}`}>Slack 연결 설정 열기 →</a>
        </p>
      `}

      ${row !== null && !formOpen && !confirmingRemove && html`
        <div className="ap-acct-actions">
          <button type="button" className=${app === null ? 'btn-primary' : 'btn-ghost'} data-action="open-form"
            disabled=${removing || unavailable !== null}
            onClick=${() => { setFormOpen(true); setFeedback(null) }}>
            ${app === null ? '전용 봇 등록' : '토큰 교체'}
          </button>
          ${app !== null && html`
            <button type="button" className="btn-ghost" data-action="remove" disabled=${removing}
              onClick=${() => { setConfirmingRemove(true); setFeedback(null) }}>
              제거
            </button>
            <a className="btn-ghost"
              href=${`#${connectorTimelinePath({ kind: 'service', service: 'slack', keeper: keeperName })}`}
              aria-label="Slack 활동 보기">활동 보기</a>
          `}
        </div>
      `}

      ${confirmingRemove && html`
        <div className="ap-inline-panel ap-inline-panel--err" data-testid="keeper-slack-bot-remove-confirm">
          <span role="alert">제거하면 토큰 파일을 지우고 연결을 끊습니다. ${keeperName}는 Slack에서 더 답하지 않습니다.</span>
          <div className="ap-acct-actions">
            <button type="button" className="btn-primary ap-danger-solid" data-action="confirm-remove"
              disabled=${removing} onClick=${() => { void remove() }}>
              ${removing ? '제거 중…' : '제거 확인'}
            </button>
            <button type="button" className="btn-ghost" data-action="cancel-remove" disabled=${removing}
              onClick=${() => setConfirmingRemove(false)}>
              취소
            </button>
          </div>
        </div>
      `}

      ${formOpen && html`
        <${KeeperSlackBotForm}
          keeperName=${keeperName}
          replacing=${app !== null}
          onSaved=${saved}
          onClose=${() => setFormOpen(false)}
        />
      `}

      ${feedback !== null && html`
        <div
          className=${feedback.kind === 'err' ? 'ap-inline-alert ap-inline-alert--err' : 'kp-roster-sub kp-wrap-text'}
          role=${feedback.kind === 'err' ? 'alert' : 'status'}
          data-testid="keeper-slack-bot-feedback"
        >
          ${feedback.text}
        </div>
      `}
    </div>
  `
}
