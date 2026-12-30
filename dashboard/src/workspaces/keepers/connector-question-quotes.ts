import { useCallback, useLayoutEffect, useMemo, useRef, useState } from 'react'
import { authSession, canAccessAdmin, isEpochCurrent, sessionEpoch } from '../../core/auth'
import { quoteSource, type Quote } from './connector-question-source'
import { contextFor, mayAsk, type TimelineSelection } from './connector-timeline-selection'
import { keeperOwnershipKey } from './keeper-access'

type Choice = Quote & { readonly include: boolean }
type Choices = ReadonlyMap<string, Choice | null>
type Read = { readonly controller: AbortController; readonly id: string | null }

export function useQuestionQuotes(selection: TimelineSelection, personal: boolean, draft: string) {
  const { open, records, selected, keeper, ownership } = selection
  const epoch = sessionEpoch.value
  const admin = canAccessAdmin(authSession.value)
  const sources = useMemo(() => {
    const byId = new Map(selected.map(row => [row.id, row]))
    return records.map(record => {
      const row = byId.get(record.id)
      return open && row ? quoteSource(row, personal, admin) : null
    })
  }, [open, records, selected, personal, admin])
  // Live refreshes rebuild row objects. Bind consent to the ordered sources
  // and their current visibility, never a group key, index or object address.
  const scope = useMemo(() => open ? JSON.stringify([epoch, keeper, keeperOwnershipKey(ownership), personal, admin,
    records.map((r, i) => [r.id, r.fields, sources[i]?.identity])]) : null,
  [open, epoch, keeper, ownership, personal, admin, records, sources])
  const [choices, setChoices] = useState<Choices | null>(null)
  const [busy, setBusy] = useState<Read | null>(null)
  const [problem, setProblem] = useState('')
  const active = useRef<Read | null>(null)
  const cancel = useCallback(() => {
    active.current?.controller.abort()
    active.current = null
    setBusy(null)
  }, [])
  const reset = useCallback((choosing: boolean) => {
    cancel()
    setChoices(choosing ? new Map() : null)
    setProblem('')
  }, [cancel])
  useLayoutEffect(() => {
    reset(false)
    return () => { active.current?.controller.abort() }
  }, [scope, reset])
  useLayoutEffect(() => {
    if (active.current?.id === null) cancel()
  }, [draft, cancel])

  const begin = (id: string | null) => {
    const request = { controller: new AbortController(), id }
    active.current = request
    setBusy(request)
    setProblem('')
    return request.controller.signal
  }
  const current = (signal: AbortSignal) => !signal.aborted && isEpochCurrent(epoch)
    && mayAsk(ownership, authSession.peek()) && admin === canAccessAdmin(authSession.peek())
  const load = async (index: number) => {
    const id = records[index]?.id
    const source = sources[index]
    if (!id || !source || !choices || active.current) return
    const signal = begin(id)
    const quote = await source.read(signal).catch(() => null)
    if (!current(signal)) return
    cancel()
    setChoices(new Map(choices).set(id, quote && { ...quote, include: false }))
  }
  const include = (id: string, value: boolean) => {
    const choice = choices?.get(id)
    if (!choice) return
    cancel()
    setProblem('')
    setChoices(new Map(choices ?? []).set(id, { ...choice, include: value }))
  }
  const approved = records.flatMap(({ id }, index) => {
    const choice = choices?.get(id)
    const source = sources[index]
    return choice?.include && source ? [{ id, index, choice, source }] : []
  })
  // surface_context becomes turn instructions. External text belongs only
  // to the user's message, with the same wire representation in Preview.
  const message = draft.trim() + (approved.length ? '\n\n외부 기록 인용 (JSON)\n' + JSON.stringify(
    approved.map(({ index, choice, source }) => ({ record: index + 1, kind: source.label, text: choice.text })),
  ) : '')
  const payload = { message, surface_context: contextFor(records) }
  const ready = !busy && (!choices || approved.length > 0)
  const send = async (post: () => void) => {
    if (!ready || active.current) return
    if (approved.length) {
      const signal = begin(null)
      for (const { id, source, choice } of approved) {
        const fresh = await source.read(signal).catch(() => null)
        if (!current(signal)) return
        if (!fresh || fresh.text !== choice.text || fresh.sourceId !== choice.sourceId) {
          cancel()
          setChoices(new Map(choices ?? []).set(id, null))
          setProblem('내용이 바뀌었거나 다시 읽을 수 없어 보내지 않았습니다. 내용을 다시 확인하세요.')
          return
        }
      }
      reset(false)
    }
    post()
  }
  return { sources, choices, reset, load, include, payload, ready, send, busy, problem,
    included: approved.map(({ index }) => index + 1) }
}
