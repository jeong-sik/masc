/** Asks before an account takes along steps that were there before it. No change can write those again. */

import type { MouseEvent } from 'react'
import { html } from '../../../lib/html'
import { keyOf, LostSteps } from '../lost-steps'
import { useModels } from '../models-view'
import { emptied } from '../only-steps'
import type { ModelPlace } from '../parts'
import { say } from '../words'
import { Press, showWhole } from './connect-parts'

export function TakeOutAsk({ places, isWaiting, onTake, onKeep }: {
  readonly places: readonly ModelPlace[]
  readonly isWaiting: boolean
  readonly onTake: () => void
  readonly onKeep: () => void
}) {
  const { stored } = useModels()
  const bare = emptied(stored, 'order', places)
  return html`
    <div ref=${showWhole} className="mdl-ask" role="group" aria-label=${say('연결 되돌리기', 'Take it back')}>
      <${LostSteps} places=${places} bare=${bare} />
      ${bare.length === 0 && html`<p className="mdl-hint">${say('빠진 칸은 되살릴 수 없습니다.', 'These steps cannot be brought back.')}</p>`}
      <div className="mdl-form-acts">
        ${bare.length === 0 && html`<${Press} key=${keyOf(places)} saves=${true} isWaiting=${isWaiting} onPress=${({ detail }: MouseEvent) => {
          // The second press of two is no answer to steps that the server has named in between.
          if (detail < 2) onTake()
        }}>${say('모두 지우기', 'Remove all of it')}<//>`}
        <${Press} takesFocus=${true} onPress=${onKeep}>${say('그대로 두기', 'Keep it')}<//>
      </div>
    </div>
  `
}
