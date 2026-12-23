/** Asks once before an account is taken away, and says which steps go with it. */

import { useState, type MouseEvent } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { disconnectAccount, type Lost } from './account-edits'
import { callersIn } from './connect/connect-plan'
import { useOpener } from './inline-field'
import { ownSteps, type Caller, type ModelAccount, type ModelSettings, type ModelStep } from './model-types'
import { useModels } from './models-view'
import { placesOnlyOf } from './only-steps'
import { everyPlace, type ModelPlace, type PlaceIn } from './parts'
import type { RefusedPlace } from './refusals'
import type { NotSaved } from './save-line'
import { FormNote } from './save-note'
import { SaveButton, useSaving } from './saving'
import { useWhatStays } from './what-stays'
import { callerWords, listWords, modelWords, placeWords, say } from './words'

const isAt = (at: PlaceIn, place: RefusedPlace): boolean => (at.kind === 'seat'
  ? place.kind === 'seat' && place.seat === at.seat
  : place.kind === at.kind && place.name === at.name && place.step === at.step)

/**
 * The steps the server names where the screen did not know of them. `null` when it was turned down for anything that
 * agreeing to lose steps does not settle, such as a job whose other steps cannot be called either.
 */
function namedBy(why: NotSaved | undefined): Lost | null {
  if (why?.kind !== 'refused' || !why.sent) return null
  const all = everyPlace(why.sent)
  const places: ModelPlace[] = []
  for (const refusal of why.refusals) {
    if (refusal.code !== 'nobody_answers') return null
    const { place } = refusal
    // An order that would be empty is named besides its steps.
    if (place.kind === 'order' && place.step === null) continue
    const named = all.find(({ in: at }) => isAt(at, place))
    if (!named) return null
    places.push(named)
  }
  return places.length > 0 ? { on: why.sent.revision, places } : null
}

/** The names of the orders, or of the jobs, that would lose every step they have. */
function emptied(kind: 'order' | 'job', lists: readonly { readonly name: string; readonly steps: readonly ModelStep[] }[], { places }: Lost): readonly string[] {
  return lists.flatMap(({ name, steps }) => {
    const lost = places.filter(({ in: at }) => at.kind === kind && at.name === name)
    return lost.length > 0 && lost.length === steps.length ? [name] : []
  })
}

function LostSteps({ lost, bare }: { readonly lost: Lost; readonly bare: readonly string[] }) {
  const { stored } = useModels()
  const [first, ...more] = lost.places
  if (!first) return null
  const [place, model] = [placeWords(first.in), modelWords(first.step)]
  const emptiesJob = emptied('job', stored.jobs.map((job) => ({ name: job.name, steps: ownSteps(job) })), lost).length > 0
  return html`
    <div className="mdl-note-more" role="alert" data-testid="models-account-lost">
      ${bare.length > 0
        ? bare.map((order) => html`<p key=${order}>${say(
            `「${order}」 순서에 부를 모델이 하나도 안 남습니다. 다른 모델을 먼저 넣으세요.`,
            `This would leave “${order}” without a model that can be called. Add another one first.`,
          )}</p>`)
        : html`
          ${more.length === 0
            ? html`<p>${say(
                `${place.ko} ${model.ko}도 같이 빠집니다. 이 계정만 부르는 칸입니다.`,
                `${model.en}, ${place.en}, goes with it. Only this account answers it.`,
              )}</p>`
            : html`
              <p>${say(`이 계정만 부르는 칸 ${lost.places.length}개도 같이 빠집니다.`, `The ${lost.places.length} steps that only this account answers go with it.`)}</p>
              <ul className="mdl-places">
                ${lost.places.map(({ in: at, step }) => html`
                  <li key=${JSON.stringify(at)}><span>${resolveCopy(placeWords(at))}</span><span className="mdl-step-manner">${resolveCopy(modelWords(step))}</span></li>
                `)}
              </ul>
            `}
          ${emptiesJob && html`<p>${say('칸이 다 없어진 작업은 기본 순서를 따릅니다.', 'A job without steps goes by the default order.')}</p>`}
          ${lost.places.some(({ in: at }) => at.kind === 'seat') && html`<p>${say('비게 된 그림 자리는 MASC가 고릅니다.', 'MASC picks a model for an empty image seat.')}</p>`}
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
  const stays = useWhatStays(account)
  const named = namedBy(saving.unsaved?.why)
  // While the answer is on its way, what the person agreed to stays in sight.
  const [agreed, setAgreed] = useState<Lost | null>(null)
  const lost = named ?? (saving.isOut && agreed ? agreed : { on: stored.revision, places: placesOnlyOf(stored, account.name) })
  const bare = emptied('order', stored.orders, lost)
  const title = say(`「${account.label}」 계정의 연결을 끊을까요?`, `Disconnect “${account.label}”?`)
  return html`
    <div className="mdl-note" role="group" aria-label=${title} data-testid="models-account-removal">
      <div className="mdl-note-text">
        <p>${title}</p>
        ${lost.places.length > 0 ? html`<${LostSteps} lost=${lost} bare=${bare} />` : html`<p className="mdl-hint">${calledBy(stored, account.name)}</p>`}
        <p className="mdl-hint">${say('되돌릴 수 없습니다. 다시 쓰려면 새로 연결하세요.', 'This cannot be undone. To use it again, connect it again.')}</p>
      </div>
      <div className="mdl-note-acts">
        ${bare.length === 0 && html`<${SaveButton} saving=${saving} isSmall=${true} canSave=${true} label=${say('연결 끊기', 'Disconnect')} onPress=${(event: MouseEvent) => {
          // The second press of two is no answer to steps that the server has named in between.
          if (event.detail > 1) return
          setAgreed(lost)
          saving.save(disconnectAccount(account, lost, stays), onClose)
        }} />`}
        <button type="button" className="btn-ghost btn-sm" autoFocus data-focus-home onClick=${() => {
          onClose()
          giveBack()
        }}>${say('그대로 두기', 'Keep it')}</button>
      </div>
    </div>
    ${!named && html`<${FormNote} saving=${saving} />`}
  `
}
