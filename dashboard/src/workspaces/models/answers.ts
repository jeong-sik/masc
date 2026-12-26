/** What came of asking the models of an order, or one account, whether they answer. It stands in the card it was asked in. */

import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { ShellIcon } from '../../shell/icons'
import type { Asked, Asking } from './asking'
import type { StepAnswer } from './connect/check-steps'
import { ASKING, NOT_HEARD, notAsked, verdictOf, type Verdict } from './connect/check-words'
import { callersIn } from './connect/connect-plan'
import { serviceNamed, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { credentialOf } from './standing-words'
import { modelWords, say } from './words'
import { WayIn } from './way-in'

/** The account that was asked, `null` when it is not known or nobody could be. */
const accountOf = (answer: StepAnswer | undefined): string | null => (answer && answer.kind !== 'unasked' ? answer.account : null)

/** What is said of a step, `null` for one a person stopped waiting for. */
export function verdictAt(settings: ModelSettings, { steps, answers, end }: Asked, at: number): Verdict | null {
  const step = steps[at]
  const answer = answers.get(at)
  const service = step && serviceNamed(settings, step.body.service)
  if (!service) return null
  if (answer) {
    const account = service.accounts.find(({ name }) => name === accountOf(answer))
    const verdict = verdictOf(answer, {
      model: step.body.model,
      service,
      credential: credentialOf(service.kind, account?.billing),
      isInOrder: account !== undefined && callersIn(settings, account.name).orders.length > 0,
    }, settings)
    // Another key or login does not bring a server into reach.
    return answer.kind === 'silent' && answer.why === 'provider_unreachable' ? { ...verdict, mayGetIn: false } : verdict
  }
  switch (end?.kind) {
    case undefined:
      return ASKING
    // Every step has its answer then.
    case 'over':
    case 'stopped':
      return null
    case 'not_asked':
      return notAsked(end.message)
    // The question may have arrived, so this does not say that the model failed, or that it was not asked.
    case 'cut_off':
      return NOT_HEARD
  }
}

function Line({ asked, at, namesAccount, onGo }: {
  readonly asked: Asked
  readonly at: number
  readonly namesAccount: boolean
  /** The person went to let the account in. */
  readonly onGo: () => void
}) {
  const { stored } = useModels()
  const step = asked.steps[at]
  const verdict = verdictAt(stored, asked, at)
  if (!step || !verdict) return null
  const service = serviceNamed(stored, step.body.service)
  const account = service?.accounts.find(({ name }) => name === accountOf(asked.answers.get(at)))
  return html`
    <li>
      <p className="mdl-verdict" data-tone=${verdict.tone}>
        <span className="mdl-dot" data-tone=${verdict.tone} aria-hidden="true" />
        <span>${[resolveCopy(modelWords(step.body)), ...(namesAccount && account ? [account.label] : []), resolveCopy(verdict.short)].join(' · ')}</span>
      </p>
      ${verdict.more.map((line) => html`<p key=${line.en} className="mdl-hint">${resolveCopy(line)}</p>`)}
      ${verdict.mayGetIn && service && account && html`<${WayIn} service=${service} account=${account} onGo=${onGo} />`}
    </li>
  `
}

export function Answers({ asking, namesAccount }: {
  readonly asking: Asking
  /** Said of an order, whose models are answered by several accounts. */
  readonly namesAccount: boolean
}) {
  const { asked } = asking
  if (!asked) return null
  return html`
    <div className="mdl-answers" data-testid="models-answers">
      <div role="status">
        <ul aria-label=${say('연결 테스트 결과', 'What they answered')}>
          ${asked.steps.map((_, at) => html`<${Line} key=${at} asked=${asked} at=${at} namesAccount=${namesAccount} onGo=${() => { if (asked.steps.length === 1) asking.close() }} />`)}
        </ul>
      </div>
      ${asked.end === null
        ? html`<button key="stop" type="button" className="btn-ghost btn-sm" onClick=${asking.stop}>${say('그만두기', 'Stop')}</button>`
        : html`<button key="close" type="button" className="mdl-close" aria-label=${say('결과 닫기', 'Close the answers')} onClick=${asking.close}>
            <${ShellIcon} name="x" size=${13} />
          </button>`}
    </div>
  `
}
