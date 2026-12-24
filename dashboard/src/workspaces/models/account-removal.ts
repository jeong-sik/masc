/** Asks once before an account is taken away, and says which steps go with it. */

import { useState, type MouseEvent } from 'react'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { disconnectAccount } from './account-edits'
import { callersIn } from './connect/connect-plan'
import { useOpener } from './inline-field'
import { keyOf, LostSteps } from './lost-steps'
import type { Caller, ModelAccount, ModelService, ModelSettings } from './model-types'
import { useModels } from './models-view'
import { emptied, namedBy, placesOnlyOf, type Lost } from './only-steps'
import { callerSpot, type ModelPlace } from './parts'
import type { NotSaved } from './save-line'
import { FormNote } from './save-note'
import { SaveButton, useSaving } from './saving'
import { credentialOf } from './standing-words'
import { useWhatStays } from './what-stays'
import { callerWords, listWords, say } from './words'

function namedIn(why: NotSaved | undefined): Lost | null {
  if (why?.kind !== 'refused' || !why.sent) return null
  const places = namedBy(why.refusals, why.sent)
  return places && { on: why.sent.revision, places }
}

/** Who calls it. Of those that lose a step with it the steps are told, and here only the others are. */
function calledBy(settings: ModelSettings, account: string, places: readonly ModelPlace[]): string | null {
  const { orders, jobs, seats } = callersIn(settings, account)
  const callers: readonly Caller[] = [
    ...orders.map((name) => ({ kind: 'order', name }) as const),
    ...jobs.map((name) => ({ kind: 'job', name }) as const),
    ...seats.map((seat) => ({ kind: 'seat', seat }) as const),
  ]
  const told = places.map((place) => callerSpot(place.in))
  const names = listWords(callers.filter((caller) => !told.includes(callerSpot(caller))).map((caller) => resolveCopy(callerWords(caller))))
  if (places.length > 0) return names === '' ? null : say(`그 밖에 부르는 곳: ${names}.`, `Also called by ${names}.`)
  if (callers.length > 0) return say(`부르는 곳: ${names}.`, `Called by ${names}.`)
  // The settings do not say which accounts those call.
  return settings.keepers.some(({ outsideOrders }) => outsideOrders)
    ? say('순서를 쓰지 않는 Keeper가 이 계정을 부를 수 있습니다.', 'A Keeper on no order may call this account.')
    : say('부르는 곳이 없습니다.', 'Nothing calls it.')
}

export interface AccountRemovalProps {
  readonly service: ModelService
  readonly account: ModelAccount
  readonly onClose: () => void
}

export function AccountRemoval({ service, account, onClose }: AccountRemovalProps) {
  const { stored } = useModels()
  const saving = useSaving()
  const giveBack = useOpener()
  const stays = useWhatStays(account, credentialOf(service.kind, account.billing))
  const named = namedIn(saving.unsaved?.why)
  // While the answer is on its way, what the person agreed to stays in sight.
  const [agreed, setAgreed] = useState<Lost | null>(null)
  const lost = named ?? (saving.isOut && agreed ? agreed : { on: stored.revision, places: placesOnlyOf(stored, account.name) })
  const { places } = lost
  const bare = emptied(stored, 'order', places)
  const called = bare.length === 0 ? calledBy(stored, account.name, places) : null
  const title = say(`「${account.label}」 계정의 연결을 끊을까요?`, `Disconnect “${account.label}”?`)
  return html`
    <div className="mdl-note" role="group" aria-label=${title} data-testid="models-account-removal" onKeyDown=${preventRepeatedEnter}>
      <div className="mdl-note-text">
        <p>${title}</p>
        <${LostSteps} places=${places} bare=${bare} />
        ${called !== null && html`<p className="mdl-hint">${called}</p>`}
        <p className="mdl-hint">${say('되돌릴 수 없습니다. 다시 쓰려면 새로 연결하세요.', 'This cannot be undone. To use it again, connect it again.')}</p>
      </div>
      <div className="mdl-note-acts">
        ${bare.length === 0 && html`<${SaveButton} key=${keyOf(places)} saving=${saving} isSmall=${true} canSave=${true} label=${say('연결 끊기', 'Disconnect')} onPress=${(event: MouseEvent) => {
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
