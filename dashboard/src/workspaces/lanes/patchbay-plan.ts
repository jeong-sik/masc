import type { GoalItem } from '../work/types'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { cableSignature, renderPatchToml, type PatchbayCable, type PatchbayPatch } from '../../patchbay/patchbay-model'
import type { PlanAnswer, PlanChangeIds } from '../../api/patchbay-plan-wire'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'

export type Proposal = Extract<PlanAnswer, { kind: 'proposed' }>

interface ConnectionEdits {
  readonly added: readonly PatchbayCable[]
  readonly removed: readonly PatchbayCable[]
}

export interface CheckedPlan extends ConnectionEdits {
  readonly patch: PatchbayPatch
  readonly sincePrevious: (ConnectionEdits & { readonly before: PatchbayPatch }) | null
  readonly explanation: string
  readonly note: string | null
  readonly activationBlocked: string | null
}

/** Only the plan the user can see and edit is sent. Linked conversations,
 * evidence, approval comments and attachments stay out of the turn. */
export function goalPlan(goal: Pick<GoalItem, 'title' | 'id' | 'measureText' | 'procedure'>): string {
  return [`${goal.title} (${goal.id})`, goal.measureText, goal.procedure].filter((line) => line.trim()).join('\n\n')
}

/** The server matches routes (including equivalent gate expressions).
 * Resolve its two id lists against their own documents. Never use a
 * provisional id to match a route across two suggestions. */
function previousChanges(
  before: PatchbayPatch | null,
  after: PatchbayPatch,
  ids: PlanChangeIds | null,
): Result<CheckedPlan['sincePrevious'], string> {
  if (before === null && ids === null) return ok(null)
  const problem = '비교 정보가 일치하지 않아 반영하지 않았습니다. 작성한 글은 남아 있습니다.'
  if (!before || !ids || before.id !== after.id) return err(problem)
  const resolve = (patch: PatchbayPatch, keys: readonly string[]) => {
    const selected = new Set(keys)
    const rows = patch.cables.filter(cable => selected.has(cable.id))
    return selected.size === keys.length && rows.length === keys.length ? rows : null
  }
  const removed = resolve(before, ids.removed)
  const added = resolve(after, ids.added)
  if (!added || !removed || (!added.length && !removed.length)
    || before.cables.length - removed.length !== after.cables.length - added.length) return err(problem)
  return ok({ before, added, removed })
}

export function reviewedConnections(
  base: PatchbayPatch,
  projected: PatchbayPatch,
  proposal: Proposal,
  previous: PatchbayPatch | null = null,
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
  const step = previousChanges(previous, patch, proposal.sincePrevious)
  if (!step.ok) return step
  return ok({ patch, added, removed, sincePrevious: step.value,
    explanation: proposal.explanation, note: proposal.note, activationBlocked: proposal.activationBlocked })
}

export async function readCheckedPlan(
  view: NonNullable<PatchbayTransport['viewDraft']>,
  base: PatchbayPatch,
  proposal: Proposal,
  previous: PatchbayPatch | null,
  signal: AbortSignal,
): Promise<Result<CheckedPlan, string | ApiError>> {
  const result = await view(base.id, proposal.toml, signal)
  if (!result.ok) return err(result.error)
  if (result.value.kind === 'validation_failure') return err(result.value.reason)
  return reviewedConnections(base, result.value.patch, proposal, previous)
}
