import { useLayoutEffect, useRef, useState } from 'react'
import { authSession, currentSessionEpoch, isEpochCurrent } from '../../core/auth'
import { randomUuid } from '../../lib/uuid'
import { recoverCutReplyFromJournal } from './chat-reply-journal'
import { streamKeeperChat } from './chat-stream'
import { acceptedReplyState } from './chat-stream-notices'
import { useQuestionQuotes } from './connector-question-quotes'
import { mayAsk, type Evidence, type TimelineSelection } from './connector-timeline-selection'

interface Question {
  readonly keeper: string
  readonly id: string
  readonly prompt: string
  readonly records: readonly Evidence[]
  readonly included: readonly number[]
  readonly reply: string
  readonly status: 'sending' | 'streaming' | 'done' | 'failed' | 'unknown'
  readonly problem?: string
}

export function useTimelineThread(selection: TimelineSelection, personal: boolean) {
  const { keeper, ownership, records, missing } = selection
  const [questions, setQuestions] = useState<readonly Question[]>([])
  const [drafts, setDrafts] = useState<ReadonlyMap<string, string>>(() => new Map())
  const active = useRef<AbortController | null>(null)
  const draft = keeper ? drafts.get(keeper) ?? '' : ''
  const quotes = useQuestionQuotes(selection, personal, draft)
  const edit = (text: string) => {
    if (keeper) setDrafts(prev => new Map(prev).set(keeper, text))
  }
  useLayoutEffect(() => () => { active.current?.abort() }, [])
  const pending = questions.find(q => q.status === 'sending' || q.status === 'streaming')
  const canSend = quotes.ready && !pending && !missing && !!records.length && !!draft.trim()
  // A cut stream may already have caused a turn. Read the same operation's
  // journal on recovery. Never submit the question again to obtain its reply.
  const run = async (previous?: Question) => {
    if (!keeper || active.current || !mayAsk(ownership, authSession.peek())) return
    if (previous ? previous.keeper !== keeper : !canSend || records.some(r => r.keeper !== keeper)) return
    const question: Question = previous ?? {
      id: 'btw-' + randomUuid(), keeper, prompt: draft.trim(), records, included: quotes.included, status: 'sending', reply: '',
    }
    const controller = new AbortController()
    active.current = controller
    const { signal } = controller
    const epoch = currentSessionEpoch()
    const current = () => !signal.aborted && isEpochCurrent(epoch) && mayAsk(ownership, authSession.peek())
    const update = (change: (q: Question) => Partial<Question>) => {
      if (current()) setQuestions(list => list.map(q => q.id === question.id ? { ...q, ...change(q) } : q))
    }
    const fail = (problem: string) => update(() => ({ status: 'failed', problem }))
    const uncertain = (problem: string) => update(() => ({ status: 'unknown', problem }))
    const resetReply = () => update(() => ({ reply: '' }))
    try {
      if (!previous) {
        setQuestions(list => [...list, question])
        edit('')
        const result = await streamKeeperChat({
          keeper, message: quotes.payload.message, operationId: question.id, signal,
          mode: { kind: 'btw', surfaceContext: quotes.payload.surface_context },
          callbacks: {
            onAccepted: () => update(() => ({ status: 'streaming' })),
            onTurnStarted: resetReply, onAttemptStarted: resetReply,
            onTextDelta: delta => update(q => ({ reply: q.reply + delta })),
            onReplyDetails: text => update(q => ({ reply: text || q.reply })),
            onFinished: () => update(() => ({ status: 'done' })),
            onError: fail, onRefused: fail,
            onCancelled: () => fail('질문이 취소됐습니다.'),
          },
        })
        if (result.terminal || !current()) return
      }
      update(() => ({ status: 'streaming', problem: undefined }))
      const read = await recoverCutReplyFromJournal(keeper, question.id, { ownership, signal })
      if (!read.ok) {
        uncertain(read.error.message)
        return
      }
      const { state, text, failureDetail } = read.value
      const { detail } = acceptedReplyState(state)
      update(q => ({ reply: text || q.reply }))
      if (state === 'Succeeded') update(() => ({ status: 'done' }))
      else if (detail) fail(failureDetail ?? detail)
      else uncertain('Keeper가 아직 답변을 마치지 않았습니다.')
    } catch (error) {
      uncertain(error instanceof Error ? error.message : '답변 상태를 확인할 수 없습니다.')
    } finally {
      active.current = null
    }
  }
  return {
    questions: questions.filter(q => q.keeper === keeper), draft, edit, canSend, pending,
    quotes, send: () => { if (canSend) void quotes.send(() => void run()) },
    recover: (question: Question) => { if (!quotes.busy) void run(question) },
  }
}
