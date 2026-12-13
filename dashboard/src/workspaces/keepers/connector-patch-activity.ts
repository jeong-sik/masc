import { useCallback, useEffect, useState } from 'react'
import { graphql } from 'relay-runtime'
import type { ConnectorPatchActivityQuery } from '../../__generated__/ConnectorPatchActivityQuery.graphql'
import { currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { fetchRelayQuery } from '../../core/relay-environment'
import { deliveryStatusInfo } from '../lanes/patchbay-delivery-status'
import { getPatchbayEnvironment } from '../lanes/patchbay-environment'
import { activityScope } from './connector-timeline-scope'
import { calendarDay, normalizeActivity, type TimelinePatch } from './connector-timeline-model'

// One operator snapshot, never a read per patch/cable. Do not bring TOML,
// event payloads or subjects into search results.
const query = graphql`
  query ConnectorPatchActivityQuery {
    patchbay {
      state { __typename }
      refusedPatches { idOrFile }
      patches {
        id
        name
        cables { id fromJack toJack lastFiredAt }
      }
      pendingDeliveries {
        deliveryId
        patchId
        cableId
        fromJack
        toJack
        plannedAt
        status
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
  | { readonly kind: 'loading' }
  | { readonly kind: 'ready'; readonly value: Observation }
  | { readonly kind: 'failed' }

const connection = { providerId: 'patchbay', providerLabel: 'Patchbay' } as const

function observation(input: Pick<TimelinePatch, 'id' | 'patchId' | 'patchName' | 'cableId' | 'ts' | 'from' | 'to' | 'status' | 'outcome'>): TimelinePatch {
  const { ts, patchId, patchName, cableId, status, from, to } = input
  const operation = input.outcome === 'signal' ? '마지막 신호' : '전달 대기'
  const instant = new Date(ts * 1000)
  if (!Number.isFinite(ts) || ts <= 0 || !Number.isFinite(instant.getTime())) throw new Error('Invalid patch time')
  return {
    ...input, flow: 'patch', operation, instant, day: calendarDay(instant), connection,
    scopes: [activityScope('patch', patchId)],
    search: normalizeActivity(['Patchbay 패치베이', patchId, patchName, cableId, status, from, to, operation].join(' ')),
  }
}

function patchActivity(data: Snapshot): Observation {
  const issues = []
  if (data.refusedPatches.length) issues.push('일부 패치 파일을 읽지 못했습니다.')
  if (data.state.__typename === 'PatchbayStateAbsent') return { rows: [], issue: issues[0] ?? null }
  if (data.state.__typename !== 'PatchbayStateLoaded') throw new Error('Patchbay state unavailable')
  const names = new Map(data.patches.map(patch => [patch.id, patch.name]))
  const rows: TimelinePatch[] = []
  for (const patch of data.patches) {
    for (const cable of patch.cables) {
      if (cable.lastFiredAt == null) continue
      rows.push(observation({
        id: JSON.stringify(['signal', patch.id, cable.id]), ts: cable.lastFiredAt,
        patchId: patch.id, patchName: patch.name, cableId: cable.id,
        outcome: 'signal', status: '현재 배선', from: cable.fromJack, to: cable.toJack,
      }))
    }
  }
  if (data.pendingDeliveries == null) issues.push('패치 전달 대기를 확인할 수 없습니다.')
  for (const delivery of data.pendingDeliveries ?? []) {
    if (delivery.status === '%future added value' || !Object.hasOwn(deliveryStatusInfo, delivery.status)) {
      issues.push('확인할 수 없는 패치 전달 상태가 있습니다.')
      continue
    }
    const info = deliveryStatusInfo[delivery.status]
    rows.push(observation({
      id: JSON.stringify(['pending', delivery.patchId, delivery.cableId, delivery.deliveryId]),
      ts: delivery.plannedAt, patchId: delivery.patchId, patchName: names.get(delivery.patchId) ?? null,
      cableId: delivery.cableId, outcome: info.attention ? 'attention' : 'pending', status: info.label,
      from: delivery.fromJack ?? null, to: delivery.toJack ?? null,
    }))
  }
  return { rows, issue: issues.length ? [...new Set(issues)].join(' ') : null }
}

// Mounted only in the authorized timeline, keyed by observer and session.
// Paged channel and tool reads never trigger another snapshot.
export function useConnectorPatchActivity() {
  const [read, setRead] = useState<PatchRead>({ kind: 'loading' })
  const refresh = useCallback(() => setRead({ kind: 'loading' }), [])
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
