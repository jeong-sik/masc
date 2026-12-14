import { isRecord } from './type-guards'

/** Where an operator makes a provider's OAuth app, and what that page will not say on its own. */
export interface OAuthClientSetup {
  readonly url: string
  readonly notes: readonly string[]
}

// The server only declares an https:// page. Anything else is not a guide
// this screen should send an operator to.
export function decodeOAuthClientSetup(raw: unknown): OAuthClientSetup | undefined {
  if (!isRecord(raw) || typeof raw.url !== 'string' || !raw.url.startsWith('https://')) return undefined
  const notes = Array.isArray(raw.notes) ? raw.notes.filter((x): x is string => typeof x === 'string') : []
  return { url: raw.url, notes }
}
