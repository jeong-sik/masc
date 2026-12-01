import { isRecord } from '../components/common/normalize'

type PartialReason = 'depth_limit' | 'entry_limit' | 'scan_read_failed'
type UnavailableReason = 'not_a_directory' | 'root_read_failed'

interface StoreObservation {
  readonly store: string
  readonly observed_at: number
}

export type RuntimeObservablesStoreEntry = StoreObservation & (
  | { readonly status: 'complete'; readonly bytes: number; readonly files: number }
  | { readonly status: 'partial'; readonly observed_bytes: number; readonly observed_files: number; readonly reasons: readonly PartialReason[] }
  | { readonly status: 'missing' }
  | { readonly status: 'unavailable'; readonly reason: UnavailableReason }
)

function isCount(value: unknown): value is number {
  return typeof value === 'number' && Number.isInteger(value) && value >= 0
}

function isPartialReason(value: unknown): value is PartialReason {
  return value === 'depth_limit' || value === 'entry_limit' || value === 'scan_read_failed'
}

function decodeStoreEntry(raw: unknown): RuntimeObservablesStoreEntry | null {
  if (!isRecord(raw)) return null
  const { store, observed_at, status } = raw
  if (typeof store !== 'string' || typeof observed_at !== 'number' || !Number.isFinite(observed_at)) return null
  switch (status) {
    case 'complete':
      return isCount(raw.bytes) && isCount(raw.files)
        ? { store, observed_at, status, bytes: raw.bytes, files: raw.files }
        : null
    case 'partial':
      return isCount(raw.observed_bytes) && isCount(raw.observed_files) &&
        Array.isArray(raw.reasons) && raw.reasons.length > 0 && raw.reasons.every(isPartialReason)
        ? { store, observed_at, status, observed_bytes: raw.observed_bytes, observed_files: raw.observed_files, reasons: raw.reasons }
        : null
    case 'missing':
      return { store, observed_at, status }
    case 'unavailable':
      return raw.reason === 'not_a_directory' || raw.reason === 'root_read_failed'
        ? { store, observed_at, status, reason: raw.reason }
        : null
    default:
      return null
  }
}

export function decodeHostStorageObservables(raw: unknown): RuntimeObservablesStoreEntry[] | null {
  if (!isRecord(raw) || !Array.isArray(raw.stores)) return null
  const stores: RuntimeObservablesStoreEntry[] = []
  for (const entry of raw.stores) {
    const observation = decodeStoreEntry(entry)
    if (!observation) return null
    stores.push(observation)
  }
  return stores
}
