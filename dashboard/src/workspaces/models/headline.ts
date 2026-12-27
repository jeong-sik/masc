/** Whether everybody can answer, in a sentence or two, and what a person has to do about it. */

import { resolveCopy, type BilingualCopy } from '../../lib/copy'
import { html } from '../../lib/html'
import { patchbayPath } from '../../routes/paths'
import { readAgain } from './blocked'
import { openConnect } from './connect/opening'
import { countToSettle } from './job-gap'
import { callAt, haltOf, inShownOrder, isAwaited, isInUse, ownSteps, patchesAstray, walksAnOrder, type ModelAccount, type ModelService, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { showEverything } from './sought'
import { askedOf, hasNoProgram, notHereWords, outlookOf, renewalOf, type Renewal } from './standing-words'
import { allCanAnswer, troublesOf } from './troubles'
import { accountName, counted, patchesWords, say } from './words'

/** The steps the server goes past for their settings. In an order nobody uses, or a job that is off, one is in nobody's way. */
function countMisfits(settings: ModelSettings): number {
  return [
    ...settings.orders.filter((order) => isInUse(settings, order)).flatMap(({ steps }) => steps),
    ...settings.jobs.filter(({ enabled }) => enabled).flatMap(ownSteps),
    ...settings.media.flatMap(({ step }) => step ?? []),
  ].filter(({ refusal }) => refusal).length
}

function showMisfit() {
  showEverything()
  const step = document.querySelector<HTMLElement>('.mdl-step[data-misfit]:not([data-off] *)')
  step?.scrollIntoView({ block: 'center' })
  step?.focus({ preventScroll: true })
}

function showFirst(selector: string) {
  showEverything()
  const row = document.querySelector<HTMLElement>(selector)
  row?.scrollIntoView({ block: 'center' })
  row?.querySelector('button')?.focus({ preventScroll: true })
}

interface WaitingAccount {
  readonly service: string
  readonly account: string
  readonly wait: Wait
}

/** What it waits for: a key where it has none, or `another` where the one it has was refused. A program that goes by a key is given that outside MASC. */
type Wait = Exclude<Renewal, 'elsewhere'> | 'another' | 'keyless' | 'refused'

const WAITS: readonly Wait[] = ['login', 'key', 'another', 'keyless', 'refused']

function waitOf(kind: ModelService['kind'], account: ModelAccount): Wait | null {
  if (askedOf(kind, account) === null) return null
  const hasNone = account.standing?.cause === 'KEY_MISSING'
  switch (renewalOf(kind, account.billing)) {
    case 'login':
      return 'login'
    case 'key':
      return hasNone ? 'key' : 'another'
    case 'elsewhere':
      return hasNone ? 'keyless' : 'refused'
  }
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
  const en = name ? `the ${name.en}` : `${those.length} accounts`
  switch (wait) {
    case 'login':
      return say(`${ko}에 로그인이 필요합니다.`, `You need to sign in to ${en}.`)
    case 'key':
      return say(`${ko}에 API 키를 넣으세요.`, `Add an API key for ${en}.`)
    case 'another':
      return say(`${ko}의 키를 교체하세요.`, `Replace the key of ${en}.`)
    case 'keyless':
      return say(`${ko}에는 맞는 키가 없습니다.`, `There is no key that works for ${en}.`)
    case 'refused':
      return name ? say(`${ko}이 거절됐습니다.`, `The ${name.en} was refused.`) : say(`${ko}가 거절됐습니다.`, `${en} were refused.`)
  }
}

/** Two orders are called by their names, of more only the first one is. */
function ordersWords(names: readonly string[]): BilingualCopy | null {
  const [first, second, ...others] = names
  if (first === undefined) return null
  if (second === undefined) return { ko: `「${first}」 순서는`, en: `“${first}”` }
  return others.length === 0
    ? { ko: `「${first}」, 「${second}」 순서는`, en: `“${first}” and “${second}”` }
    : { ko: `「${first}」 순서 외 ${names.length - 1}개는`, en: `“${first}” and ${counted(names.length - 1, 'other order')}` }
}

export function Headline() {
  const { stored, mayChange } = useModels()
  const halt = haltOf(stored)
  const count = stored.keepers.filter(walksAnOrder).length
  const troubles = troublesOf(stored)
  const undone = troubles.find(({ about }) => about === 'jobs')
  const unassigned = troubles.find(({ about }) => about === 'unassigned')
  const passedOn = inShownOrder(stored).filter(({ name, steps, answersNow }) => {
    const call = callAt(steps, answersNow)
    return answersNow && answersNow.step > 0 && call && outlookOf(call) === 'answers' && isAwaited(stored, name)
  })
  const passedOnWords = ordersWords(passedOn.map(({ name }) => name))
  const waiting = waitingAccounts(stored)
  const misfits = countMisfits(stored)
  const absent = stored.services.flatMap(({ name: service, label, accounts }) => {
    const first = accounts.find(hasNoProgram)
    return first ? [{ service, label, account: first.name }] : []
  })
  const [firstAbsent] = absent
  // Settings that the server does not run can be without an order that is still there.
  const astray = halt === null ? patchesAstray(stored) : []
  const [firstAstray] = astray
  const strayWords = firstAstray && patchesWords(astray.map(({ name }) => name))
  // With the number a person knows that the links are all there is, and need not look for more further down.
  const asks = (unassigned ? 1 : 0) + (undone ? countToSettle(stored) : 0) + absent.length + waiting.length + misfits + astray.length
  return html`
    <p className="mdl-headline">
      ${troubles.filter(({ about }) => about === 'halt').map(({ tone, says }) => html`<span key=${says} data-tone=${tone}>${says}</span>`)}
      ${halt?.kind === 'refused' && html`
        <span className="mdl-refusal">${halt.why}</span>
        <button type="button" className="mdl-link" onClick=${() => readAgain(mayChange)}>${say('설정 파일을 수정했으면 다시 불러오기', 'Reload the settings file after editing')}</button>
      `}
      ${allCanAnswer(stored) && html`<span>${count === 1
        ? say('Keeper가 응답할 수 있습니다.', 'Your Keeper can answer.')
        : say(`Keeper ${count}명 모두 응답할 수 있습니다.`, `All ${count} Keepers can answer.`)}</span>`}
      ${troubles.filter(({ about }) => about === 'keepers' || about === 'waiting').map(({ tone, says }) => html`<span key=${says} data-tone=${tone}>${says}</span>`)}
      ${passedOnWords && html`<span>${say(
        `${passedOnWords.ko} 앞 모델이 응답하지 못해 다음 모델이 응답합니다.`,
        `In ${passedOnWords.en} the first model cannot answer, so a later one does.`,
      )}</span>`}
      ${asks > 0 && html`<span className="mdl-asks">
        <b>${say(`조치할 곳 ${asks}`, `What needs you: ${asks}`)}</b>
        ${unassigned && html`<button type="button" className="mdl-link" onClick=${() => showFirst('.mdl-card[data-unassigned]')}>${unassigned.says}</button>`}
        ${undone && html`<button type="button" className="mdl-link" onClick=${() => showFirst('.mdl-job[data-undone]')}>${undone.says}</button>`}
        ${firstAbsent && html`<button type="button" className="mdl-link" disabled=${!mayChange} onClick=${() => openConnect(firstAbsent.service, firstAbsent.account)}>${absent.length === 1
          ? resolveCopy(notHereWords(firstAbsent.label))
          : say(`모델 프로그램 ${absent.length}개가 이 컴퓨터에 없습니다`, `${absent.length} model programs are not on this computer`)}.</button>`}
        ${WAITS.map((wait) => {
          const those = waiting.filter((entry) => entry.wait === wait)
          const [first] = those
          return first && html`<button key=${wait} type="button" className="mdl-link" disabled=${!mayChange} onClick=${() => openConnect(first.service, first.account)}>${waitingWords(stored, wait, those)}</button>`
        })}
        ${misfits > 0 && html`<button type="button" className="mdl-link" onClick=${showMisfit}>${say(
          `모델 ${misfits}개는 설정이 맞지 않습니다.${mayChange ? ' 바꾸세요.' : ''}`,
          `The settings of ${counted(misfits, 'model')} do not fit.${mayChange ? ` Change ${misfits === 1 ? 'it' : 'them'}.` : ''}`,
        )}</button>`}
        ${firstAstray && strayWords && html`<a className="mdl-link" href=${`#${patchbayPath(firstAstray.id)}`}>${say(
          `${strayWords.ko}에 적힌 순서가 없습니다. 다른 순서를 고르세요.`,
          `The order written in ${strayWords.en} is gone. Choose another one.`,
        )}</a>`}
      </span>`}
    </p>
  `
}
