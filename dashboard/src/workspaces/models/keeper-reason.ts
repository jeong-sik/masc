/**
 * Why one Keeper is answered by the model it is answered by.
 *
 * Every line comes from what the server states of the Keeper's next turn. It
 * is read off the saved settings, so an edit that is on its way does not
 * change the reason before the server has.
 */

import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { callAt, orderNamed, serviceNamed, walksAnOrder, type ModelKeeper, type ModelSettings, type ModelStep } from './model-types'
import { useModels } from './models-view'
import { isRetry, standingWords, toneOf } from './standing-words'
import { firstReady, hasOtherReady, mayNotAnswer, walkOf, type WalkedStep } from './walk'
import { clockWords, modelWords, say } from './words'

type Next = NonNullable<ModelKeeper['next']>

interface PassedStep extends WalkedStep {
  /** The accounts that were passed over, or what keeps the step as a whole from being called. */
  readonly why: ModelKeeper['skipped'] | 'misfit' | 'narrow'
}

const isAt = (next: Next) => ({ order, index }: WalkedStep): boolean => order === next.order && index === next.step

/**
 * The steps that are gone past before the next call, and that of the call
 * itself when it has other accounts. The server lists the accounts it passes
 * over. A step it never calls has none in that list, and says so itself.
 */
function passedSteps(walk: readonly WalkedStep[], { next, skipped }: ModelKeeper): readonly PassedStep[] {
  const reached = next ? walk.slice(0, walk.findIndex(isAt(next)) + 1) : walk
  return reached.flatMap((place): readonly PassedStep[] => {
    if (place.step.refusal) return [{ ...place, why: 'misfit' }]
    if (place.isNarrow) return [{ ...place, why: 'narrow' }]
    const why = skipped.filter((skip) => skip.order === place.order && skip.step === place.index)
    return why.length > 0 ? [{ ...place, why }] : []
  })
}

function accountLabel(settings: ModelSettings, step: ModelStep, name: string): string {
  return serviceNamed(settings, step.service)?.accounts.find((account) => account.name === name)?.label ?? name
}

const nameOf = (step: ModelStep): string => resolveCopy(modelWords(step))

/**
 * The last account a turn came to, when nobody answers it and nobody comes back. A turn ends at an account that needs
 * a key and has none, even when others behind it are ready.
 */
function endsAt({ next, resumesAt, skipped }: ModelKeeper, { order, index }: WalkedStep): boolean {
  const last = skipped.at(-1)
  return !next && typeof resumesAt !== 'number' && last?.standing.cause === 'KEY_MISSING' && last.order === order && last.step === index
}

function passedWords(why: PassedStep['why'], isTheEnd: boolean): string {
  switch (why) {
    case 'misfit':
      return say('모델은 설정이 맞지 않아 건너뜁니다.', 'is passed over: its settings do not fit.')
    case 'narrow':
      return say('모델은 컨텍스트가 좁아 건너뜁니다.', 'is passed over: it takes less context.')
    default:
      return isTheEnd ? say('모델에서 멈춥니다.', 'is where the turn stops.') : say('모델은 건너뜁니다.', 'is passed over.')
  }
}

function Passed({ keeper, passed }: { readonly keeper: ModelKeeper; readonly passed: PassedStep }) {
  const { stored, now } = useModels()
  const { order, index, step, why } = passed
  const kind = serviceNamed(stored, step.service)?.kind
  const isPartOfAnswer = keeper.next !== null && keeper.next !== undefined && isAt(keeper.next)(passed)
  const which = order === keeper.order
    ? say(`${index + 1}번`, `Number ${index + 1}`)
    : say(`「${order}」 ${index + 1}번`, `Number ${index + 1} of “${order}”,`)
  return html`
    <div className="mdl-why-skip">
      <span>
        ${isPartOfAnswer
          ? say('이 모델의 다른 계정은 건너뜁니다.', 'Other accounts of this model are passed over.')
          : html`${which} <b>${nameOf(step)}</b> ${passedWords(why, endsAt(keeper, passed))}`}
      </span>
      ${typeof why !== 'string' && html`
        <ul>
          ${why.map((skip) => html`
            <li key=${skip.account}>
              <span className="mdl-dot" data-tone=${toneOf(true, skip.standing)} aria-hidden="true" />
              ${accountLabel(stored, step, skip.account)}
              <span className="mdl-why-when">${resolveCopy(standingWords(kind, skip.standing, now))}</span>
            </li>
          `)}
        </ul>
      `}
    </div>
  `
}

/** Nobody answers, and what changes that: time, where a provider has said when, or else a person. */
function stuckWords(resumesAt: number | null | undefined, hasReasons: boolean, now: number): string {
  const nobody = say('지금은 답할 수 있는 계정이 없습니다.', 'No account can answer right now.')
  if (typeof resumesAt === 'number') {
    const back = clockWords(resumesAt, now)
    return `${nobody} ${say(`${back.ko}에 돌아옵니다.`, `Back ${back.en}.`)}`
  }
  return hasReasons ? say('지금은 답하지 못합니다. 아래를 손봐야 다시 답합니다.', 'It cannot be answered right now. What is below needs you first.') : nobody
}

/** Who is called when the next call is not answered: the same model on another account, then the first step after it that is ready, or the spare order. */
function fallbackWords(walk: readonly WalkedStep[], next: Next): string | null {
  const at = walk.findIndex(isAt(next))
  const here = walk[at]
  const hasOther = here !== undefined && hasOtherReady(here, next.account)
  const later = firstReady(walk.slice(at + 1))
  if (!later) return hasOther ? say('안 되면 같은 모델을 다른 계정으로 부릅니다.', 'If that fails, the same model is called on another account.') : null
  const then = later.order === next.order
    ? say(`${later.index + 1}번 ${nameOf(later.step)} 모델`, `number ${later.index + 1}, ${nameOf(later.step)}`)
    : say(`예비 순서 「${later.order}」`, `the spare order “${later.order}”`)
  return hasOther
    ? say(`안 되면 같은 모델을 다른 계정으로 부르고, 그다음은 ${then}입니다.`, `If that fails, the same model is called on another account, then ${then}.`)
    : say(`안 되면 다음은 ${then}입니다.`, `If that fails, next is ${then}.`)
}

function Answer({ keeper, walk, next }: { readonly keeper: ModelKeeper; readonly walk: readonly WalkedStep[]; readonly next: Next }) {
  const { stored } = useModels()
  const steps = orderNamed(stored, next.order)?.steps ?? []
  const step = steps[next.step]
  if (!step) return null
  const service = serviceNamed(stored, step.service)?.label ?? step.service
  const account = accountLabel(stored, step, next.account)
  const isAgain = isRetry(callAt(steps, next))
  const fallback = fallbackWords(walk, next)
  return html`
    ${mayNotAnswer(stored, keeper) && html`<p className="mdl-why-now" data-tone="rest">${say(
      '지난번에 답하지 못한 계정만 남아 답이 안 올 수 있습니다.',
      'Only accounts that did not answer last time are left, so there may be no answer.',
    )}</p>`}
    <p className="mdl-why-now">
      ${isAgain ? say('다음 턴은 ', 'The next turn tries ') : say('다음 턴은 ', 'The next turn is answered by ')}<b>${nameOf(step)}</b>${say(
        ` ${isAgain ? '모델을 다시 불러 봅니다' : '모델이 답합니다'}. ${service} 「${account}」 계정을 씁니다.`,
        `${isAgain ? ' again' : ''}, on the ${service} account “${account}”.`,
      )}
    </p>
    ${fallback !== null && html`<p className="mdl-why-after">${fallback}</p>`}
  `
}

function LastAnswer({ last }: { readonly last: NonNullable<ModelKeeper['lastAnswered']> }) {
  const { now } = useModels()
  const when = clockWords(last.at, now)
  const { model, effort } = last
  // Of a model that is no longer in the settings, the server has only the id it was called by.
  const what = typeof model === 'string'
    ? modelWords({ model, effort })
    : { ko: `${last.runtimeId} (지금 설정에는 없습니다)`, en: `${last.runtimeId} (no longer in the settings)` }
  return html`<p className="mdl-why-after">${say(`마지막 답: ${when.ko}, ${what.ko}`, `Last answer: ${when.en}, ${what.en}`)}</p>`
}

/** The turn of a Keeper on an order: who answers it, or why nobody does, and what was passed over on the way. */
function NextTurn({ keeper }: { readonly keeper: ModelKeeper }) {
  const { stored, now } = useModels()
  const { order, next } = keeper
  const walk = walkOf(stored, keeper)
  const passed = passedSteps(walk, keeper)
  return html`
    ${next && next.order !== order && html`<p className="mdl-why-now" data-tone="rest">${say(
      `「${order}」 순서에는 바로 답할 계정이 없어 예비 순서 「${next.order}」 차례입니다.`,
      `Nobody in “${order}” is ready, so it is the turn of the spare order “${next.order}”.`,
    )}</p>`}
    ${next
      ? html`<${Answer} keeper=${keeper} walk=${walk} next=${next} />`
      : html`<p className="mdl-why-now" data-tone="bad">${stuckWords(keeper.resumesAt, passed.length > 0, now)}</p>`}
    ${passed.map((place) => html`<${Passed} key=${`${place.order}/${place.index}`} keeper=${keeper} passed=${place} />`)}
  `
}

export function KeeperReason({ name }: { readonly name: string }) {
  const { stored } = useModels()
  const keeper = stored.keepers.find((entry) => entry.name === name)
  if (!keeper) return null
  return html`
    ${walksAnOrder(keeper)
      ? html`<${NextTurn} keeper=${keeper} />`
      : html`<p className="mdl-why-now">${say('순서를 쓰지 않아 누가 답하는지 여기서는 알 수 없습니다.', 'It is on no order, so who answers it cannot be told here.')}</p>`}
    ${keeper.lastAnswered && html`<${LastAnswer} last=${keeper.lastAnswered} />`}
  `
}
