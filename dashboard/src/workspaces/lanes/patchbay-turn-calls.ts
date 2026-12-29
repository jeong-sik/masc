import { useEffect, useMemo, useState } from 'react'
import type { RecordedToolOutcome } from '../../lib/recorded-tool-outcome'
import type { PassageAttempt } from '../../patchbay/cable-passages'
import type { PassageEvidence, TurnCalls } from '../../patchbay/passage-evidence'

export const outcomes: Record<RecordedToolOutcome, string> = {
  succeeded: '성공', failed: '실패', deferred: '보류', unsettled: '결과 미확정', malformed: '결과 확인 불가',
}

export function callSummary(calls: TurnCalls | null | undefined) {
  if (calls === undefined) return { value: '조회 중' }
  if (!calls) return { value: '확인 불가', tone: 'unknown' } as const
  if (!calls.entries.length) return { value: '호출 기록 없음', tone: 'unknown' } as const
  const counts = new Map<RecordedToolOutcome, number>()
  for (const entry of calls.entries) counts.set(entry.outcome, (counts.get(entry.outcome) ?? 0) + 1)
  const failed = counts.has('failed') || counts.has('malformed')
  const waiting = counts.has('deferred') || counts.has('unsettled')
  return { value: [...counts].map(([key, n]) => `${outcomes[key]} ${n}건`).join(' · '),
    tone: failed ? 'error' : waiting ? 'wait' : 'ok' } as const
}

/** A delayed response cannot paint the previous turn's calls in the new one. */
export function useTurnCalls(read: PassageEvidence, keeper: string | null, row?: PassageAttempt | null) {
  // A live read reconstructs objects even when this closed span did not change.
  const { ref, start, end, until, outcome } = row ?? {}
  const attempt = useMemo(() => ref && start !== undefined && end !== undefined && until !== undefined && outcome
    ? { ref, start, end, until, outcome } : null, [ref, start, end, until, outcome])
  const [answer, setAnswer] = useState<{ keeper: string; attempt: PassageAttempt; calls: TurnCalls | null }>()
  useEffect(() => {
    if (!keeper || !attempt) return
    const controller = new AbortController()
    void read.calls(keeper, attempt, controller.signal).catch(() => null).then(calls => {
      if (!controller.signal.aborted) setAnswer({ keeper, attempt, calls })
    })
    return () => controller.abort()
  }, [keeper, attempt, read])
  return answer && answer.keeper === keeper && answer.attempt === attempt ? answer.calls : undefined
}
