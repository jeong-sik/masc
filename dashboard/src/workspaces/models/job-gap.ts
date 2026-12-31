/** What a job without steps of its own goes by, and what keeps a job from being done. */

import { html } from '../../lib/html'
import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { orderNamed, type ModelJob, type ModelMediaSeat, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { accountName, backWords, clockWords, jobWords, say } from './words'

interface Gap {
  readonly says: string
  /** What fills it: steps of its own, or the length of its answers. `null` where nothing in the row does. */
  readonly act: { readonly fills: 'steps' | 'length'; readonly words: BilingualCopy } | null
}

/** What a job needs before it runs, and waiting does not bring. */
function lackOf({ followsDefault, lacks }: ModelJob): Gap | null {
  switch (lacks) {
    case 'OUTPUT_LIMIT':
      return {
        says: say('지금은 돌지 않습니다. 출력 길이 한도를 적으면 돕니다.', 'It does not run now. It will once its output length has a limit.'),
        act: { fills: 'length', words: { ko: '출력 길이 정하기', en: 'Set output length' } },
      }
    case 'MODEL':
    case 'TABLE':
      return {
        says: say('지금은 돌지 않습니다. 모델을 정하면 돕니다.', 'It does not run now. It will once it has a model.'),
        act: { fills: 'steps', words: { ko: '모델 선택', en: 'Choose a model' } },
      }
    case 'ABLE_ACCOUNT':
      return {
        says: followsDefault
          ? say('이 순서에는 이 일을 맡을 수 있는 계정이 없습니다.', 'No account in this order can do this job.')
          : say('이 일을 맡을 수 있는 계정이 없습니다.', 'No account can do this job.'),
        act: null,
      }
    case null:
    case undefined:
      return null
    default: {
      const unnamed: '%future added value' = lacks
      void unnamed
      return {
        says: say('알 수 없는 원인으로 실행되지 않습니다. 화면을 새로고침하세요.', 'It does not run, for a reason this page does not know. Reload the page.'),
        act: null,
      }
    }
  }
}

/** Whether nobody does a job now that is on. */
const isUndone = ({ enabled, lacks, answersNow }: ModelJob): boolean => enabled && (Boolean(lacks) || !answersNow)

/** Whether the model a person chose for a seat is not called now. */
export const isAway = ({ step, answersNow }: ModelMediaSeat): boolean => Boolean(step) && !answersNow

/** Whether nobody does the work of the model a person chose. While the one that makes images is away, MASC finds another. */
export const isVacant = (media: ModelMediaSeat): boolean => isAway(media) && !media.picked

/** Whether MASC has no model to read images with where a person chose none. Before the first order there is none for anything. */
export const isUnfilled = ({ running, orders }: ModelSettings, { seat, step, picked }: ModelMediaSeat): boolean =>
  seat === 'READS_IMAGES' && !step && !picked && running && orders.length > 0

/**
 * Before the first order nothing is to be done about a job without a model: the order brings it one. It brings none to
 * the job of an Add-on that the settings have no table for.
 */
export const waitsForAnOrder = ({ orders }: ModelSettings, { enabled, steps, lacks }: ModelJob): boolean =>
  orders.length === 0 && enabled && steps.length === 0 && lacks !== 'TABLE'

/** Whether nobody in the default order answers now. */
const isDefaultSilent = ({ defaultOrder, orders }: ModelSettings): boolean => !orders.find(({ name }) => name === defaultOrder)?.answersNow

/** Whether a job only waits for the default order: whatever helps that order helps the job, and there is nothing to do about the job itself. */
const waitsWithTheDefault = (settings: ModelSettings, job: ModelJob): boolean =>
  isUndone(job) && job.followsDefault && !job.lacks && isDefaultSilent(settings)

/** Whether nobody does a job now, for a reason of its own. */
export const isToSettle = (settings: ModelSettings, job: ModelJob): boolean =>
  isUndone(job) && !waitsForAnOrder(settings, job) && !waitsWithTheDefault(settings, job)

/** How many internal jobs nobody does now for a reason of their own, reading and making images among them. */
export const countToSettle = (settings: ModelSettings): number =>
  settings.jobs.filter((job) => isToSettle(settings, job)).length + settings.media.filter(isVacant).length

/** How many do nothing now only because nobody in the default order answers. */
export const countWaiting = (settings: ModelSettings): number =>
  settings.jobs.filter((job) => waitsWithTheDefault(settings, job)).length

/** Whether some job is on, and somebody does each one that is. */
export const allRun = (settings: ModelSettings): boolean =>
  settings.running && settings.jobs.some(({ enabled }) => enabled) && !settings.jobs.some(isUndone)
  && !settings.media.some((media) => isVacant(media) || isUnfilled(settings, media))

/**
 * Why nobody does a job now that is on: it lacks something, or an account comes
 * back. When nothing in the default order answers, the card of that order says
 * so, and while the server runs no settings, the headline does.
 */
export function stuckWords(stored: ModelSettings, name: string, now: number): string | null {
  const saved = stored.jobs.find((entry) => entry.name === name)
  if (!saved?.enabled || saved.answersNow || saved.steps.length === 0 || !stored.running) return null
  const lack = lackOf(saved)
  if (lack) return lack.says
  const order = typeof stored.defaultOrder === 'string' ? orderNamed(stored, stored.defaultOrder) : undefined
  if (saved.followsDefault && !order?.answersNow) return null
  const resumesAt = typeof saved.resumesAt === 'number' ? saved.resumesAt : null
  // The order answers and the job does not: a job leaves out the accounts that cannot do it, for their model or for what they do not say.
  const calls = saved.followsDefault ? order?.answersNow : null
  const model = calls ? order?.steps[calls.step]?.model : undefined
  if (!calls || model === undefined) {
    const none = say('지금은 이 일을 할 수 있는 계정이 없습니다.', 'No account can do this job right now.')
    return resumesAt === null ? none : `${none} ${resolveCopy(backWords(resumesAt, now))}.`
  }
  const account = accountName(stored, calls.account)
  const unable = say(`이 순서가 지금 호출하는 계정(${account.ko}, ${model})은 이 일을 맡을 수 없습니다.`, `The ${account.en} (${model}) that this order calls now cannot do this job.`)
  if (resumesAt === null) return unable
  const when = clockWords(resumesAt, now)
  return `${unable} ${say(`맡을 수 있는 계정은 ${when.ko}에 다시 사용 가능합니다.`, `One that can is available again ${when.en}.`)}`
}

/** What a job without steps of its own goes by, or would once it is on, or what it lacks. `null` until the server has said it. */
function gapOf(job: ModelJob, order: string | null | undefined): Gap | null {
  if (!job.followsDefault) return job.enabled ? lackOf(job) : null
  return {
    says: job.enabled
      ? say(`「${order}」 순서를 따릅니다.`, `Follows “${order}”.`)
      : say(`켜면 「${order}」 순서를 따릅니다.`, `Follows “${order}” once it is on.`),
    act: { fills: 'steps', words: { ko: '따로 정하기', en: 'Choose its own' } },
  }
}

export function JobGap({ job, writes, onChoose, onLength, register }: {
  readonly job: ModelJob
  /** Whether the length of its answers is being written. */
  readonly writes: boolean
  readonly onChoose: () => void
  readonly onLength: () => void
  readonly register: (element: HTMLElement | null) => void
}) {
  const { shown, mayChange } = useModels()
  const gap = gapOf(job, shown.defaultOrder)
  if (!gap) return null
  const { name } = jobWords(job.name)
  const { says, act } = gap
  const asksLength = act?.fills === 'length'
  return html`
    <div className="mdl-unset">
      <span className="mdl-hint">${says}</span>
      ${mayChange && act && html`
        <button
          ref=${register} type="button" className="btn-ghost btn-sm" aria-expanded=${asksLength ? (writes ? 'true' : 'false') : undefined}
          aria-label=${say(`「${name.ko}」 ${act.words.ko}`, `${act.words.en}: “${name.en}”`)}
          onClick=${asksLength ? onLength : onChoose}
        >${resolveCopy(act.words)}</button>
      `}
    </div>
  `
}
