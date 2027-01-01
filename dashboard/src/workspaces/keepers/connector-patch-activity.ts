import { useCallback, useEffect, useState } from 'react'
import { graphql } from 'relay-runtime'
import type { ConnectorPatchActivityQuery } from '../../__generated__/ConnectorPatchActivityQuery.graphql'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import { getPatchbayEnvironment } from '../../api/patchbay-environment'
import { PATCH_ACTIVITY, queuedCountText, unreadQueuesText, decodeUndeliveredReason, isUndeliveredFault, undeliveredText } from '../../lib/patchbay-delivery'
import { activityScope } from './connector-timeline-scope'
import { calendarDay, normalizeActivity, type TimelinePatch } from './connector-timeline-model'

// One operator snapshot, never a read per patch/cable. Do not bring TOML,
// event payloads or subjects into search results.
const query = graphql`
  query ConnectorPatchActivityQuery {
    patchbay {
      refusedPatches { idOrFile }
      passageRecord { readError unreadQueues oldestAt unreadableLineCount }
      patches {
        id
        name
        revision
        cables {
          id
          fromJack
          toJack
          lastFiredAt
          passage {
            undelivered { reason count lastAt }
            waiting { rowCount oldestAt }
          }
        }
      }
    }
  }
`

type Snapshot = ConnectorPatchActivityQuery['response']['patchbay']
interface Observation {
  readonly rows: readonly TimelinePatch[]
  readonly issue: string | null
}

type PatchRead =
  | { readonly kind: 'loading'; readonly previous?: Observation }
  | { readonly kind: 'ready'; readonly value: Observation }
  | { readonly kind: 'failed' }

const connection = { providerId: 'patchbay', providerLabel: 'Patchbay' } as const

function observation(input: Pick<TimelinePatch, 'id' | 'patchId' | 'patchName' | 'savedRevision' | 'cableId' | 'ts' | 'from' | 'to' | 'status' | 'outcome' | 'retainedFrom' | 'unreadableLines'>): TimelinePatch {
  const { ts, patchId, patchName, cableId, status, from, to } = input
  const operation = PATCH_ACTIVITY[input.outcome]
  // A time the record holds can be zero or beyond the JS Date range. Keep
  // the row and the patch's other cables; the row shows no time.
  const time = new Date(ts * 1000)
  const instant = Number.isFinite(ts) && Number.isFinite(time.getTime()) ? time : null
  return {
    ...input, flow: 'patch', operation, instant, day: instant ? calendarDay(instant) : '', connection,
    scopes: [activityScope('patch', patchId)],
    search: normalizeActivity(['Patchbay 패치베이', patchId, patchName, cableId, status, from, to, operation].join(' ')),
  }
}

// Every row is a saved cable with the ends it has now: its last firing, the
// rows it put in Keeper queues that are still there, and the deliveries it
// did not make for a fault. A closed condition is the patch's own choice and
// stays in the cable's passage log, as the rack has it.
function patchActivity(data: Snapshot): Observation {
  const issues: string[] = []
  if (data.refusedPatches.length) issues.push('일부 패치 파일을 읽지 못했습니다.')
  if (data.passageRecord.readError != null) issues.push('패치 통과 기록을 읽지 못했습니다.')
  if (data.passageRecord.unreadQueues.length) issues.push(unreadQueuesText(data.passageRecord.unreadQueues))
  const rows: TimelinePatch[] = []
  for (const patch of data.patches) {
    for (const cable of patch.cables) {
      // The log and its open state belong to this saved route. Cable IDs
      // can be reused in a second patch or with different endpoints.
      const route = [patch.id, cable.id, cable.fromJack, cable.toJack]
      const base = { patchId: patch.id, patchName: patch.name, cableId: cable.id, from: cable.fromJack, to: cable.toJack,
        savedRevision: patch.revision ?? null,
        retainedFrom: data.passageRecord.oldestAt ?? null, unreadableLines: data.passageRecord.unreadableLineCount ?? null }
      if (cable.lastFiredAt != null) {
        rows.push(observation({
          ...base, id: JSON.stringify(['signal', ...route]), ts: cable.lastFiredAt,
          outcome: 'signal', status: '현재 배선',
        }))
      }
      const passage = cable.passage
      if (passage == null) continue
      const waiting = passage.waiting
      if (waiting != null && waiting.rowCount > 0) {
        rows.push(observation({
          ...base, id: JSON.stringify(['queued', ...route]), ts: waiting.oldestAt ?? Number.NaN,
          outcome: 'pending', status: queuedCountText(waiting.rowCount),
        }))
      }
      for (const one of passage.undelivered) {
        const reason = decodeUndeliveredReason(one.reason)
        if (!reason.ok) {
          issues.push('확인할 수 없는 패치 기록이 있습니다.')
          continue
        }
        if (!isUndeliveredFault(reason.value)) continue
        rows.push(observation({
          ...base, id: JSON.stringify(['undelivered', ...route, reason.value]), ts: one.lastAt,
          outcome: 'attention', status: `${undeliveredText(reason.value)} · ${one.count}건`,
        }))
      }
    }
  }
  if (rows.some(row => !row.instant)) issues.push('일부 패치의 시각을 확인할 수 없습니다.')
  return { rows, issue: issues.length ? [...new Set(issues)].join(' ') : null }
}

// Mounted only in the authorized timeline, keyed by observer and session.
// Paged channel and tool reads never trigger another snapshot.
export function useConnectorPatchActivity(enabled = true) {
  const initial: PatchRead = enabled ? { kind: 'loading' } : { kind: 'ready', value: { rows: [], issue: null } }
  const [read, setRead] = useState<PatchRead>(initial)
  const refresh = useCallback(() => {
    // Keep a mounted log's page and selection during a same-session refresh.
    // A failed read drops it, and a different saved route has a new row ID.
    if (enabled) setRead(last => last.kind === 'loading' ? last
      : { kind: 'loading', previous: last.kind === 'ready' ? last.value : undefined })
  }, [enabled])
  useEffect(() => {
    if (read.kind !== 'loading') return
    const epoch = currentSessionEpoch()
    const ctrl = new AbortController()
    const current = () => !ctrl.signal.aborted && isEpochCurrent(epoch)
    void fetchRelayQuery<ConnectorPatchActivityQuery>(query, {}, {
      signal: ctrl.signal, environment: getPatchbayEnvironment(),
    }).then(result => {
      if (!current()) return
      setRead(result.ok ? { kind: 'ready', value: patchActivity(result.value.patchbay) } : { kind: 'failed' })
    }).catch(() => {
      if (current()) setRead({ kind: 'failed' })
    })
    return () => ctrl.abort()
  }, [read])
  return { read, refresh }
}
