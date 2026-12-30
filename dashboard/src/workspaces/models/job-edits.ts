/** What a person does to an internal job, and to the models that deal with images. */

import { stepBody, type Change } from './changes'
import type { Edit } from './edit'
import { orderNamed, seatName, type ModelJob, type ModelSettings, type ModelStep, type SeatName } from './model-types'
import { changedOnto, describeChanges, draftOf, drawDescribed, drawStep, offersSaid, withSizes, type StepDraft } from './step-draft'
import { chainWords, jobWords, modelWords, seatWords, tokenWords } from './words'

export type JobSetting =
  | { readonly kind: 'enabled'; readonly enabled: boolean }
  /** `null` leaves the length of an answer to the model. */
  | { readonly kind: 'max_output'; readonly tokens: number | null }
  /** Gives up the steps of its own. `order` is the default one, which it goes by from then on. */
  | { readonly kind: 'follow'; readonly order: string }

/** Who answers, and what is missing for that, is the server's to say again. */
function following(settings: ModelSettings, job: ModelJob): ModelJob {
  const order = typeof settings.defaultOrder === 'string' ? orderNamed(settings, settings.defaultOrder) : undefined
  return { ...job, followsDefault: order !== undefined, steps: order?.steps ?? [], lacks: null, answersNow: null, resumesAt: null }
}

interface JobEdit extends Pick<Edit, 'says' | 'deed'> {
  readonly draw: (job: ModelJob, settings: ModelSettings) => ModelJob
  readonly change: Change
}

function jobEdit(name: string, setting: JobSetting): JobEdit {
  const job = jobWords(name).name
  switch (setting.kind) {
    case 'enabled':
      return {
        says: setting.enabled
          ? { ko: `「${job.ko}」 작업을 켰습니다.`, en: `Turned on “${job.en}”.` }
          : { ko: `「${job.ko}」 작업을 껐습니다.`, en: `Turned off “${job.en}”.` },
        deed: setting.enabled
          ? { ko: `「${job.ko}」 작업을 켠 것`, en: `turning on “${job.en}”` }
          : { ko: `「${job.ko}」 작업을 끈 것`, en: `turning off “${job.en}”` },
        draw: (before) => ({ ...before, enabled: setting.enabled }),
        change: { change: 'set_job', job: name, enabled: setting.enabled },
      }
    case 'max_output': {
      const { tokens } = setting
      return {
        says: tokens === null
          ? { ko: `「${job.ko}」 작업의 출력 길이를 모델에 맡겼습니다.`, en: `“${job.en}” leaves its output length to the model.` }
          : { ko: `「${job.ko}」 작업의 출력 길이를 ${tokenWords(tokens)} 토큰까지로 정했습니다.`, en: `Answers of “${job.en}” now stop at ${tokenWords(tokens)} tokens.` },
        deed: tokens === null
          ? { ko: `「${job.ko}」 작업의 출력 길이를 모델에 맡긴 것`, en: `leaving the output length of “${job.en}” to the model` }
          : { ko: `「${job.ko}」 작업의 출력 길이를 ${tokenWords(tokens)} 토큰까지로 정한 것`, en: `stopping the answers of “${job.en}” at ${tokenWords(tokens)} tokens` },
        // A job that runs only with a limit goes by the default order as soon as it has one.
        draw: (before, settings) => {
          const after = { ...before, maxOutputTokens: tokens }
          return tokens !== null && before.lacks === 'OUTPUT_LIMIT' && before.steps.length === 0 ? following(settings, after) : after
        },
        change: { change: 'set_job', job: name, max_output_tokens: tokens },
      }
    }
    case 'follow':
      return {
        says: { ko: `「${job.ko}」 작업이 이제 「${setting.order}」 순서를 따릅니다.`, en: `“${job.en}” now follows the default order.` },
        deed: { ko: `「${job.ko}」 작업이 기본 순서를 따르게 한 것`, en: `having “${job.en}” follow the default order` },
        draw: (before, settings) => following(settings, before),
        change: { change: 'set_job', job: name, steps: null },
      }
  }
}

export function setJob(name: string, setting: JobSetting): Edit {
  const { says, deed, draw, change } = jobEdit(name, setting)
  return {
    target: { kind: 'job', job: name },
    title: chainWords({ kind: 'job', name }),
    says,
    deed,
    draw: (settings) => settings.jobs.some((job) => job.name === name)
      ? { ...settings, jobs: settings.jobs.map((job) => (job.name === name ? draw(job, settings) : job)) }
      : null,
    changes: () => [change],
  }
}

/** `was` is the step as it stood in the editor before the person changed it, `null` for a seat that had none. */
export function setSeat(seat: SeatName, was: StepDraft | null, draft: StepDraft | null): Edit {
  const what = seatWords(seat).name
  const drafts = draft ? [draft] : []
  return {
    target: { kind: 'seat', seat },
    also: offersSaid(drafts),
    title: { ko: `「${what.ko}」 모델`, en: `The model of “${what.en}”` },
    says: withSizes(draft
      ? { ko: `「${what.ko}」 모델을 ${modelWords(draft).ko} 모델로 정했습니다.`, en: `“${what.en}” now uses ${modelWords(draft).en}.` }
      : { ko: `「${what.ko}」 모델을 비웠습니다.`, en: `“${what.en}” has no model any more.` }, drafts),
    deed: draft
      ? { ko: `「${what.ko}」 모델을 ${modelWords(draft).ko} 모델로 정한 것`, en: `choosing ${modelWords(draft).en} for “${what.en}”` }
      : { ko: `「${what.ko}」 모델을 비운 것`, en: `leaving “${what.en}” without a model` },
    draw: (settings) => {
      const media = settings.media.find((entry) => seatName(entry.seat) === seat)
      const now = media?.step ? draftOf(settings, media.step) : null
      // Somebody else put another model there, and what the person changed was not of that one.
      if (!media || now?.service !== was?.service || now?.model !== was?.model) return null
      const described = drawDescribed(settings, drafts)
      if (!described) return null
      const step: ModelStep | null = draft && drawStep(described, now && was ? changedOnto(now, was, draft) : draft)
      return { ...described, media: described.media.map((entry) => (seatName(entry.seat) === seat ? { ...entry, step, answersNow: null } : entry)) }
    },
    changes: (drawn, before) => {
      const step = drawn.media.find((entry) => seatName(entry.seat) === seat)?.step
      return [...describeChanges(before, step ? [step] : [], drafts), { change: 'set_media', seat, step: step ? stepBody(step) : null }]
    },
  }
}
