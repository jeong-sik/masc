/**
 * Why one Keeper is answered by the model it is answered by.
 *
 * Every line comes from what the server states of the Keeper's next turn. It
 * is read off the saved settings, so an edit that is on its way does not
 * change the reason before the server has.
 */

import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { haltOf, orderNamed, serviceNamed, walksAnOrder, type ModelKeeper, type ModelSettings, type ModelStep } from './model-types'
import { useModels } from './models-view'
import { renewalIn, standingWords, stepState, toneOf, type Outlook } from './standing-words'
import { outlookAt, outlookOfTurn, walkOf, type Place, type TurnOutlook, type WalkedStep } from './walk'
import { clockWords, modelWords, say } from './words'

interface PassedStep extends WalkedStep {
  /** The accounts that were passed over, or what keeps the step as a whole from being called. */
  readonly why: ModelKeeper['skipped'] | 'misfit' | 'narrow' | 'nobody'
}

const isAt = (next: Place) => ({ order, index }: WalkedStep): boolean => order === next.order && index === next.step

/**
 * The steps that are gone past before the next call, and that of the call
 * itself when it has other accounts. The server lists the accounts it passes
 * over. A step it never calls has none in that list, and says so itself.
 */
function passedSteps(settings: ModelSettings, walk: readonly WalkedStep[], { next, skipped }: ModelKeeper, now: number): readonly PassedStep[] {
  const reached = next ? walk.slice(0, walk.findIndex(isAt(next)) + 1) : walk
  return reached.flatMap((place): readonly PassedStep[] => {
    if (place.step.refusal) return [{ ...place, why: 'misfit' }]
    if (place.isNarrow) return [{ ...place, why: 'narrow' }]
    // Of the steps with nobody to call, one whose accounts were all called before it says nothing.
    if (!place.step.calls.some((call) => call.enabled)) return stepState(settings, place.step, now).tone === 'bad' ? [{ ...place, why: 'nobody' }] : []
    const why = skipped.filter((skip) => skip.order === place.order && skip.step === place.index)
    return why.length > 0 ? [{ ...place, why }] : []
  })
}

function accountLabel(settings: ModelSettings, step: ModelStep, name: string): string {
  return serviceNamed(settings, step.service)?.accounts.find((account) => account.name === name)?.label ?? name
}

const nameOf = (step: ModelStep): string => resolveCopy(modelWords(step))

/** What becomes of the accounts the next call goes past: a turn may still call one after it, when that call fails. */
function skippedWords({ nextAfter }: ModelKeeper, skipped: ModelKeeper['skipped']): { readonly ko: string; readonly en: string } {
  const later = skipped.filter(({ order, step, account }) =>
    nextAfter.some((place) => place.order === order && place.step === step && place.account === account)).length
  if (later === 0) return { ko: '건너뜁니다', en: 'passed over' }
  return later === skipped.length ? { ko: '뒤로 미룹니다', en: 'put off' } : { ko: '건너뛰거나 뒤로 미룹니다', en: 'passed over or put off' }
}

function passedWords(keeper: ModelKeeper, why: PassedStep['why']): string {
  if (typeof why !== 'string') {
    const does = skippedWords(keeper, why)
    return say(`모델은 ${does.ko}.`, `is ${does.en}.`)
  }
  switch (why) {
    case 'misfit':
      return say('모델은 설정이 맞지 않아 건너뜁니다.', 'is passed over: its settings do not fit.')
    case 'narrow':
      return say('모델은 컨텍스트가 좁아 건너뜁니다.', 'is passed over: it takes less context.')
    case 'nobody':
      return say('모델은 부를 계정이 없어 건너뜁니다.', 'is passed over: it has no account to call.')
  }
}

function Passed({ keeper, passed }: { readonly keeper: ModelKeeper; readonly passed: PassedStep }) {
  const { stored, now } = useModels()
  const { order, index, step, why } = passed
  const isPartOfAnswer = keeper.next !== null && keeper.next !== undefined && isAt(keeper.next)(passed)
  const which = order === keeper.order
    ? say(`${index + 1}번`, `Number ${index + 1}`)
    : say(`「${order}」 ${index + 1}번`, `Number ${index + 1} of “${order}”,`)
  return html`
    <div className="mdl-why-skip">
      <span>
        ${isPartOfAnswer && typeof why !== 'string'
          ? say(`이 모델의 다른 계정은 ${skippedWords(keeper, why).ko}.`, `Other accounts of this model are ${skippedWords(keeper, why).en}.`)
          : html`${which} <b>${nameOf(step)}</b> ${passedWords(keeper, why)}`}
      </span>
      ${why === 'misfit' && html`<p className="mdl-refusal">${step.refusal}</p>`}
      ${typeof why !== 'string' && html`
        <ul>
          ${why.map((skip) => html`
            <li key=${skip.account}>
              <span className="mdl-dot" data-tone=${toneOf(true, skip.standing)} aria-hidden="true" />
              ${accountLabel(stored, step, skip.account)}
              <span className="mdl-why-when">${resolveCopy(standingWords(renewalIn(stored, step.service, skip.account), skip.standing, now))}</span>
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

/** The step of a later call, as it is told after the next one: `from` is the order of that one, `own` the Keeper's. */
function laterWords(settings: ModelSettings, { order, step: index }: Place, from: string, own: ModelKeeper['order']): string | null {
  const step = orderNamed(settings, order)?.steps[index]
  if (!step) return null
  if (order === from) return say(`${index + 1}번 ${nameOf(step)} 모델`, `number ${index + 1}, ${nameOf(step)}`)
  // From the spare order a turn comes back to the accounts of its own that did not answer last time.
  if (order === own) return say(`「${order}」 순서의 ${index + 1}번 ${nameOf(step)} 모델`, `number ${index + 1} of “${order}”, ${nameOf(step)}`)
  return say(`예비 순서 「${order}」`, `the spare order “${order}”`)
}

/** Where a turn goes once nobody of its own order has answered. The server says whether it does, and names whom it calls there: nobody while all of them rest. */
function spareWords({ orders, spareOrder }: ModelSettings, { order, nextAfter }: ModelKeeper): string {
  if (typeof spareOrder !== 'string' || !orders.find(({ name }) => name === order)?.goesOnToSpare) return ''
  return ` ${nextAfter.some((place) => place.order === spareOrder)
    ? say(`모두 안 되면 「${spareOrder}」 순서로 넘어갑니다.`, `If all of them fail, it goes on to “${spareOrder}”.`)
    : say(
      `모두 안 되면 「${spareOrder}」 순서로 넘어가지만, 거기에도 지금 답할 계정이 없습니다.`,
      `If all of them fail, it goes on to “${spareOrder}”, where no account can answer now either.`,
    )}`
}

/** Who is called when the next call is not answered, as the server lists them: the same model on another account, or the next model. */
function fallbackWords(settings: ModelSettings, keeper: ModelKeeper, next: Place): string | null {
  const { order, nextAfter, outsideOrders } = keeper
  const isHere = (place: Place) => place.order === next.order && place.step === next.step
  const [first] = nextAfter
  const isSameModel = first !== undefined && isHere(first)
  const later = nextAfter.find((place) => !isHere(place))
  // The server does not say when the turn leaves the orders, only that no call that is ready comes after that.
  if (outsideOrders && (!later || outlookAt(settings, later) !== 'answers')) {
    return say('안 되면 순서 밖의 모델도 부릅니다.', 'If that fails, a model outside the orders is called too.')
  }
  const then = later ? laterWords(settings, later, next.order, order) : null
  // Whose turn it is in the spare order, or comes there next, is told by that.
  const goesOn = [next, later].some((place) => place?.order === settings.spareOrder) ? '' : spareWords(settings, keeper)
  if (then === null) {
    return isSameModel ? `${say('안 되면 같은 모델을 다른 계정으로 부릅니다.', 'If that fails, the same model is called on another account.')}${goesOn}` : goesOn.trim() || null
  }
  return `${isSameModel
    ? say(`안 되면 같은 모델을 다른 계정으로 부르고, 그다음은 ${then}입니다.`, `If that fails, the same model is called on another account, then ${then}.`)
    : say(`안 되면 다음은 ${then}입니다.`, `If that fails, next is ${then}.`)}${goesOn}`
}

/** What the next turn does with its first call. Only one that is known to be ready is said to answer. */
function callWords(outlook: Outlook, model: string, on: { readonly ko: string; readonly en: string }) {
  const b = html`<b>${model}</b>`
  switch (outlook) {
    case 'answers':
      return html`${say('다음 턴은 ', 'The next turn is answered by ')}${b}${say(` 모델이 답합니다. ${on.ko}`, `, ${on.en}`)}`
    case 'retried':
      return html`${say('다음 턴은 ', 'The next turn tries ')}${b}${say(` 모델을 다시 불러 봅니다. ${on.ko}`, ` again, ${on.en}`)}`
    case 'unknown':
      return html`${say('다음 턴은 ', 'The next turn calls ')}${b}${say(` 모델을 부릅니다. ${on.ko}`, `, ${on.en}`)}`
  }
}

/** What to expect of a turn that nobody ready takes. */
function doubtWords(outlook: TurnOutlook | null): string | null {
  switch (outlook) {
    case 'answers':
    case null:
      return null
    case 'retried':
      return say(
        '지난번에 답하지 못한 계정만 남아 답이 안 올 수 있습니다.',
        'Only accounts that did not answer last time are left, so there may be no answer.',
      )
    case 'outside':
      return say(
        '순서에는 지난번에 답하지 못한 계정만 남았습니다. 순서 밖의 모델도 부르는데, 답할지는 이 화면이 모릅니다.',
        'Only accounts that did not answer last time are left in the orders. A model outside them is called too, and this page does not know whether it answers.',
      )
    case 'unknown':
      return say(
        '이 화면이 상태를 모르는 계정이 있어서 답이 올지 알 수 없습니다. 화면을 새로 고치세요.',
        'This page does not know the state of an account, so whether there will be an answer cannot be told. Reload the page.',
      )
  }
}

function Answer({ keeper, next }: { readonly keeper: ModelKeeper; readonly next: Place }) {
  const { stored } = useModels()
  const step = orderNamed(stored, next.order)?.steps[next.step]
  if (!step) return null
  const service = serviceNamed(stored, step.service)?.label ?? step.service
  const account = accountLabel(stored, step, next.account)
  const doubt = doubtWords(outlookOfTurn(stored, keeper))
  const fallback = fallbackWords(stored, keeper, next)
  return html`
    ${doubt !== null && html`<p className="mdl-why-now" data-tone="rest">${doubt}</p>`}
    <p className="mdl-why-now">
      ${callWords(outlookAt(stored, next), nameOf(step), { ko: `${service} 「${account}」 계정을 씁니다.`, en: `on the ${service} account “${account}”.` })}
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

/** Why no account of the orders is called first. Where the spare is no order, that one may be. */
function UnansweredHere({ keeper: { outsideOrders, resumesAt }, hasReasons }: { readonly keeper: ModelKeeper; readonly hasReasons: boolean }) {
  const { now } = useModels()
  return outsideOrders
    ? html`<p className="mdl-why-now" data-tone="rest">${say(
      '다음 턴은 순서 밖의 모델을 먼저 부릅니다. 그 모델이 답할지는 이 화면이 모릅니다.',
      'The next turn calls a model outside the orders first. This page does not know whether that one answers.',
    )}</p>`
    : html`<p className="mdl-why-now" data-tone="bad">${stuckWords(resumesAt, hasReasons, now)}</p>`
}

/** The turn of a Keeper on an order: who answers it, or why nobody does, and what was passed over on the way. */
function NextTurn({ keeper }: { readonly keeper: ModelKeeper }) {
  const { stored, now } = useModels()
  const { order, next } = keeper
  const passed = passedSteps(stored, walkOf(stored, keeper), keeper, now)
  return html`
    ${next && next.order !== order && html`<p className="mdl-why-now" data-tone="rest">${say(
      `「${order}」 순서에는 바로 답할 계정이 없어 예비 순서 「${next.order}」 차례입니다.`,
      `Nobody in “${order}” is ready, so it is the turn of the spare order “${next.order}”.`,
    )}</p>`}
    ${next
      ? html`<${Answer} keeper=${keeper} next=${next} />`
      : html`<${UnansweredHere} keeper=${keeper} hasReasons=${passed.length > 0} />`}
    ${passed.map((place) => html`<${Passed} key=${`${place.order}/${place.index}`} keeper=${keeper} passed=${place} />`)}
  `
}

/** Who answers a Keeper, or what has to be there first. */
function Turn({ keeper }: { readonly keeper: ModelKeeper }) {
  const halt = haltOf(useModels().stored)
  if (halt !== null) {
    return html`<p className="mdl-why-now" data-tone="bad">${halt.kind === 'refused'
      ? say('서버가 이 설정을 받지 않아서 답하지 않습니다.', 'It does not answer: the server refuses these settings.')
      : say('서버가 설정을 아직 읽지 않아서 답하지 않습니다.', 'It does not answer: the server has not read the settings yet.')}</p>`
  }
  if (walksAnOrder(keeper)) return html`<${NextTurn} keeper=${keeper} />`
  return html`<p className="mdl-why-now">${keeper.outsideOrders
    ? say('순서를 쓰지 않아 누가 답하는지 여기서는 알 수 없습니다.', 'It is on no order, so who answers it cannot be told here.')
    : say('아직 모델을 정하지 않았습니다.', 'No model has been chosen for it yet.')}</p>`
}

export function KeeperReason({ name }: { readonly name: string }) {
  const { stored } = useModels()
  const keeper = stored.keepers.find((entry) => entry.name === name)
  if (!keeper) return null
  return html`
    <${Turn} keeper=${keeper} />
    ${keeper.lastAnswered && html`<${LastAnswer} last=${keeper.lastAnswered} />`}
  `
}
