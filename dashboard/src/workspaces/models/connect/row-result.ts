/** What a row says once it has an account in hand: who calls it now, whether it answers, and what can be done about it. */

import { useEffect, useRef, useState } from 'react'
import { resolveCopy } from '../../../lib/copy'
import { html } from '../../../lib/html'
import { keeperPath, ROUTE } from '../../../routes/paths'
import type { ModelSettings } from '../model-types'
import { useModels } from '../models-view'
import { placesOnlyOf } from '../only-steps'
import type { ModelPlace } from '../parts'
import { credentialIn } from '../standing-words'
import { accountName, say } from '../words'
import { ASKING, NOT_HEARD, notAsked, verdictOf, type Verdict } from './check-words'
import type { ConnectFlow } from './connect-flow'
import { BusyLine, isFocusLost, OutcomeLines, Press, ProgramKey, TerminalLogin } from './connect-parts'
import { callersIn, planFor, turnWords, type CallPlan, type Picked } from './connect-plan'
import type { ConnectableService } from './connections-read'
import { KeyForm } from './key-forms'
import { LoginProgress } from './login-form'
import { placeWords } from './place-words'
import { PlanLine } from './plan-line'
import type { Check, RowAccount, RowState } from './row-state'
import type { LoginInput } from './sign-in'
import { serviceOfAccount } from './step-to-ask'
import { canTakeOut, losesMore, staysBehind } from './take-out'
import { TakeOutAsk } from './take-out-ask'
import { orderToSee, SeeOrders } from './to-orders'
import { wayBackIn } from './way-back-in'

/** `null` while there is no model to ask it for, or the account is gone. */
function verdictFor(check: Check, name: string, settings: ModelSettings): Verdict | null {
  switch (check.kind) {
    case 'asking':
      return ASKING
    case 'nothing':
      return null
    case 'unasked':
      return notAsked(check.message)
    case 'cut':
      return NOT_HEARD
    case 'over': {
      const service = serviceOfAccount(settings, name)
      if (!service) return null
      const { model, answer } = check.heard
      const isInOrder = callersIn(settings, name).orders.length > 0
      return verdictOf(answer, { model, service, credential: credentialIn(settings, service.name, name), isInOrder }, settings)
    }
  }
}

/** Where on the screen behind a person puts it into an order, when that cannot be done here. */
function elsewhereWords(settings: ModelSettings, plan: CallPlan, hasModel: boolean): string | null {
  if (plan.kind === 'untouched') {
    return say(
      '여기를 닫고, 새 순서를 만들고 Keeper를 그 순서로 옮기세요. 옮기기 전에는 쓰던 모델을 그대로 씁니다.',
      'Close this, make a new order, and move your Keepers to it. Until you move them they go on with the models they use now.',
    )
  }
  if (plan.kind === 'called') {
    return say(
      '이 서비스를 쓰는 모델마다 부를 계정을 따로 골라 두었습니다. 여기를 닫고 순서 카드에서 그 모델에 이 계정도 고르세요.',
      'The models of this service each name the accounts they use. Close this, and choose this account too for one of them, on the card of its order.',
    )
  }
  // Only the server knows its models, and the list to pick one from is on the screen behind.
  if (hasModel || plan.kind !== 'left_out') return null
  return settings.orders.length === 0
    ? say('여기를 닫고 「새 순서」에서 이 서버의 모델을 고르세요.', 'Close this, and pick a model of this server under “New order”.')
    : say('여기를 닫고 순서 카드에서 이 서버의 모델을 더하세요.', 'Close this, and add a model of this server on the card of an order.')
}

/** The Keepers answer from here on, so the one thing left is to talk to one. */
function NextStep() {
  const { stored, onNavigate } = useModels()
  const [keeper, ...others] = stored.keepers
  const isOnly = keeper !== undefined && others.length === 0
  return html`
    <${Press} look="primary" onPress=${() => onNavigate(isOnly ? keeperPath(keeper.name, 'chat') : ROUTE.keepers)}>${
      keeper === undefined ? say('Keeper 만들기', 'Make a Keeper')
      : isOnly ? say(`「${keeper.name}」에게 말 걸기`, `Talk to “${keeper.name}”`)
      : say('Keeper에게 말 걸기', 'Talk to a Keeper')
    }<//>
  `
}

export interface RowResultProps {
  readonly flow: ConnectFlow
  readonly row: string
  readonly state: RowState
  readonly account: RowAccount
  readonly label: string
  /** Its service as it can be connected. `undefined` for a server of one's own, which may take a key. */
  readonly connectable: ConnectableService | undefined
}

export function RowResult({ flow, row, state, account, label, connectable }: RowResultProps) {
  const { stored } = useModels()
  const { phase, outcome } = state
  const { check, connected, name } = account
  // It is open for the answer it was opened at. Once the key is replaced the account is asked again, and that closes it.
  const [keyFor, setKeyFor] = useState<Check | null>(null)
  const [picked, setPicked] = useState<Picked | null>(null)
  /** `kept` once the person has been asked, and keeps it. */
  const [removal, setRemoval] = useState<'asks' | 'kept' | null>(null)
  /** What was asked about when it was last taken back, `null` where there was nothing to ask. */
  const [agreed, setAgreed] = useState<readonly ModelPlace[] | null>(null)
  const holder = useRef<HTMLDivElement>(null)
  useEffect(() => {
    if (!holder.current || !isFocusLost(holder.current)) return
    holder.current.focus({ preventScroll: true })
    holder.current.scrollIntoView({ block: 'nearest' })
  }, [phase.kind, check])
  const service = serviceOfAccount(stored, name)
  const kept = service?.accounts.find((one) => one.name === name)
  const callers = callersIn(stored, name)
  const verdict = verdictFor(check, name, stored)
  const isWaiting = phase.kind !== 'idle'
  const isGoing = phase.kind === 'busy' && phase.act === 'take_back' && agreed !== null
  const isReplacing = keyFor === check
  // Offered too where nobody knows whether it was let in.
  const mayRetry = verdict?.mayGetIn === true || outcome?.kind === 'unheard'
  const back = mayRetry && service && kept && connectable?.way.kind !== 'open' ? wayBackIn(service, kept) : null
  const backLook = verdict?.tone === 'ok' ? 'ghost' : 'primary'
  // An account no order calls can still be put into one.
  const placeable = service && connected && callers.orders.length === 0 && phase.kind !== 'signing_in'
    ? { service: service.name, suggested: account.first, offers: service.offers }
    : null
  const plan = placeable && planFor(stored, placeable, picked)
  // What the server says goes counts, and while the answer is on its way, what the person agreed to stays in sight.
  const named = outcome?.kind === 'undone' && outcome.lost?.on === stored.revision ? outcome.lost.places : null
  const loses = named ?? (isGoing ? agreed : placesOnlyOf(stored, name))
  const mustAsk = named !== null || losesMore(stored, name, account.put)
  const toSee = connected && kept ? orderToSee(stored, name, account.put) : null
  const staying = connected && kept ? staysBehind(stored, name, account.put) : null
  const isAskingBack = removal === 'asks' && (mustAsk || isGoing)
  const takeBack = () => {
    setAgreed(isAskingBack ? loses : null)
    setRemoval('asks')
    void flow.takeBack(row, loses)
  }
  const elsewhere = plan && elsewhereWords(stored, plan, account.first !== null)
  return html`
    <div ref=${holder} className="mdl-result" tabIndex=${-1} role="group" aria-label=${label} data-testid="connect-result">
      <div role="status">
        <p className="mdl-result-head">${connected
          ? say(`${label} 계정을 연결했습니다.`, `Connected the ${label} account.`)
          : resolveCopy(accountName(stored, name))}</p>
        ${connected && service && kept && placeWords(stored, service.name, name, account.put).map((line) => html`<p key=${line.en}>${resolveCopy(line)}</p>`)}
        ${verdict && html`
          <p className="mdl-verdict" data-tone=${verdict.tone}><span className="mdl-dot" data-tone=${verdict.tone} aria-hidden="true" />${resolveCopy(verdict.short)}</p>
          ${verdict.more.map((line) => html`<p key=${line.en} className="mdl-hint">${resolveCopy(line)}</p>`)}
        `}
        ${connected?.warnings.map((warning) => html`<p key=${warning.en} className="mdl-hint" data-tone="rest">${resolveCopy(warning)}</p>`)}
        ${!isReplacing && html`<${BusyLine} phase=${phase} />`}
      </div>
      ${back?.kind === 'terminal' && html`<${TerminalLogin} command=${back.command} />`}
      ${back?.kind === 'key_of_program' && html`<${ProgramKey} />`}
      ${elsewhere !== null ? html`<p className="mdl-hint">${elsewhere}</p>`
        : placeable && plan && html`<${PlanLine}
            settings=${stored} placeable=${placeable} plan=${plan} turn=${turnWords(stored, placeable.service, plan, name)} picked=${picked} onPick=${setPicked}
          />`}
      ${phase.kind === 'signing_in' && html`
        <${LoginProgress} login=${phase.login} onSay=${(input: LoginInput) => { void flow.say(row, input) }} onStop=${() => flow.stopSignIn(row)} />
      `}
      ${isReplacing
        ? html`<${KeyForm}
            outcome=${outcome} isWaiting=${isWaiting} page=${connectable?.page ?? null}
            press=${say('키 바꾸기', 'Replace the key')} waits=${say('바꾸는 중', 'Replacing')} onKey=${(key: string) => { void flow.replaceKey(row, name, key) }}
          />`
        : html`<${OutcomeLines} outcome=${named ? null : outcome} />`}
      ${staying !== null && html`<p className="mdl-hint">${say(
        `계정만 끊으려면 계정 줄의 메뉴에서 [연결 끊기]를 누르세요. 「${staying}」 순서는 남습니다.`,
        `To disconnect only the account, press Disconnect in the menu of its row. The order “${staying}” stays.`,
      )}</p>`}
      ${isAskingBack && html`<${TakeOutAsk} places=${loses} isWaiting=${isWaiting} onTake=${takeBack} onKeep=${() => setRemoval('kept')} />`}
      ${phase.kind !== 'signing_in' && !isAskingBack && html`
        <div className="mdl-form-acts">
          ${(plan?.kind === 'join' || plan?.kind === 'begin') && html`<${Press} look="primary" saves=${true} isWaiting=${isWaiting} onPress=${() => { void flow.place(row, plan) }}>${
            plan.kind === 'begin' ? say('첫 순서 만들기', 'Make the first order') : say('순서에 넣기', 'Put it into the order')
          }<//>`}
          ${account.put?.kind === 'begin' && verdict?.tone === 'ok' && html`<${NextStep} />`}
          ${toSee !== null && html`<${SeeOrders} order=${toSee} />`}
          ${back?.kind === 'login' && html`<${Press} look=${backLook} isWaiting=${isWaiting} onPress=${() => { void flow.signInAgain(row, name) }}>${say('다시 로그인', 'Sign in again')}<//>`}
          ${back?.kind === 'key' && !isReplacing && html`<${Press} look=${backLook} isWaiting=${isWaiting} onPress=${() => setKeyFor(check)}>${say('키 바꾸기', 'Replace the key')}<//>`}
          ${verdict && check.kind !== 'asking' && verdict.tone !== 'ok' && html`<${Press} isWaiting=${isWaiting} onPress=${() => { void flow.ask(row, name) }}>${say('다시 불러 보기', 'Ask again')}<//>`}
          ${connected && kept && canTakeOut(stored, name, account.put) && html`<${Press}
            saves=${true} isWaiting=${isWaiting} takesFocus=${removal === 'kept'} onPress=${mustAsk ? () => setRemoval('asks') : takeBack}
          >${say('연결 되돌리기', 'Take it back')}<//>`}
        </div>
      `}
    </div>
  `
}
