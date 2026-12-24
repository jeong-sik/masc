/** Whether everybody can answer, in a sentence or two, and what a person has to do about it. */

import { resolveCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { openConnect } from './connect/opening'
import { callAt, haltOf, hasNoModel, isAwaited, isInUse, isStuck, ownSteps, walksAnOrder, type ModelAccount, type ModelService, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { askedOf, hasNoProgram, notHereWords, outlookOf, renewalOf, type Renewal } from './standing-words'
import { outlookOfTurn } from './walk'
import { accountName, counted, say } from './words'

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

interface WaitingAccount {
  readonly service: string
  readonly account: string
  readonly wait: Wait
}

/** What it waits for. A program that goes by a key can have none, or have one, or a token, that was refused. */
type Wait = Exclude<Renewal, 'elsewhere'> | 'keyless' | 'refused'

const WAITS: readonly Wait[] = ['login', 'key', 'keyless', 'refused']

function waitOf(kind: ModelService['kind'], account: ModelAccount): Wait | null {
  if (askedOf(kind, account) === null) return null
  const renewal = renewalOf(kind, account.billing)
  if (renewal !== 'elsewhere') return renewal
  return account.standing?.cause === 'KEY_MISSING' ? 'keyless' : 'refused'
}

/** The accounts that do not answer before a person has done something for them. */
const waitingAccounts = ({ services }: ModelSettings): readonly WaitingAccount[] =>
  services.flatMap(({ name: service, kind, accounts }) => accounts.flatMap((account) => {
    const wait = waitOf(kind, account)
    return wait === null ? [] : [{ service, account: account.name, wait }]
  }))

/** One account is called by its name, more by their number. */
function waitingWords(settings: ModelSettings, wait: Wait, those: readonly WaitingAccount[]): string {
  const [only] = those.length === 1 ? those : []
  const name = only && accountName(settings, only.account)
  const ko = name ? `${name.ko} 계정` : `계정 ${those.length}개`
  const en = name ? name.en : `${those.length} accounts`
  switch (wait) {
    case 'login':
      return say(`${ko}에 로그인이 필요합니다.`, `You need to sign in to ${en}.`)
    case 'key':
      return say(`${ko}에 맞는 키를 넣으세요.`, `Give ${en} a key that works.`)
    case 'keyless':
      return say(`${ko}에는 맞는 키가 없습니다.`, `No key that works: ${en}.`)
    case 'refused':
      return name ? say(`${ko}이 거절됐습니다.`, `${en} was refused.`) : say(`${ko}가 거절됐습니다.`, `${en} were refused.`)
  }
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
  const waiting = waitingAccounts(stored)
  const misfits = countMisfits(stored)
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
      ${stored.services.map(({ name, label, accounts }) => {
        const first = accounts.find(hasNoProgram)
        return first && html`<button key=${name} type="button" className="mdl-link" disabled=${!mayChange} onClick=${() => openConnect(name, first.name)}>${resolveCopy(notHereWords(label))}.</button>`
      })}
      ${WAITS.map((wait) => {
        const those = waiting.filter((entry) => entry.wait === wait)
        const [first] = those
        return first && html`<button key=${wait} type="button" className="mdl-link" disabled=${!mayChange} onClick=${() => openConnect(first.service, first.account)}>${waitingWords(stored, wait, those)}</button>`
      })}
      ${misfits > 0 && html`<button type="button" className="mdl-link" onClick=${showMisfit}>${say(
        `모델 ${misfits}개는 설정이 맞지 않습니다.${mayChange ? ' 바꾸세요.' : ''}`,
        `The settings of ${counted(misfits, 'model')} do not fit.${mayChange ? ` Change ${misfits === 1 ? 'it' : 'them'}.` : ''}`,
      )}</button>`}
    </p>
  `
}
