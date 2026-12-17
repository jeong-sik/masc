/**
 * Keeper Config → Slack 전용 봇.
 *
 * One Keeper's own Slack app: its state, the form that registers it or
 * replaces its tokens, the two-step removal, and the one-click release of the
 * shared rows that keep it from starting. Every route here is Admin-only, so
 * the config tab renders this section for an Admin only: inside the messenger
 * card of an Operator Keeper, on a card of its own for a Person Keeper.
 */

import { useEffect, useRef, useState, type ReactElement } from 'react'
import { RefreshButton } from '../../components/primitives/refresh-button'
import { currentSessionEpoch, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { RETAINED_VALUE_NOTE } from '../../core/resource-cache'
import { apiMutate } from '../../core/transport'
import { html } from '../../lib/html'
import { readFailureMessage } from '../../lib/read-failure'
import { KEEPER_SLACK_BOT_SECTION, settingsConnectorsPath } from '../../routes/paths'
import { pushShellToast } from '../../shell/shell-state'
import { SLACK_UNBIND_PATH, unbindRequestBody } from '../runtime/connector-bindings'
import { liveRemainingOverlap, type SlackAppOverlap } from '../runtime/slack-app-meta'
import { slackBotAppState, slackBotUnavailableReason } from './keeper-slack-bot-app-state'
import { KeeperSlackBotForm, SLACK_APPS_PATH } from './keeper-slack-bot-form'
import {
  keeperSlackApp,
  loadKeeperSlackConnector,
  slackConnectorChanged,
  useKeeperSlackConnector,
} from './keeper-slack-bot-read'
import './keeper-config-sections.css'

// The unbind route's answers for a row that no longer names the Keeper: the
// row is gone, or it now names another Keeper. The server's own release in the
// save route takes both as done.
const HTTP_NOT_FOUND = 404
const HTTP_CONFLICT = 409

type Busy = 'removing' | 'releasing'
type Feedback = { readonly kind: 'ok' | 'err'; readonly text: string }
type Flight = { readonly startEpoch: number; readonly seq: number }

function releaseSummary(keeperName: string, released: number, alreadyFree: number): string {
  if (released === 0) return `${keeperName}의 겹치는 공용 연결 ${alreadyFree}건은 이미 풀려 있었습니다.`
  const done = `${keeperName}의 겹치는 공용 연결 ${released}건을 해제했습니다.`
  return alreadyFree === 0 ? done : `${done} ${alreadyFree}건은 이미 풀려 있었습니다.`
}

export interface KeeperSlackBotSectionProps {
  readonly keeperName: string
  /** The `section` named by the address the Keepers screen is drawn for. This one takes the focus. */
  readonly routeSection: string | undefined
}

export function KeeperSlackBotSection({ keeperName, routeSection }: KeeperSlackBotSectionProps): ReactElement {
  // A new session starts the section over in the same render: the open form
  // and its typed tokens go, and so does whatever was in flight.
  return html`<${SlackBotSectionBody} key=${sessionEpoch.value} keeperName=${keeperName} routeSection=${routeSection} />`
}

function SlackBotSectionBody({ keeperName, routeSection }: KeeperSlackBotSectionProps): ReactElement {
  const read = useKeeperSlackConnector()
  const row = read.kind === 'value' ? read.data : null
  const app = row === null ? null : keeperSlackApp(row, keeperName)

  const [formOpen, setFormOpen] = useState(false)
  const [busy, setBusy] = useState<Busy | null>(null)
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

  const begin = (next: Busy): Flight => {
    busyRef.current = true
    setBusy(next)
    setFeedback(null)
    return { startEpoch: currentSessionEpoch(), seq: ++seqRef.current }
  }
  const current = (flight: Flight) =>
    mountedRef.current && isEpochCurrent(flight.startEpoch) && seqRef.current === flight.seq
  const finish = (flight: Flight) => {
    if (!current(flight)) return
    busyRef.current = false
    setBusy(null)
  }

  const remove = async () => {
    if (busyRef.current) return
    const flight = begin('removing')
    try {
      const res = await apiMutate<unknown>('DELETE', SLACK_APPS_PATH, { keeper_name: keeperName })
      if (!isEpochCurrent(flight.startEpoch)) return
      if (res.ok) slackConnectorChanged()
      if (!current(flight)) return
      setConfirmingRemove(false)
      if (!res.ok) {
        setFeedback({ kind: 'err', text: `전용 봇 제거 실패: ${res.error.message}` })
        return
      }
      setFeedback({ kind: 'ok', text: `${keeperName} 전용 Slack 봇을 제거했습니다.` })
      pushShellToast(`${keeperName} 전용 Slack 봇을 제거했습니다.`, 'success')
    } finally {
      finish(flight)
    }
  }

  // One unbind per shared row, in order. A row that no longer names the Keeper
  // counts as free; any other failure stops and says which row.
  const release = async (overlap: SlackAppOverlap) => {
    if (busyRef.current) return
    const queue = [
      ...overlap.channels.map((channelId) => ({
        label: `채널 ${channelId}`,
        body: unbindRequestBody({ channel_id: channelId, keeper_name: keeperName }),
      })),
      ...overlap.directMessages.map((teamId) => ({
        label: `DM ${teamId}`,
        body: unbindRequestBody({ team_id: teamId, keeper_name: keeperName }),
      })),
    ]
    const flight = begin('releasing')
    let released = 0
    let alreadyFree = 0
    try {
      for (const item of queue) {
        const res = await apiMutate<unknown>('POST', SLACK_UNBIND_PATH, item.body)
        if (!isEpochCurrent(flight.startEpoch)) return
        if (res.ok) {
          released += 1
        } else if (res.error.status === HTTP_NOT_FOUND || res.error.status === HTTP_CONFLICT) {
          alreadyFree += 1
        } else {
          if (released > 0) slackConnectorChanged()
          if (current(flight)) {
            setFeedback({ kind: 'err', text: `공용 연결(${item.label}) 해제 실패: ${res.error.message}` })
          }
          return
        }
        if (!current(flight)) {
          if (released > 0) slackConnectorChanged()
          return
        }
      }
      slackConnectorChanged()
      if (!current(flight)) return
      const summary = releaseSummary(keeperName, released, alreadyFree)
      setFeedback({ kind: 'ok', text: `${summary} 전용 봇의 연결 상태를 다시 확인합니다.` })
      pushShellToast(summary, 'success')
    } finally {
      finish(flight)
    }
  }

  const saved = () => {
    setFormOpen(false)
    const text = `${keeperName} 전용 Slack 봇을 저장했습니다. Slack 이 두 토큰을 확인했고 연결을 시작했습니다.`
    setFeedback({ kind: 'ok', text })
    pushShellToast(`${keeperName} 전용 Slack 봇을 저장하고 연결을 시작했습니다.`, 'success')
  }

  const unavailable = row === null ? null : slackBotUnavailableReason(row)
  const slackApps = row?.gateway?.slackApps ?? null
  const overlap = row !== null && app !== null && app.phase === 'rows_remain'
    ? liveRemainingOverlap(row, app)
    : null
  const liveOverlap = overlap !== null && (overlap.channels.length > 0 || overlap.directMessages.length > 0)
    ? overlap
    : null
  const refreshError = read.kind === 'value' ? read.refreshError ?? null : null
  const readAgain = () => loadKeeperSlackConnector('manual')

  const state = (() => {
    switch (read.kind) {
      case 'loading':
        return html`<p className="kp-empty" role="status">전용 봇 상태 확인 중…</p>`
      case 'failed':
        return html`
          <div className="ap-inline-alert ap-inline-alert--err" role="alert" data-testid="keeper-slack-bot-read-failed">
            <span>Slack 커넥터 조회 실패: ${readFailureMessage(read.error)}</span>
            <${RefreshButton} targetLabel="Slack 전용 봇" label="다시 시도" onRefresh=${readAgain} />
          </div>
        `
      case 'absent':
      case 'unreported':
        return html`<p className="kp-empty" role="status">${read.reason ?? '이 서버에는 Slack 커넥터가 없습니다.'}</p>`
      case 'value':
        if (app !== null) return slackBotAppState(app, overlap)
        return html`
          <p className="kp-roster-sub kp-wrap-text" data-testid="keeper-slack-bot-none">
            ${slackApps === null
              ? '서버가 전용 봇 상태를 보고하지 않았습니다.'
              : `등록된 전용 봇이 없습니다. 등록하면 ${keeperName}가 자기 이름의 Slack 앱으로 DM·스레드에서 답합니다.`}
          </p>
        `
    }
  })()

  return html`
    <div className="kp-slack-bot" data-testid="keeper-slack-bot-section">
      <div className="kp-slack-bot-head">
        <h4 ref=${headingRef} tabIndex=${-1}>Slack 전용 봇</h4>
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
          <a href=${`#${settingsConnectorsPath({ connector: 'slack', keeper: keeperName })}`}>커넥터 설정에서 보기 →</a>
        </p>
      `}

      ${row !== null && !formOpen && !confirmingRemove && html`
        <div className="ap-acct-actions">
          ${liveOverlap !== null && html`
            <button type="button" className="btn-primary" data-action="release-overlap" disabled=${busy !== null}
              onClick=${() => { void release(liveOverlap) }}>
              ${busy === 'releasing' ? '해제 중…' : '겹치는 공용 연결 해제'}
            </button>
          `}
          <button type="button" className=${app === null ? 'btn-primary' : 'btn-ghost'} data-action="open-form"
            disabled=${busy !== null || unavailable !== null}
            onClick=${() => { setFormOpen(true); setFeedback(null) }}>
            ${app === null ? '전용 봇 등록' : '토큰 교체'}
          </button>
          ${app !== null && html`
            <button type="button" className="btn-ghost" data-action="remove" disabled=${busy !== null}
              onClick=${() => { setConfirmingRemove(true); setFeedback(null) }}>
              제거
            </button>
          `}
        </div>
      `}

      ${confirmingRemove && html`
        <div className="ap-inline-panel ap-inline-panel--err" data-testid="keeper-slack-bot-remove-confirm">
          <span>제거하면 토큰 파일을 지우고 연결을 끊습니다. ${keeperName}는 공용 봇 연결로 돌아갑니다.</span>
          <div className="ap-acct-actions">
            <button type="button" className="btn-primary ap-danger-solid" data-action="confirm-remove"
              disabled=${busy !== null} onClick=${() => { void remove() }}>
              ${busy === 'removing' ? '제거 중…' : '제거 확인'}
            </button>
            <button type="button" className="btn-ghost" data-action="cancel-remove" disabled=${busy !== null}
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
