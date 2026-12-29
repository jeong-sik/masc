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

export type OAuthAppRequirement = 'client_id' | 'client_id_and_secret'

/** Mirror the server's app_for_login. Only a missing app falls back.
 * A partial listing cannot tell us whether an unlisted account has its own app. */
export function loginApp(apps: readonly OAuthProviderApp[], account: string, appsProblem?: string): OAuthProviderApp | undefined {
  const own = apps.find(app => app.account === account)
  if (account === DEFAULT_ACCOUNT || (own && own.state !== 'none')) return own
  if (!own && appsProblem !== undefined) return { account, state: 'unknown' }
  return apps.find(app => app.account === DEFAULT_ACCOUNT)
}

/** Only redirect a login to setup when the server has established a prerequisite
 * and the selected app is known to be absent or unusable. Older servers and
 * incomplete listings still decide at login time. */
export function appSetupNeeded(provider: {
  readonly app_requirement?: OAuthAppRequirement
  readonly apps: readonly OAuthProviderApp[]
  readonly apps_problem?: string
}, account = DEFAULT_ACCOUNT): 'none' | 'problem' | undefined {
  if (!provider.app_requirement) return undefined
  const state = loginApp(provider.apps, account, provider.apps_problem)?.state
  return state === 'none' || state === 'problem' ? state : undefined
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
