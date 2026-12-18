/**
 * What a runtime field offers: a Keeper's runtime, the default route, a media
 * override.
 *
 * A person on such a field mostly switches to something that works. So a field
 * leads with what is known to answer: a runtime the server has seen answer
 * (standing `verified`, RFC
 * quotas-says-who-works-what-is-usable-and-when-limits-free D4), and a declared
 * lane with at least one such runtime.
 *
 * What is not known to answer is offered apart, with its reason. The server
 * keeps answers in process memory, so after a restart nothing reads verified,
 * and a runtime never called (a new account, a lane just edited) never would:
 * hiding them left a field nothing to pick. Undocumented values are not
 * offered; the value a field holds is described whatever it is. Standing
 * comes from GET /api/v1/runtime/resolved.
 */

import { standingShortLabel } from './standing-view'
import type { RuntimeResolution, RuntimeResolvedPayload, RuntimeStanding } from './types'

const UNKNOWN_STANDING = '상태 모름'
const NO_ANSWERING_RUNTIME = '확인된 런타임 없음'
/** How many distinct models a lane line names before it counts the rest. */
const LANE_MODELS_SHOWN = 3

export interface TargetRuntime {
  readonly id: string
  readonly model: string
  /** Provider display name: prose for people. */
  readonly provider: string
  /** The `[providers.<id>]` key operators name accounts by. */
  readonly providerId: string
  readonly standing: RuntimeStanding
}

export interface TargetLane {
  readonly id: string
  /** The candidates the document names, head first. */
  readonly runtimes: readonly TargetRuntime[]
}

export type TargetChoice =
  | { readonly kind: 'lane'; readonly lane: TargetLane }
  | { readonly kind: 'runtime'; readonly runtime: TargetRuntime }
  | { readonly kind: 'unknown'; readonly id: string }

export interface RuntimeTargetOffer {
  /** The value the field holds; `null` when it holds nothing. */
  readonly current: TargetChoice | null
  /** The value the config holds; `null` when it holds nothing. */
  readonly saved: TargetChoice | null
  /** Declared lanes with at least one runtime known to answer. */
  readonly lanes: readonly TargetLane[]
  /** Runtimes known to answer. */
  readonly runtimes: readonly TargetRuntime[]
  /** Declared lanes with no runtime known to answer. */
  readonly unconfirmedLanes: readonly TargetLane[]
  /** Runtimes not known to answer. */
  readonly unconfirmedRuntimes: readonly TargetRuntime[]
}

export function targetChoiceId(choice: TargetChoice): string {
  switch (choice.kind) {
    case 'lane':
      return choice.lane.id
    case 'runtime':
      return choice.runtime.id
    case 'unknown':
      return choice.id
  }
}

export function runtimeAnswers(rt: { readonly standing: RuntimeStanding }): boolean {
  return rt.standing.state === 'verified'
}

export function laneAnswers(lane: TargetLane): boolean {
  return lane.runtimes.some(runtimeAnswers)
}

/** A value in plain words: a lane by its name, a runtime by its model and
 *  account, an undocumented value by itself. */
export function targetChoiceLabel(choice: TargetChoice): string {
  switch (choice.kind) {
    case 'lane':
      return choice.lane.id
    case 'runtime':
      return `${choice.runtime.model} (${choice.runtime.provider})`
    case 'unknown':
      return choice.id
  }
}

/** The models a lane walks, head first, each named once: what the lane is,
 *  whatever its name says. Empty when the document knows none of them. */
export function laneModelsLabel(lane: TargetLane): string {
  const models = [...new Set(lane.runtimes.map((rt) => rt.model))]
  const shown = models.slice(0, LANE_MODELS_SHOWN).join(' → ')
  const rest = models.length - LANE_MODELS_SHOWN
  return rest > 0 ? `${shown} 외 ${rest}개` : shown
}

/** Why a value is not known to answer, or `null` when it is. */
export function targetNotAnsweringReason(choice: TargetChoice): string | null {
  switch (choice.kind) {
    case 'lane':
      return laneAnswers(choice.lane) ? null : NO_ANSWERING_RUNTIME
    case 'runtime':
      return runtimeAnswers(choice.runtime) ? null : standingShortLabel(choice.runtime.standing)
    case 'unknown':
      return UNKNOWN_STANDING
  }
}

function targetRuntime(rt: RuntimeResolution): TargetRuntime {
  return { id: rt.id, model: rt.model, provider: rt.provider, providerId: rt.provider_id, standing: rt.standing }
}

function runtimeMatches(rt: TargetRuntime, needle: string): boolean {
  return [rt.id, rt.model, rt.provider, rt.providerId].some((text) => text.toLowerCase().includes(needle))
}

/** A lane matches by its own name or through one of its runtimes. */
function laneMatches(lane: TargetLane, needle: string): boolean {
  return lane.id.toLowerCase().includes(needle) || lane.runtimes.some((rt) => runtimeMatches(rt, needle))
}

/** Describes a field value from the runtime document. A declared lane wins
 *  over a runtime of the same name: the lane is what a Keeper assigned to
 *  that name walks. The document also lists the bare runtime ids assignments
 *  resolve through as lanes not declared; those are the runtimes they name. */
export function describeRuntimeTarget(resolved: Pick<RuntimeResolvedPayload, 'runtimes' | 'lanes'>): (id: string) => TargetChoice {
  const runtimes = new Map(resolved.runtimes.map((rt) => [rt.id, targetRuntime(rt)] as const))
  const declaredLanes = new Map(
    resolved.lanes.filter((lane) => lane.declared).map((lane) => [lane.id, lane] as const),
  )
  return (id) => {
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
}

/** What a field offers from its values, split by whether each is known to
 *  answer. `query` filters both by name; the current and saved values are
 *  described whatever it is. */
export function runtimeTargetOffer(
  choices: readonly string[],
  resolved: Pick<RuntimeResolvedPayload, 'runtimes' | 'lanes'>,
  value: { readonly current: string; readonly saved: string },
  query: string,
): RuntimeTargetOffer {
  const describe = describeRuntimeTarget(resolved)
  const needle = query.trim().toLowerCase()
  const lanes: TargetLane[] = []
  const answering: TargetRuntime[] = []
  const unconfirmedLanes: TargetLane[] = []
  const unconfirmedRuntimes: TargetRuntime[] = []
  for (const id of choices) {
    const choice = describe(id)
    switch (choice.kind) {
      case 'lane':
        if (needle !== '' && !laneMatches(choice.lane, needle)) break
        if (laneAnswers(choice.lane)) lanes.push(choice.lane)
        else unconfirmedLanes.push(choice.lane)
        break
      case 'runtime':
        if (needle !== '' && !runtimeMatches(choice.runtime, needle)) break
        if (runtimeAnswers(choice.runtime)) answering.push(choice.runtime)
        else unconfirmedRuntimes.push(choice.runtime)
        break
      case 'unknown':
        break
    }
  }

  return {
    current: value.current === '' ? null : describe(value.current),
    saved: value.saved === '' ? null : describe(value.saved),
    lanes,
    runtimes: answering,
    unconfirmedLanes,
    unconfirmedRuntimes,
  }
}
