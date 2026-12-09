/**
 * What a drop on the Patchbay rack asks the server, and what it hears back.
 *
 * `Query.patchbayDock` works one drop out over the editor's unsaved document
 * and `Query.patchbayDockTargets` says which places take what is dragged.
 * Neither stores anything. The server holds the rules for what fits where and
 * for the questions a drop raises, so this file only carries the drop there
 * and the answer back.
 *
 * GraphQL has no input union: a subject, a target and an answer each have one
 * field per kind, and exactly one is set. The closed sums below are turned
 * into that shape here, so a caller cannot set two.
 */

import { graphql } from 'relay-runtime'
import type {
  PatchbayDockAnswerInput,
  PatchbayDockQuery,
  PatchbayDockSubjectInput,
  PatchbayDockTargetInput,
} from '../../__generated__/PatchbayDockQuery.graphql'
import type { PatchbayDockTargetsQuery } from '../../__generated__/PatchbayDockTargetsQuery.graphql'
import type { PatchbayRelayPatch_patch$key } from '../../__generated__/PatchbayRelayPatch_patch.graphql'
import { err, ok, type Result } from '../../lib/result'
import type { PatchbayPatch } from './patchbay-model'

/** A module that is not on the rack yet, asked for by kind. The server asks
 *  for its name when it is dropped. The server's list also has SCHEDULE,
 *  CONNECTOR and FUSION, which the grammar is dropping: no screen offers them. */
export type DockTemplate =
  | 'KEEPER'
  | 'GROUP'
  | 'GOAL'
  | 'BOARD'
  | 'ADDON'
  | 'TOOL'
  | 'UTILITY_JOIN'
  | 'UTILITY_GATE'
  | 'UTILITY_SWITCH'

/** What is dragged. */
export type DockSubject =
  | { readonly kind: 'module'; readonly address: string }
  | { readonly kind: 'template'; readonly template: DockTemplate }
  | { readonly kind: 'cable_from_jack'; readonly outJack: string }
  | { readonly kind: 'cable_from_card'; readonly address: string }

/** Where it is dropped. */
export type DockTarget =
  /** A new stage before stage `insertIndex`, or after the last one. */
  | { readonly kind: 'bay_gap'; readonly insertIndex: number }
  | { readonly kind: 'bay_slot'; readonly bayIndex: number; readonly slotIndex: number }
  /** On a cable, which the module then sits in the middle of. */
  | { readonly kind: 'cable_splice'; readonly cableId: string }
  | { readonly kind: 'in_jack'; readonly inJack: string }
  | { readonly kind: 'in_card'; readonly address: string }

/** One answer to a question a drop raised. */
export type DockAnswer =
  | { readonly kind: 'text'; readonly fieldId: string; readonly text: string }
  | { readonly kind: 'number'; readonly fieldId: string; readonly number: number }
  | { readonly kind: 'flag'; readonly fieldId: string; readonly flag: boolean }
  | { readonly kind: 'items'; readonly fieldId: string; readonly items: readonly string[] }

export type DockRefusalCode =
  | 'OUTPUT_ONLY_TARGET'
  | 'NO_COMPATIBLE_PORTS'
  | 'INCOMPATIBLE_PAYLOAD_REFS'
  | 'OPERATOR_AUTHORITY_REQUIRED'
  | 'TURNLESS_CYCLE'
  | 'OUT_OF_BOUNDS'
  | 'INVALID_LAYOUT'
  | 'CABLE_NOT_FOUND'
  | 'DUPLICATE_CABLE'
  | 'INVALID_PAIR'

interface DockQuestionBase {
  readonly fieldId: string
  readonly prompt: string
  readonly required: boolean
}

/** A question the drop waits on. Each is answered with the `DockAnswer` kind
 *  named beside it. */
export type DockQuestion =
  /** Answered with `text`. `slug` means a lowercase id, not a free name. */
  | (DockQuestionBase & {
      readonly kind: 'text'
      readonly placeholder: string
      readonly suggestions: readonly string[]
      readonly slug: boolean
    })
  /** Answered with `text`: the key of one option. */
  | (DockQuestionBase & {
      readonly kind: 'select'
      readonly options: readonly { readonly key: string; readonly label: string }[]
      readonly defaultKey: string | null
    })
  /** Answered with `number`. */
  | (DockQuestionBase & { readonly kind: 'number'; readonly minNumber: number; readonly defaultNumber: number })
  /** Answered with `items`. */
  | (DockQuestionBase & { readonly kind: 'list'; readonly minItems: number; readonly defaultItems: readonly string[] })
  /** Answered with `flag`. */
  | (DockQuestionBase & { readonly kind: 'flag'; readonly defaultFlag: boolean })
  /** Asks an admin to agree that the patch becomes operator-protected. Answered with `flag`. */
  | (DockQuestionBase & { readonly kind: 'authority'; readonly detail: string })

/** Why the answers sent with a drop did not dock it. */
export interface DockRejected {
  /** The question whose answer is missing or wrong. */
  readonly fieldId: string | null
  /** Set when the answers name a drop the patch does not take. */
  readonly refusal: DockRefusalCode | null
  readonly detail: string
}

export type DockOutcome =
  /** The document after the drop. It is not stored: it becomes the editor's draft. */
  | { readonly kind: 'docked'; readonly patch: PatchbayPatch; readonly focusModule: string | null }
  /** The drop is allowed and waits on `questions`. Send the same drop again
   *  with an answer for each of them, defaults included. */
  | { readonly kind: 'needs_answers'; readonly questions: readonly DockQuestion[]; readonly rejected: DockRejected | null }
  | { readonly kind: 'refused'; readonly code: DockRefusalCode; readonly detail: string }
  /** The draft, or the document the drop would make, is not a patch. */
  | { readonly kind: 'invalid_draft'; readonly reason: string }

export type DockTargetCheck =
  | { readonly takes: true }
  | { readonly takes: false; readonly code: DockRefusalCode; readonly detail: string }

export type DockTargetsOutcome =
  /** One check for each target, in the order sent. */
  | { readonly kind: 'checked'; readonly checks: readonly DockTargetCheck[] }
  | { readonly kind: 'invalid_draft'; readonly reason: string }

export const patchbayDockQuery = graphql`
  query PatchbayDockQuery(
    $patchId: String!
    $toml: String!
    $subject: PatchbayDockSubjectInput!
    $target: PatchbayDockTargetInput!
    $answers: [PatchbayDockAnswerInput!]!
  ) {
    patchbayDock(patchId: $patchId, toml: $toml, subject: $subject, target: $target, answers: $answers) {
      __typename
      ... on PatchbayDocked {
        patch {
          ...PatchbayRelayPatch_patch
        }
        focusModule
      }
      ... on PatchbayDockNeedsAnswers {
        questions {
          __typename
          ... on PatchbayDockTextQuestion {
            fieldId
            prompt
            required
            placeholder
            suggestions
            slug
          }
          ... on PatchbayDockSelectQuestion {
            fieldId
            prompt
            required
            options {
              key
              label
            }
            defaultKey
          }
          ... on PatchbayDockNumberQuestion {
            fieldId
            prompt
            required
            minNumber
            defaultNumber
          }
          ... on PatchbayDockListQuestion {
            fieldId
            prompt
            required
            minItems
            defaultItems
          }
          ... on PatchbayDockFlagQuestion {
            fieldId
            prompt
            required
            defaultFlag
          }
          ... on PatchbayDockAuthorityQuestion {
            fieldId
            prompt
            required
            detail
          }
        }
        rejected {
          fieldId
          refusal
          detail
        }
      }
      ... on PatchbayDockRefused {
        code
        detail
      }
      ... on PatchValidationFailure {
        reason
      }
    }
  }
`

export const patchbayDockTargetsQuery = graphql`
  query PatchbayDockTargetsQuery(
    $patchId: String!
    $toml: String!
    $subject: PatchbayDockSubjectInput!
    $targets: [PatchbayDockTargetInput!]!
  ) {
    patchbayDockTargets(patchId: $patchId, toml: $toml, subject: $subject, targets: $targets) {
      __typename
      ... on PatchbayDockTargets {
        checks {
          refusal
          detail
        }
      }
      ... on PatchValidationFailure {
        reason
      }
    }
  }
`

export function dockSubjectInput(subject: DockSubject): PatchbayDockSubjectInput {
  switch (subject.kind) {
    case 'module':
      return { module: subject.address }
    case 'template':
      return { template: subject.template }
    case 'cable_from_jack':
      return { cableFromJack: subject.outJack }
    case 'cable_from_card':
      return { cableFromCard: subject.address }
  }
}

export function dockTargetInput(target: DockTarget): PatchbayDockTargetInput {
  switch (target.kind) {
    case 'bay_gap':
      return { bayGap: target.insertIndex }
    case 'bay_slot':
      return { baySlot: { bayIndex: target.bayIndex, slotIndex: target.slotIndex } }
    case 'cable_splice':
      return { cableSplice: target.cableId }
    case 'in_jack':
      return { inJack: target.inJack }
    case 'in_card':
      return { inCard: target.address }
  }
}

export function dockAnswerInput(answer: DockAnswer): PatchbayDockAnswerInput {
  switch (answer.kind) {
    case 'text':
      return { fieldId: answer.fieldId, text: answer.text }
    case 'number':
      return { fieldId: answer.fieldId, number: answer.number }
    case 'flag':
      return { fieldId: answer.fieldId, flag: answer.flag }
    case 'items':
      return { fieldId: answer.fieldId, items: [...answer.items] }
  }
}

function refusalCode(raw: string): Result<DockRefusalCode, string> {
  switch (raw) {
    case 'OUTPUT_ONLY_TARGET':
    case 'NO_COMPATIBLE_PORTS':
    case 'INCOMPATIBLE_PAYLOAD_REFS':
    case 'OPERATOR_AUTHORITY_REQUIRED':
    case 'TURNLESS_CYCLE':
    case 'OUT_OF_BOUNDS':
    case 'INVALID_LAYOUT':
    case 'CABLE_NOT_FOUND':
    case 'DUPLICATE_CABLE':
    case 'INVALID_PAIR':
      return ok(raw)
    default:
      return err(`Unknown PatchbayDockRefusalCode: ${raw}`)
  }
}

type DockPayload = PatchbayDockQuery['response']['patchbayDock']
type QuestionPayload = Extract<DockPayload, { readonly __typename: 'PatchbayDockNeedsAnswers' }>['questions'][number]

function dockQuestion(question: QuestionPayload): Result<DockQuestion, string> {
  switch (question.__typename) {
    case 'PatchbayDockTextQuestion':
      return ok({
        kind: 'text',
        fieldId: question.fieldId,
        prompt: question.prompt,
        required: question.required,
        placeholder: question.placeholder,
        suggestions: [...question.suggestions],
        slug: question.slug,
      })
    case 'PatchbayDockSelectQuestion':
      return ok({
        kind: 'select',
        fieldId: question.fieldId,
        prompt: question.prompt,
        required: question.required,
        options: question.options.map((option) => ({ key: option.key, label: option.label })),
        defaultKey: question.defaultKey ?? null,
      })
    case 'PatchbayDockNumberQuestion':
      return ok({
        kind: 'number',
        fieldId: question.fieldId,
        prompt: question.prompt,
        required: question.required,
        minNumber: question.minNumber,
        defaultNumber: question.defaultNumber,
      })
    case 'PatchbayDockListQuestion':
      return ok({
        kind: 'list',
        fieldId: question.fieldId,
        prompt: question.prompt,
        required: question.required,
        minItems: question.minItems,
        defaultItems: [...question.defaultItems],
      })
    case 'PatchbayDockFlagQuestion':
      return ok({
        kind: 'flag',
        fieldId: question.fieldId,
        prompt: question.prompt,
        required: question.required,
        defaultFlag: question.defaultFlag,
      })
    case 'PatchbayDockAuthorityQuestion':
      return ok({
        kind: 'authority',
        fieldId: question.fieldId,
        prompt: question.prompt,
        required: question.required,
        detail: question.detail,
      })
    default:
      return err(`Unknown PatchbayDockQuestion: ${question.__typename}`)
  }
}

/**
 * Reads the answer to one drop. `readPatch` turns the patch of a docked
 * answer into the editor's patch; the rack's transport owns that reading.
 * `Error` names a value this screen does not know, so that it is not drawn as
 * something else.
 */
export function decodeDockOutcome(
  payload: DockPayload,
  readPatch: (patch: PatchbayRelayPatch_patch$key) => PatchbayPatch,
): Result<DockOutcome, string> {
  switch (payload.__typename) {
    case 'PatchbayDocked':
      return ok({ kind: 'docked', patch: readPatch(payload.patch), focusModule: payload.focusModule ?? null })
    case 'PatchbayDockNeedsAnswers': {
      const questions: DockQuestion[] = []
      for (const raw of payload.questions) {
        const question = dockQuestion(raw)
        if (!question.ok) return question
        questions.push(question.value)
      }
      if (payload.rejected === null || payload.rejected === undefined) {
        return ok({ kind: 'needs_answers', questions, rejected: null })
      }
      const rawRefusal = payload.rejected.refusal ?? null
      const refusal = rawRefusal === null ? ok<DockRefusalCode | null, string>(null) : refusalCode(rawRefusal)
      if (!refusal.ok) return refusal
      return ok({
        kind: 'needs_answers',
        questions,
        rejected: { fieldId: payload.rejected.fieldId ?? null, refusal: refusal.value, detail: payload.rejected.detail },
      })
    }
    case 'PatchbayDockRefused': {
      const code = refusalCode(payload.code)
      if (!code.ok) return code
      return ok({ kind: 'refused', code: code.value, detail: payload.detail })
    }
    case 'PatchValidationFailure':
      return ok({ kind: 'invalid_draft', reason: payload.reason })
    default:
      return err(`Unknown PatchbayDockResult: ${payload.__typename}`)
  }
}

export function decodeDockTargetsOutcome(
  payload: PatchbayDockTargetsQuery['response']['patchbayDockTargets'],
): Result<DockTargetsOutcome, string> {
  switch (payload.__typename) {
    case 'PatchbayDockTargets': {
      const checks: DockTargetCheck[] = []
      for (const raw of payload.checks) {
        const rawRefusal = raw.refusal ?? null
        if (rawRefusal === null) {
          checks.push({ takes: true })
          continue
        }
        const code = refusalCode(rawRefusal)
        if (!code.ok) return code
        checks.push({ takes: false, code: code.value, detail: raw.detail ?? '' })
      }
      return ok({ kind: 'checked', checks })
    }
    case 'PatchValidationFailure':
      return ok({ kind: 'invalid_draft', reason: payload.reason })
    default:
      return err(`Unknown PatchbayDockTargetsResult: ${payload.__typename}`)
  }
}
