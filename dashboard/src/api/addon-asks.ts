import { apiGet, apiMutate, type ApiRequestOptions } from '../core/transport'
import { asNonEmptyString } from '../lib/json-coerce'
import type { AskAnswers } from '../workspaces/work/ask-answer'
import type { AskChoiceItem, AskQuestionItem } from '../workspaces/work/types'
import type { LaneAddonAskRow, LaneAddonAsksResponse, LaneAddonAskTarget, StudyAddress, StudyLanes, StudyNote } from '../workspaces/runtime/types'
import {
  expectNullableStringField,
  expectRequiredNumberField,
  expectRequiredArrayField,
  expectRequiredRecordField,
  expectRequiredStringField,
  expectWireRecord,
} from '../lib/wire-decode'

const ASK_PATH = '/api/v1/lane-addons/asks'
export type AddonAskId = Pick<LaneAddonAskRow, 'declaration_id' | 'ask_id'>

export function fetchLaneAddonAsks(
  opts: Pick<ApiRequestOptions<unknown>, 'signal' | 'timeoutMs' | 'fetchImpl'>,
) {
  return apiGet<LaneAddonAsksResponse>(ASK_PATH, { ...opts, decode: decodeLaneAddonAsksResponse })
}

export function decodeStudyLanes(raw: unknown): StudyLanes {
  const fields = expectWireRecord(raw, 'study')
  const lane = (name: keyof StudyLanes) => {
    const id = expectRequiredStringField(fields, name, 'study')
    if (id.trim() === '') throw new Error(`학습 결과 위치가 비었습니다 (${name}).`)
    return id
  }
  const lanes = {
    questions_lane: lane('questions_lane'), measures_lane: lane('measures_lane'),
    review_lane: lane('review_lane'), scorecard_lane: lane('scorecard_lane'),
    topics_lane: lane('topics_lane'), sessions_lane: lane('sessions_lane'),
  }
  if (new Set(Object.values(lanes)).size !== Object.keys(lanes).length) throw new Error('학습 결과의 위치가 겹칩니다.')
  return lanes
}

function decodeMode(raw: string, context: string): AskQuestionItem['mode'] {
  if (raw === 'single' || raw === 'multi') return raw
  throw new Error(`${context}: 알 수 없는 답변 방식 "${raw}"입니다.`)
}

function decodeChoice(raw: unknown, context: string): AskChoiceItem {
  const choice = expectWireRecord(raw, context)
  return {
    choiceId: expectRequiredStringField(choice, 'choice_id', context),
    label: expectRequiredStringField(choice, 'label', context),
    description: expectNullableStringField(choice, 'description', context),
  }
}

/** One question as `Keeper_ask_operator_projection.ask_question_json` writes it. */
function decodeQuestion(raw: unknown, context: string): AskQuestionItem {
  const question = expectWireRecord(raw, context)
  const freeText = expectRequiredRecordField(question, 'free_text', context)
  return {
    questionId: expectRequiredStringField(question, 'question_id', context),
    header: expectRequiredStringField(question, 'header', context),
    prompt: expectRequiredStringField(question, 'prompt', context),
    mode: decodeMode(expectRequiredStringField(question, 'mode', context), context),
    // `free_text` comes with every question; its `hint` comes only when the author invited words.
    // A blank hint is none, as the Inbox reads it.
    freeTextHint: freeText.hint === undefined
      ? null
      : asNonEmptyString(expectNullableStringField(freeText, 'hint', `${context}.free_text`)),
    choices: expectRequiredArrayField(question, 'choices', context)
      .map((choice, index) => decodeChoice(choice, `${context}.choices[${index}]`)),
  }
}

/** Absent or null when the Add-on asks for nobody in particular. */
function decodeKeeper(raw: unknown, context: string): LaneAddonAskRow['keeper'] {
  if (raw === undefined || raw === null) return null
  const keeper = expectWireRecord(raw, context)
  const { called } = keeper
  if (typeof called !== 'boolean') throw new Error(`${context}: "called" 필드는 참이나 거짓이어야 합니다.`)
  return { name: expectRequiredStringField(keeper, 'name', context), called }
}

/** What became of a recorded answer for the Keeper that the question was asked for, as `told_json` writes it. */
export type ToldKeeper =
  | { readonly keeper: string; readonly delivered: true }
  | { readonly keeper: string; readonly delivered: false; readonly detail: string }

/** Null when the Add-on asked for nobody in particular. */
function decodeToldKeeper(told: unknown): ToldKeeper | null {
  const context = 'POST /api/v1/lane-addons/ask-answer'
  if (told === undefined || told === null) return null
  const outcome = expectWireRecord(told, `${context} told`)
  const keeper = expectRequiredStringField(outcome, 'keeper', `${context} told`)
  if (typeof outcome.delivered !== 'boolean') throw new Error(`${context}: Keeper 전달 여부가 없습니다.`)
  return outcome.delivered
    ? { keeper, delivered: true }
    : { keeper, delivered: false, detail: expectRequiredStringField(outcome, 'detail', `${context} told`) }
}

function decodeTarget(ask: Record<string, unknown>, context: string): LaneAddonAskTarget {
  if (ask.study === undefined) {
    if (ask.addon_id === undefined && ask.answer_instance_id === undefined) return {}
    const addon_id = expectRequiredStringField(ask, 'addon_id', context)
    if (ask.answer_instance_id === undefined) return { addon_id }
    const answer_instance_id = expectRequiredStringField(ask, 'answer_instance_id', context)
    if (!answer_instance_id.trim()) throw new Error(`${context}에서 답을 받을 워커 ID가 비었습니다.`)
    return { addon_id, answer_instance_id }
  }
  if (ask.addon_id !== undefined || ask.answer_instance_id !== undefined) {
    throw new Error(`${context}에서 답변 화면을 두 곳으로 지정했습니다.`)
  }
  const study = expectWireRecord(ask.study, `${context}.study`)
  if ('state' in study) {
    if ((study.state !== 'waiting_for_worker' && study.state !== 'disabled') || Object.keys(study).length !== 1) {
      throw new Error(`${context}에서 퀴즈 워커 상태를 확인할 수 없습니다.`)
    }
    return { study: { state: study.state } }
  }
  return { study: {
    ...decodeStudyLanes(study), instance_id: expectRequiredStringField(study, 'instance_id', context),
  } }
}

function decodeNotes(ask: Record<string, unknown>, questions: readonly AskQuestionItem[], context: string): StudyNote[] {
  const notes = expectRequiredArrayField(ask, 'study_notes', context)
  if (notes.length !== questions.length) throw new Error(`${context}에서 시험 범위와 문항 수가 다릅니다.`)
  return notes.map((raw, index) => {
    const path = `${context}.study_notes[${index}]`
    const note = expectWireRecord(raw, path)
    const questionId = expectRequiredStringField(note, 'question_id', path)
    const topic = expectRequiredStringField(note, 'topic', path)
    const summary = expectRequiredStringField(note, 'summary', path)
    const quotes = expectRequiredArrayField(note, 'quotes', path).map(value => {
      if (typeof value !== 'string' || !value.trim()) throw new Error(`${path}에 근거가 비었습니다.`)
      return value
    })
    if (questionId !== questions[index]?.questionId || !topic.trim() || !summary.trim() || !quotes.length
        || Object.keys(note).some(key => !['question_id', 'topic', 'summary', 'quotes'].includes(key))) {
      throw new Error(`${path}의 정리 노트를 확인할 수 없습니다.`)
    }
    return { questionId, topic, summary, quotes }
  })
}

export function decodeLaneAddonAsksResponse(raw: unknown): LaneAddonAsksResponse {
  const route = `GET ${ASK_PATH}`
  const asks = expectRequiredArrayField(expectWireRecord(raw, route), 'asks', route)
  return {
    asks: asks.map((row, index): LaneAddonAskRow => {
      const context = `${route} asks[${index}]`
      const ask = expectWireRecord(row, context)
      const target = decodeTarget(ask, context)
      const questions = expectRequiredArrayField(ask, 'questions', context)
        .map((question, at) => decodeQuestion(question, `${context}.questions[${at}]`))
      if (questions.length === 0 || new Set(questions.map((q) => q.questionId)).size !== questions.length) {
        throw new Error(`${context}에서 답할 질문을 구분할 수 없습니다.`)
      }
      return {
        asked_at: expectRequiredNumberField(ask, 'asked_at', context),
        ...target,
        declaration_id: expectRequiredStringField(ask, 'declaration_id', context),
        title: expectRequiredStringField(ask, 'title', context),
        ask_id: expectRequiredStringField(ask, 'ask_id', context),
        context: expectNullableStringField(ask, 'context', context),
        keeper: decodeKeeper(ask.keeper, `${context}.keeper`),
        questions,
        ...(ask.study_notes === undefined ? {} : { studyNotes: decodeNotes(ask, questions, context) }),
      }
    }),
  }
}

/** Only the installation id is needed for the whole history. To recover an
 *  individual receipt the server must confirm that exact answer as well. */
type StudyLookup =
  | { readonly state: 'installation' | 'answered'; readonly address: StudyAddress | null }
  | { readonly state: 'missing' | 'open' | 'withdrawn'; readonly address: null }

export function findStudyAddress(declarationId: string, askId: string | null, signal?: AbortSignal) {
  const query = new URLSearchParams({ declaration_id: declarationId })
  if (askId !== null) query.set('ask_id', askId)
  const route = `${ASK_PATH}?${query}`
  return apiGet<StudyLookup>(route, {
    ...(signal && { signal }), cache: 'no-store',
    decode: raw => {
      const row = expectWireRecord(raw, route)
      if (row.declaration_id !== declarationId || row.ask_id !== askId) {
        throw new Error('확인할 수 있는 풀이가 없습니다. 요청한 설치 또는 질문과 다른 응답입니다.')
      }
      let state: 'installation' | 'answered'
      if (askId === null) {
        if (row.resolution !== null) throw new Error('설치 기록과 질문 상태가 섞여 있습니다.')
        state = 'installation'
      } else {
        if (row.resolution === null) return { state: 'missing', address: null }
        const status = expectRequiredStringField(expectRequiredRecordField(row, 'resolution', route), 'state', route)
        if (status === 'open' || status === 'withdrawn') return { state: status, address: null }
        if (status !== 'answered') throw new Error('질문의 저장 상태를 읽을 수 없습니다.')
        state = status
      }
      if (row.study === null) return { state, address: null }
      const study = expectWireRecord(row.study, route)
      return { state, address: { ...decodeStudyLanes(study), instance_id: expectRequiredStringField(study, 'instance_id', route) } }
    },
  })
}

/** The receipt belongs to the exact target. A failed delivery to a Keeper
 *  still records the answer and must never trigger another submission. */
export function answerLaneAddonAsk(
  ask: AddonAskId,
  answers: AskAnswers,
  opts: Pick<ApiRequestOptions<unknown>, 'timeoutMs'> = {},
) {
  const { declaration_id, ask_id } = ask
  return apiMutate('POST', '/api/v1/lane-addons/ask-answer', { declaration_id, ask_id, answers }, {
    ...opts,
    decode: (raw) => {
      const receipt = expectWireRecord(raw, 'ask-answer')
      if (receipt.recorded !== true || receipt.declaration_id !== declaration_id
        || receipt.ask_id !== ask_id || receipt.answer_count !== answers.length) {
        throw new Error('보낸 답이 이 질문에 기록됐는지 확인할 수 없습니다.')
      }
      return decodeToldKeeper(receipt.told)
    },
  })
}
