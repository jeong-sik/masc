/** A short undo history for this editor session. Only the server advances a
 * revision. A snapshot is usable strictly on its direct successor. */
import { sessionEpoch } from '../../core/auth'
import { cablesWithActivity } from './patchbay-cable-activity'
import {
  cableSignature, createEmptyPatch, patchRequiresOperatorAuthority, renderPatchToml,
  type PatchbayPatch,
} from './patchbay-model'
import { patchWriteBase } from './patchbay-rack-writes'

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

function sameAuthority(left: PatchbayPatch, right: PatchbayPatch): boolean {
  return left.access?.owner?.id === right.access?.owner?.id
    && patchRequiresOperatorAuthority(left) === patchRequiresOperatorAuthority(right)
}

export function rememberReplaced(
  listed: PatchbayPatch | undefined, replaced: string | undefined, saved: PatchbayPatch,
): void {
  if (listed && listed.id === saved.id && listed.revision === replaced && replaced && saved.revision
    && sameAuthority(listed, saved) && listed.access?.editable !== false && saved.access?.editable !== false) {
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
): readonly Version[] {
  const start = patchWriteBase(draft, isNew)
  if (!start || stored?.access?.editable === false) return []
  if (start.creating ? stored !== null : stored?.id !== draft.id || stored.revision !== start.revision) return []
  const choices: Version[] = []
  const rendered = new Set<string>()
  const take = (version: Version) => {
    if (version.document.id !== draft.id || !sameAuthority(version.document, draft)) return
    if (rendered.size === 0) rendered.add(renderPatchToml(draft))
    const text = renderPatchToml(version.document)
    if (rendered.has(text)) return
    rendered.add(text)
    choices.push(version)
  }
  const plan = draft.editBase && beforePlan.get(draft.editBase)
  if (dirty && plan && plan.revision === (start.revision ?? null)) {
    take({ kind: 'plan', name: '제안 반영 전 초안', document: plan.before })
  }
  if (dirty && stored) take({ kind: 'base', name: '현재 저장본', document: stored })
  if (stored) {
    const last = previous.get(stored.id)
    if (last && last.successor === start.revision) {
      take({ kind: 'previous', name: '직전 저장본', document: last.before })
    }
  } else if (start.creating && dirty && draft.cables.length > 0) {
    take({ kind: 'empty', name: '새 빈 패치', document: createEmptyPatch(draft.id) })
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

/** Like saved activity, a comparison in the editor distinguishes cable ids.
 * Replacing a cable may affect its operation record even on the same route. */
export function connectionEdits(before: PatchbayPatch, after: PatchbayPatch) {
  const absent = (left: PatchbayPatch, right: PatchbayPatch) => {
    const others = new Set(right.cables.map(cableSignature))
    return left.cables.filter((cable) => !others.has(cableSignature(cable)))
  }
  return { added: absent(after, before), removed: absent(before, after) }
}
