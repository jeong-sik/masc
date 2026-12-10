/**
 * What narrows a cable's firing, as a lane card writes it beside the cable: the signals the cable lets
 * through (`when`), whether it leaves out whoever raised the event (`exclude_actor`), and the gate it
 * must pass (`gate`). A cable with none of them fires for every event of its source jack, and its row
 * says nothing more.
 *
 * The settings are read with the rack's parsers (`parseFilterExpr`, `parseGateExpr`) and worded by the
 * two functions the rack describes an expression with (`humanFilterLabel`, `humanGateLabel`), which is
 * how the rack's status line words the gate of the same cable. The rack's editor names the kinds in its
 * own select options, and those are other words.
 */

import { cableEndsOf, type CableEnd, type ReachCable } from './lane-patch-reach'
import type { LaneCableFields } from './lanes-patch-links'
import { humanFilterLabel, humanGateLabel, parseFilterExpr, parseGateExpr } from './patchbay-model'

export type LaneCableConditionKind = 'signals' | 'gate' | 'actor'

export interface LaneCableCondition {
  readonly kind: LaneCableConditionKind
  readonly label: string
  /** The setting as a patch file writes it, for the hover. */
  readonly setting: string
}

/** The rack's label of the button that sets `exclude_actor`. */
const EXCLUDE_ACTOR_LABEL = '작성자 본인 제외'

/**
 * The signals a `when` filter lets through, or null for one that lets every signal through. A filter on
 * one Goal is written with the Goal's title when the list holds that Goal, with its id otherwise.
 */
function signalsLabel(filter: string, goalTitleOf: (goalId: string) => string | null): string | null {
  const parsed = parseFilterExpr(filter)
  switch (parsed.kind) {
    case 'any':
      return null
    case 'goal':
      return parsed.value === '' ? parsed.raw : `목표 「${goalTitleOf(parsed.value) ?? parsed.value}」 신호만`
    case 'tool':
      return parsed.value === '' ? parsed.raw : `도구 ${parsed.value} 신호만`
    case 'verdict_approved':
    case 'verdict_rejected':
    case 'has_ref_task':
    case 'has_ref_goal':
    case 'has_ref_artifact':
    case 'has_ref_verification':
    case 'has_ref_addon_output':
    case 'custom':
      return humanFilterLabel(parsed.raw)
  }
}

/**
 * Whether the server leaves the author out of a cable that ends here. It reads `exclude_actor` when it
 * delivers to a Keeper's inbox and when it picks among the members of a group, and at no other end, so
 * the setting narrows nothing on a cable that ends elsewhere. An end no one could read names no one.
 */
function authorIsLeftOutAt(sink: CableEnd | null): boolean {
  if (sink === null) return false
  switch (sink.kind) {
    case 'keeper':
    case 'group':
      return true
    case 'addon':
    case 'goal':
    case 'outside':
      return false
  }
}

/** The conditions of a cable in the order a patch file writes them: `when`, `exclude_actor`, `gate`. */
export function laneCableConditions(
  cable: Pick<LaneCableFields, 'whenFilter' | 'excludeActor' | 'gate'> & ReachCable,
  goalTitleOf: (goalId: string) => string | null,
): readonly LaneCableCondition[] {
  const conditions: LaneCableCondition[] = []
  const signals = signalsLabel(cable.whenFilter, goalTitleOf)
  if (signals !== null) {
    conditions.push({ kind: 'signals', label: signals, setting: `when = ${cable.whenFilter.trim()}` })
  }
  if (cable.excludeActor && authorIsLeftOutAt(cableEndsOf(cable).sink)) {
    conditions.push({ kind: 'actor', label: EXCLUDE_ACTOR_LABEL, setting: 'exclude_actor = true' })
  }
  if (parseGateExpr(cable.gate).kind !== 'always_open') {
    conditions.push({
      kind: 'gate',
      label: `통과 조건: ${humanGateLabel(cable.gate)}`,
      setting: `gate = ${(cable.gate ?? '').trim()}`,
    })
  }
  return conditions
}
