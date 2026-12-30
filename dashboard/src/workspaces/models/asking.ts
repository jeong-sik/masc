/**
 * Puts a question to the models of some steps, to see whether they answer. It uses up a little of what an account has
 * left, so a person presses for it. What came of it stands where it was pressed until they close it. Leaving the screen
 * ends it: the server stops the question that is out and asks no more.
 */

import { useEffect, useRef, useState } from 'react'
import type { BilingualCopy } from '../../lib/copy'
import { stepBody } from './changes'
import { checkSteps, type CheckedStep, type CheckEnd, type StepAnswer } from './connect/check-steps'
import { serviceNamed, type ModelAccount, type ModelOrder, type ModelSettings } from './model-types'
import { say } from './words'

export interface Asked {
  readonly steps: readonly CheckedStep[]
  /** The answers so far, by the number of the step. */
  readonly answers: ReadonlyMap<number, StepAnswer>
  /** `null` while answers are still to come. */
  readonly end: CheckEnd | null
}

export interface Asking {
  /** `null` when nothing was asked, or what came of it was closed. */
  readonly asked: Asked | null
  readonly ask: (steps: readonly CheckedStep[]) => void
  /** Waits for no more answers. Those that came stay. */
  readonly stop: () => void
  readonly close: () => void
}

/** Whether answers are still to come. Asking once more would call every model twice. */
export const isAsking = ({ asked }: Asking): boolean => asked !== null && asked.end === null

/** The steps of an order that can be asked, each with its own number in the order. The server has said already why it goes past another one. */
export const stepsToAsk = ({ name, steps }: ModelOrder): readonly CheckedStep[] =>
  steps.flatMap((step, at): readonly CheckedStep[] => (step.refusal ? [] : [{
    body: stepBody(step),
    firstAccount: step.calls.find(({ enabled }) => enabled)?.account ?? null,
    place: { kind: 'order', name, step: at },
  }]))

/** What a question uses up of whoever pays for the account. A computer of one's own asks for nothing. */
function usedUpWords(billings: readonly ModelAccount['billing'][]): BilingualCopy | null {
  const paid = billings.filter((billing) => billing !== 'LOCAL')
  if (paid.length === 0) return null
  if (paid.every((billing) => billing === 'SUBSCRIPTION')) return { ko: '한도를 조금 씁니다', en: 'uses a little of the allowance' }
  if (paid.every((billing) => billing === 'API_KEY')) return { ko: '요금이 조금 듭니다', en: 'costs a little' }
  return { ko: '한도나 요금을 조금 씁니다', en: 'uses a little of the allowance or costs a little' }
}

/** Said before models are asked, since that is not for nothing. */
export function costWords(count: number, billings: readonly ModelAccount['billing'][]): string {
  const calls: BilingualCopy = count === 1
    ? { ko: '모델을 한 번', en: 'Calls the model once' }
    : { ko: `모델 ${count}개를 한 번씩`, en: `Calls each of the ${count} models once` }
  const uses = usedUpWords(billings)
  return uses === null
    ? say(`${calls.ko} 호출합니다`, calls.en)
    : say(`${calls.ko} 호출하므로 ${uses.ko}`, `${calls.en}, which ${uses.en}`)
}

/** How the accounts are paid for that can answer when an order is asked. */
export const billingsOf = (settings: ModelSettings, { steps }: ModelOrder): readonly ModelAccount['billing'][] =>
  steps.flatMap((step) => (step.refusal ? [] : step.calls.filter(({ enabled }) => enabled).flatMap(({ account }) =>
    serviceNamed(settings, step.service)?.accounts.find(({ name }) => name === account)?.billing ?? [])))

type AskedAt = Asked & { readonly revision: string }

/** Once nobody waits any more. With no answer there is nothing left to say. */
const ended = (now: AskedAt, end: CheckEnd): AskedAt | null => (end.kind === 'stopped' && now.answers.size === 0 ? null : { ...now, end })

export function useAsking(revision: string): Asking {
  const [asked, setAsked] = useState<AskedAt | null>(null)
  const out = useRef<AbortController | null>(null)
  const cut = () => {
    out.current?.abort()
    out.current = null
  }
  useEffect(() => {
    setAsked((now) => now?.revision === revision ? now : null)
    return cut
  }, [revision])
  return {
    asked: asked?.revision === revision ? asked : null,
    ask(steps) {
      cut()
      const mine = new AbortController()
      out.current = mine
      const put = (change: (now: AskedAt) => AskedAt | null) => { if (out.current === mine) setAsked((now) => now && change(now)) }
      setAsked({ revision, steps, answers: new Map(), end: null })
      void checkSteps(steps, {
        revision,
        signal: mine.signal,
        onAnswer: ({ at, answer }) => put((now) => ({ ...now, answers: new Map(now.answers).set(at, answer) })),
      }).then((end) => put((now) => ended(now, end)))
    },
    stop() {
      cut()
      setAsked((now) => now && ended(now, { kind: 'stopped' }))
    },
    close() {
      cut()
      setAsked(null)
    },
  }
}
