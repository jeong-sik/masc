import { useCallback, useLayoutEffect, useRef, useState } from 'react'
import { html } from '../../lib/html'
import type { ChatMark } from './use-chat-landmark'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { observerConnected } from '../../core/observer'
import { callWords, type CallNames } from '../runtime/call-words'
import { formatElapsedCompact } from './chat-blocks'
import {
  describeLiveTurn,
  type ConfirmedTurn,
  type LiveTurn,
  type TurnRows,
  type TurnSnapshot,
} from './chat-live-turn'
import { retainTurnPreview, type ReceivedTurnPreview } from './chat-turn-progress'
import { KeeperTurnElapsed, OpenWorkSince, useNowMs } from './turn-elapsed'
import {
  openActivityLeavesMasc,
  openActivityPhrase,
  openActivityReachLabel,
  openActivityTone,
  openWorkPieces,
} from './turn-open-work'
import type { KeeperActiveTurnPreview, KeeperRosterItem, TurnOpenActivity } from './types'

export interface LiveTurnReadings {
  readonly turn: LiveTurn
  readonly receivePreview: (ownerKey: string, preview: KeeperActiveTurnPreview) => void
  /** What was read no longer shows that the turn runs. The next read decides. */
  readonly invalidate: () => void
  readonly reset: () => void
}

export function useLiveTurn(keeper: KeeperRosterItem, read: TurnSnapshot | undefined): LiveTurnReadings {
  const [previews, setPreviews] = useState<readonly ReceivedTurnPreview[]>([])
  const [invalidatedRows, setInvalidatedRows] = useState<TurnRows | undefined>()
  const readRef = useRef(read)
  readRef.current = read
  const lastConfirmed = useRef<ConfirmedTurn | null>(null)

  const row = read?.kind === 'value' ? read.data.get(keeper.name) : undefined
  let confirmed = lastConfirmed.current?.keeper === keeper.name && isEpochCurrent(lastConfirmed.current.epoch)
    ? lastConfirmed.current : null
  if (read?.kind === 'value' && row?.status === 'ok' && (!read.stale || !confirmed)) {
    const retiredOwners = confirmed?.retiredOwners ?? new Set<string>()
    const previousOwner = confirmed?.active?.owner_key
    const observedOwner = row.active?.owner_key
    // An idle or replacement receipt can end an owner before its first
    // preview arrives. A preview for another owner may still be ahead of HTTP.
    if (!read.stale && previousOwner
        && (row.active === null || (observedOwner && observedOwner !== previousOwner))) {
      retiredOwners.add(previousOwner)
    }
    confirmed = {
      keeper: keeper.name, epoch: currentSessionEpoch(),
      active: row.active, updatedAt: read.updatedAt, retiredOwners,
      rows: read.stale ? undefined : read.data,
    }
    lastConfirmed.current = confirmed
  }
  const activeTurn = read ? confirmed?.active ?? null : keeper.active_turn
  const ownerRef = useRef(activeTurn?.owner_key)
  ownerRef.current = activeTurn?.owner_key

  const invalidate = useCallback(() => {
    const latest = readRef.current
    setInvalidatedRows(lastConfirmed.current?.rows ?? (latest?.kind === 'value' ? latest.data : undefined))
    setPreviews((previous) => previous.some((sample) => sample.live)
      ? previous.map((sample) => ({ ...sample, live: false }))
      : previous)
  }, [])
  useLayoutEffect(() => {
    if (read?.kind === 'failed' || read?.kind === 'absent'
      || (read?.kind === 'value' && row?.status !== 'ok')) invalidate()
  }, [read, row, invalidate])

  const receivePreview = useCallback((ownerKey: string, preview: KeeperActiveTurnPreview) => {
    const sample: ReceivedTurnPreview = { ownerKey, preview, receivedAt: Date.now(), live: true }
    const owner = ownerRef.current
    const last = lastConfirmed.current
    const retiredOwners = last?.keeper === keeper.name && isEpochCurrent(last.epoch) ? last.retiredOwners : undefined
    setPreviews((previous) => retainTurnPreview(previous, owner, sample, retiredOwners))
  }, [keeper.name])

  const reset = useCallback(() => {
    setPreviews([])
    setInvalidatedRows(undefined)
  }, [])

  const turn = describeLiveTurn({
    read, row, confirmed, activeTurn, previews, invalidatedRows, isConnected: observerConnected.value,
  })
  return { turn, receivePreview, invalidate, reset }
}

/** RFC open-tool-carries-cohort-and-reach D4: the turn's open work, one row
 *  each, with how long it has been in its current stage. */
export function OpenWorkRows({ activities, live }: {
  readonly activities: readonly TurnOpenActivity[]
  readonly live: boolean
}) {
  const now = useNowMs(live)
  const row = (activity: TurnOpenActivity, key: string) => {
    const reach = openActivityReachLabel(activity)
    const seconds = Math.max(0, (now - activity.since_unix * 1000) / 1000)
    return html`
      <li className="kp-open-work-row" key=${key} data-tone=${openActivityTone(activity)}
        data-leaves-masc=${openActivityLeavesMasc(activity) ? 'true' : 'false'}>
        <span className="kp-open-work-glyph" aria-hidden="true">${activity.kind === 'tool' ? '▪' : '✦'}</span>
        <span className="kp-open-work-phrase">${openActivityPhrase(activity)}</span>
        ${reach && html`<span className="kp-open-work-reach">${reach}</span>`}
        ${live && html`<span className="kp-turn-elapsed kp-open-work-elapsed">${formatElapsedCompact(seconds)}</span>`}
      </li>
    `
  }
  return html`
    <ul className="kp-open-work" data-testid="chat-open-work" aria-label="진행 중인 일">
      ${openWorkPieces(activities).map((piece, index) => piece.kind === 'single'
        ? row(piece.activity, `s${index}`)
        : html`
          <li className="kp-open-work-batch" key=${`b${index}`}>
            <span className="kp-open-work-batch-head">
              ${piece.members.length < piece.batchSize
                ? `동시 실행 ${piece.members.length}/${piece.batchSize}개 진행 중`
                : `동시 실행 ${piece.members.length}개`}
            </span>
            <ul className="kp-open-work">
              ${piece.members.map((member, memberIndex) => row(member, `b${index}:${memberIndex}`))}
            </ul>
          </li>
        `)}
    </ul>
  `
}

/** A running turn that no message row of the conversation shows yet. */
export function LiveTurnCard({ turn, names, mark }: { readonly turn: LiveTurn; readonly names: CallNames | null; readonly mark?: ChatMark }) {
  const { preview, openWork } = turn
  const runtimeId = preview?.runtime_id ?? null
  return html`
    <section ...${mark} className="kp-live-turn-card" data-testid="chat-live-turn-card">
      <div className="kp-msg-head">
        <div className="kp-pill-row">
          <span className="kp-pill" data-tone="brass" title=${preview?.status_text || undefined}>${turn.laneLabel}</span>
          ${runtimeId && html`<span className="kp-pill" data-testid="chat-turn-runtime">${callWords(names, runtimeId)}</span>`}
        </div>
      </div>
      <div className="kp-hierarchy-rail">
        ${turn.lastToolLabel && html`
          <div className="kp-pill-row">
            <span className="kp-pill" data-tone="info">${turn.lastToolLabel}</span>
          </div>
        `}
        ${turn.cardDoing && html`
          <div className="kp-live-turn-status" data-testid="chat-turn-doing" data-tone=${turn.cardDoing.tone}>${turn.cardDoing.phrase}</div>
        `}
        ${openWork !== null && openWork.length > 0 && html`
          <${OpenWorkRows} activities=${openWork} live=${turn.isWorking} />
        `}
        ${turn.failure && html`
          <div className="kp-live-turn-status" data-testid="chat-turn-failure" data-tone="bad">${turn.failure}</div>
        `}
        ${preview?.text_tail && html`
          <div className="kp-live-turn-tail">… ${preview.text_tail}</div>
        `}
      </div>
    </section>
  `
}

/** The running turn in one line, above the input. */
export function TurnProgressLine({ turn, mark }: { readonly turn: LiveTurn; readonly mark?: ChatMark }) {
  const { doing, isLive, isWorking, startedAt, observedAt } = turn
  return html`
    <div ...${mark} className="kp-turn-progress">
      <div className="kp-turn-progress-active" data-tone=${turn.tone} data-live=${isLive ? 'true' : 'false'}>
        ${isWorking && html`<span className="kp-live-dot" aria-hidden="true"></span>`}
        <span className="kp-turn-progress-line">
          <span role="status">
            <strong>${turn.progressLabel}</strong>
            ${doing && (!isLive || isWorking) && html`<span> · ${doing.phrase}</span>`}
          </span>
          ${doing && doing.sinceUnix !== null && isWorking && html`
            <span> · </span><${OpenWorkSince} sinceUnix=${doing.sinceUnix} />
          `}
          <span> · ${turn.laneLabel}</span>
          ${startedAt !== null && observedAt !== undefined && html`
            <span> </span><${KeeperTurnElapsed} key=${turn.id} startedAt=${startedAt} observedAt=${observedAt} live=${isWorking} />
          `}
        </span>
      </div>
    </div>
  `
}
