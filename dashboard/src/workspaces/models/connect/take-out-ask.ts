/** Asks before an account takes along steps that were there before it. No change can write those again. */

import { html } from '../../../lib/html'
import { jobWords, say, seatWords } from '../words'
import { same } from './check-words'
import { Press, showWhole } from './connect-parts'
import { quotedNames, type Callers } from './connect-plan'

export const losesNothing = ({ orders, jobs, seats }: Callers): boolean => orders.length + jobs.length + seats.length === 0

export function TakeOutAsk({ loses, isWaiting, onTake, onKeep }: {
  readonly loses: Callers
  readonly isWaiting: boolean
  readonly onTake: () => void
  readonly onKeep: () => void
}) {
  const { orders, jobs, seats } = loses
  const all = [...orders.map(same), ...jobs.map((job) => jobWords(job).name), ...seats.map((seat) => seatWords(seat).name)]
  const names = quotedNames(all, all.length)
  return html`
    <div ref=${showWhole} className="mdl-ask" role="group" aria-label=${say('연결 되돌리기', 'Take it back')}>
      <p>${say(
        `이 계정만 부르던 모델이 ${names.ko}에도 있습니다. 연결을 되돌리면 그 모델도 없어지고, 되살릴 수 없습니다.`,
        `Models that only this account answers are in ${names.en} too. They go with it, and cannot be brought back.`,
      )}</p>
      ${jobs.length + seats.length > 0 && html`<p className="mdl-hint">${say(
        '남은 모델이 없는 작업은 기본 순서를 따르고, 그림을 맡은 모델이 없어지면 MASC가 고릅니다.',
        'A job that is left without a model follows the default order, and once the model for images is gone MASC picks one.',
      )}</p>`}
      <div className="mdl-form-acts">
        <${Press} saves=${true} isWaiting=${isWaiting} onPress=${onTake}>${say('모두 지우기', 'Remove all of it')}<//>
        <${Press} takesFocus=${true} onPress=${onKeep}>${say('그대로 두기', 'Keep it')}<//>
      </div>
    </div>
  `
}
