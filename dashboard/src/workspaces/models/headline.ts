/** Whether everybody can answer, in a sentence or two, and what a person has to do about it. */

import { html } from '../../lib/html'
import { openConnect } from './connect/opening'
import { callAt, haltOf, hasNoModel, isAwaited, isInUse, isStuck, ownSteps, walksAnOrder, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { askedOf, outlookOf, type Asked } from './standing-words'
import { outlookOfTurn } from './walk'
import { counted, say } from './words'

/** The steps the server goes past for their settings. In an order nobody uses, or a job that is off, one is in nobody's way. */
function countMisfits(settings: ModelSettings): number {
  return [
    ...settings.orders.filter((order) => isInUse(settings, order)).flatMap(({ steps }) => steps),
    ...settings.jobs.filter(({ enabled }) => enabled).flatMap(ownSteps),
    ...settings.media.flatMap(({ step }) => step ?? []),
  ].filter(({ refusal }) => refusal).length
}

function showMisfit() {
  const step = document.querySelector<HTMLElement>('.mdl-step[data-misfit]:not([data-off] *)')
  step?.scrollIntoView({ block: 'center' })
  step?.focus({ preventScroll: true })
}

export function Headline() {
  const { stored, mayChange } = useModels()
  const halt = haltOf(stored)
  // Of a Keeper that is on no order, the server does not say who answers it.
  const keepers = stored.keepers.filter(walksAnOrder)
  const count = keepers.length
  const stuck = keepers.filter(isStuck).length
  const outlooks = keepers.map((keeper) => outlookOfTurn(stored, keeper))
  const unsure = outlooks.filter((outlook) => outlook === 'retried').length
  const unknown = outlooks.filter((outlook) => outlook === 'unknown').length
  const outside = outlooks.filter((outlook) => outlook === 'outside').length
  const areAll = count === stored.keepers.length
  // Before the first order nobody has one, and the page says that there is none.
  const without = stored.orders.length > 0 ? stored.keepers.filter(hasNoModel).length : 0
  const lead = areAll ? '' : '순서를 쓰는 '
  const tail = areAll ? '' : ' on an order'
  const passedOn = stored.orders.filter(({ name, steps, answersNow }) => {
    const call = callAt(steps, answersNow)
    return answersNow && answersNow.step > 0 && call && outlookOf(call) === 'answers' && isAwaited(stored, name)
  }).length
  const asked = stored.services.flatMap(({ kind, accounts }) => accounts.flatMap((account) => askedOf(kind, account) ?? []))
  const logins = asked.filter((what) => what === 'login').length
  const keys = asked.length - logins
  const misfits = countMisfits(stored)
  const toAccounts = (what: Asked) => () => openConnect(stored.services.find(({ kind, accounts }) => accounts.some((account) => askedOf(kind, account) === what))?.name)
  return html`
    <p className="mdl-headline">
      ${halt?.kind === 'refused' && html`
        <span data-tone="bad">${say('서버가 이 설정을 받지 않아서 Keeper가 답하지 않습니다.', 'The server refuses these settings, so no Keeper answers.')}</span>
        <span className="mdl-refusal">${halt.why}</span>
      `}
      ${halt?.kind === 'unread' && html`<span data-tone="bad">${say(
        '설정 파일은 괜찮은데 서버가 아직 읽지 않아서 Keeper가 답하지 않습니다.',
        'The settings file is fine, but the server has not read it yet, so no Keeper answers.',
      )}</span>`}
      ${count > 0 && stuck === 0 && unsure === 0 && unknown === 0 && outside === 0 && html`<span>${count === 1
        ? say(`${lead}Keeper가 답할 수 있습니다.`, `Your Keeper${tail} can answer.`)
        : say(`${lead}Keeper ${count}명 모두 답할 수 있습니다.`, `All ${count} Keepers${tail} can answer.`)}</span>`}
      ${stuck > 0 && halt === null && html`<span data-tone="bad">${say(
        `${lead}Keeper ${count}명 가운데 ${stuck}명은 지금 답할 수 없습니다.`,
        `${stuck} of ${counted(count, 'Keeper')}${tail} cannot answer right now.`,
      )}</span>`}
      ${without > 0 && html`<span data-tone="bad">${say(
        `Keeper ${without}명은 아직 모델이 없습니다.`,
        `${counted(without, 'Keeper')} ${without === 1 ? 'has' : 'have'} no model yet.`,
      )}</span>`}
      ${unsure > 0 && html`<span data-tone="rest">${say(
        `${lead}Keeper ${count}명 가운데 ${unsure}명은 지난번에 답하지 못한 계정만 남아 답이 안 올 수 있습니다.`,
        `Only accounts that did not answer last time are left for ${unsure} of ${counted(count, 'Keeper')}${tail}, so there may be no answer.`,
      )}</span>`}
      ${unknown > 0 && html`<span data-tone="rest">${say(
        `${lead}Keeper ${count}명 가운데 ${unknown}명은 부를 계정의 상태를 이 화면이 모릅니다. 화면을 새로 고치세요.`,
        `This page does not know the state of the accounts it takes to answer ${unknown} of ${counted(count, 'Keeper')}${tail}. Reload the page.`,
      )}</span>`}
      ${outside > 0 && html`<span data-tone="rest">${say(
        `${lead}Keeper ${count}명 가운데 ${outside}명은 순서 밖의 모델까지 불러야 하는데, 그 모델이 답할지는 이 화면이 모릅니다.`,
        `For ${outside} of ${counted(count, 'Keeper')}${tail} it is up to a model outside the orders, and this page does not know whether that one answers.`,
      )}</span>`}
      ${passedOn > 0 && html`<span>${say(
        `순서 ${passedOn}개는 앞 모델이 답하지 못해 다음 모델이 답합니다.`,
        `In ${counted(passedOn, 'order')} the first model cannot answer, so a later one does.`,
      )}</span>`}
      ${logins > 0 && html`<button type="button" className="mdl-link" disabled=${!mayChange} onClick=${toAccounts('login')}>${say(
        `계정 ${logins}개에 다시 로그인하세요.`,
        `Sign in again to ${counted(logins, 'account')}.`,
      )}</button>`}
      ${keys > 0 && html`<button type="button" className="mdl-link" disabled=${!mayChange} onClick=${toAccounts('key')}>${say(
        `계정 ${keys}개에 맞는 키를 넣으세요.`,
        keys === 1 ? 'Give 1 account a key that works.' : `Give ${keys} accounts keys that work.`,
      )}</button>`}
      ${misfits > 0 && html`<button type="button" className="mdl-link" onClick=${showMisfit}>${say(
        `모델 ${misfits}개는 설정이 맞지 않습니다.${mayChange ? ' 바꾸세요.' : ''}`,
        `The settings of ${counted(misfits, 'model')} do not fit.${mayChange ? ` Change ${misfits === 1 ? 'it' : 'them'}.` : ''}`,
      )}</button>`}
    </p>
  `
}
