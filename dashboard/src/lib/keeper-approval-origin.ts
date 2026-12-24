import type { KeeperApprovalOrigin } from '../types'
import { isNonBlank, isRecord } from './type-guards'

function exactKeys(raw: Record<string, unknown>, required: string[]): boolean {
  return required.every(key => Object.hasOwn(raw, key))
    && Object.keys(raw).every(key => required.includes(key))
}

export function normalizeKeeperApprovalOrigin(raw: unknown): KeeperApprovalOrigin | null {
  if (!isRecord(raw) || !exactKeys(raw, ['source', 'turn_ref']) || !isRecord(raw.source)) return null
  const source = raw.source
  if (source.kind === 'no_admitted_source') {
    return raw.turn_ref === null && exactKeys(source, ['kind'])
      ? { source: { kind: 'no_admitted_source' }, turn_ref: null }
      : null
  }
  // Turn_ref is an opaque join key. Validate its canonical scalar envelope,
  // while the host retains authority for its trace/absolute-turn identity.
  if (!isNonBlank(raw.turn_ref) || !/^.+#-?(0|[1-9][0-9]*)$/.test(raw.turn_ref)) return null
  if (source.kind === 'direct_operation') {
    if (!exactKeys(source, ['kind', 'operation_id']) || typeof source.operation_id !== 'string'
      || !/^[A-Za-z0-9_.-]{1,128}$/.test(source.operation_id)
      || source.operation_id === '.' || source.operation_id === '..') return null
    return { source: { kind: 'direct_operation', operation_id: source.operation_id }, turn_ref: raw.turn_ref }
  }
  if (source.kind !== 'admitted_sources' || !exactKeys(source, ['kind', 'sources'])
    || !Array.isArray(source.sources) || source.sources.length === 0) return null
  const seen = new Set<string>()
  const sources: Extract<KeeperApprovalOrigin['source'], { kind: 'admitted_sources' }>['sources'] = []
  for (const item of source.sources) {
    if (!isRecord(item) || !exactKeys(item, ['snapshot_ref', 'admitted_revision', 'board_post_id'])
      || typeof item.snapshot_ref !== 'string' || !/^[a-f0-9]{64}$/.test(item.snapshot_ref)
      || typeof item.admitted_revision !== 'string' || !/^(0|[1-9][0-9]*)$/.test(item.admitted_revision)
      || BigInt(item.admitted_revision) > 9223372036854775807n
      || (item.board_post_id !== null && (!isNonBlank(item.board_post_id) || item.board_post_id.trim() !== item.board_post_id))) return null
    const key = `${item.snapshot_ref}@${item.admitted_revision}`
    if (seen.has(key)) return null
    seen.add(key)
    sources.push({ snapshot_ref: item.snapshot_ref, admitted_revision: item.admitted_revision, board_post_id: item.board_post_id })
  }
  return { source: { kind: 'admitted_sources', sources }, turn_ref: raw.turn_ref }
}
