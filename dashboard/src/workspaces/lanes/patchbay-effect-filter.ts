// A cable from `out.tool_input` says which kinds of tool call it takes. The server reads the same words
// (`Patchbay_toml`), and sends the kinds a cable can name (`outsideTextEffects`).
import { approvalRuleLabel } from '../../lib/patchbay-approval-labels'

export const EFFECT_FILTER_PREFIX = 'effect:'

type EffectFilter =
  | { readonly kind: 'every' }
  | { readonly kind: 'these'; readonly effects: readonly string[] }
  | { readonly kind: 'unreadable' }

export function parseEffectFilter(raw: string): EffectFilter {
  const value = raw.trim()
  if (value === '' || value === 'any') return { kind: 'every' }
  if (!value.startsWith(EFFECT_FILTER_PREFIX)) return { kind: 'unreadable' }
  const effects = value.slice(EFFECT_FILTER_PREFIX.length).split(',')
  if (effects.includes('') || new Set(effects).size !== effects.length) return { kind: 'unreadable' }
  return { kind: 'these', effects }
}

/** A cable takes a call by membership. The order in which the effects were picked does not matter. */
export function sameEffectFilter(left: string, right: string): boolean {
  if (left === right) return true
  const a = parseEffectFilter(left)
  const b = parseEffectFilter(right)
  switch (a.kind) {
    case 'every': return b.kind === 'every'
    case 'these': return b.kind === 'these' && a.effects.length === b.effects.length
      && a.effects.every(effect => b.effects.includes(effect))
    case 'unreadable': return false
  }
}

export function isEffectFilter(raw: string): boolean {
  return raw.trim().startsWith(EFFECT_FILTER_PREFIX)
}

export function effectFilterLabel(raw: string): string {
  const filter = parseEffectFilter(raw)
  switch (filter.kind) {
    case 'every': return '모든 호출'
    case 'these': return filter.effects.map(approvalRuleLabel).join(' 또는 ')
    case 'unreadable': return raw
  }
}
