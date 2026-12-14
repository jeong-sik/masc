import { isRecord } from './type-guards'

/** An operator app filed under one account name, and whether it reads. */
export interface OAuthProviderApp {
  readonly account: string
  readonly state: 'on_file' | 'none' | 'problem'
}

/** A service row's `apps` list. An entry whose state this screen does not know is left out. */
export function decodeProviderApps(raw: unknown): readonly OAuthProviderApp[] {
  if (!Array.isArray(raw)) return []
  return raw.flatMap((entry): OAuthProviderApp[] => {
    if (!isRecord(entry) || typeof entry.account !== 'string' || !isRecord(entry.app_state)) return []
    const kind = entry.app_state.kind
    return kind === 'on_file' || kind === 'none' || kind === 'problem'
      ? [{ account: entry.account, state: kind }]
      : []
  })
}
