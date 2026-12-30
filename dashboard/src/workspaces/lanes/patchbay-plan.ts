import type { GoalItem } from '../work/types'
import type { ApiError } from '../../core/transport'
import { err, ok, type Result } from '../../lib/result'
import { cableSignature, renderPatchToml, type PatchbayCable, type PatchbayPatch } from '../../patchbay/patchbay-model'
import type { PlanAnswer, PlanChangeIds, PlanDocument, PlanExample, PlanLine, PlanSample, ReviewedSelection } from '../../api/patchbay-plan-wire'
import type { PatchbayTransport } from '../../patchbay/patchbay-relay'

export type Proposal = Extract<PlanAnswer, { kind: 'proposed' }>

interface ConnectionEdits {
  readonly added: readonly PatchbayCable[]
  readonly removed: readonly PatchbayCable[]
}

export interface CheckedEdit extends ConnectionEdits {
  readonly patch: PatchbayPatch
  readonly activationBlocked: string | null
}

export interface CheckedPlan extends CheckedEdit {
  readonly base: PatchbayPatch
  readonly lines: readonly PlanLine[]
  readonly sources: ReadonlyMap<string, readonly PlanLine[]>
  readonly examples: readonly PlanExample[]
  readonly sincePrevious: (ConnectionEdits & { readonly before: PatchbayPatch }) | null
  readonly explanation: string
  readonly note: string | null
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

function checkedEdit(
  base: PatchbayPatch,
  projected: PatchbayPatch,
  proposal: PlanDocument,
): Result<CheckedEdit, string> {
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
    || (projected.enabled && proposal.activationBlocked !== null)
    || before.size !== base.cables.length || after.size !== projected.cables.length
    || !matches(proposal.added, added) || !matches(proposal.removed, removed)
    || (added.length === 0 && removed.length === 0)) {
    return err('검사한 연결과 화면에 표시할 변경이 다릅니다. 다시 제안받아 주세요.')
  }
  // Preserve this editor's version and local fields, even when the projection
  // came with its own access, layout, or edited patch metadata.
  return ok({ patch: applyChanges(base, added, removed), added, removed, activationBlocked: proposal.activationBlocked })
}

function applyChanges(base: PatchbayPatch, added: readonly PatchbayCable[], removed: readonly PatchbayCable[]) {
  const omit = new Set(removed.map(cable => cable.id))
  const next = { ...base, cables: [...base.cables.filter(cable => !omit.has(cable.id)), ...added] }
  return { ...next, toml: renderPatchToml(next) }
}

export function selectedDraft(plan: CheckedPlan, selected: ReadonlySet<string>) {
  const keep = (cable: PatchbayCable) => selected.has(cable.id)
  const added = plan.added.filter(keep)
  const removed = plan.removed.filter(keep)
  return { added, removed, patch: applyChanges(plan.base, added, removed) }
}

/** Server-issued references name positions in the person's messages.
 * A carried change points to a specific cable in the last proposal, even
 * when this proposal reused its id for another route. */
function planSources(proposal: Proposal, previous: CheckedPlan | null) {
  const { lines, links } = proposal.evidence
  const rows = new Map(lines.map(line => [line.id, line]))
  const pending = new Set([...proposal.added, ...proposal.removed])
  const sources = new Map<string, readonly PlanLine[]>()
  const used = new Set<string>()
  if (rows.size !== lines.length || previous?.lines.some(line => rows.get(line.id)?.text !== line.text)) return null
  for (const link of links) {
    if (!pending.delete(link.id)) return null
    if ('previousId' in link) {
      const prior = previous?.sources.get(link.previousId)
      const step = proposal.sincePrevious
      if (!prior || !previous || !step || used.has(link.previousId)) return null
      const survives = proposal.added.includes(link.id)
        ? previous.added.some(c => c.id === link.previousId) && !step.removed.includes(link.previousId)
          && !step.added.includes(link.id)
        : previous.removed.some(c => c.id === link.previousId) && link.id === link.previousId
      if (!survives) return null
      used.add(link.previousId)
      sources.set(link.id, prior)
    } else {
      const refs = link.sources.map(id => rows.get(id)).filter((line): line is PlanLine => line !== undefined)
      if (!refs.length || refs.length !== link.sources.length || new Set(refs).size !== refs.length) return null
      sources.set(link.id, refs)
    }
  }
  return pending.size ? null : sources
}

export function reviewedConnections(
  base: PatchbayPatch,
  projected: PatchbayPatch,
  proposal: Proposal,
  previous: CheckedPlan | null = null,
): Result<CheckedPlan, string> {
  const edit = checkedEdit(base, projected, proposal)
  if (!edit.ok) return edit
  const step = previousChanges(previous?.patch ?? null, edit.value.patch, proposal.sincePrevious)
  if (!step.ok) return step
  const sources = planSources(proposal, previous)
  if (sources === null) return err('요청과 연결의 근거가 일치하지 않아 반영하지 않았습니다.')
  const outputs = new Set([...base.cables, ...edit.value.added].map(c => c.fromJack))
  for (const example of proposal.examples) {
    if (!outputs.delete(example.from)) return err('제안에 없는 사건이거나 중복된 사건입니다.')
  }
  return ok({
    ...edit.value, base, sincePrevious: step.value, sources, lines: proposal.evidence.lines,
    examples: proposal.examples, explanation: proposal.explanation, note: proposal.note,
  })
}

export interface CheckedSelection extends CheckedEdit {
  readonly sample: ReviewedSelection['sample']
}

/** Server checks permissions, the stored revision, offered ports, delivery
 * and activation. The exact selection must also survive projection. */
export async function readCheckedSelection(
  view: NonNullable<PatchbayTransport['viewDraft']>,
  base: PatchbayPatch,
  selection: PatchbayPatch,
  requested: PlanSample | null,
  checked: ReviewedSelection,
  signal: AbortSignal,
): Promise<Result<CheckedSelection, string | ApiError>> {
  const result = await view(base.id, checked.toml, signal)
  if (!result.ok) return err(result.error)
  if (result.value.kind === 'validation_failure') return err(result.value.reason)
  const edit = checkedEdit(base, result.value.patch, checked)
  if (!edit.ok) return edit
  const expected = new Map(selection.cables.map(c => [c.id, cableSignature(c)]))
  const cables = edit.value.patch.cables
  if (expected.size !== cables.length || cables.some(c => expected.get(c.id) !== cableSignature(c))) {
    return err('검사 결과가 선택한 연결과 다릅니다. 선택을 확인해 주세요.')
  }
  const sample = checked.sample
  const matches = sample === null
    ? requested === null || checked.activationBlocked !== null
    : checked.activationBlocked === null && requested !== null && sample.from === requested.from
      && sample.actor === requested.actor && sample.producer === requested.producer
      && sample.toolName === requested.toolName && sample.goalId === requested.goalId
      && sample.effects.every(effect => effect.cables.length > 0 && effect.cables.every(id => expected.has(id)))
  if (!matches) return err('시험한 사건이나 연결이 다릅니다. 다시 검사해 주세요.')
  return ok({ ...edit.value, sample })
}

export async function readCheckedPlan(
  view: NonNullable<PatchbayTransport['viewDraft']>,
  base: PatchbayPatch,
  proposal: Proposal,
  previous: CheckedPlan | null,
  signal: AbortSignal,
): Promise<Result<CheckedPlan, string | ApiError>> {
  const result = await view(base.id, proposal.toml, signal)
  if (!result.ok) return err(result.error)
  if (result.value.kind === 'validation_failure') return err(result.value.reason)
  return reviewedConnections(base, result.value.patch, proposal, previous)
}
