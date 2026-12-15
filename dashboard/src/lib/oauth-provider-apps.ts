import { isRecord } from './type-guards'
import { DEFAULT_ACCOUNT } from './oauth-account'

/** The first name is the server's default for a fresh registration. */
export function registrationClientNames(raw: unknown): readonly string[] {
  return Array.isArray(raw) && raw.every(name => typeof name === 'string' && name.trim())
    ? raw : []
}

/**
 * An operator app filed under one account name, and whether it reads. `unknown` is a state this screen does not know,
 * from a newer server: the account is still listed, so it is not taken for one without an app.
 */
export interface OAuthProviderApp {
  readonly account: string
  readonly state: 'on_file' | 'none' | 'problem' | 'unknown'
}

/** The default app is used when the requested account has none.
 * Keep the automatic choice available when the listing is incomplete. */
export function mayHaveLoginApp(apps: readonly OAuthProviderApp[], account: string, appsProblem?: string): boolean {
  const own = apps.find(app => app.account === account)
  if (own?.state && own.state !== 'none') return true
  if (!own && appsProblem !== undefined) return true
  return apps.find(app => app.account === DEFAULT_ACCOUNT)?.state !== 'none'
}

/** A service row's `apps` list. An entry without an account name is left out. */
export function decodeProviderApps(raw: unknown): readonly OAuthProviderApp[] {
  if (!Array.isArray(raw)) return []
  return raw.flatMap((entry): OAuthProviderApp[] => {
    if (!isRecord(entry) || typeof entry.account !== 'string' || !isRecord(entry.app_state)) return []
    const kind = entry.app_state.kind
    return [{
      account: entry.account,
      state: kind === 'on_file' || kind === 'none' || kind === 'problem' ? kind : 'unknown',
    }]
  })
}
