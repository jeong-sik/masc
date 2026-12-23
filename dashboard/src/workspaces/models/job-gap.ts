/** What a job without steps of its own goes by, and what keeps a job from being done. */

import { html } from '../../lib/html'
import { orderNamed, type ModelJob } from './model-types'
import { useModels } from './models-view'
import { clockWords, say } from './words'

/** What a job needs before it runs, and waiting does not bring. */
function lackWords({ followsDefault, lacks }: ModelJob): string | null {
  switch (lacks) {
    case 'OUTPUT_LIMIT':
      return say('답 길이 한도를 적으면 이 작업이 돌아갑니다.', 'It runs once its answers have a limit.')
    case 'MODEL':
      return say('모델을 정하면 이 작업이 돌아갑니다.', 'It runs once it has a model.')
    case 'ABLE_ACCOUNT':
      return followsDefault
        ? say('이 순서에는 이 일을 맡을 수 있는 계정이 없습니다.', 'No account in this order can do this job.')
        : say('이 일을 맡을 수 있는 계정이 없습니다.', 'No account can do this job.')
    case null:
    case undefined:
      return null
    default: {
      const unnamed: '%future added value' = lacks
      void unnamed
      return say('이 화면이 모르는 까닭으로 돌지 않습니다. 화면을 새로 고치세요.', 'It does not run, for a reason this page does not know. Reload the page.')
    }
  }
}

/**
 * A job that is on and that nobody does now: it lacks something, or an account
 * comes back. When nothing in the default order answers, the card of that order
 * says so, and while the server runs no settings, the headline does.
 */
export function StuckLine({ job }: { readonly job: ModelJob }) {
  const { stored, now } = useModels()
  if (!job.enabled || job.answersNow || job.steps.length === 0 || !stored.running) return null
  const lack = lackWords(job)
  if (lack !== null) return html`<p className="mdl-stuck">${lack}</p>`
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

/** What a job without steps of its own goes by, or what it lacks. */
export function JobGap({ job }: { readonly job: ModelJob }) {
  const { defaultOrder } = useModels().stored
  const says = job.followsDefault ? say(`「${defaultOrder}」 순서를 따릅니다.`, `Follows “${defaultOrder}”.`) : lackWords(job)
  return says !== null && html`<p className="mdl-hint">${says}</p>`
}
