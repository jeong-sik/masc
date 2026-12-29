/** 「맡기기」: what a person marked goes to the host, as the answer to its question. */

import { signal, type ReadonlySignal, type Signal } from '@preact/signals-react'
import { resourceCache, type Observed } from '../../core/resource-cache'
import { err, ok, type Result } from '../../lib/result'
import { answerLaneAddonAsk, type ToldKeeper } from '../../api/addon-asks'
import { LANE_ADDON_ASKS_KEY, readLaneAddonAsks } from '../runtime/addon-asks-read'
import type { LaneAddonAskRow, LaneAddonAsksResponse } from '../runtime/types'
import { answersOf, NO_ANSWER, type AskAnswerDraft, type AskAnswers } from '../work/ask-answer'
import type { AskQuestionItem } from '../work/types'
import type { Pin, Round } from './design-answers'
import { forgetMarks, marksOn, saysSomething, type Marks, type Which } from './design-marks'
import { troubleIn, type Design, type DesignStore } from './design-store'
import { placeOf } from './design-pins'

export type HandIn =
  | { readonly kind: 'idle' }
  | { readonly kind: 'sending' }
  | { readonly kind: 'recorded'; readonly marks: Marks; readonly told: ToldKeeper | null }
  /** The host takes no answer any more. The round says who answered, or why the question was taken back. */
  | { readonly kind: 'closed' }
  /** Nothing says whether the answer is there. The round shows it when it is, and it can be handed in again. */
  | { readonly kind: 'unsure' }
  /** The answer is not there. */
  | { readonly kind: 'refused'; readonly say: string }

/** An answer is written down in an instant. A telephone that lost its network never says so by itself. */
const ANSWER_WITHIN_MS = 20_000

/** The questions that the design studio's worker asks about a round (`design_show`). */
const WHICH = 'which'
const WHY = 'why'
const WORDS = 'words'

const SKIPPED: AskAnswerDraft = { ...NO_ANSWER, isSkipped: true }

const choiceOf = (round: Round, which: Which) => (which.kind === 'this' ? `${round.design}/${which.draft}` : which.kind)

/** What people left on the pictures of this round since it was asked. The Keeper hears of it with the answer. */
function leftOn(design: Design, { order, at }: Round): readonly Pin[] {
  return design.pins.filter(({ who, draft, at: left }) => who === undefined && order.includes(draft) && left >= at)
}

/**
 * The answer to every question that the host asks about this round. A question without a mark is answered as skipped:
 * the host takes nothing less than all of them. A question that this board does not show is not answered for the person.
 */
export function answersFor(
  round: Round, questions: readonly AskQuestionItem[], marks: Marks, left: readonly Pin[],
): Result<AskAnswers, string> {
  const words = [
    marks.words.trim(),
    left.length > 0
      ? ['그림에 남긴 말입니다.', ...left.map(pin => `- ${placeOf(round.design, pin)}: ${pin.say.replaceAll('\n', '\n  ')}`)].join('\n')
      : '',
  ].filter(Boolean).join('\n\n')
  const given = new Map<string, AskAnswerDraft>()
  given.set(WHICH, marks.which === null
    ? { ...NO_ANSWER, text: words }
    : { ...NO_ANSWER, choiceIds: [choiceOf(round, marks.which)] })
  if (marks.because.length > 0) given.set(WHY, { ...NO_ANSWER, choiceIds: marks.because })
  if (marks.which !== null && words !== '') given.set(WORDS, { ...NO_ANSWER, text: words })

  const asked = new Map(questions.map(question => [question.questionId, question]))
  const known = [...asked.keys()].every(id => id === WHICH || id === WHY || id === WORDS)
  const takes = ([id, { choiceIds }]: readonly [string, AskAnswerDraft]) => {
    const question = asked.get(id)
    return question !== undefined && choiceIds.every(choice => question.choices.some(offered => offered.choiceId === choice))
  }
  const whole = answersOf(questions, new Map([...asked.keys()].map(id => [id, given.get(id) ?? SKIPPED])))
  return known && [...given].every(takes) && whole.kind === 'complete'
    ? ok(whole.answers)
    : err('이 물음은 여기에서 답할 수 없습니다. 플러그인 화면에서 답해 주세요.')
}

/** The words that people left on the pictures, for an answer that brings them along. */
export interface LeftWords {
  /** Those of them that nothing else brings to a Keeper. */
  unsent(design: Design, pins: readonly Pin[]): Promise<Result<readonly Pin[], string>>
  /** They went with an answer, and nothing else is to bring them. */
  settle(design: string, pins: readonly Pin[]): void
}

interface Answering { readonly answers: AskAnswers; readonly left: readonly Pin[] }

export interface Counter {
  /** How handing in the answer to this question goes. */
  of(round: Round): ReadonlySignal<HandIn>
  /** Whether the host still waits for the answer. The worker, which keeps the rounds, hears of one a moment later. */
  waits(round: Round): boolean
  /** Whether what is left on its pictures now would still go along with the answer. */
  takes(round: Round): boolean
  /** Who hears of the answer, for whoever is about to hand it in. */
  recipient(round: Round): string
  /** Reads what the host asks about the questions that wait, so that an answer can leave at once. */
  prepare(): void
  /** Hands in what is marked. While one answer is on its way no other leaves. */
  handIn(round: Round): Promise<void>
}

/**
 * `available` says whether this board still takes an answer: not when its installation was taken away or another person
 * signed in, however long an answer took to leave.
 */
export function openCounter(
  installationId: string, marksScope: string, store: DesignStore, available: () => boolean, words: LeftWords,
): Counter {
  const states = new Map<string, Signal<HandIn>>()
  function stateOf(round: Round): Signal<HandIn> {
    const had = states.get(round.ask)
    if (had !== undefined) return had
    const state = signal<HandIn>({ kind: 'idle' })
    states.set(round.ask, state)
    return state
  }

  function askedIn(asks: Observed<LaneAddonAsksResponse> | undefined, round: Round): LaneAddonAskRow | undefined {
    return asks?.kind === 'value'
      ? asks.data.asks.find(ask => ask.declaration_id === installationId && ask.ask_id === round.ask)
      : undefined
  }

  /** The whole answer, with the words that it brings along. Nothing has left for the host yet. */
  async function answering(round: Round, marks: Marks): Promise<Result<Answering, string>> {
    await store.readDesign(round.design)
    const known = store.design(round.design).peek()
    const trouble = troubleIn(known)
    if (known.kind !== 'known' || !known.whole || trouble !== undefined) {
      return err(`그림에 남긴 말을 읽지 못해 맡기지 못했습니다. ${trouble ?? '다시 맡겨 주세요.'}`)
    }
    const nobody = err('이 보드에 더 이상 답할 수 없습니다.')
    if (!available()) return nobody
    const left = await words.unsent(known.value, leftOn(known.value, round))
    if (!left.ok) return left

    let ask = askedIn(resourceCache.peek<LaneAddonAsksResponse>(LANE_ADDON_ASKS_KEY), round)
    if (ask === undefined) {
      const asks = await readLaneAddonAsks('manual')
      if (asks.kind !== 'value') return err('서버와 이어지지 않아 보내지 못했습니다.')
      ask = askedIn(asks, round)
      if (ask === undefined) return err('서버가 모르는 물음이거나 이미 닫힌 물음입니다.')
    }
    if (!available()) return nobody
    const answers = answersFor(round, ask.questions, marks, left.value)
    return answers.ok ? ok({ answers: answers.value, left: left.value }) : answers
  }

  async function send(round: Round, marks: Marks, { answers, left }: Answering): Promise<HandIn> {
    const sent = await answerLaneAddonAsk(
      { declaration_id: installationId, ask_id: round.ask }, answers, { timeoutMs: ANSWER_WITHIN_MS },
    )
    if (sent.ok) {
      words.settle(round.design, left)
      return { kind: 'recorded', marks, told: sent.value }
    }
    switch (sent.error.kind) {
      case 'conflict_cas': return { kind: 'closed' }
      case 'validation':
      case 'not_found': return { kind: 'refused', say: `서버가 이 답을 받지 않았습니다. ${sent.error.message}` }
      case 'unauthorized':
      case 'forbidden':
      case 'csrf_rejected': return { kind: 'refused', say: '이 계정으로는 답할 수 없습니다. 다시 로그인해 주세요.' }
      case 'aborted':
      case 'epoch_stale':
      case 'timeout':
      case 'network':
      case 'server':
      case 'decode': return { kind: 'unsure' }
    }
  }

  const waits = ({ kind }: HandIn) => kind !== 'recorded' && kind !== 'closed'

  return {
    of: stateOf,
    waits: round => waits(stateOf(round).value),
    takes(round) {
      const { kind } = stateOf(round).value
      return kind === 'idle' || kind === 'refused'
    },
    recipient(round) {
      const asks = resourceCache.observe<LaneAddonAsksResponse>(LANE_ADDON_ASKS_KEY).value
      const ask = askedIn(asks, round)
      if (ask === undefined) {
        return asks.kind === 'loading' ? '답을 들을 Keeper를 확인하고 있습니다.' : '답을 들을 Keeper를 확인하지 못했습니다.'
      }
      const { keeper } = ask
      if (keeper === null) return '답은 디자인 스튜디오에만 남습니다.'
      return keeper.called ? `맡기면 ${keeper.name}에게도 전합니다.`
        : `이 물음이 ${keeper.name}의 것인지 서버가 확인하지 못했습니다. 답은 디자인 스튜디오에만 남습니다.`
    },
    prepare() { void readLaneAddonAsks('mount') },
    async handIn(round) {
      const state = stateOf(round)
      if (!available()) return
      const marks = marksOn(marksScope, round)
      const before = state.peek()
      if (before.kind === 'sending' || !waits(before) || !saysSomething(marks)) return
      // What is left from now on goes by itself.
      state.value = { kind: 'sending' }
      const ready = await answering(round, marks)
      const became: HandIn = ready.ok ? await send(round, marks, ready.value)
        // That nothing leaves this time does not say that no earlier answer is there.
        : before.kind === 'unsure' ? before : { kind: 'refused', say: ready.error }
      state.value = became
      if (became.kind === 'recorded') forgetMarks(marksScope, round)
      // The rounds say what became of the answer.
      store.refresh()
    },
  }
}
