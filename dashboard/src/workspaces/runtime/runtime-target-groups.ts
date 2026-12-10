/**
 * The values of a `runtime_target` field, grouped by the standing the server
 * gives each runtime (RFC quotas-says-who-works-what-is-usable-and-when-limits-free,
 * D4). Verified ones come first and blocked ones last; none is left out, and
 * inside a group the server's order stays. A lane's group is the best of its
 * candidates, and a lane held back names the cause of its first candidate in
 * that group, as a runtime does. Verified and unverified candidates come first in the walk, so a
 * lane that has one is listed there. Between deferred and blocked the order
 * follows the operator's wish to see blocked last, not the walk, which calls
 * a blocked runtime before a deferred one.
 */

import { standingCauseLabel, standingStateLabel } from './standing-view'
import type { RuntimeResolution, RuntimeResolvedPayload, StandingState } from './types'

const GROUP_ORDER = ['verified', 'unverified', 'deferred', 'blocked', 'unknown'] as const

/** `unknown` holds a value the runtime document does not describe. */
export type RuntimeTargetGroupKey = (typeof GROUP_ORDER)[number]

export interface RuntimeTargetOption {
  readonly value: string
  readonly label: string
}

export interface RuntimeTargetGroup {
  readonly key: RuntimeTargetGroupKey
  readonly label: string
  readonly options: readonly RuntimeTargetOption[]
}

function groupOfState(state: StandingState): RuntimeTargetGroupKey {
  switch (state) {
    case 'verified':
      return 'verified'
    case 'unverified':
      return 'unverified'
    case 'deferred':
      return 'deferred'
    case 'blocked_account':
    case 'blocked':
      return 'blocked'
  }
}

function groupLabel(key: RuntimeTargetGroupKey): string {
  switch (key) {
    case 'verified':
    case 'unverified':
    case 'deferred':
    case 'blocked':
      return standingStateLabel(key)
    case 'unknown':
      return '상태 모름'
  }
}

/** Why a runtime is held back, as the tail of its option; empty when it is not. */
function heldSuffix(runtime: RuntimeResolution): string {
  const { state, cause } = runtime.standing
  switch (state) {
    case 'blocked_account':
    case 'deferred':
    case 'blocked':
      return cause === null ? '' : ` · ${standingCauseLabel(cause, state)}`
    case 'verified':
    case 'unverified':
      return ''
  }
}

export function groupRuntimeTargets(
  values: readonly string[],
  resolved: Pick<RuntimeResolvedPayload, 'runtimes' | 'lanes'>,
): readonly RuntimeTargetGroup[] {
  const runtimes = new Map(resolved.runtimes.map((runtime) => [runtime.id, runtime]))
  // The document also lists, as lanes not declared, the bare runtime ids that
  // assignments resolve through: those are the runtimes they name. A declared
  // lane wins over a runtime of the same id, as the server resolves it.
  const lanes = new Map(resolved.lanes.filter((lane) => lane.declared).map((lane) => [lane.id, lane]))
  const described = values.map((value) => {
    const lane = lanes.get(value)
    if (lane !== undefined) {
      const candidates = lane.runtime_ids.flatMap((id) => {
        const runtime = runtimes.get(id)
        return runtime === undefined ? [] : [runtime]
      })
      const key =
        GROUP_ORDER.find((group) => candidates.some((runtime) => groupOfState(runtime.standing.state) === group)) ??
        'unknown'
      const best = candidates.find((runtime) => groupOfState(runtime.standing.state) === key)
      return { key, option: { value, label: `${value} (lane)${best === undefined ? '' : heldSuffix(best)}` } }
    }
    const runtime = runtimes.get(value)
    return runtime === undefined
      ? { key: 'unknown' as const, option: { value, label: value } }
      : { key: groupOfState(runtime.standing.state), option: { value, label: `${runtime.id}${heldSuffix(runtime)}` } }
  })
  return GROUP_ORDER.flatMap((key) => {
    const options = described.flatMap((item) => (item.key === key ? [item.option] : []))
    return options.length === 0 ? [] : [{ key, label: groupLabel(key), options }]
  })
}
