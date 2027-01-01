/** The card and the smaller recovery view show one observation of this Keeper. */
import { useEffect } from 'react'
import {
  boardAttentionEntryFor, loadKeeperBoardAttention, observeKeeperBoardAttention,
  type BoardAttentionHeldReason, type BoardAttentionLedger, type KeeperBoardAttentionData,
} from '../../api/keeper-board-attention'
import { sessionEpoch } from '../../core/auth'
import {
  extractObserverTopics, keeperRosterSources, observerStreamLost, subscribeObserverFrames,
  subscribeObserverReconnect, subscribeObserverResync,
} from '../../core/observer'
import { observedUnreported } from '../../core/resource-cache'

export const BOARD_ATTENTION_HELD_REASON_LABELS: Readonly<Record<BoardAttentionHeldReason, string>> = {
  candidate_membership_conflict: '후보 소속 충돌',
  durable_partition_invariant: '파티션 불변식 불일치',
  exact_flow_replayed: '정확 흐름 재실행 감지',
  exact_flow_bookkeeping_failed: '정확 흐름 장부 기록 실패',
  exact_completion_failed: '정확 완료 기록 실패',
  unexpected_worker_failure: '예기치 않은 워커 실패',
  exact_execution_quarantined: '정확 실행 격리됨',
}

export const BOARD_ATTENTION_LEDGER_LABELS: Readonly<Record<BoardAttentionLedger, string>> = {
  candidate: '후보 원장',
  partition: '파티션 원장',
}

export function useBoardAttention(keeperName: string, epoch: number, enabled = true) {
  const observed = enabled ? observeKeeperBoardAttention(keeperName).value : observedUnreported<KeeperBoardAttentionData>()
  useEffect(() => {
    if (!enabled) return
    void loadKeeperBoardAttention(keeperName, 'mount')
    const refresh = () => {
      if (sessionEpoch.value === epoch) void loadKeeperBoardAttention(keeperName, 'sse')
    }
    const unsubFrames = subscribeObserverFrames((frame) => {
      const topics = extractObserverTopics(frame)
      if (
        topics.includes('board')
        || topics.includes('keeper')
        || topics.includes(keeperRosterSources.turns)
      ) {
        refresh()
      }
    })
    const unsubReconnect = subscribeObserverReconnect(refresh)
    const unsubResync = subscribeObserverResync(refresh)
    return () => {
      unsubFrames()
      unsubReconnect()
      unsubResync()
    }
  }, [keeperName, epoch, enabled])

  const streamLost = observerStreamLost.value
  const prior = observed.kind === 'value' && (streamLost || observed.stale || observed.refreshError !== undefined)
  const data = observed.kind === 'value' && observed.data.keeper === keeperName ? observed.data : null
  const entry = data && boardAttentionEntryFor(data, keeperName)
  const ledgerErrors = data?.errors.filter((error) => error.keeperName === keeperName) ?? []
  const waiting = entry?.waiting ?? null
  const failed = entry?.failed ?? null
  const held = entry?.held ?? []
  const issues = waiting !== null || failed !== null || held.length > 0 || ledgerErrors.length > 0
  const status = observed.kind === 'value'
    ? issues ? 'issues' : entry === null ? 'unreported' : prior ? 'prior' : 'clear'
    : observed.kind
  return { observed, status, waiting, failed, held, ledgerErrors, prior, streamLost } as const
}
