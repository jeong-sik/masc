import { isDiscordSnowflake } from '../../lib/discord-wire'
import { isRecord } from '../../lib/type-guards'

export type DeliveryState = 'confirmed' | 'unconfirmed' | 'not_sent'
export type UploadGroup = { readonly count: number; readonly required: boolean } & (
  | { readonly state: 'confirmed'; readonly remoteIds?: readonly string[] }
  | { readonly state: 'unconfirmed' | 'not_sent' }
)

export interface UploadReport {
  readonly groups: readonly UploadGroup[]
  readonly total: number
  readonly counts: Readonly<Record<DeliveryState, number>>
}

function references(service: 'slack' | 'discord', count: number, raw: unknown): readonly string[] | null {
  if (!Array.isArray(raw)) return null
  if (service === 'discord') return raw.length === 1 && isDiscordSnowflake(raw[0]) ? [raw[0]] : null
  // Mirror Authz_types.Slack_file_id. Never trim, linkify or coerce an ID.
  if (raw.length !== count || new Set(raw).size !== count) return null
  return raw.every((id): id is string => typeof id === 'string' && /^[A-Z0-9]{1,64}$/.test(id)) ? raw : null
}

export function decodeUploads(service: 'slack' | 'discord', raw: unknown): UploadReport | null {
  if (!Array.isArray(raw) || raw.length === 0) return null
  const groups: UploadGroup[] = []
  const counts = { confirmed: 0, unconfirmed: 0, not_sent: 0 }
  let total = 0
  for (const entry of raw) {
    if (!isRecord(entry)) return null
    const { count, required, state, remote_ids: ids } = entry
    if (typeof count !== 'number' || !Number.isSafeInteger(count) || count < 1 || typeof required !== 'boolean') return null
    total += count
    if (!Number.isSafeInteger(total)) return null
    if (state === 'confirmed') {
      if (ids === undefined) groups.push({ count, required, state })
      else {
        const remoteIds = references(service, count, ids)
        if (!remoteIds) return null
        groups.push({ count, required, state, remoteIds })
      }
    } else if ((state === 'not_sent' || state === 'unconfirmed') && ids === undefined) {
      groups.push({ count, required, state })
    } else return null
    counts[state] += count
  }
  return { groups, counts, total }
}
