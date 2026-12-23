/** What a job without steps of its own goes by, and what keeps a job from being done. */

import { html } from '../../lib/html'
import { orderNamed, type ModelJob } from './model-types'
import { useModels } from './models-view'
import { clockWords, say } from './words'

/**
 * A job that is on and that nobody does now. Either an account comes back, or
 * none of those it calls can do the job, and then waiting does not help. When
 * nothing in the default order answers, the card of that order says so.
 */
export function StuckLine({ job }: { readonly job: ModelJob }) {
  const { stored, now } = useModels()
  if (!job.enabled || job.answersNow || job.steps.length === 0) return null
  if (job.lacks === 'ABLE_ACCOUNT') {
    return html`<p className="mdl-stuck">${job.followsDefault
      ? say('이 순서에는 이 일을 맡을 수 있는 계정이 없습니다.', 'No account in this order can do this job.')
      : say('이 일을 맡을 수 있는 계정이 없습니다.', 'No account can do this job.')}</p>`
  }
  const order = typeof stored.defaultOrder === 'string' ? orderNamed(stored, stored.defaultOrder) : undefined
  if (job.followsDefault && !order?.answersNow) return null
  const back = typeof job.resumesAt === 'number' ? clockWords(job.resumesAt, now) : null
  return html`
    <p className="mdl-stuck">
      ${say('지금은 이 일을 할 수 있는 계정이 없습니다.', 'No account can do this job right now.')}
      ${back && ` ${say(`${back.ko}에 돌아옵니다.`, `Back ${back.en}.`)}`}
    </p>
  `
}

/**
 * What a job without steps of its own goes by, or what it needs before it runs. `null` until the server has said it.
 * With no order to go by, a job that needs a limit needs a model before that: the server takes no limit without one.
 */
function gapWords(job: ModelJob, order: string | null | undefined): string | null {
  if (job.followsDefault) return say(`「${order}」 순서를 따릅니다.`, `Follows “${order}”.`)
  const lack = job.lacks === 'OUTPUT_LIMIT' && typeof order !== 'string' ? 'MODEL' : job.lacks
  switch (lack) {
    case 'OUTPUT_LIMIT':
      return say('답 길이 한도를 적으면 이 작업이 돌아갑니다.', 'It runs once its answers have a limit.')
    case 'MODEL':
      return say('모델을 정하면 이 작업이 돌아갑니다.', 'It runs once it has a model.')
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

export function JobGap({ job }: { readonly job: ModelJob }) {
  const says = gapWords(job, useModels().stored.defaultOrder)
  return says !== null && html`<p className="mdl-hint">${says}</p>`
}
