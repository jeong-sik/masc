/** The accounts, one card for each service. */

import { useState } from 'react'
import { html } from '../../lib/html'
import { areRanked, type ModelService } from './model-types'
import { useModels } from './models-view'
import { useNoteSpot } from './save-note'
import { ServiceCard } from './service-card'
import { counted, say } from './words'

const isOff = (service: ModelService): boolean => service.accounts.every((account) => !account.enabled)

export function Accounts() {
  const { shown } = useModels()
  const noteSpot = useNoteSpot()
  const [all, setAll] = useState(false)
  // A service that has to say that a change was not saved stays in sight.
  const speaks = ({ name, accounts }: ModelService) =>
    noteSpot === `service ${name}` || accounts.some((account) => noteSpot === `account ${account.name}`)
  const ranked = shown.services.filter(areRanked)
  const off = shown.services.filter((service) => isOff(service) && !speaks(service))
  return html`
    <section className="mdl-services" aria-labelledby="mdl-accounts-title">
      <header className="mdl-section-head">
        <h2 id="mdl-accounts-title">${say('함께 쓰는 모델 계정', 'Shared model accounts')}</h2>
        ${ranked.length > 0 && html`<p className="mdl-hint">${ranked.some(({ start }) => start === 'BY_KEEPER')
          ? say('한 계정이 안 되면 다음 계정을 씁니다.', 'When one cannot answer, the next one is used.')
          : say('위에 있는 계정부터 쓰고, 안 되면 다음 계정을 씁니다.', 'The one on top is used first. When it cannot answer, the next one is.')}</p>`}
      </header>
      <div className="mdl-service-list">
        ${shown.services.filter((service) => !off.includes(service)).map((service) => html`<${ServiceCard} key=${service.name} service=${service} />`)}
        ${all && off.map((service) => html`<${ServiceCard} key=${service.name} service=${service} />`)}
      </div>
      ${off.length > 0 && html`
        <button type="button" className="mdl-fold" aria-expanded=${all ? 'true' : 'false'} onClick=${() => setAll(!all)}>
          ${all ? say('꺼 둔 서비스 접기', 'Hide the services turned off') : say(`꺼 둔 서비스 ${off.length}개 보기`, `Show ${counted(off.length, 'service')} turned off`)}
        </button>
      `}
    </section>
  `
}
