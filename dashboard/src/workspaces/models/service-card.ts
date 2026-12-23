/** One service: its accounts in the order they are called in, and those that answer only where they are named. */

import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { AccountRow } from './account-row'
import { accountsInOrder, areRanked, type ModelAccount, type ModelService } from './model-types'
import { useModels } from './models-view'
import { billingWords, say } from './words'

export function ServiceCard({ service }: { readonly service: ModelService }) {
  const { stored } = useModels()
  // Accounts nobody has put in order are shown as they come.
  const inOrder = service.undecided ? service.accounts.filter((account) => account.enabled) : accountsInOrder(service)
  const isRanked = areRanked(service)
  const aside = service.accounts.filter((account) => !inOrder.includes(account))
  const billings = [...new Set(service.accounts.map((account) => account.billing))].map((billing) => resolveCopy(billingWords(billing)))
  const row = (account: ModelAccount, number: number | null) => html`<${AccountRow} key=${account.name} service=${service} account=${account} number=${number} />`
  return html`
    <article className="mdl-card" data-testid="models-service">
      <header className="mdl-card-head">
        <h3>${service.label}</h3>
        <span className="mdl-hint">${billings.join(' · ')}</span>
      </header>
      ${service.undecided && stored.orders.length > 0 && html`
        <div className="mdl-note">
          <p className="mdl-note-text">${say('어느 계정부터 부를지 아직 정하지 않았습니다.', 'Nobody has said which account comes first.')}</p>
        </div>
      `}
      ${inOrder.length > 0 && html`<${isRanked ? 'ol' : 'ul'} className="mdl-accounts">${inOrder.map((account, index) => row(account, isRanked ? index + 1 : null))}<//>`}
      ${isRanked && service.start === 'BY_KEEPER' && html`<p className="mdl-hint">${say('Keeper마다 다른 계정에서 시작합니다.', 'Each Keeper starts at a different account.')}</p>`}
      ${aside.length > 0 && html`
        <div className="mdl-aside">
          <h4>${service.undecided ? say('꺼 둔 계정', 'Turned off') : say('이름을 적은 순서에서만 씁니다', 'Used only where it is named')}</h4>
          <ul className="mdl-accounts">${aside.map((account) => row(account, null))}</ul>
        </div>
      `}
    </article>
  `
}
