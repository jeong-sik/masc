/** One service: its accounts in the order they are called in, and those that answer only where they are named. */

import { SegmentedControl } from '../../components/primitives/segmented-control'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { accountsAsShown, canOrder, moveAccount, setStart, settleAccounts } from './account-edits'
import { AccountRow } from './account-row'
import { pointed } from './dragging'
import { areRanked, type ModelAccount, type ModelService } from './model-types'
import { useModels } from './models-view'
import { CardNote, useNoteSpot } from './save-note'
import { isAccountFound, sought } from './sought'
import { billingWords, say } from './words'

function StartChoice({ service }: { readonly service: ModelService }) {
  const { mayChange, isBlocked, change } = useModels()
  const label = say(`${service.label} 계정을 호출하는 차례`, `Where ${service.label} starts`)
  const first = say('1번 계정부터', 'From account 1')
  const byKeeper = say('Keeper별 분산 배정', 'Distribute across Keepers')
  const eachItsOwn = say('Keeper를 이 계정들에 나눠 둡니다.', 'Keepers are spread over these accounts.')
  if (service.start !== 'FIRST' && service.start !== 'BY_KEEPER') return null
  if (!mayChange) return service.start === 'BY_KEEPER' && html`<p className="mdl-hint">${eachItsOwn}</p>`
  return html`
    <${SegmentedControl}
      className="mdl-seg" ariaLabel=${label} value=${service.start}
      options=${[
        { value: 'FIRST', label: first, disabled: isBlocked, title: say('1번 계정이 쉬면 2번으로 넘어갑니다.', 'When account 1 rests, account 2 is called.') },
        { value: 'BY_KEEPER', label: byKeeper, disabled: isBlocked, title: eachItsOwn },
      ]}
      onChange=${(start: 'FIRST' | 'BY_KEEPER') => change(setStart(service, start))}
    />
  `
}

/**
 * No order can call a service that has several accounts in no order of their own. Before the first order nothing calls
 * it yet, so it is not said to lack one: it is asked for, since an order that names the service is refused without it.
 */
function Undecided({ service }: { readonly service: ModelService }) {
  const { stored, mayChange, canChange, change } = useModels()
  const canSettle = mayChange && canOrder(service)
  const isCalled = stored.orders.length > 0
  if (!isCalled && !canSettle) return null
  return html`
    <div className="mdl-note">
      <p className="mdl-note-text">${isCalled
        ? say('어느 계정부터 호출할지 아직 정하지 않았습니다.', 'Nobody has said which account comes first.')
        : say('순서에 넣으려면 어느 계정부터 호출할지 정하세요.', 'To use it in an order, say which account comes first.')}</p>
      ${canSettle && html`<div className="mdl-note-acts">
        <button type="button" className="btn-primary btn-sm" aria-disabled=${!canChange} onClick=${() => change(settleAccounts(service))}>${say('이 순서로 사용', 'Use this order')}</button>
      </div>`}
    </div>
  `
}

export function ServiceCard({ service, isHidden, linked }: {
  readonly service: ModelService
  readonly isHidden: boolean
  /** The account a link on another screen led to. */
  readonly linked?: string | undefined
}) {
  const { shown, change } = useModels()
  const noteSpot = useNoteSpot()
  const looks = sought.value
  const isUnfound = ({ name }: ModelAccount) => looks !== null && name !== linked && noteSpot !== `account ${name}` && !isAccountFound(looks, shown, name)
  const inOrder = accountsAsShown(service)
  const aside = service.accounts.filter((account) => !inOrder.includes(account))
  const billings = [...new Set(service.accounts.map((account) => account.billing))].map((billing) => resolveCopy(billingWords(billing)))
  const move = (from: number, to: number) => {
    const account = inOrder[from]
    if (account) change(moveAccount(service, account, to))
  }
  const row = (account: ModelAccount, index: number | null) => html`
    <${AccountRow}
      key=${account.name} service=${service} account=${account} isHidden=${isUnfound(account)} isLinked=${account.name === linked}
      place=${index === null ? null : { index, names: inOrder.map((entry) => entry.name), onMove: move }}
    />
  `
  return html`
    <article className="mdl-card" hidden=${isHidden} data-testid="models-service" data-lit=${pointed.value === service.name ? 'true' : undefined}>
      <header className="mdl-card-head">
        <h3>${service.label}</h3>
        <span className="mdl-hint">${billings.join(' · ')}</span>
      </header>
      ${service.undecided && html`<${Undecided} service=${service} />`}
      ${inOrder.length > 0 && html`<ol className="mdl-accounts" hidden=${inOrder.every(isUnfound)}>${inOrder.map((account, index) => row(account, index))}</ol>`}
      ${areRanked(service) && html`<${StartChoice} service=${service} />`}
      ${aside.length > 0 && html`
        <div className="mdl-aside" hidden=${aside.every(isUnfound)}>
          <h4>${service.undecided ? say('꺼 둔 계정', 'Turned off') : say('계정 순서에서 제외한 계정', 'Out of the account order')}</h4>
          <ul className="mdl-accounts">${aside.map((account) => row(account, null))}</ul>
        </div>
      `}
      <${CardNote} spot=${`service ${service.name}`} />
    </article>
  `
}
