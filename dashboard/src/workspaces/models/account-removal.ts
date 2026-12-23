/** Asks before an account is taken away, and again when steps that only it answers would go with it. */

import { useState, type MouseEvent } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { disconnectAccount } from './account-edits'
import { callersIn } from './connect/connect-plan'
import { useOpener } from './inline-field'
import { ownSteps, seatName, type Caller, type ModelAccount, type ModelSettings, type ModelStep } from './model-types'
import { useModels } from './models-view'
import type { Refusal, RefusedPlace } from './refusals'
import type { NotSaved } from './save-line'
import { FormNote } from './save-note'
import { SaveButton, useSaving } from './saving'
import { callerWords, chainWords, listWords, modelWords, say, seatWords } from './words'

/** What the server says would be lost with the account. */
interface Lost {
  /** The revision of the settings it was read off. */
  readonly on: string
  readonly steps: readonly { readonly place: RefusedPlace; readonly step: ModelStep | undefined }[]
  /** The orders that would be left without a step. No order can be. */
  readonly emptied: readonly string[]
  /** An internal job would be left without a step of its own. */
  readonly emptiesJob: boolean
}

const isNobody = (refusal: Refusal): refusal is Extract<Refusal, { readonly code: 'nobody_answers' }> => refusal.code === 'nobody_answers'

function stepOf({ orders, jobs, media }: ModelSettings, place: RefusedPlace): ModelStep | undefined {
  switch (place.kind) {
    case 'order':
      return orders.find(({ name }) => name === place.name)?.steps[place.step ?? -1]
    case 'job':
      return jobs.filter(({ name }) => name === place.name).flatMap(ownSteps)[place.step ?? -1]
    case 'seat':
      return media.find(({ seat }) => seatName(seat) === place.seat)?.step ?? undefined
  }
}

/** `null` when it was turned down for anything that agreeing to lose the steps does not settle. */
function lostWith(why: NotSaved | undefined): Lost | null {
  if (why?.kind !== 'refused' || !why.sent || !why.refusals.every(isNobody)) return null
  const { sent } = why
  const places = why.refusals.filter(isNobody).map(({ place }) => place)
  // No step to name: the ones a job keeps cannot be called either. Taking more out does not help, so the refusal says which job.
  if (places.some((place) => place.kind === 'job' && place.step === null)) return null
  const steps = places.filter((place) => place.kind === 'seat' || place.step !== null)
  return {
    on: sent.revision,
    steps: steps.map((place) => ({ place, step: stepOf(sent, place) })),
    emptied: places.flatMap((place) => (place.kind === 'order' && place.step === null ? [place.name] : [])),
    emptiesJob: sent.jobs.some((job) => {
      const own = ownSteps(job).length
      return own > 0 && steps.filter((place) => place.kind === 'job' && place.name === job.name).length === own
    }),
  }
}

function placeWords(place: RefusedPlace): string {
  if (place.kind === 'seat') return resolveCopy(seatWords(place.seat).name)
  const chain = resolveCopy(chainWords(place))
  return place.step === null ? chain : `${chain} ${say(`${place.step + 1}번`, `number ${place.step + 1}`)}`
}

function LostSteps({ lost: { steps, emptied, emptiesJob } }: { readonly lost: Lost }) {
  return html`
    <div className="mdl-note-more" role="alert" data-testid="models-account-lost">
      ${emptied.length > 0
        ? emptied.map((order) => html`<p key=${order}>${say(
            `「${order}」 순서에 부를 모델이 하나도 안 남습니다. 다른 모델을 먼저 넣으세요.`,
            `This would leave “${order}” without a model that can be called. Add another one first.`,
          )}</p>`)
        : html`
          <p>${say(
            `이 계정만 부르는 칸도 같이 뺍니다. 모두 ${steps.length}개입니다.`,
            `The steps only it answers go with it: ${steps.length} in all.`,
          )}</p>
          <ul className="mdl-places">
            ${steps.map(({ place, step }) => html`
              <li key=${JSON.stringify(place)}><span>${placeWords(place)}</span>${step && html`<span className="mdl-step-manner">${resolveCopy(modelWords(step))}</span>`}</li>
            `)}
          </ul>
          ${emptiesJob && html`<p>${say('칸이 다 없어진 작업은 기본 순서를 따릅니다.', 'A job without steps goes by the default order.')}</p>`}
          ${steps.some(({ place }) => place.kind === 'seat') && html`<p>${say('비게 된 그림 자리는 MASC가 고릅니다.', 'MASC picks a model for an empty image seat.')}</p>`}
        `}
    </div>
  `
}

function calledBy(settings: ModelSettings, account: string): string {
  const { orders, jobs, seats } = callersIn(settings, account)
  const callers: readonly Caller[] = [
    ...orders.map((name) => ({ kind: 'order', name }) as const),
    ...jobs.map((name) => ({ kind: 'job', name }) as const),
    ...seats.map((seat) => ({ kind: 'seat', seat }) as const),
  ]
  const names = listWords(callers.map((caller) => resolveCopy(callerWords(caller))))
  if (callers.length > 0) return say(`부르는 곳: ${names}.`, `Called by ${names}.`)
  // The settings do not say which accounts those call.
  return settings.keepers.some(({ outsideOrders }) => outsideOrders)
    ? say('순서를 쓰지 않는 Keeper가 이 계정을 부를 수 있습니다.', 'A Keeper on no order may call this account.')
    : say('부르는 곳이 없습니다.', 'Nothing calls it.')
}

export function AccountRemoval({ account, onClose }: { readonly account: ModelAccount; readonly onClose: () => void }) {
  const { stored } = useModels()
  const saving = useSaving()
  const giveBack = useOpener()
  const told = lostWith(saving.unsaved?.why)
  // While the second answer is on its way, what the person agreed to stays in sight.
  const [agreed, setAgreed] = useState<Lost | null>(null)
  const lost = told ?? (saving.isOut ? agreed : null)
  const title = say(`「${account.label}」 계정의 연결을 끊을까요?`, `Disconnect “${account.label}”?`)
  const send = (agrees: Lost | null) => {
    setAgreed(agrees)
    saving.save(disconnectAccount(account, agrees?.on ?? null), onClose)
  }
  return html`
    <div className="mdl-note" role="group" aria-label=${title} data-testid="models-account-removal">
      <div className="mdl-note-text">
        <p>${title}</p>
        ${lost ? html`<${LostSteps} lost=${lost} />` : html`<p className="mdl-hint">${calledBy(stored, account.name)}</p>`}
        <p className="mdl-hint">${say('되돌릴 수 없습니다. 다시 쓰려면 새로 연결하세요.', 'This cannot be undone. To use it again, connect it again.')}</p>
      </div>
      <div className="mdl-note-acts">
        ${lost
          ? lost.emptied.length === 0 && html`<${SaveButton} key="with" saving=${saving} isSmall=${true} canSave=${true} label=${say('칸도 같이 빼기', 'Take the steps out too')} onPress=${(event: MouseEvent) => {
              // It stands where the first button was. The second press of two is not an answer to what the person has not read.
              if (event.detail <= 1) send(lost)
            }} />`
          : html`<${SaveButton} key="alone" saving=${saving} isSmall=${true} canSave=${true} label=${say('연결 끊기', 'Disconnect')} onPress=${() => send(null)} />`}
        <button type="button" className="btn-ghost btn-sm" autoFocus data-focus-home onClick=${() => {
          onClose()
          giveBack()
        }}>${say('그대로 두기', 'Keep it')}</button>
      </div>
    </div>
    ${!lost && html`<${FormNote} saving=${saving} />`}
  `
}
