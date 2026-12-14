import { isRecord } from './type-guards'

/**
 * An operator app filed under one account name, and whether it reads. `unknown` is a state this screen does not know,
 * from a newer server: the account is still listed, so it is not taken for one without an app.
 */
export interface OAuthProviderApp {
  readonly account: string
  readonly state: 'on_file' | 'none' | 'problem' | 'unknown'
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
