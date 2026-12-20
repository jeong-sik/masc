import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { apiGet, apiMutate, authSession, canAccessMemberWorkspace, isEpochCurrent } from '../../core'
import { randomUuid } from '../../lib/uuid'
import { readReceipt, type QuestionReceipt, type QuestionRequest, type WorkshopOffer } from './addon-workshop-model'
import type { LaneAddonInstanceRow } from './types'

const actions = '/api/v1/lane-addons/actions'
export interface QuestionTarget {
  readonly epoch: number
  readonly instance: LaneAddonInstanceRow
  readonly offer: WorkshopOffer
  readonly enabled: boolean
  readonly refresh: () => void
}
interface Attempt {
  readonly request: QuestionRequest
  readonly receipt: QuestionReceipt | { state: 'sending' }
}

/** A submission is never retried by this hook. An observer refresh or an
 * explicit check looks up the retained receipt by the original pair of IDs.
 * Mount with a new key for every session, worker incarnation and cost scope. */
export function useQuestionRequest(target: QuestionTarget) {
  const [attempt, setAttempt] = useState<Attempt | null>(null)
  const [reading, setReading] = useState(false)
  const [refreshId, setRefreshId] = useState(0)
  const inFlight = useRef<QuestionRequest | null>(null)
  const mounted = useRef(false)
  const refresh = useRef(target.refresh)
  const { instance, epoch, offer, enabled } = target
  useLayoutEffect(() => { refresh.current = target.refresh })
  useLayoutEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])

  const submit = async (topic: string) => {
    if (!mounted.current || !enabled || !isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek()) ||
        inFlight.current || !topic.trim() || Array.from(topic).length > offer.max) return
    const request: QuestionRequest = {
      instance_id: instance.instance_id, expected_incarnation: instance.incarnation,
      request_id: `question-${randomUuid()}`, action: { kind: 'ask', topic: topic.trim(), confirm: offer.scope },
    }
    inFlight.current = request
    setAttempt({ request, receipt: { state: 'sending' } })
    const outcome = await apiMutate<unknown>('POST', actions, request)
    if (!mounted.current || inFlight.current !== request || !isEpochCurrent(epoch)) return
    if (!outcome.ok) {
      const denied = ['unauthorized', 'forbidden', 'csrf_rejected', 'validation'].includes(outcome.error.kind)
      setAttempt({ request, receipt: denied
        ? { state: 'rejected', reason: '요청을 접수할 수 없어요. 권한과 현재 플러그인 설정을 확인해 주세요.' }
        : { state: 'unverified' } })
      return
    }
    const receipt = readReceipt(outcome.value, request)
    setAttempt({ request, receipt })
    if (receipt.state === 'confirmed' || receipt.state === 'unknown') refresh.current()
  }

  const request = attempt?.request
  const state = attempt?.receipt.state
  const seq = instance.observation_seq
  useEffect(() => {
    if (!request || !enabled || !isEpochCurrent(epoch) || !canAccessMemberWorkspace(authSession.peek()) ||
        !state || state === 'sending' || state === 'confirmed' || state === 'rejected') {
      setReading(false)
      return
    }
    const controller = new AbortController()
    const query = new URLSearchParams({ instance_id: request.instance_id, request_id: request.request_id })
    setReading(true)
    void apiGet<unknown>(`${actions}?${query}`, { signal: controller.signal, cache: 'no-store' }).then(result => {
      if (controller.signal.aborted || inFlight.current !== request || !isEpochCurrent(epoch)) return
      setReading(false)
      if (!result.ok) return
      const receipt = readReceipt(result.value, request)
      setAttempt(previous => {
        if (!previous || previous.request !== request || receipt.state === 'unverified') return previous
        return { request, receipt }
      })
      if (receipt.state === 'confirmed') refresh.current()
    })
    return () => controller.abort()
  }, [request, state, seq, refreshId, epoch, enabled])

  function check() {
    if (!enabled || !isEpochCurrent(epoch)) return
    refresh.current()
    setRefreshId(n => n + 1)
  }
  function clear() {
    if (state === 'sending') return
    inFlight.current = null
    setAttempt(null)
    setReading(false)
  }
  return { attempt, submit, reading, check, clear }
}
