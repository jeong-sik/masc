/**
 * The select for a configuration field that names a runtime or a lane (field
 * kind `runtime_target`). Once the runtime document is read it offers the
 * lanes and runtimes known to answer (runtime-target-offer.ts), then the
 * other declared lanes, one group per readiness, and the value the field
 * holds. An option not known to answer names its reason, so a closed select
 * still says it. A select has no search, so runtimes not known to answer, a
 * few hundred, stay out; the Keeper runtime picker finds them by name. While
 * the document is not read it offers the server's values as sent, so the
 * field stays editable.
 */

import { useEffect, useMemo, type HTMLAttributes, type Ref, type SyntheticEvent } from 'react'
import { sessionEpoch } from '../../core/auth'
import { resourceCache } from '../../core/resource-cache'
import { html } from '../../lib/html'
import {
  LATER_READINESS,
  laneModelsLabel,
  readinessLabel,
  runtimeTargetOffer,
  targetChoiceId,
  targetChoiceLabel,
  targetNotAnsweringReason,
  type RuntimeTargetOffer,
  type TargetLane,
} from './runtime-target-offer'
import {
  loadRuntimeResolved,
  RUNTIME_RESOLVED_KEY,
  RUNTIME_RESOLVED_NOTICES,
  RUNTIME_RESOLVED_TTL_MS,
  type RuntimeResolvedPayload,
} from './types'

/** What an empty assignment reads as: the Keeper takes the default route. */
export const NO_RUNTIME_ASSIGNMENT_LABEL = '배정 없음 (기본 라우트)'

/** Said while a field shows runtime standing from an earlier read because the
 *  latest read failed. */
export const RUNTIME_REFRESH_FAILED_NOTICE = '런타임 상태를 새로 읽지 못해 이전에 읽은 상태로 보입니다.'

/** Said when no lane or runtime is known to answer, so the select offers
 *  nothing to pick. The server keeps answers in process memory, so this is
 *  what a field shows after a restart until a runtime is called. */
export const NOTHING_ANSWERED_NOTICE = '아직 응답이 확인된 레인·런타임이 없습니다. Keeper 가 한 번 부르면 여기에 나옵니다.'

export type RuntimeControlLabel = Pick<HTMLAttributes<HTMLElement>, 'id' | 'aria-labelledby' | 'aria-describedby' | 'aria-invalid'>

export interface RuntimeTargetSelectProps {
  readonly control?: RuntimeControlLabel
  readonly selectRef?: Ref<HTMLSelectElement>
  readonly label: string
  readonly className: string
  readonly values: readonly string[]
  readonly value: string
  /** What the empty value reads as. */
  readonly emptyLabel: string
  /** The empty value is a choice of its own. Otherwise it only says that the
   *  field holds nothing, and is not offered once a value is set. */
  readonly emptySelectable: boolean
  readonly disabled?: boolean
  readonly onChange: (value: string) => void
}

export function RuntimeTargetSelect(props: RuntimeTargetSelectProps) {
  const { values, value } = props
  const epoch = sessionEpoch.value
  const resolved = resourceCache.observeKeepingLastValue<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY).value
  // The server marks the held document stale when a standing moves. Read it
  // again then, and when the session changes. A read that failed is not read
  // again here: that would loop on a server that answers with an error.
  const heldIsStale = resolved.kind === 'value' && resolved.stale && resolved.refreshError === undefined

  useEffect(() => {
    void resourceCache.fetch<RuntimeResolvedPayload>(RUNTIME_RESOLVED_KEY, loadRuntimeResolved, {
      ttlMs: RUNTIME_RESOLVED_TTL_MS,
      topics: RUNTIME_RESOLVED_NOTICES,
      reason: 'mount',
    })
  }, [epoch, heldIsStale])

  const offer = useMemo(
    () => (resolved.kind === 'value' ? runtimeTargetOffer(values, resolved.data, { current: value, saved: value }, '') : null),
    [resolved, values, value],
  )
  const notice =
    resolved.kind === 'failed'
      ? '런타임 상태를 읽지 못해 상태 없이 보입니다.'
      : resolved.kind === 'value' && resolved.refreshError !== undefined
        ? RUNTIME_REFRESH_FAILED_NOTICE
        : offer !== null && offer.lanes.length === 0 && offer.runtimes.length === 0
            && LATER_READINESS.every((readiness) => offer[readiness].lanes.length === 0)
          ? NOTHING_ANSWERED_NOTICE
          : null

  // One element, so a field row that lays out its label and editor side by
  // side keeps its two columns when the notice shows.
  return html`
    <div className="kp-runtime-target">
      <select
        ref=${props.selectRef}
        className=${props.className}
        aria-label=${props.control ? undefined : props.label}
        ...${props.control}
        disabled=${props.disabled ?? false}
        value=${value}
        onChange=${(event: SyntheticEvent) => props.onChange((event.currentTarget as HTMLSelectElement).value)}
      >
        ${(props.emptySelectable || value === '') && html`
          <option value="" disabled=${!props.emptySelectable}>${props.emptyLabel}</option>
        `}
        ${offer === null
          ? values.map((id) => html`<option key=${id} value=${id}>${id}</option>`)
          : offeredOptions(offer)}
      </select>
      ${notice !== null && html`<div className="kp-roster-sub" role="status">${notice}</div>`}
    </div>
  `
}

/** A lane option: its name, the models it walks when the document knows
 *  them, and why it is not known to answer when it is not. */
function laneOptionLabel(lane: TargetLane): string {
  const reason = targetNotAnsweringReason({ kind: 'lane', lane })
  return [lane.id, laneModelsLabel(lane), reason ?? ''].filter((part) => part !== '').join(' · ')
}

function laneGroup(label: string, lanes: readonly TargetLane[]) {
  return lanes.length > 0 && html`
    <optgroup label=${label}>
      ${lanes.map((lane) => html`<option key=${lane.id} value=${lane.id}>${laneOptionLabel(lane)}</option>`)}
    </optgroup>
  `
}

/** The held value when the offer leaves it out, then the lanes and runtimes
 *  known to answer, then the other declared lanes by readiness. A select must
 *  hold an option for its value, so a held value the groups leave out stays
 *  as one option that says why. */
function offeredOptions(offer: RuntimeTargetOffer) {
  const offered = new Set([
    ...offer.lanes.map((lane) => lane.id),
    ...offer.runtimes.map((rt) => rt.id),
    ...LATER_READINESS.flatMap((readiness) => offer[readiness].lanes.map((lane) => lane.id)),
  ])
  const held = offer.current !== null && !offered.has(targetChoiceId(offer.current)) ? offer.current : null
  const heldReason = held === null ? null : targetNotAnsweringReason(held)
  return html`
    ${held !== null && html`
      <option value=${targetChoiceId(held)}>
        ${targetChoiceLabel(held)}${heldReason === null ? '' : ` · ${heldReason}`}
      </option>
    `}
    ${laneGroup('레인', offer.lanes)}
    ${offer.runtimes.length > 0 && html`
      <optgroup label="런타임">
        ${offer.runtimes.map((rt) => html`
          <option key=${rt.id} value=${rt.id}>${targetChoiceLabel({ kind: 'runtime', runtime: rt })}</option>
        `)}
      </optgroup>
    `}
    ${LATER_READINESS.map((readiness) => laneGroup(`레인 · ${readinessLabel(readiness)}`, offer[readiness].lanes))}
  `
}
