/** The models of the reviewers of a plugin, saved as the steps of the internal jobs that ask them. */

import type { BilingualCopy } from '../../lib/copy'
import { stepBody } from '../models/changes'
import type { Edit } from '../models/edit'
import { accountsFor, offerOf, ownSteps, serviceNamed, type ModelJob, type ModelSettings, type ModelStep } from '../models/model-types'
import { describeChanges, drawDescribed, drawStep, offersSaid, type StepDraft } from '../models/step-draft'
import { takesPictures, unfitOf, unfitWords, votersOf, type Called, type ReviewRole, type Team } from './addon-role-plan'

/** One place in a role. */
export interface Seat {
  readonly role: ReviewRole
  /** Counts from 0. */
  readonly index: number
  /** The internal job that asks it, and the one that asks the first reviewer of the role. */
  readonly job: string
  readonly firstJob: string
  /** Whether the plugin holds commissions to the calls it makes, or will once it is on the list. */
  readonly isHeld: boolean
}

export function seatWords({ role, index }: Seat): BilingualCopy {
  return role.seats.length === 1
    ? { ko: `「${role.title}」 검수자`, en: `The reviewer of “${role.title}”` }
    : { ko: `「${role.title}」 ${index + 1}번 검수자`, en: `Reviewer ${index + 1} of “${role.title}”` }
}

export const jobNamed = (settings: ModelSettings, name: string): ModelJob | undefined => settings.jobs.find((job) => job.name === name)

export function stepsOfJob(settings: ModelSettings, name: string): readonly ModelStep[] {
  const job = jobNamed(settings, name)
  return job ? ownSteps(job) : []
}

/**
 * The draft with the accounts that are on now written into it, and the same draft where they are. The plugin holds a
 * commission to the calls it began with, so an account that is connected or turned on later must not become one of them.
 * Of a client whose accounts nobody chose, those that do not say how many calls they take at once do no jobs: the server
 * leaves them out, and would refuse them by name.
 */
export function withAccountsOn(settings: ModelSettings, draft: StepDraft): StepDraft {
  const on = accountsFor(settings, draft.service, draft.accounts).filter(({ enabled }) => enabled)
  const isOpen = draft.accounts === null && serviceNamed(settings, draft.service)?.kind === 'CLIENT'
  const able = isOpen ? on.filter(({ maxConcurrent }) => typeof maxConcurrent === 'number') : on
  const names = (able.length > 0 ? able : on).map(({ name }) => name)
  return names.length === 0 || names.length === draft.accounts?.length ? draft : { ...draft, accounts: names }
}

/** Why the plugin could not hold a role to its reviewers once an edit of some of them is saved, or `null`. */
export function troubleAfter(edit: Edit | null, stored: ModelSettings, called: Called, seats: readonly Seat[], { role, team }: { readonly role: ReviewRole; readonly team: Team }): string | null {
  const drawn = edit?.draw(stored)
  if (!drawn) return null
  const next = new Map(called.admitted)
  for (const seat of seats.filter((entry) => entry.role.id === role.id)) {
    const calls = stepsOfJob(drawn, seat.job).flatMap((step) => step.calls.filter(({ enabled }) => enabled).map(({ account }) => ({ id: `${account} ${step.model}`, model: step.model, unfit: unfitOf(called, step, [account]) })))
    next.set(role.seats[seat.index]!, calls)
  }
  const voters = votersOf(role, team, { ...called, admitted: next })
  return voters.ok ? null : voters.error
}

/** Why a model cannot read what a role sends, or `null`. */
function misfitOf(settings: ModelSettings, role: ReviewRole, { service, model, listed }: StepDraft): BilingualCopy | null {
  if (!takesPictures(role)) return null
  const { title, images, singleUserMessage } = role
  if ((offerOf(settings, service, model) ?? listed)?.takesImages !== true) {
    return images === null ? {
      ko: `플러그인이 「${title}」에 그림을 보내는지 알려 주지 않습니다. ${model} 모델은 그림을 받는다고 알려져 있지 않으니 다른 모델을 고르세요.`,
      en: `The plugin does not say whether it sends images to “${title}”, and ${model} is not known to take them. Choose another model.`,
    } : {
      ko: `「${title}」에는 그림이 필요한데, ${model} 모델이 그림을 받는다고 알려져 있지 않습니다. 다른 모델을 고르세요.`,
      en: `“${title}” needs images, and ${model} is not known to take them. Choose another model.`,
    }
  }
  if (singleUserMessage || serviceNamed(settings, service)?.kind !== 'CLIENT') return null
  return singleUserMessage === null ? {
    ko: `플러그인이 「${title}」에 그림을 어떻게 보내는지 알려 주지 않습니다. 여러 메시지로 나눠 보내면 공식 클라이언트는 받지 못하니 API 서비스의 모델을 고르세요.`,
    en: `The plugin does not say how it sends images to “${title}”. Over several messages an official client cannot take them, so choose a model of an API service.`,
  } : {
    ko: `「${title}」 역할은 그림을 여러 메시지로 나눠 보냅니다. 공식 클라이언트는 그렇게 받지 못하니 API 서비스의 모델을 고르세요.`,
    en: `“${title}” sends its images over several messages, which an official client cannot take. Choose a model of an API service.`,
  }
}

/** What the server said of a call like it, which another step makes or made when the models were read, or `null`. */
function unfitWordsOf(settings: ModelSettings, called: Called, draft: StepDraft): BilingualCopy | null {
  const unfit = unfitOf(called, draft, accountsFor(settings, draft.service, draft.accounts).map(({ name }) => name))
  return unfit && unfitWords(unfit)
}

/** The same models for some reviewers, in one save. `chosen` takes the place of all the steps they had. */
export function setReviewers(stored: ModelSettings, called: Called, seats: readonly Seat[], chosen: readonly StepDraft[]): Edit | null {
  const [first, ...rest] = seats
  if (!first) return null
  const misfit = [
    ...seats.flatMap(({ role }) => chosen.map((draft) => misfitOf(stored, role, draft))),
    ...chosen.map((draft) => unfitWordsOf(stored, called, draft)),
  ].find((why) => why !== null)
  const who = rest.length === 0 ? seatWords(first)
    : { ko: `역할 ${seats.length}개의 첫 검수자`, en: `The first reviewer of ${seats.length} roles` }
  const models = chosen.map(({ model }) => model).join(', ')
  // A reviewer that had no job yet may answer at the length the first one may.
  const limitOf = ({ firstJob }: Seat) => jobNamed(stored, firstJob)?.maxOutputTokens ?? null
  return {
    target: { kind: 'job', job: first.job },
    also: [...rest.map(({ job }) => ({ kind: 'job', job }) as const), ...offersSaid(chosen)],
    title: who,
    says: { ko: `${who.ko}를 ${models} 모델로 정했습니다.`, en: `${who.en} is now ${models}.` },
    deed: { ko: `${who.ko}를 ${models} 모델로 정한 것`, en: `choosing ${models} for ${who.en}` },
    gone: misfit ?? undefined,
    draw: (settings) => misfit ? null : seats.reduce<ModelSettings>((drawn, seat) => {
      const drafts = seat.isHeld ? chosen.map((draft) => withAccountsOn(stored, draft)) : chosen
      const asks = { followsDefault: false, steps: drafts.map((draft) => drawStep(drawn, draft)), lacks: null, answersNow: null, resumesAt: null }
      const job: ModelJob = { name: seat.job, required: false, enabled: true, maxOutputTokens: limitOf(seat), ...jobNamed(drawn, seat.job), ...asks }
      return { ...drawn, jobs: jobNamed(drawn, seat.job) ? drawn.jobs.map((entry) => (entry.name === seat.job ? job : entry)) : [...drawn.jobs, job] }
    }, drawDescribed(settings, chosen)),
    changes: (drawn, before) => [
      ...describeChanges(before, seats.flatMap(({ job }) => stepsOfJob(drawn, job)), chosen),
      ...seats.map((seat) => {
        const limit = jobNamed(before, seat.job) ? null : limitOf(seat)
        return {
          change: 'set_job' as const, job: seat.job, steps: stepsOfJob(drawn, seat.job).map(stepBody),
          ...(limit !== null && { max_output_tokens: limit }),
        }
      }),
    ],
  }
}
