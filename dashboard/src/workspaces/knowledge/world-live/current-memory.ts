import { useMemo } from 'react'
import { formatTimeHms } from '../../../lib/format-time'
import { isWorldMemorySequence, worldMemoryEventHref, worldMemoryReplyHref } from '../../../routes/world-memory-link'
import type { WorldEdgeKind } from '../memory-graph-model'
import type { WorldMemoryNow } from '../world-memory-chronology-model'
import { worldMemoryHash } from '../world-memory-location'
import { archive, ready, unread, type District, type MemoryPeer, type RecordView, type Scene } from './scene'
import type { LiveWorldProps } from './use-scene'

/** Same local clock and width for the archive and the map, including
 * the transition from one to two digits for each part of the time. */
export function lastReadLabel({ at, failed }: NonNullable<LiveWorldProps['lastRead']>) {
  return `마지막 조회 ${formatTimeHms(at / 1000)} · ${failed ? '갱신 실패' : '갱신 중'}`
}

export function useMemoryDistrict({ memory, current, scope, lastRead, sequence }: LiveWorldProps): District {
  const onlyAdditions = !!lastRead
  return useMemo(() => {
    const snapshot = scope === 'current'
      ? typeof current === 'string' ? { ...unread(current), memoryScope: scope } : currentMemory(current)
      : typeof memory === 'string' ? unread(memory) : archive(memory, sequence)
    return onlyAdditions ? { ...snapshot, onlyAdditions } : snapshot
  }, [memory, current, scope, onlyAdditions, sequence])
}

/** The current shared claims are a separate read from the period's log.
 * Show direct relationships only if both ends are in this reader's map. */
export function currentMemory(now: WorldMemoryNow): District {
  const peers = new Map<string, MemoryPeer[]>()
  const key = (id: string) => `claim:${id}`
  function connect(from: string, to: string, kind: WorldEdgeKind, seq: number, reason: string, fromHere: boolean) {
    const revision = now.claims.get(to)?.revision
    if (revision == null || revision < 1) return
    let list = peers.get(from)
    if (!list) { list = []; peers.set(from, list) }
    // A question is about the linked wording too, even if only the
    // neighbour was edited and the relation itself stayed in place.
    list.push({ key: key(to), revision, kind, seq, reason, fromHere })
  }
  for (const [seq, { fromFactId: from, toFactId: to, kind, reason }] of now.edges) {
    if (from === to || !now.claims.has(from) || !now.claims.has(to)) continue
    connect(from, to, kind, seq, reason, true)
    connect(to, from, kind, seq, reason, false)
  }
  const records: RecordView[] = []
  const recent = [...now.claims.values()].sort((a, b) =>
    (b.updatedSeq ?? 0) - (a.updatedSeq ?? 0) || (a.claimId < b.claimId ? -1 : a.claimId > b.claimId ? 1 : 0))
  for (const { claimId, claim, stage, revision, updatedSeq, supportingKeepers, category } of recent) {
    if (revision === null || revision < 1) continue
    const links = (peers.get(claimId) ?? []).sort((a, b) => a.seq - b.seq)
    records.push({
      key: key(claimId), place: 'memory', state: 'current', address: { fact_id: claimId, revision },
      version: JSON.stringify([revision, stage, claim, category, [...supportingKeepers].sort(), links]),
      title: claim, line: [`현재 기억 · ${revision}판`, ...supportingKeepers].join(' · '),
      detail: [stage, category?.replaceAll('_', ' ')].filter(Boolean).join(' · '),
      at: null, peers: links, href: worldMemoryHash({ kind: 'claim', id: claimId }),
      ...(isWorldMemorySequence(updatedSeq) && {
        reviewSeq: updatedSeq,
        changeHref: worldMemoryEventHref(updatedSeq),
        versionHref: worldMemoryReplyHref({ factId: claimId, revision, updatedSeq }),
      }),
    })
  }
  const missing = now.claims.size - records.length
  return { ...ready(records, missing ? `판을 확인할 수 없는 기억 ${missing}건이 있습니다.` : null, { readGap: missing > 0 }),
    memoryScope: 'current' }
}

export function relatedMemory(scene: Scene, chosen: readonly RecordView[]) {
  const keys = new Set<string>()
  for (const row of chosen) {
    if (row.place === 'memory') for (const peer of row.peers ?? []) keys.add(peer.key)
  }
  for (const row of chosen) keys.delete(row.key)
  return keys.size ? scene.memory.records.filter(other => keys.has(other.key)) : []
}
