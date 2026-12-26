/** The questions installed Add-ons ask the operator: `GET /api/v1/lane-addons/asks`, and the answer to one. */

import { noticeNamesFor } from '../../core/observer-notice'
import { resourceCache, type FetchReason, type Observed } from '../../core/resource-cache'
import { apiGet, apiMutate, type ApiError, type ApiRequestOptions } from '../../core/transport'
import { asNonEmptyString } from '../../lib/json-coerce'
import type { Result } from '../../lib/result'
import {
  expectNullableStringField,
  expectRequiredArrayField,
  expectRequiredNumberField,
  expectRequiredRecordField,
  expectRequiredStringField,
  expectWireRecord,
} from '../../lib/wire-decode'
import type { AskAnswers } from '../work/ask-answer'
import type { AskChoiceItem, AskQuestionItem } from '../work/types'
import type { LaneAddonAskRow, LaneAddonAsksResponse } from './types'

export const LANE_ADDON_ASKS_KEY = 'runtime:lane-addons-asks'

type AskId = Pick<LaneAddonAskRow, 'declaration_id' | 'ask_id'>

/** Two installations of one package may ask under the same id. */
export const addonAskKey = (ask: AskId): string => JSON.stringify([ask.declaration_id, ask.ask_id])

function decodeMode(raw: string, context: string): AskQuestionItem['mode'] {
  if (raw === 'single' || raw === 'multi') return raw
  throw new Error(`${context}: 알 수 없는 답변 방식 "${raw}" 입니다.`)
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
function decodeToldKeeper(raw: unknown): ToldKeeper | null {
  const context = 'POST /api/v1/lane-addons/ask-answer'
  const { recorded, told } = expectWireRecord(raw, context)
  if (recorded !== true) throw new Error(`${context}: 답을 기록했다는 말이 없는 응답입니다.`)
  if (told === undefined || told === null) return null
  const outcome = expectWireRecord(told, `${context} told`)
  const keeper = expectRequiredStringField(outcome, 'keeper', `${context} told`)
  return outcome.delivered === true
    ? { keeper, delivered: true }
    : { keeper, delivered: false, detail: expectRequiredStringField(outcome, 'detail', `${context} told`) }
}

function decodeLaneAddonAsksResponse(raw: unknown): LaneAddonAsksResponse {
  const route = 'GET /api/v1/lane-addons/asks'
  const asks = expectRequiredArrayField(expectWireRecord(raw, route), 'asks', route)
  return {
    asks: asks.map((row, index): LaneAddonAskRow => {
      const context = `${route} asks[${index}]`
      const ask = expectWireRecord(row, context)
      return {
        declaration_id: expectRequiredStringField(ask, 'declaration_id', context),
        title: expectRequiredStringField(ask, 'title', context),
        ask_id: expectRequiredStringField(ask, 'ask_id', context),
        asked_at: expectRequiredNumberField(ask, 'asked_at', context),
        context: expectNullableStringField(ask, 'context', context),
        keeper: decodeKeeper(ask.keeper, `${context}.keeper`),
        questions: expectRequiredArrayField(ask, 'questions', context)
          .map((question, at) => decodeQuestion(question, `${context}.questions[${at}]`)),
      }
    }),
  }
}

/** The questions that wait now. Whoever may read the workspace may read them; an answer requires CanAdmin. */
export function fetchLaneAddonAsks(
  opts: Pick<ApiRequestOptions<unknown>, 'signal' | 'timeoutMs' | 'fetchImpl'>,
): Promise<Result<LaneAddonAsksResponse, ApiError>> {
  return apiGet('/api/v1/lane-addons/asks', { ...opts, decode: decodeLaneAddonAsksResponse })
}

/** Reads the questions that wait into the shared cache entry. */
export function readLaneAddonAsks(reason: FetchReason): Promise<Observed<LaneAddonAsksResponse>> {
  return resourceCache.fetch<LaneAddonAsksResponse>(
    LANE_ADDON_ASKS_KEY,
    (signal) => fetchLaneAddonAsks({ signal }),
    { ttlMs: 15_000, topics: ['lane_addon', 'lane_addon_asks_changed', ...noticeNamesFor(['lane_addon_asks'])], reason },
  )
}

/** The server reads the body with `decode_ask_answer` (server_routes_http_routes_lane_addons.ml) and requires CanAdmin. */
export function answerLaneAddonAsk(
  ask: AskId,
  answers: AskAnswers,
  opts: Pick<ApiRequestOptions<unknown>, 'timeoutMs'> = {},
): Promise<Result<ToldKeeper | null, ApiError>> {
  return apiMutate('POST', '/api/v1/lane-addons/ask-answer', {
    declaration_id: ask.declaration_id,
    ask_id: ask.ask_id,
    answers,
  }, { ...opts, decode: decodeToldKeeper })
}
