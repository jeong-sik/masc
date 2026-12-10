/**
 * The Keeper runtime picker (Keeper config tab, `runtime.assignments.runtime`).
 *
 * The schema lists every declared lane and every enabled runtime, a few
 * hundred values in file order. The picker shows the current value with its
 * standing (every candidate named), one line per lane (a standing dot per
 * candidate), and the runtimes grouped by
 * account behind one fold; deferred and blocked runtimes fold again inside
 * their account. Standing comes from the server (runtime-resolved), shared
 * with Quotas and Lanes through the `runtime:resolved` cache entry. Until that
 * document is read, the plain list stands in and says why.
 */

import { html } from '../../lib/html'
import { useEffect, useMemo, useState, type SyntheticEvent } from 'react'
import { resourceCache } from '../../core/resource-cache'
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
// The same topics the Quotas tab reads the entry under, so a standing change
// pushed by the server refreshes the picker too.
const RESOLVED_TOPICS = ['runtime', 'runtime_resolved', 'provider_standing', 'quota', 'config'] as const

export interface KeeperRuntimePickerProps {
  /** The field's full key; names the control for assistive tech and tests. */
  readonly fullKey: string
  readonly choices: readonly string[]
  readonly value: string
  readonly onPick: (value: string) => void
}

function standingTone(standing: RuntimeStanding): 'ok' | 'info' | 'warn' | 'bad' {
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
        <b>${n}</b> <span className="mono">${candidate.id}</span> <span className="kp-pill">상태 모름</span>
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
  return html`
    <button
      type="button"
      className="kp-rtpick-row"
      aria-pressed=${props.selected ? 'true' : 'false'}
      data-choice=${props.id}
      onClick=${() => props.onPick(props.id)}
    >
      ${props.children}
    </button>
  `
}

/** One dot per candidate, in declared order, colored by standing. The name and
 *  standing are in the tooltip and in text for assistive tech. */
function candidateDot(candidate: PickerCandidate, index: number) {
  const n = index + 1
  const id = candidate.kind === 'runtime' ? candidate.runtime.id : candidate.id
  const tone = candidate.kind === 'runtime' ? standingTone(candidate.runtime.standing) : 'unknown'
  const text = candidate.kind === 'runtime'
    ? `${n} ${candidate.runtime.provider} · ${candidate.runtime.model} ${standingShortLabel(candidate.runtime.standing)}`
    : `${n} ${candidate.id} 상태 모름`
  return html`
    <li key=${`${n}:${id}`} className="kp-rtpick-dot" data-tone=${tone} title=${text}>
      <span className="sr-only">${text}</span>
    </li>
  `
}

function laneSummary(lane: PickerLane): { readonly text: string; readonly tone: 'ok' | 'info' | 'bad' } {
  const { first, open } = laneOpenings(lane)
  if (first === null) return { text: `후보 ${lane.candidates.length}개 모두 미룸·막힘`, tone: 'bad' }
  if (lane.order === 'spread_by_keeper') {
    return { text: `Keeper 마다 순서를 돌려요 · 막히지 않은 후보 ${open}개`, tone: 'info' }
  }
  const rt = first.runtime
  const place = first.position === 1 ? '첫 후보' : `${first.position}번째 후보`
  return {
    text: `막히지 않은 ${place}: ${rt.provider} · ${rt.model} ${standingShortLabel(rt.standing)}`,
    tone: rt.standing.state === 'verified' ? 'ok' : 'info',
  }
}

function laneRow(lane: PickerLane, value: string, onPick: (value: string) => void) {
  const summary = laneSummary(lane)
  return html`
    <li key=${lane.id}>
      <${ChoiceButton} id=${lane.id} selected=${lane.id === value} onPick=${onPick}>
        <span className="kp-rtpick-name">${lane.id}</span>
        <ol className="kp-rtpick-dots">${lane.candidates.map(candidateDot)}</ol>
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

function accountGroup(
  account: PickerAccount,
  value: string,
  onPick: (value: string) => void,
  nowUnix: number,
  searching: boolean,
) {
  const verified = account.open.filter((rt) => rt.standing.state === 'verified').length
  const unverified = account.open.length - verified
  const holdsCurrent = [...account.open, ...account.heldBack].some((rt) => rt.id === value)
  const heldHoldsCurrent = account.heldBack.some((rt) => rt.id === value)
  const parts = [
    verified > 0 ? `${standingStateLabel('verified')} ${verified}` : null,
    unverified > 0 ? `${standingStateLabel('unverified')} ${unverified}` : null,
    account.heldBack.length > 0 ? `미룸·막힘 ${account.heldBack.length}` : null,
  ].filter((part): part is string => part !== null)
  return html`
    <details key=${account.providerId} className="kp-rtpick-account" open=${searching || holdsCurrent || verified > 0}>
      <summary>
        <span className="kp-rtpick-name">${account.provider}</span>
        ${account.provider !== account.providerId && html`<span className="kp-rtpick-id mono">${account.providerId}</span>`}
        <span className="kp-rtpick-note">${parts.join(' · ')}</span>
      </summary>
      <ul className="kp-rtpick-list">${account.open.map((rt) => runtimeRow(rt, value, onPick, nowUnix))}</ul>
      ${account.heldBack.length > 0 && html`
        <details className="kp-rtpick-held" open=${searching || heldHoldsCurrent}>
          <summary>미룸·막힘 ${account.heldBack.length}개</summary>
          <ul className="kp-rtpick-list">${account.heldBack.map((rt) => runtimeRow(rt, value, onPick, nowUnix))}</ul>
        </details>
      `}
    </details>
  `
}

function currentBlock(rows: RuntimePickerRows, nowUnix: number) {
  const current = rows.current
  switch (current.kind) {
    case 'none':
      return html`<div className="kp-rtpick-current"><span className="kp-rtpick-note">배정 없음 — 기본 런타임을 써요</span></div>`
    case 'lane':
      return html`
        <div className="kp-rtpick-current">
          <span className="kp-rtpick-label">지금</span>
          <span className="kp-rtpick-name">${current.lane.id}</span>
          ${current.lane.order === 'spread_by_keeper' && html`<span className="kp-rtpick-note">Keeper 마다 순서를 돌려요</span>`}
          <ol className="kp-rtpick-chips">${current.lane.candidates.map(candidateChip)}</ol>
        </div>
      `
    case 'runtime':
      return html`
        <div className="kp-rtpick-current">
          <span className="kp-rtpick-label">지금</span>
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
          <span className="kp-rtpick-label">지금</span>
          <span className="kp-rtpick-id mono">${current.id}</span>
          <span className="kp-pill">상태 모름</span>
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
    `막힘 ${c.blocked + c.blocked_account}`,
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

export function KeeperRuntimePicker(props: KeeperRuntimePickerProps) {
  const resolvedObs = resourceCache.observeKeepingLastValue<RuntimeResolvedPayload>(RESOLVED_KEY).value
  const [query, setQuery] = useState('')

  // The cache entry is the external store; reading it on mount follows the
  // Quotas and Lanes tabs, which share it.
  useEffect(() => {
    void resourceCache.fetch<RuntimeResolvedPayload>(RESOLVED_KEY, loadRuntimeResolved, {
      ttlMs: RESOLVED_TTL_MS,
      topics: RESOLVED_TOPICS,
      reason: 'mount',
    })
  }, [])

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

  const nowUnix = Date.now() / 1000
  const searching = query.trim() !== ''
  const runtimeHoldsCurrent = rows.current.kind === 'runtime'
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
      ${currentBlock(rows, nowUnix)}

      <section aria-label="레인">
        <h4 className="kp-rtpick-head">레인 ${rows.lanes.length}개</h4>
        ${rows.lanes.length === 0
          ? html`<p className="kp-rtpick-note">찾는 이름의 레인이 없어요.</p>`
          : html`<ul className="kp-rtpick-list">${rows.lanes.map((lane) => laneRow(lane, props.value, props.onPick))}</ul>`}
      </section>

      <details className="kp-rtpick-runtimes" open=${searching || runtimeHoldsCurrent}>
        <summary>
          <span className="kp-rtpick-name">런타임 직접 고르기</span>
          <span className="kp-rtpick-note">${countsSummary(rows)}</span>
        </summary>
        ${rows.accounts.map((account) => accountGroup(account, props.value, props.onPick, nowUnix, searching))}
      </details>

      ${rows.unmatched.length > 0 && html`
        <section aria-label="상태 문서에 없는 값">
          <h4 className="kp-rtpick-head">상태 문서에 없는 값 ${rows.unmatched.length}개</h4>
          <ul className="kp-rtpick-list">
            ${rows.unmatched.map((id) => html`
              <li key=${id}>
                <${ChoiceButton} id=${id} selected=${id === props.value} onPick=${props.onPick}>
                  <span className="kp-rtpick-id mono">${id}</span> <span className="kp-pill">상태 모름</span>
                </${ChoiceButton}>
              </li>
            `)}
          </ul>
        </section>
      `}
    </div>
  `
}
