/**
 * What MASC itself calls models for, besides the answers of the Keepers: its internal jobs, and the two that deal
 * with images. A job nobody chose a model for goes by the default order.
 */

import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { Chain } from './chain'
import { JobGap, StuckLine } from './job-gap'
import { ownSteps, seatName, type ModelJob, type ModelMediaSeat, type SeatName } from './model-types'
import { useModels } from './models-view'
import { StepChip } from './step-chip'
import { counted, jobWords, say, seatWords } from './words'

function JobRow({ job }: { readonly job: ModelJob }) {
  const words = jobWords(job.name)
  return html`
    <li className="mdl-job" data-testid="models-job" data-off=${job.enabled ? undefined : 'true'}>
      <div>
        <h3>${resolveCopy(words.name)}</h3>
        ${words.about && html`<p className="mdl-hint">${resolveCopy(words.about)}</p>`}
      </div>
      <div className="mdl-job-body">
        ${!job.enabled && html`<p className="mdl-hint">${say('꺼 두었습니다.', 'Turned off.')}</p>`}
        ${ownSteps(job).length > 0
          ? html`<${Chain} chain=${{ kind: 'job', name: job.name }} answersNow=${job.answersNow} isAwaited=${false} />`
          : job.enabled && html`<${JobGap} job=${job} />`}
        <${StuckLine} job=${job} />
      </div>
    </li>
  `
}

function SeatRow({ media, seat }: { readonly media: ModelMediaSeat; readonly seat: SeatName }) {
  const words = seatWords(seat)
  const name = resolveCopy(words.name)
  const { step } = media
  return html`
    <li className="mdl-job" data-testid="models-seat">
      <div>
        <h3>${name}</h3>
        <p className="mdl-hint">${resolveCopy(words.about)}</p>
      </div>
      <div className="mdl-job-body">
        ${step
          ? html`<ol className="mdl-chain" aria-label=${name}><li><${StepChip} step=${step} number=${null} answering=${null} /></li></ol>`
          : html`<p className="mdl-hint">${say('정하지 않아 MASC가 고릅니다.', 'Not set, so MASC picks one.')}</p>`}
      </div>
    </li>
  `
}

export function Jobs() {
  const { stored } = useModels()
  if (stored.jobs.length === 0 && stored.media.length === 0) return null
  // Before the first order nothing is to be done about these here: it brings them their models.
  const idle = stored.orders.length === 0 ? stored.jobs.filter((job) => job.enabled && job.steps.length === 0) : []
  const jobs = stored.jobs.filter((job) => !idle.includes(job))
  return html`
    <section className="mdl-jobs" aria-labelledby="mdl-jobs-title">
      <header className="mdl-section-head">
        <h2 id="mdl-jobs-title">${say('내부 작업', 'Internal jobs')}</h2>
        <p className="mdl-hint">${say('MASC가 뒤에서 하는 일입니다.', 'What MASC does behind the scenes.')}</p>
      </header>
      ${idle.length > 0 && html`<p className="mdl-hint">${say(
        `작업 ${idle.length}개는 모델이 없어 아직 돌지 않습니다.`,
        `Without a model, ${counted(idle.length, 'job')} cannot run yet.`,
      )}</p>`}
      ${jobs.length + stored.media.length > 0 && html`
        <ul className="mdl-job-list">
          ${jobs.map((job) => html`<${JobRow} key=${job.name} job=${job} />`)}
          ${stored.media.map((media) => {
            const seat = seatName(media.seat)
            return seat && html`<${SeatRow} key=${seat} media=${media} seat=${seat} />`
          })}
        </ul>
      `}
    </section>
  `
}
