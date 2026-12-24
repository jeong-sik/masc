/** The accounts, one card for each service. The services nobody uses are folded away. */

import { useState } from 'react'
import { html } from '../../lib/html'
import { areRanked, type ModelAccount, type ModelService, type ModelSettings } from './model-types'
import { useModels } from './models-view'
import { useNoteSpot } from './save-note'
import { ServiceCard } from './service-card'
import { isUncalled } from './standing-words'
import { counted, say } from './words'

const isUnused = (settings: ModelSettings, account: ModelAccount): boolean => !account.enabled || isUncalled(settings, account)

export function Accounts() {
  const { shown } = useModels()
  const noteSpot = useNoteSpot()
  const [all, setAll] = useState(false)
  // Nothing goes away under the hands of a person: an account that was connected or let go here stays in sight.
  const [unusedAtFirst] = useState(() => new Set(
    shown.services.flatMap(({ accounts }) => accounts).filter((account) => isUnused(shown, account)).map(({ name }) => name),
  ))
  // A service that has to say that a change was not saved stays in sight.
  const speaks = ({ name, accounts }: ModelService) =>
    noteSpot === `service ${name}` || accounts.some((account) => noteSpot === `account ${account.name}`)
  const ranked = shown.services.filter(areRanked)
  const unused = shown.services.filter((service) =>
    service.accounts.every((account) => isUnused(shown, account) && unusedAtFirst.has(account.name)) && !speaks(service))
  // Before the first order nothing is called yet, and all of them are what there is to see.
  const folded = unused.length < shown.services.length ? unused : []
  return html`
    <section className="mdl-services" aria-labelledby="mdl-accounts-title">
      <header className="mdl-section-head">
        <h2 id="mdl-accounts-title">${say('함께 쓰는 모델 계정', 'Shared model accounts')}</h2>
        ${ranked.length > 0 && html`<p className="mdl-hint">${ranked.some(({ start }) => start === 'BY_KEEPER')
          ? say('한 계정이 안 되면 다음 계정을 씁니다.', 'When one cannot answer, the next one is used.')
          : say('위에 있는 계정부터 쓰고, 안 되면 다음 계정을 씁니다.', 'The one on top is used first. When it cannot answer, the next one is.')}</p>`}
      </header>
      <div className="mdl-service-list">
        ${shown.services.filter((service) => !folded.includes(service)).map((service) => html`<${ServiceCard} key=${service.name} service=${service} />`)}
        ${all && folded.map((service) => html`<${ServiceCard} key=${service.name} service=${service} />`)}
      </div>
      ${folded.length > 0 && html`
        <button type="button" className="mdl-fold" aria-expanded=${all ? 'true' : 'false'} onClick=${() => setAll(!all)}>
          ${all ? say('쓰지 않는 서비스 접기', 'Hide the services nothing uses') : say(`쓰지 않는 서비스 ${folded.length}개 보기`, `Show ${counted(folded.length, 'service')} nothing uses`)}
        </button>
      `}
    </section>
  `
}
