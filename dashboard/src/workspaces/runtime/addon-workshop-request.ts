import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { signal } from '@preact/signals-react'
import { apiMutate, authSession, canAccessMemberWorkspace, isEpochCurrent, sessionEpoch } from '../../core'
import { canWriteWorkspaceContent, resolveWorkspaceUrl, workspaceTargets } from '../../core/auth'
import { DEFAULT_GET_TIMEOUT_MS, DEFAULT_POST_TIMEOUT_MS } from '../../config/constants'
import { actionResponse, admissionDenied } from './lane-action-response'
import { randomUuid } from '../../lib/uuid'
import { sameBrief, type Brief } from './addon-workshop-contract'
import { readReceipt, type QuestionReceipt, type QuestionRequest, type WorkshopOffer } from './addon-workshop-model'
import { fetchLaneAddonActionStatusRelay } from './lane-addons-relay'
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

interface Questions {
  readonly active: Attempt | null
  readonly unresolved: readonly Attempt[]
}
const empty: Questions = { active: null, unresolved: [] }
// Survive a trip to the wiring editor. Private questions never enter browser
// storage or the URL. Session changes drop the requests and fence late replies.
const queries = signal<ReadonlyMap<string, Questions>>(new Map())
export interface Draft { text: string; brief?: Brief }
interface Writing {
  draft: Draft
  paused: readonly Draft[]
  query: string
  page: 'library' | 'own' | 'make' | 'history'
}
// Tab-local, like outstanding requests. Authorization is never part of a draft.
const drafts = new Map<string, Writing>()
export const workshopEndpoint = signal(resolveWorkspaceUrl(actions))
sessionEpoch.subscribe(() => {
  drafts.clear()
  queries.value = new Map()
  workshopEndpoint.value = resolveWorkspaceUrl(actions)
})
workspaceTargets.subscribe(() => {
  const next = resolveWorkspaceUrl(actions)
  if (next !== workshopEndpoint.peek()) {
    drafts.clear()
    queries.value = new Map()
  }
  workshopEndpoint.value = next
})

function allowed(epoch: number) {
  return isEpochCurrent(epoch) && canAccessMemberWorkspace(authSession.peek())
}

export function requestKey({ instance, epoch, offer }: Pick<QuestionTarget, 'instance' | 'epoch' | 'offer'>) {
  return JSON.stringify([epoch, workshopEndpoint.value, instance.instance_id, instance.incarnation, offer.scope])
}

export function useWriting(target: QuestionTarget) {
  const key = requestKey(target)
  const { epoch } = target
  const base = workshopEndpoint.value
  const [initial] = useState(() => drafts.get(key))
  const [draft, setDraft] = useState<Draft>(initial?.draft ?? { text: '' })
  const [pausedDrafts, setPausedDrafts] = useState<readonly Draft[]>(initial?.paused ?? [])
  const [query, setQuery] = useState(initial?.query ?? '')
  const [page, setPage] = useState<Writing['page']>(initial?.page ?? 'make')
  useLayoutEffect(() => {
    if (!allowed(epoch) || base !== resolveWorkspaceUrl(actions)) return
    if (!draft.text && !draft.brief && !pausedDrafts.length && !query && page === 'make') drafts.delete(key)
    else drafts.set(key, { draft, paused: pausedDrafts, page, query })
  }, [key, base, epoch, draft, pausedDrafts, page, query])
  return { draft, setDraft, pausedDrafts, setPausedDrafts, page, setPage, query, setQuery }
}

export function useQuestionRequest(target: QuestionTarget) {
  const [reading, setReading] = useState(false)
  const [refreshId, setRefreshId] = useState(0)
  const mounted = useRef(false)
  const refresh = useRef(target.refresh)
  const { instance, epoch, offer, enabled } = target
  const base = resolveWorkspaceUrl(actions)
  const key = requestKey(target)
  const { active: attempt, unresolved } = queries.value.get(key) ?? empty
  const current = () => queries.peek().get(key) ?? empty
  function put(active: Attempt | null, remaining: readonly Attempt[] = current().unresolved) {
    if (!allowed(epoch) || resolveWorkspaceUrl(actions) !== base) return
    const updated = new Map(queries.peek())
    if (!active && !remaining.length) updated.delete(key)
    else updated.set(key, { active, unresolved: remaining })
    queries.value = updated
  }
  useLayoutEffect(() => { refresh.current = target.refresh })
  useLayoutEffect(() => {
    mounted.current = true
    return () => { mounted.current = false }
  }, [])

  function restore(item: Attempt) {
    const held = current()
    if (!held.active && held.unresolved.includes(item)) put(item, held.unresolved.filter(other => other !== item))
  }

  async function submit(topic: string, brief?: Brief) {
    if (!mounted.current || !enabled || !allowed(epoch) || !canWriteWorkspaceContent(authSession.peek()) ||
        resolveWorkspaceUrl(actions) !== base || current().active ||
        !topic.trim() || Array.from(topic).length > offer.max) return
    const previous = current().unresolved.find(item =>
      item.request.action.topic.normalize('NFC') === topic.trim().normalize('NFC') && sameBrief(item.request.action.brief, brief))
    if (previous) {
      restore(previous)
      return
    }
    const request: QuestionRequest = {
      instance_id: instance.instance_id, expected_incarnation: instance.incarnation,
      request_id: `question-${randomUuid()}`, action: { kind: 'ask', topic: topic.trim(), confirm: offer.scope, ...(brief && { brief }) },
    }
    put({ request, receipt: { state: 'sending' } })
    const outcome = await apiMutate<unknown>('POST', actions, request, { timeoutMs: DEFAULT_POST_TIMEOUT_MS, decode: actionResponse })
    if (!allowed(epoch) || current().active?.request !== request) return
    if (!outcome.ok) {
      const denied = admissionDenied(outcome.error)
      put({ request, receipt: denied
        ? { state: 'rejected', reason: '요청을 접수할 수 없습니다. 권한과 현재 Add-on 설정을 확인해 주세요.' }
        : { state: 'unverified' } })
      return
    }
    const receipt = readReceipt(outcome.value, request)
    put({ request, receipt })
  }

  const request = attempt?.request
  const state = attempt?.receipt.state
  const seq = instance.observation_seq
  useEffect(() => {
    if (!request || !allowed(epoch) || !state || state === 'sending' || state === 'rejected') {
      setReading(false)
      return
    }
    if (state === 'confirmed' || state === 'unknown') {
      setReading(false)
      return
    }
    const controller = new AbortController()
    setReading(true)
    void fetchLaneAddonActionStatusRelay(
      { instanceId: request.instance_id, requestId: request.request_id },
      { signal: controller.signal, timeoutMs: DEFAULT_GET_TIMEOUT_MS },
    ).then(result => {
      if (controller.signal.aborted || current().active?.request !== request || !allowed(epoch)) return
      setReading(false)
      if (!result.ok) return
      const receipt = readReceipt(result.value, request)
      if (receipt.state !== 'unverified') put({ request, receipt })
    })
    return () => controller.abort()
  }, [request, state, seq, refreshId, epoch, key])
  useEffect(() => {
    if ((state === 'confirmed' || state === 'unknown') && allowed(epoch)) refresh.current()
  }, [request, state, epoch])

  function check() {
    if (!allowed(epoch)) return
    refresh.current()
    setRefreshId(n => n + 1)
  }
  function clear(ended: boolean, conflict: boolean) {
    if (state === 'sending' || current().active !== attempt) return
    // A local document can be closed while the corresponding submission
    // remains unresolved. Keep its request ID until the records agree.
    const pending = state === 'unknown' || state === 'unverified' || state === 'queued' || state === 'running'
    const keep = attempt && (conflict || (!ended && pending))
    put(null, keep ? [...unresolved, attempt] : unresolved)
    setReading(false)
  }
  return { attempt, submit, reading, check, clear, unresolved, restore }
}
