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
 * The rest is offered apart, grouped by readiness: not answered yet
 * (`untried`), resting until a stated time (`resting`), and `blocked`. The
 * server keeps answers in process memory, so after a restart nothing reads
 * verified and a runtime never called never would. A failed attempt reads
 * blocked until the runtime answers again, which takes someone calling it.
 * Hiding any group left a field no way to reach it but `runtime.toml`.
 * Standing is shown, never a gate: each field decides how far down the
 * groups it lists. Undocumented values are not offered; the value a field
 * holds is described whatever it is. Standing comes from
 * GET /api/v1/runtime/resolved.
 */

import { standingCauseLabel, standingShortLabel, standingStateLabel } from './standing-view'
import type { RuntimeResolution, RuntimeResolvedPayload, RuntimeStanding } from './types'

/** Where a lane or runtime stands for a field. A lane stands as its best
 *  candidate. */
export type TargetReadiness = 'answers' | 'untried' | 'resting' | 'blocked'

/** Best first: a lane stands as the first of its candidates in this order. */
const READINESS_RANK: Readonly<Record<TargetReadiness, number>> = { answers: 0, untried: 1, resting: 2, blocked: 3 }

const UNKNOWN_STANDING = '상태 모름'
/** A lane none of whose candidates the runtime document knows. */
export const NO_KNOWN_CANDIDATE = '쓸 수 있는 후보 없음'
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
  /** Not answered in this server process yet: after a restart, or never
   *  called. */
  readonly untried: TargetGroup
  /** Held back until a stated time. */
  readonly resting: TargetGroup
  /** Failed and not answered since, or refused by the account; a lane none of
   *  whose candidates the document knows. */
  readonly blocked: TargetGroup
}

/** The readiness groups after what answers, in the order a field lists them. */
export const LATER_READINESS = ['untried', 'resting', 'blocked'] as const
export type LaterReadiness = (typeof LATER_READINESS)[number]

/** A group's name: the standing state the rest of the dashboard calls it by. */
export function readinessLabel(readiness: LaterReadiness): string {
  switch (readiness) {
    case 'untried':
      return standingStateLabel('unverified')
    case 'resting':
      return standingStateLabel('deferred')
    case 'blocked':
      return standingStateLabel('blocked')
  }
}

export interface TargetGroup {
  readonly lanes: readonly TargetLane[]
  readonly runtimes: readonly TargetRuntime[]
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

export function runtimeReadiness(rt: { readonly standing: RuntimeStanding }): TargetReadiness {
  switch (rt.standing.state) {
    case 'verified':
      return 'answers'
    case 'unverified':
      return 'untried'
    case 'deferred':
      return 'resting'
    case 'blocked':
    case 'blocked_account':
      return 'blocked'
  }
}

/** The lane's best candidate, head first among equals; `null` when the
 *  document knows none of them. */
function laneBest(lane: TargetLane): TargetRuntime | null {
  let best: TargetRuntime | null = null
  for (const rt of lane.runtimes) {
    if (best === null || READINESS_RANK[runtimeReadiness(rt)] < READINESS_RANK[runtimeReadiness(best)]) best = rt
  }
  return best
}

/** A lane none of whose candidates the document knows cannot run: blocked. */
export function laneReadiness(lane: TargetLane): TargetReadiness {
  const best = laneBest(lane)
  return best === null ? 'blocked' : runtimeReadiness(best)
}

export function runtimeAnswers(rt: { readonly standing: RuntimeStanding }): boolean {
  return runtimeReadiness(rt) === 'answers'
}

export function laneAnswers(lane: TargetLane): boolean {
  return laneReadiness(lane) === 'answers'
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
    case 'lane': {
      const best = laneBest(choice.lane)
      if (best === null) return NO_KNOWN_CANDIDATE
      return runtimeAnswers(best) ? null : standingShortLabel(best.standing)
    }
    case 'runtime':
      return runtimeAnswers(choice.runtime) ? null : standingShortLabel(choice.runtime.standing)
    case 'unknown':
      return UNKNOWN_STANDING
  }
}

/** What a line under a readiness group adds to the group's name: the cause,
 *  when the standing has one. A blocked account without a stated cause says
 *  that it is the account (`standingShortLabel`). */
function groupLineDetail(standing: RuntimeStanding): string | null {
  if (standing.state === 'blocked_account') return standingShortLabel(standing)
  return standing.cause === null ? null : standingCauseLabel(standing.cause, standing.state)
}

export function targetGroupDetail(choice: TargetChoice): string | null {
  switch (choice.kind) {
    case 'lane': {
      const best = laneBest(choice.lane)
      return best === null ? NO_KNOWN_CANDIDATE : groupLineDetail(best.standing)
    }
    case 'runtime':
      return groupLineDetail(choice.runtime.standing)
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

/** What a field offers from its values, split by readiness. `query` filters
 *  every group by name; the current and saved values are described whatever
 *  it is. */
export function runtimeTargetOffer(
  choices: readonly string[],
  resolved: Pick<RuntimeResolvedPayload, 'runtimes' | 'lanes'>,
  value: { readonly current: string; readonly saved: string },
  query: string,
): RuntimeTargetOffer {
  const describe = describeRuntimeTarget(resolved)
  const needle = query.trim().toLowerCase()
  const lanes: Record<TargetReadiness, TargetLane[]> = { answers: [], untried: [], resting: [], blocked: [] }
  const runtimes: Record<TargetReadiness, TargetRuntime[]> = { answers: [], untried: [], resting: [], blocked: [] }
  for (const id of choices) {
    const choice = describe(id)
    switch (choice.kind) {
      case 'lane':
        if (needle === '' || laneMatches(choice.lane, needle)) lanes[laneReadiness(choice.lane)].push(choice.lane)
        break
      case 'runtime':
        if (needle === '' || runtimeMatches(choice.runtime, needle)) runtimes[runtimeReadiness(choice.runtime)].push(choice.runtime)
        break
      case 'unknown':
        break
    }
  }

  return {
    current: value.current === '' ? null : describe(value.current),
    saved: value.saved === '' ? null : describe(value.saved),
    lanes: lanes.answers,
    runtimes: runtimes.answers,
    untried: { lanes: lanes.untried, runtimes: runtimes.untried },
    resting: { lanes: lanes.resting, runtimes: runtimes.resting },
    blocked: { lanes: lanes.blocked, runtimes: runtimes.blocked },
  }
}
