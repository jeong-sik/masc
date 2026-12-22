/** Whether everybody can answer, in a sentence or two, and what a person has to do about it. */

import { html } from '../../lib/html'
import { settingsSectionPath } from '../../routes/paths'
import { callAt, isInUse, isStuck, keepersOf, ownSteps, walksAnOrder, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { askedOf, isRetry } from './standing-words'
import { mayNotAnswer } from './walk'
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
  const step = document.querySelector<HTMLElement>('.mdl-step[data-misfit]')
  step?.scrollIntoView({ block: 'center' })
  step?.focus({ preventScroll: true })
}

export function Headline() {
  const { stored, onNavigate } = useModels()
  // Of a Keeper that is on no order, the server does not say who answers it.
  const keepers = stored.keepers.filter(walksAnOrder)
  const count = keepers.length
  const stuck = keepers.filter(isStuck).length
  const unsure = keepers.filter((keeper) => mayNotAnswer(stored, keeper)).length
  const areAll = count === stored.keepers.length
  const lead = areAll ? '' : '순서를 쓰는 '
  const tail = areAll ? '' : ' on an order'
  const passedOn = stored.orders.filter(({ name, steps, answersNow }) =>
    answersNow && answersNow.step > 0 && !isRetry(callAt(steps, answersNow)) && keepersOf(stored, name).length > 0).length
  const asked = stored.services.flatMap(({ kind, accounts }) => accounts.flatMap((account) => askedOf(kind, account) ?? []))
  const logins = asked.filter((what) => what === 'login').length
  const keys = asked.length - logins
  const misfits = countMisfits(stored)
  const toAccounts = () => onNavigate(settingsSectionPath('providers'))
  return html`
    <p className="mdl-headline">
      ${count > 0 && stuck === 0 && unsure === 0 && html`<span>${count === 1
        ? say(`${lead}Keeper가 답할 수 있습니다.`, `Your Keeper${tail} can answer.`)
        : say(`${lead}Keeper ${count}명 모두 답할 수 있습니다.`, `All ${count} Keepers${tail} can answer.`)}</span>`}
      ${stuck > 0 && html`<span data-tone="bad">${say(
        `${lead}Keeper ${count}명 가운데 ${stuck}명은 지금 답할 수 없습니다.`,
        `${stuck} of ${counted(count, 'Keeper')}${tail} cannot answer right now.`,
      )}</span>`}
      ${unsure > 0 && html`<span data-tone="rest">${say(
        `${lead}Keeper ${count}명 가운데 ${unsure}명은 지난번에 답하지 못한 계정만 남아 답이 안 올 수 있습니다.`,
        `Only accounts that did not answer last time are left for ${unsure} of ${counted(count, 'Keeper')}${tail}, so there may be no answer.`,
      )}</span>`}
      ${passedOn > 0 && html`<span>${say(
        `순서 ${passedOn}개는 앞 모델이 답하지 못해 다음 모델이 답합니다.`,
        `In ${counted(passedOn, 'order')} the first model cannot answer, so a later one does.`,
      )}</span>`}
      ${logins > 0 && html`<button type="button" className="mdl-link" onClick=${toAccounts}>${say(
        `계정 ${logins}개에 다시 로그인하세요.`,
        `Sign in again to ${counted(logins, 'account')}.`,
      )}</button>`}
      ${keys > 0 && html`<button type="button" className="mdl-link" onClick=${toAccounts}>${say(
        `계정 ${keys}개에 맞는 키를 넣으세요.`,
        keys === 1 ? 'Give 1 account a key that works.' : `Give ${keys} accounts keys that work.`,
      )}</button>`}
      ${misfits > 0 && html`<button type="button" className="mdl-link" onClick=${showMisfit}>${say(
        `모델 ${misfits}개는 설정이 맞지 않습니다. 바꾸세요.`,
        misfits === 1 ? 'The settings of 1 model do not fit. Change it.' : `The settings of ${misfits} models do not fit. Change them.`,
      )}</button>`}
    </p>
  `
}
