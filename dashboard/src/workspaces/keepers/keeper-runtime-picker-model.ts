/**
 * What the Keeper runtime picker offers (Keeper config tab, a `runtime_target`
 * field).
 *
 * The schema lists every declared lane and every enabled runtime, a few
 * hundred values, most of them runtimes no Keeper has called yet. A person on
 * this field decides one thing: switch to something that works, or not. So the
 * picker offers only what is known to answer: a runtime the server has seen
 * answer (standing `verified`), and a lane with at least one such runtime.
 * Held-back, never-answered and undocumented values are not offered here; the
 * value the field holds is described whatever it is. Standing comes from the
 * resolved runtime document (GET /api/v1/runtime/resolved).
 */

import type { RuntimeResolution, RuntimeResolvedPayload, RuntimeStanding } from '../runtime/types'

export interface PickerRuntime {
  readonly id: string
  readonly model: string
  /** Provider display name: prose for people. */
  readonly provider: string
  /** The `[providers.<id>]` key operators name accounts by. */
  readonly providerId: string
  readonly standing: RuntimeStanding
}

export interface PickerLane {
  readonly id: string
  /** The candidates the document names, head first. */
  readonly runtimes: readonly PickerRuntime[]
}

export type PickerChoice =
  | { readonly kind: 'lane'; readonly lane: PickerLane }
  | { readonly kind: 'runtime'; readonly runtime: PickerRuntime }
  | { readonly kind: 'unknown'; readonly id: string }

export interface RuntimePickerView {
  /** The value the field holds; `null` when it holds nothing. */
  readonly current: PickerChoice | null
  /** The value the Keeper's config holds; `null` when it holds nothing. */
  readonly saved: PickerChoice | null
  /** Declared lanes with at least one verified runtime. */
  readonly lanes: readonly PickerLane[]
  /** Verified runtimes. */
  readonly runtimes: readonly PickerRuntime[]
}

export function choiceId(choice: PickerChoice): string {
  switch (choice.kind) {
    case 'lane':
      return choice.lane.id
    case 'runtime':
      return choice.runtime.id
    case 'unknown':
      return choice.id
  }
}

export function runtimeIsVerified(rt: PickerRuntime): boolean {
  return rt.standing.state === 'verified'
}

export function laneHasVerified(lane: PickerLane): boolean {
  return lane.runtimes.some(runtimeIsVerified)
}

function pickerRuntime(rt: RuntimeResolution): PickerRuntime {
  return { id: rt.id, model: rt.model, provider: rt.provider, providerId: rt.provider_id, standing: rt.standing }
}

function runtimeMatches(rt: PickerRuntime, needle: string): boolean {
  return [rt.id, rt.model, rt.provider, rt.providerId].some((text) => text.toLowerCase().includes(needle))
}

/** A lane matches by its own name or through one of its runtimes. */
function laneMatches(lane: PickerLane, needle: string): boolean {
  return lane.id.toLowerCase().includes(needle) || lane.runtimes.some((rt) => runtimeMatches(rt, needle))
}

/** What the picker offers from the schema's choices. `query` filters the
 *  offer by name; the current and saved values are described whatever it is. */
export function runtimePickerView(
  choices: readonly string[],
  resolved: RuntimeResolvedPayload,
  value: { readonly current: string; readonly saved: string },
  query: string,
): RuntimePickerView {
  const runtimes = new Map(resolved.runtimes.map((rt) => [rt.id, pickerRuntime(rt)] as const))
  const declaredLanes = new Map(
    resolved.lanes.filter((lane) => lane.declared).map((lane) => [lane.id, lane] as const),
  )

  // A declared lane wins over a runtime of the same name: the lane is what a
  // Keeper assigned to that name walks.
  const describe = (id: string): PickerChoice => {
    const lane = declaredLanes.get(id)
    if (lane !== undefined) {
      const known = lane.runtime_ids.flatMap((rid) => {
        const rt = runtimes.get(rid)
        return rt === undefined ? [] : [rt]
      })
      return { kind: 'lane', lane: { id, runtimes: known } }
    }
    const rt = runtimes.get(id)
    return rt === undefined ? { kind: 'unknown', id } : { kind: 'runtime', runtime: rt }
  }

  const needle = query.trim().toLowerCase()
  const lanes: PickerLane[] = []
  const verifiedRuntimes: PickerRuntime[] = []
  for (const id of choices) {
    const choice = describe(id)
    switch (choice.kind) {
      case 'lane':
        if (laneHasVerified(choice.lane) && (needle === '' || laneMatches(choice.lane, needle))) lanes.push(choice.lane)
        break
      case 'runtime':
        if (runtimeIsVerified(choice.runtime) && (needle === '' || runtimeMatches(choice.runtime, needle))) {
          verifiedRuntimes.push(choice.runtime)
        }
        break
      case 'unknown':
        break
    }
  }

  return {
    current: value.current === '' ? null : describe(value.current),
    saved: value.saved === '' ? null : describe(value.saved),
    lanes,
    runtimes: verifiedRuntimes,
  }
}
