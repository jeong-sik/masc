import type { GoalItem } from '../work/types'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { cableSignature, renderPatchToml, type PatchbayCable, type PatchbayPatch } from '../../patchbay/patchbay-model'
import type { PlanAnswer } from '../../api/patchbay-plan-wire'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'

export type Proposal = Extract<PlanAnswer, { kind: 'proposed' }>

export interface CheckedPlan {
  readonly patch: PatchbayPatch
  readonly added: readonly PatchbayCable[]
  readonly removed: readonly PatchbayCable[]
  readonly explanation: string
  readonly note: string | null
  readonly activationBlocked: string | null
}

/** Only the plan the user can see and edit is sent. Linked conversations,
 * evidence, approval comments and attachments stay out of the turn. */
export function goalPlan(goal: Pick<GoalItem, 'title' | 'id' | 'measureText' | 'procedure'>): string {
  return [`${goal.title} (${goal.id})`, goal.measureText, goal.procedure].filter((line) => line.trim()).join('\n\n')
}

export function reviewedConnections(
  base: PatchbayPatch,
  projected: PatchbayPatch,
  proposal: Proposal,
): Result<CheckedPlan, string> {
  const before = new Map(base.cables.map((cable) => [cable.id, cable]))
  const after = new Map(projected.cables.map((cable) => [cable.id, cable]))
  const added = projected.cables.filter((cable) => !before.has(cable.id))
  const removed = base.cables.filter((cable) => !after.has(cable.id))
  const unchanged = base.cables.every((cable) => {
    const next = after.get(cable.id)
    return !next || cableSignature(cable) === cableSignature(next)
  })
  const matches = (ids: readonly string[], cables: readonly PatchbayCable[]) => {
    const declared = new Set(ids)
    return declared.size === ids.length && ids.length === cables.length && cables.every((cable) => declared.has(cable.id))
  }
  if (base.id !== projected.id || !unchanged || base.enabled !== projected.enabled
    || before.size !== base.cables.length || after.size !== projected.cables.length
    || !matches(proposal.added, added) || !matches(proposal.removed, removed)
    || (added.length === 0 && removed.length === 0)) {
    return err('검사한 연결과 화면에 표시할 변경이 다릅니다. 다시 제안받아 주세요.')
  }
  // Preserve this editor's version and local fields, even when the projection
  // came with its own access, layout, or edited patch metadata.
  const next = { ...base, cables: [...base.cables.filter((cable) => after.has(cable.id)), ...added] }
  const patch = { ...next, toml: renderPatchToml(next) }
  return ok({ patch, added, removed, explanation: proposal.explanation, note: proposal.note, activationBlocked: proposal.activationBlocked })
}

export async function readCheckedPlan(
  view: NonNullable<PatchbayTransport['viewDraft']>,
  base: PatchbayPatch,
  proposal: Proposal,
  signal: AbortSignal,
): Promise<Result<CheckedPlan, string | ApiError>> {
  const result = await view(base.id, proposal.toml, signal)
  if (!result.ok) return err(result.error)
  if (result.value.kind === 'validation_failure') return err(result.value.reason)
  return reviewedConnections(base, result.value.patch, proposal)
}
