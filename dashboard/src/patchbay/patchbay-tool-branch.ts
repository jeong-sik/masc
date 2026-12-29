import { EFFECT_FILTER_PREFIX, parseEffectFilter } from './patchbay-effect-filter'
import { cableSignature, type PatchbayCable, type PatchbayJudge } from './patchbay-model'

/** The same partition drives the preview and the two filters written to the draft.
 *  Only the server knows the full set of effects that "any" covers. */
export function splitToolScope(source: PatchbayCable, effect: string, effects: readonly string[]) {
  const filter = parseEffectFilter(source.whenFilter)
  if (!source.judge || filter.kind === 'unreadable') return null
  const covered = filter.kind === 'every' ? effects : filter.effects
  if (!covered.includes(effect) || covered.some(item => !effects.includes(item))
    || new Set(covered).size !== covered.length) return null
  const remaining = covered.filter(item => item !== effect)
  if (!remaining.length) return null
  return {
    kind: 'split' as const, source, judge: source.judge, effect, remaining, expandsAny: filter.kind === 'every',
    // A draft judge must not silently move onto a replaced wire after a refresh.
    key: JSON.stringify([cableSignature(source), effect, remaining]),
  }
}

export type ToolSplit = NonNullable<ReturnType<typeof splitToolScope>>

export interface ToolConnection {
  readonly keeper: string
  readonly judge: string | PatchbayJudge
  readonly route: { readonly kind: 'single'; readonly effect: string } | ToolSplit
}

/** Start with a fresh cable. Copy the condition and delivery settings, never the
 *  original's observations. The other effects keep the old ID and judge. */
export function toolBranch(wire: PatchbayCable, { route, judge }: Pick<ToolConnection, 'route' | 'judge'>) {
  const added = {
    ...wire, whenFilter: EFFECT_FILTER_PREFIX + route.effect,
    judge: typeof judge === 'string' ? judge : judge.id,
    ...(route.kind === 'split' && { gate: route.source.gate, wake: route.source.wake, excludeActor: route.source.excludeActor }),
  }
  return {
    added,
    append: (cables: readonly PatchbayCable[]) => {
      const kept = route.kind === 'single' ? cables : cables.map(cable => cable.id === route.source.id
        ? { ...cable, whenFilter: EFFECT_FILTER_PREFIX + route.remaining.join(',') } : cable)
      return [...kept, added]
    },
  }
}
