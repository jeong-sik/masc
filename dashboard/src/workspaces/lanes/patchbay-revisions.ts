/** A short undo history for this editor session. Only the server advances a
 * revision. A snapshot is usable strictly on its direct successor. */
import { sessionEpoch } from '../../core/auth'
import { cablesWithActivity } from './patchbay-cable-activity'
import { currentPatchEdit, samePatchAuthority } from './patchbay-edit-rights'
import {
  cableSignature, createEmptyPatch, patchRequiresOperatorAuthority, renderPatchToml,
  type PatchbayCable, type PatchbayPatch,
} from '../../patchbay/patchbay-model'

interface Previous {
  readonly before: PatchbayPatch
  readonly successor: string
}

type Edit = NonNullable<PatchbayPatch['editBase']>
type BeforePlan = { readonly before: PatchbayPatch; readonly revision: string | null }
const previous = new Map<string, Previous>()
let beforePlan = new WeakMap<Edit, BeforePlan>()
sessionEpoch.subscribe(() => {
  previous.clear()
  beforePlan = new WeakMap()
})

export function rememberBeforePlan(draft: PatchbayPatch): void {
  if (draft.editBase) {
    beforePlan.set(draft.editBase, { before: draft, revision: draft.editBase.current?.revision ?? null })
  }
}

export function forgetPreviousSave(id: string): void {
  previous.delete(id)
}

export function rememberReplaced(
  listed: PatchbayPatch | undefined, replaced: string | undefined, saved: PatchbayPatch,
): void {
  if (listed && listed.id === saved.id && listed.revision === replaced && replaced && saved.revision
    && samePatchAuthority(listed, saved) && listed.access?.editable !== false && saved.access?.editable !== false) {
    if (saved.revision !== replaced) previous.set(saved.id, { before: listed, successor: saved.revision })
  } else {
    forgetPreviousSave(saved.id)
  }
}

export interface Version {
  readonly kind: 'plan' | 'base' | 'previous' | 'empty'
  readonly name: string
  readonly document: PatchbayPatch
}

export function versionsFor(
  draft: PatchbayPatch, stored: PatchbayPatch | null, dirty: boolean, isNew: boolean,
  preferSaved = false,
): readonly Version[] {
  const start = currentPatchEdit(draft, isNew, stored)
  if (!start) return []
  const choices: Version[] = []
  const rendered = new Set<string>()
  const take = (version: Version) => {
    if (version.document.id !== draft.id || !samePatchAuthority(version.document, draft)) return
    if (rendered.size === 0) rendered.add(renderPatchToml(draft))
    const text = renderPatchToml(version.document)
    if (rendered.has(text)) return
    rendered.add(text)
    choices.push(version)
  }
  // A plan applied to an untouched patch has the same starting point as
  // the saved file. Deduplicate under the label the user came to review.
  const baseline: Version | null = stored
    ? { kind: 'base', name: '현재 저장본', document: stored }
    : start.creating && draft.cables.length > 0
      ? { kind: 'empty', name: '새 빈 패치', document: createEmptyPatch(draft.id) }
      : null
  if (dirty && preferSaved && baseline) take(baseline)
  const plan = draft.editBase && beforePlan.get(draft.editBase)
  if (dirty && plan && plan.revision === (start.revision ?? null)) {
    take({ kind: 'plan', name: '제안 반영 전 초안', document: plan.before })
  }
  if (dirty && !preferSaved && baseline) take(baseline)
  if (stored) {
    const last = previous.get(stored.id)
    if (last && last.successor === start.revision) {
      take({ kind: 'previous', name: '직전 저장본', document: last.before })
    }
  }
  return choices
}

/** Prepare the selected content for a new conditional save. It can never
 * restore the old revision, its permissions, or its delivery observations. */
export function asCurrentDraft(
  draft: PatchbayPatch, stored: PatchbayPatch | null, version: Version,
): PatchbayPatch {
  const prior = version.document
  const judges = prior.judges ?? []
  const outsideText = prior.outsideText ?? []
  const next: PatchbayPatch = {
    ...prior,
    id: draft.id,
    revision: stored?.revision,
    editBase: draft.editBase,
    access: stored?.access,
    operatorAuthority: draft.operatorAuthority,
    layout: undefined,
    selfRunningLoop: undefined,
    cables: cablesWithActivity(prior.cables, stored?.cables ?? []),
    judges, outsideText,
    clearedJudges: judges.length === 0 && !!stored?.judges?.length,
    clearedOutsideText: outsideText.length === 0 && !!stored?.outsideText?.length,
  }
  return { ...next, toml: renderPatchToml(next) }
}

export interface CableEdit {
  readonly before: PatchbayCable
  readonly after: PatchbayCable
}

/** As in the passage log, a connection keeps its identity when its options
 * change. A different id or pair of endpoints starts a different history. */
export function connectionEdits(before: PatchbayPatch, after: PatchbayPatch) {
  const remaining = new Map(before.cables.map(cable => [cable.id, cable]))
  const added: PatchbayCable[] = []
  const modified: CableEdit[] = []
  for (const cable of after.cables) {
    const prior = remaining.get(cable.id)
    if (!prior || prior.fromJack !== cable.fromJack || prior.toJack !== cable.toJack) {
      added.push(cable)
      continue
    }
    remaining.delete(cable.id)
    if (cableSignature(prior) !== cableSignature(cable)) modified.push({ before: prior, after: cable })
  }
  return { added, removed: [...remaining.values()], modified }
}

/** Only describe fields that belong to the patch document. A refresh can
 * change its layout, latest deliveries and access without editing it. */
export function changedSettings(before: PatchbayPatch, after: PatchbayPatch): string[] {
  const labels: string[] = []
  if ((before.name.trim() || before.id) !== (after.name.trim() || after.id)) labels.push('이름')
  if (before.description !== after.description) labels.push('설명')
  if (before.enabled !== after.enabled) labels.push('활성화')
  if (patchRequiresOperatorAuthority(before) !== patchRequiresOperatorAuthority(after)) labels.push('운영자 권한')
  if ((before.cover ?? null) !== (after.cover ?? null) || (before.archetype ?? null) !== (after.archetype ?? null)) {
    labels.push('표지')
  }
  const sections = {
    mounted: '모듈', bays: '단계 배치', utilities: '제어 모듈', walks: '작업 분리', judges: '심판', outsideText: '승인 규칙',
  } as const
  for (const key of Object.keys(sections) as (keyof typeof sections)[]) {
    if (before[key] !== after[key] && JSON.stringify(before[key] ?? []) !== JSON.stringify(after[key] ?? [])) {
      labels.push(sections[key])
    }
  }
  return labels
}
