/**
 * Rows of the Keeper runtime picker (keeper-runtime-picker.ts): the picked
 * value, one line per lane, runtimes by account. Each row reads its standing
 * from the server's runtime document through the picker model.
 */

import { html } from '../../lib/html'
import { standingBadge, standingSentence, standingShortLabel, standingStateLabel } from '../runtime/standing-view'
import { NO_RUNTIME_ASSIGNMENT_LABEL } from '../runtime/runtime-target-select'
import type { RuntimeStanding } from '../runtime/types'
import {
  laneOpenings,
  type PickerAccount,
  type PickerCandidate,
  type PickerLane,
  type PickerRuntime,
  type RuntimePickerRows,
} from './keeper-runtime-picker-model'

export const UNKNOWN_STANDING = '상태 모름'
const HELD_BACK = `${standingStateLabel('deferred')}·${standingStateLabel('blocked')}`
const NOT_HELD_BACK = `${HELD_BACK}이 아닌`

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

export function ChoiceButton(props: {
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

export function laneRow(lane: PickerLane, value: string, onPick: (value: string) => void) {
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
export interface FoldContext {
  readonly mode: 'search' | 'browse'
  /** The value the picker opened on; a fold holding it starts open. */
  readonly openedWith: string
}

export function accountGroup(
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

export function pickedBlock(rows: RuntimePickerRows, saved: string, value: string, nowUnix: number) {
  const current = rows.current
  switch (current.kind) {
    case 'none':
      return html`
        <div className="kp-rtpick-current">
          ${pickedLabel(value, saved)}
          <span className="kp-rtpick-note">${NO_RUNTIME_ASSIGNMENT_LABEL}</span>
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

export function countsSummary(rows: RuntimePickerRows): string {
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
