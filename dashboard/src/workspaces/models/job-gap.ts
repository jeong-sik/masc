/** What a job without steps of its own goes by, and what keeps a job from being done. */

import { html } from '../../lib/html'
import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { orderNamed, type ModelJob } from './model-types'
import { useModels } from './models-view'
import { clockWords, jobWords, say } from './words'

/**
 * A job that is on and that nobody does now. Either an account comes back, or
 * none of those it calls can do the job, and then waiting does not help. When
 * nothing in the default order answers, the card of that order says so.
 */
export function StuckLine({ job }: { readonly job: ModelJob }) {
  const { stored, now } = useModels()
  const saved = stored.jobs.find((entry) => entry.name === job.name)
  if (!saved?.enabled || saved.answersNow || saved.steps.length === 0) return null
  if (saved.lacks === 'ABLE_ACCOUNT') {
    return html`<p className="mdl-stuck">${saved.followsDefault
      ? say('이 순서에는 이 일을 할 수 있는 모델이 없습니다.', 'No model in this order can do this job.')
      : say('이 일을 할 수 있는 모델이 없습니다. 다른 모델을 더하세요.', 'None of these models can do this job. Add another one.')}</p>`
  }
  const order = typeof stored.defaultOrder === 'string' ? orderNamed(stored, stored.defaultOrder) : undefined
  if (saved.followsDefault && !order?.answersNow) return null
  const back = typeof saved.resumesAt === 'number' ? clockWords(saved.resumesAt, now) : null
  return html`
    <p className="mdl-stuck">
      ${say('지금은 이 일을 할 수 있는 계정이 없습니다.', 'No account can do this job right now.')}
      ${back && ` ${say(`${back.ko}에 돌아옵니다.`, `Back ${back.en}.`)}`}
    </p>
  `
}

interface Gap {
  readonly says: string
  /** What fills it: steps of its own, or the length of its answers. */
  readonly fill: 'steps' | 'length'
  readonly act: BilingualCopy
}

/**
 * What a job without steps of its own goes by, or what it needs before it runs. `null` until the server has said it.
 * With no order to go by, a job that needs a limit needs a model before that: the server takes no limit without one.
 */
function gapOf(job: ModelJob, order: string | null | undefined): Gap | null {
  if (job.followsDefault) {
    return {
      says: say(`「${order}」 순서를 따릅니다.`, `Follows “${order}”.`),
      fill: 'steps',
      act: { ko: '따로 정하기', en: 'Choose its own' },
    }
  }
  const lack = job.lacks === 'OUTPUT_LIMIT' && typeof order !== 'string' ? 'MODEL' : job.lacks
  switch (lack) {
    case 'OUTPUT_LIMIT':
      return {
        says: say('답 길이 한도를 적으면 돕니다.', 'It runs once its answers have a limit.'),
        fill: 'length',
        act: { ko: '답 길이 정하기', en: 'Set the length' },
      }
    case 'MODEL':
      return { says: say('모델을 정하면 돕니다.', 'It runs once it has a model.'), fill: 'steps', act: { ko: '모델 고르기', en: 'Choose a model' } }
    // Said of steps, and this job has none.
    case 'ABLE_ACCOUNT':
    case null:
    case undefined:
      return null
    default: {
      const unnamed: '%future added value' = lack
      void unnamed
      return null
    }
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
  const { shown, editable } = useModels()
  const gap = gapOf(job, shown.defaultOrder)
  if (!gap) return null
  const { name } = jobWords(job.name)
  const asksLength = gap.fill === 'length'
  return html`
    <div className="mdl-unset">
      <span className="mdl-hint">${gap.says}</span>
      ${editable && html`
        <button
          ref=${register} type="button" className="btn-ghost btn-sm" aria-expanded=${asksLength ? (writes ? 'true' : 'false') : undefined}
          aria-label=${say(`「${name.ko}」 ${gap.act.ko}`, `${gap.act.en}: “${name.en}”`)}
          onClick=${asksLength ? onLength : onChoose}
        >${resolveCopy(gap.act)}</button>
      `}
    </div>
  `
}
