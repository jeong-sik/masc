/**
 * The Keeper runtime picker (Keeper config tab, `runtime.assignments.runtime`).
 *
 * The schema lists every declared lane and every enabled runtime, a few
 * hundred values in file order. The picker shows the picked value with every
 * candidate and its standing, one line per lane (a standing dot per
 * candidate), and the runtimes grouped by account behind one fold; deferred
 * and blocked runtimes fold again inside their account. Standing comes from
 * the server (runtime-resolved), read through the `runtime:resolved` cache
 * entry the Quotas and Lanes tabs also read. Until that document is read, the
 * plain list stands in and says why.
 */

import { html } from '../../lib/html'
import { useEffect, useMemo, useState, type SyntheticEvent } from 'react'
import {
  extractObserverTopics,
  subscribeObserverFrames,
  subscribeObserverReconnect,
  subscribeObserverResync,
} from '../../core/observer'
import { resourceCache } from '../../core/resource-cache'
import { restClockDelayMs, someRestIsOver } from '../runtime/quota-rest-groups'
import { standingBadge, standingSentence, standingShortLabel, standingStateLabel } from '../runtime/standing-view'
import { loadRuntimeResolved, type RuntimeResolvedPayload, type RuntimeStanding } from '../runtime/types'
import {
  laneOpenings,
  runtimePickerRows,
  type PickerAccount,
  type PickerCandidate,
  type PickerLane,
  type PickerRuntime,
  type RuntimePickerRows,
} from './keeper-runtime-picker-model'
import './keeper-runtime-picker.css'

const RESOLVED_KEY = 'runtime:resolved'
const RESOLVED_TTL_MS = 15_000
// The topics the Quotas tab reads the entry under. A server frame on one of
// them only marks the cache entry stale; the picker reads again itself.
const RESOLVED_TOPICS = ['runtime', 'runtime_resolved', 'provider_standing', 'quota', 'config'] as const
// Frames come in bursts; one read after the burst settles, as the Quotas tab waits.
const FRAME_SETTLE_MS = 450

const UNKNOWN_STANDING = '상태 모름'
const HELD_BACK = `${standingStateLabel('deferred')}·${standingStateLabel('blocked')}`
const NOT_HELD_BACK = `${HELD_BACK}이 아닌`

export interface KeeperRuntimePickerProps {
  /** The field's full key; names the control for assistive tech and tests. */
  readonly fullKey: string
  readonly choices: readonly string[]
  /** The picked value: the draft when there is one, else the saved value. */
  readonly value: string
  /** The value the Keeper's config holds now. */
  readonly saved: string
  readonly onPick: (value: string) => void
}

type Tone = 'ok' | 'info' | 'warn' | 'bad'

function standingTone(standing: RuntimeStanding): Tone {
  const badge = standingBadge(standing)
  if (badge !== null) return badge.tone
  return standing.state === 'verified' ? 'ok' : 'info'
}

function StandingPill(props: { readonly standing: RuntimeStanding }) {
  return html`<span className="kp-pill" data-tone=${standingTone(props.standing)}>${standingShortLabel(props.standing)}</span>`
}

function candidateChip(candidate: PickerCandidate, index: number) {
  const n = index + 1
  if (candidate.kind === 'unknown') {
    return html`
      <li key=${`${n}:${candidate.id}`} className="kp-rtpick-chip" data-state="unknown" title=${candidate.id}>
        <b>${n}</b> <span className="mono">${candidate.id}</span> <span className="kp-pill">${UNKNOWN_STANDING}</span>
      </li>
    `
  }
  const rt = candidate.runtime
  return html`
    <li key=${`${n}:${rt.id}`} className="kp-rtpick-chip" data-state=${rt.standing.state} title=${rt.id}>
      <b>${n}</b> ${rt.provider} · ${rt.model} <${StandingPill} standing=${rt.standing} />
    </li>
  `
}

function runtimeSentence(rt: PickerRuntime, nowUnix: number): string {
  return standingSentence(rt.standing, { lastSuccessAt: rt.lastSuccessAt, failedAt: rt.failedAt }, nowUnix)
}

function ChoiceButton(props: {
  readonly id: string
  readonly selected: boolean
  readonly onPick: (value: string) => void
  readonly children: unknown
}) {
  // Picking the picked value again changes nothing; the config tab would
  // otherwise make a new draft object and drop its dry-run preview.
  return html`
    <button
      type="button"
      className="kp-rtpick-row"
      aria-pressed=${props.selected ? 'true' : 'false'}
      data-choice=${props.id}
      onClick=${() => { if (!props.selected) props.onPick(props.id) }}
    >
      ${props.children}
    </button>
  `
}

/** One dot per candidate, in declared order, colored by standing. The name and
 *  standing are in the tooltip and in text for assistive tech. Spans, not a
 *  list: a button holds phrasing content only. */
function candidateDot(candidate: PickerCandidate, index: number) {
  const n = index + 1
  const id = candidate.kind === 'runtime' ? candidate.runtime.id : candidate.id
  const tone = candidate.kind === 'runtime' ? standingTone(candidate.runtime.standing) : 'unknown'
  const text = candidate.kind === 'runtime'
    ? `${n} ${candidate.runtime.provider} · ${candidate.runtime.model} ${standingShortLabel(candidate.runtime.standing)}`
    : `${n} ${candidate.id} ${UNKNOWN_STANDING}`
  return html`
    <span key=${`${n}:${id}`} role="listitem" className="kp-rtpick-dot" data-tone=${tone} title=${text}>
      <span className="sr-only">${text}</span>
    </span>
  `
}

function laneSummary(lane: PickerLane): { readonly text: string; readonly tone: Tone } {
  const { first, open, unknown } = laneOpenings(lane)
  if (first === null) {
    // A candidate the document does not name has no standing: it is neither
    // usable nor held back.
    if (unknown > 0) return { text: `${NOT_HELD_BACK} 후보 없음 · ${UNKNOWN_STANDING} ${unknown}개`, tone: 'warn' }
    return { text: `후보 ${lane.candidates.length}개 모두 ${HELD_BACK}`, tone: 'bad' }
  }
  if (lane.order === 'spread_by_keeper') {
    return { text: `Keeper 마다 순서를 돌려요 · ${NOT_HELD_BACK} 후보 ${open}개`, tone: 'info' }
  }
  const rt = first.runtime
  const place = first.position === 1 ? '첫 후보' : `${first.position}번째 후보`
  return {
    text: `${NOT_HELD_BACK} ${place}: ${rt.provider} · ${rt.model} ${standingShortLabel(rt.standing)}`,
    tone: rt.standing.state === 'verified' ? 'ok' : 'info',
  }
}

function laneRow(lane: PickerLane, value: string, onPick: (value: string) => void) {
  const summary = laneSummary(lane)
  return html`
    <li key=${lane.id}>
      <${ChoiceButton} id=${lane.id} selected=${lane.id === value} onPick=${onPick}>
        <span className="kp-rtpick-name">${lane.id}</span>
        <span className="kp-rtpick-dots" role="list">${lane.candidates.map(candidateDot)}</span>
        <span className="kp-rtpick-standing" data-tone=${summary.tone}>${summary.text}</span>
      </${ChoiceButton}>
    </li>
  `
}

function runtimeRow(rt: PickerRuntime, value: string, onPick: (value: string) => void, nowUnix: number) {
  return html`
    <li key=${rt.id}>
      <${ChoiceButton} id=${rt.id} selected=${rt.id === value} onPick=${onPick}>
        <span className="kp-rtpick-name">${rt.model}</span>
        <span className="kp-rtpick-id mono">${rt.id}</span>
        <span className="kp-rtpick-standing" data-tone=${standingTone(rt.standing)}>${runtimeSentence(rt, nowUnix)}</span>
      </${ChoiceButton}>
    </li>
  `
}

/** Folds are opened by the browser once mounted; the picker sets `open` only
 *  when a fold mounts. A fold mounts again when searching starts or stops
 *  (its key names the mode), so a search opens what it matched without
 *  closing a fold the person opened while it lasts. */
interface FoldContext {
  readonly mode: 'search' | 'browse'
  /** The value the picker opened on; a fold holding it starts open. */
  readonly openedWith: string
}

function accountGroup(
  account: PickerAccount,
  value: string,
  onPick: (value: string) => void,
  nowUnix: number,
  fold: FoldContext,
) {
  const verified = account.open.filter((rt) => rt.standing.state === 'verified').length
  const unverified = account.open.length - verified
  const searching = fold.mode === 'search'
  const holdsOpenedWith = [...account.open, ...account.heldBack].some((rt) => rt.id === fold.openedWith)
  const heldHoldsOpenedWith = account.heldBack.some((rt) => rt.id === fold.openedWith)
  const parts = [
    verified > 0 ? `${standingStateLabel('verified')} ${verified}` : null,
    unverified > 0 ? `${standingStateLabel('unverified')} ${unverified}` : null,
    account.heldBack.length > 0 ? `${HELD_BACK} ${account.heldBack.length}` : null,
  ].filter((part): part is string => part !== null)
  return html`
    <details
      key=${`${account.providerId}:${fold.mode}`}
      className="kp-rtpick-account"
      open=${searching || holdsOpenedWith || verified > 0}
    >
      <summary>
        <span className="kp-rtpick-name">${account.provider}</span>
        ${account.provider !== account.providerId && html`<span className="kp-rtpick-id mono">${account.providerId}</span>`}
        <span className="kp-rtpick-note">${parts.join(' · ')}</span>
      </summary>
      <ul className="kp-rtpick-list">${account.open.map((rt) => runtimeRow(rt, value, onPick, nowUnix))}</ul>
      ${account.heldBack.length > 0 && html`
        <details key=${`held:${fold.mode}`} className="kp-rtpick-held" open=${searching || heldHoldsOpenedWith}>
          <summary>${HELD_BACK} ${account.heldBack.length}개</summary>
          <ul className="kp-rtpick-list">${account.heldBack.map((rt) => runtimeRow(rt, value, onPick, nowUnix))}</ul>
        </details>
      `}
    </details>
  `
}

function pickedLabel(value: string, saved: string) {
  if (value === saved) return html`<span className="kp-rtpick-label">지금</span>`
  return html`
    <span className="kp-rtpick-label">고른 값 · 저장 전</span>
    <span className="kp-rtpick-note">저장된 값: <span className="mono">${saved === '' ? '배정 없음' : saved}</span></span>
  `
}

function pickedBlock(rows: RuntimePickerRows, saved: string, value: string, nowUnix: number) {
  const current = rows.current
  switch (current.kind) {
    case 'none':
      return html`
        <div className="kp-rtpick-current">
          ${pickedLabel(value, saved)}
          <span className="kp-rtpick-note">배정 없음 — 기본 런타임을 써요</span>
        </div>
      `
    case 'lane':
      return html`
        <div className="kp-rtpick-current">
          ${pickedLabel(value, saved)}
          <span className="kp-rtpick-name">${current.lane.id}</span>
          ${current.lane.order === 'spread_by_keeper' && html`<span className="kp-rtpick-note">Keeper 마다 순서를 돌려요</span>`}
          <ol className="kp-rtpick-chips">${current.lane.candidates.map(candidateChip)}</ol>
        </div>
      `
    case 'runtime':
      return html`
        <div className="kp-rtpick-current">
          ${pickedLabel(value, saved)}
          <span className="kp-rtpick-name">${current.runtime.model}</span>
          <span className="kp-rtpick-id mono">${current.runtime.id}</span>
          <span className="kp-rtpick-standing" data-tone=${standingTone(current.runtime.standing)}>
            ${runtimeSentence(current.runtime, nowUnix)}
          </span>
        </div>
      `
    case 'unmatched':
      return html`
        <div className="kp-rtpick-current">
          ${pickedLabel(value, saved)}
          <span className="kp-rtpick-id mono">${current.id}</span>
          <span className="kp-pill">${UNKNOWN_STANDING}</span>
        </div>
      `
  }
}

function countsSummary(rows: RuntimePickerRows): string {
  const c = rows.runtimeCounts
  const total = c.verified + c.unverified + c.deferred + c.blocked + c.blocked_account
  const parts = [
    `${standingStateLabel('verified')} ${c.verified}`,
    `${standingStateLabel('unverified')} ${c.unverified}`,
    `${standingStateLabel('deferred')} ${c.deferred}`,
    `${standingStateLabel('blocked')} ${c.blocked + c.blocked_account}`,
  ]
  return `${total}개 · ${parts.join(' · ')}`
}

/** The schema's list as it was before: names only. Stands in while the
 *  runtime document is loading or could not be read. */
function PlainSelect(props: KeeperRuntimePickerProps & { readonly note: string }) {
  return html`
    <div className="kp-rtpick">
      <select
        className="kp-input"
        aria-label=${props.fullKey}
        value=${props.value}
        onChange=${(e: SyntheticEvent) => props.onPick((e.currentTarget as HTMLSelectElement).value)}
      >
        ${props.choices.map((v) => html`<option key=${v} value=${v}>${v}</option>`)}
      </select>
      <span className="kp-rtpick-note" role="status">${props.note}</span>
    </div>
  `
}

function readResolved(reason: 'mount' | 'sse' | 'manual') {
  return resourceCache.fetch<RuntimeResolvedPayload>(RESOLVED_KEY, loadRuntimeResolved, {
    ttlMs: RESOLVED_TTL_MS,
    topics: RESOLVED_TOPICS,
    reason,
  })
}

export function KeeperRuntimePicker(props: KeeperRuntimePickerProps) {
  const resolvedObs = resourceCache.observeKeepingLastValue<RuntimeResolvedPayload>(RESOLVED_KEY).value
  const [query, setQuery] = useState('')
  const [openedWith] = useState(props.value)
  const [nowMs, setNowMs] = useState(() => Date.now())

  useEffect(() => {
    void readResolved('mount')
  }, [])

  // Relative times ("3분 전") count from when the document was last read.
  const fresh = resolvedObs.kind === 'value' && resolvedObs.refreshError === undefined ? resolvedObs.data : null
  useEffect(() => {
    if (fresh !== null) setNowMs(Date.now())
  }, [fresh])

  // The cache only marks the entry stale when the server says a standing
  // moved; each reader reads again itself, as the Quotas tab does.
  useEffect(() => {
    const watched = new Set<string>(RESOLVED_TOPICS)
    let timer: ReturnType<typeof setTimeout> | null = null
    const readAfterBurst = () => {
      if (timer !== null) clearTimeout(timer)
      timer = setTimeout(() => {
        timer = null
        void readResolved('sse')
      }, FRAME_SETTLE_MS)
    }
    const unsubFrames = subscribeObserverFrames((frame) => {
      if (extractObserverTopics(frame).some((topic) => watched.has(topic))) readAfterBurst()
    })
    const recover = () => { void readResolved('sse') }
    const unsubReconnect = subscribeObserverReconnect(recover)
    const unsubResync = subscribeObserverResync(recover)
    return () => {
      if (timer !== null) clearTimeout(timer)
      unsubFrames()
      unsubReconnect()
      unsubResync()
    }
  }, [])

  // A deferred standing ends at its `until`, and the server sends no frame
  // when it does. While one holds, look at the clock after the next end and
  // read again once one is over. A kept document whose re-read failed sets no
  // clock, as on the Quotas tab.
  const standingEnds = useMemo(
    () => (fresh?.runtimes ?? []).flatMap((rt) => (rt.standing.until !== null ? [rt.standing.until] : [])),
    [fresh],
  )
  useEffect(() => {
    const delayMs = restClockDelayMs(standingEnds, Date.now())
    if (delayMs === null) return undefined
    const timer = window.setTimeout(() => {
      const now = Date.now()
      setNowMs(now)
      if (someRestIsOver(standingEnds, now)) void readResolved('manual')
    }, delayMs)
    return () => window.clearTimeout(timer)
  }, [standingEnds, nowMs])

  const resolved = resolvedObs.kind === 'value' ? resolvedObs.data : null
  const rows = useMemo(
    () => (resolved === null ? null : runtimePickerRows(props.choices, resolved, props.value, query)),
    [props.choices, resolved, props.value, query],
  )

  if (rows === null) {
    const note = resolvedObs.kind === 'loading'
      ? '런타임 상태를 읽는 중이에요. 이름만 보여요.'
      : '런타임 상태를 읽지 못했어요. 이름만 보여요.'
    return html`<${PlainSelect} ...${props} note=${note} />`
  }

  const nowUnix = nowMs / 1000
  const fold: FoldContext = { mode: query.trim() === '' ? 'browse' : 'search', openedWith }
  return html`
    <div className="kp-rtpick" role="group" aria-label=${props.fullKey}>
      <input
        type="search"
        className="kp-input"
        placeholder="레인·런타임·모델 이름으로 찾기"
        aria-label="런타임 찾기"
        value=${query}
        onInput=${(e: SyntheticEvent) => setQuery((e.currentTarget as HTMLInputElement).value)}
      />
      ${pickedBlock(rows, props.saved, props.value, nowUnix)}

      <section aria-label="레인">
        <h4 className="kp-rtpick-head">레인 ${rows.lanes.length}개</h4>
        ${rows.lanes.length === 0
          ? html`<p className="kp-rtpick-note">찾는 이름의 레인이 없어요.</p>`
          : html`<ul className="kp-rtpick-list">${rows.lanes.map((lane) => laneRow(lane, props.value, props.onPick))}</ul>`}
      </section>

      <details
        key=${`runtimes:${fold.mode}`}
        className="kp-rtpick-runtimes"
        open=${fold.mode === 'search' || rows.accounts.some((a) => [...a.open, ...a.heldBack].some((rt) => rt.id === openedWith))}
      >
        <summary>
          <span className="kp-rtpick-name">런타임 직접 고르기</span>
          <span className="kp-rtpick-note">${countsSummary(rows)}</span>
        </summary>
        ${rows.accounts.map((account) => accountGroup(account, props.value, props.onPick, nowUnix, fold))}
      </details>

      ${rows.unmatched.length > 0 && html`
        <section aria-label="상태 문서에 없는 값">
          <h4 className="kp-rtpick-head">상태 문서에 없는 값 ${rows.unmatched.length}개</h4>
          <ul className="kp-rtpick-list">
            ${rows.unmatched.map((id) => html`
              <li key=${id}>
                <${ChoiceButton} id=${id} selected=${id === props.value} onPick=${props.onPick}>
                  <span className="kp-rtpick-id mono">${id}</span> <span className="kp-pill">${UNKNOWN_STANDING}</span>
                </${ChoiceButton}>
              </li>
            `)}
          </ul>
        </section>
      `}
    </div>
  `
}
