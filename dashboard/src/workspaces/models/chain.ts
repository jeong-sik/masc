/** The steps of an order or an internal job, in the order they are called. */

import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { ShellIcon } from '../../shell/icons'
import { callAt, stepsOf, type ChainRef, type ModelJob } from './model-types'
import { useModels } from './models-view'
import { StepChip } from './step-chip'
import { chainWords, say } from './words'

export interface ChainProps {
  readonly chain: ChainRef
  readonly answersNow: ModelJob['answersNow']
  /** Whether somebody waits for its answers. Of a list nobody waits on, only a later step that answers is worth saying. */
  readonly isAwaited: boolean
}

export function Chain({ chain, answersNow, isAwaited }: ChainProps) {
  const steps = stepsOf(useModels().stored, chain) ?? []
  return html`
    <ol className="mdl-chain" aria-label=${resolveCopy(chainWords(chain))}>
      ${steps.map((step, i) => html`
        <li key=${i}>
          ${i > 0 && html`<span className="mdl-then" aria-hidden="true"><${ShellIcon} name="chevron" size=${12} /></span>`}
          <${StepChip}
            step=${step} number=${i + 1}
            answering=${answersNow?.step === i && (isAwaited || i > 0) ? callAt(steps, answersNow) ?? null : null}
          />
        </li>
      `)}
      ${steps.length === 0 && html`<li><span className="mdl-hint">${say('아직 모델이 없습니다.', 'No model yet.')}</span></li>`}
    </ol>
  `
}
