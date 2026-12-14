import { isRecord } from './type-guards'

/** What goes into a field of the provider's page: a fixed text, or this masc's callback address. */
export type OAuthSetupEntry =
  | { readonly kind: 'text'; readonly text: string }
  | { readonly kind: 'callback_url' }

/**
 * One thing the operator does on the provider's page, in the shape that page
 * shows it. `field` is the page's own label, spelled as the page spells it;
 * `say` is the instruction in the operator's words.
 */
export type OAuthSetupStep =
  | { readonly look: 'type_in'; readonly field: string; readonly button: string | null; readonly entry: OAuthSetupEntry; readonly say: string }
  | { readonly look: 'tick'; readonly field: string; readonly say: string }
  | { readonly look: 'press'; readonly field: string; readonly say: string }
  | { readonly look: 'copy_back'; readonly fields: readonly string[]; readonly say: string }

/** Where an operator makes a provider's OAuth app, the steps on that page, and what such an app cannot do. */
export interface OAuthClientSetup {
  readonly url: string
  readonly steps: readonly OAuthSetupStep[]
  readonly limits: readonly string[]
}

function text(v: unknown): string | null {
  return typeof v === 'string' && v.trim().length > 0 ? v : null
}

function decodeStep(raw: unknown): OAuthSetupStep | null {
  if (!isRecord(raw)) return null
  const say = text(raw.say)
  if (!say) return null
  switch (raw.look) {
    case 'type_in': {
      const field = text(raw.field)
      if (!field) return null
      const value = text(raw.value)
      const entry: OAuthSetupEntry | null = value !== null && raw.value_from === undefined
        ? { kind: 'text', text: value }
        : value === null && raw.value_from === 'callback_url'
          ? { kind: 'callback_url' }
          : null
      if (!entry) return null
      return { look: 'type_in', field, button: text(raw.button), entry, say }
    }
    case 'tick':
    case 'press': {
      const field = text(raw.field)
      return field ? { look: raw.look, field, say } : null
    }
    case 'copy_back': {
      if (!Array.isArray(raw.fields)) return null
      const fields = raw.fields.flatMap(f => {
        const field = text(f)
        return field ? [field] : []
      })
      if (fields.length === 0 || fields.length !== raw.fields.length) return null
      return { look: 'copy_back', fields, say }
    }
    default:
      return null
  }
}

// The server only declares an https:// page. Anything else is not a guide
// this screen should send an operator to. A step this screen cannot draw
// drops the whole guide: half the steps would lead the operator to a page
// that fails at the step left out.
export function decodeOAuthClientSetup(raw: unknown): OAuthClientSetup | undefined {
  if (!isRecord(raw) || typeof raw.url !== 'string' || !raw.url.startsWith('https://')) return undefined
  const steps: OAuthSetupStep[] = []
  for (const rawStep of Array.isArray(raw.steps) ? raw.steps : []) {
    const step = decodeStep(rawStep)
    if (!step) return undefined
    steps.push(step)
  }
  const limits = Array.isArray(raw.limits) ? raw.limits.filter((x): x is string => typeof x === 'string') : []
  return { url: raw.url, steps, limits }
}
