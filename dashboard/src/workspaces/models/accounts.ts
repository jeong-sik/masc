/** The accounts, one card for each service. */

import { useState } from 'react'
import { html } from '../../lib/html'
import { hasNote } from './entries'
import type { ModelService } from './model-types'
import { useModels } from './models-view'
import { ServiceCard } from './service-card'
import { counted, say } from './words'

const isOff = (service: ModelService): boolean => service.accounts.every((account) => !account.enabled)

export function Accounts() {
  const { shown, entries } = useModels()
  const [all, setAll] = useState(false)
  // A service that has to say what became of a change stays in sight.
  const speaks = ({ name, accounts }: ModelService) => entries.some((entry) => {
    const { target } = entry.edit
    return hasNote(entry) && (target.kind === 'service'
      ? target.service === name
      : target.kind === 'account' && accounts.some((account) => account.name === target.account))
  })
  const off = shown.services.filter((service) => isOff(service) && !speaks(service))
  return html`
    <section className="mdl-services" aria-labelledby="mdl-accounts-title">
      <header className="mdl-section-head">
        <h2 id="mdl-accounts-title">${say('계정', 'Accounts')}</h2>
        <p className="mdl-hint">${say('위에 있는 계정부터 씁니다.', 'The one on top is used first.')}</p>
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
