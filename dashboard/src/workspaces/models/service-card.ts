/** One service: its accounts in the order they are called in, and those that answer only where they are named. */

import { useLayoutEffect, useRef } from 'react'
import { SegmentedControl } from '../../components/primitives/segmented-control'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { canOrder, moveAccount, setStart, settleAccounts } from './account-edits'
import { AccountRow } from './account-row'
import { pointed } from './dragging'
import { EntryNote } from './entry-note'
import { accountsInOrder, type ModelAccount, type ModelService } from './model-types'
import { modelsLine } from './models-read'
import { restingOn, useModels } from './models-view'
import { billingWords, say } from './words'

function StartChoice({ service }: { readonly service: ModelService }) {
  const { editable } = useModels()
  const label = say(`${service.label} 계정을 부르는 차례`, `Where ${service.label} starts`)
  const first = say('1번 계정부터', 'From account 1')
  const byKeeper = say('Keeper마다 나눠서', 'Spread over Keepers')
  if (service.start !== 'FIRST' && service.start !== 'BY_KEEPER') return null
  if (!editable) return html`<p className="mdl-hint">${service.start === 'FIRST' ? first : byKeeper}</p>`
  return html`
    <${SegmentedControl}
      className="mdl-seg" ariaLabel=${label} value=${service.start}
      options=${[
        { value: 'FIRST', label: first, title: say('1번 계정이 쉬면 2번으로 넘어갑니다.', 'When account 1 rests, account 2 is called.') },
        { value: 'BY_KEEPER', label: byKeeper, title: say('Keeper마다 다른 계정에서 시작합니다.', 'Each Keeper starts at a different account.') },
      ]}
      onChange=${(start: 'FIRST' | 'BY_KEEPER') => { void modelsLine.add(setStart(service, start)) }}
    />
  `
}

export function ServiceCard({ service }: { readonly service: ModelService }) {
  const { entries, editable } = useModels()
  // Accounts nobody has put in order are shown as they come; the first move puts them in order.
  const inOrder = service.undecided ? service.accounts.filter((account) => account.enabled) : accountsInOrder(service)
  const aside = service.accounts.filter((account) => !inOrder.includes(account))
  const billings = [...new Set(service.accounts.map((account) => account.billing))].map((billing) => resolveCopy(billingWords(billing)))
  const notes = restingOn(entries, { kind: 'service', service: service.name })

  // A browser takes the focus off a row it puts elsewhere in the list.
  const list = useRef<HTMLOListElement>(null)
  const focusNext = useRef<string | null>(null)
  useLayoutEffect(() => {
    if (focusNext.current === null) return
    const row = list.current?.querySelector(`[data-account="${CSS.escape(focusNext.current)}"]`)
    focusNext.current = null
    row?.querySelector('button')?.focus({ preventScroll: true })
  })
  const move = (from: number, to: number) => {
    const account = inOrder[from]
    if (!account) return
    if (list.current?.contains(document.activeElement)) focusNext.current = account.name
    void modelsLine.add(moveAccount(service, account, to))
  }
  const row = (account: ModelAccount, index: number | null) => html`
    <${AccountRow}
      key=${account.name} service=${service} account=${account}
      place=${index === null ? null : { index, names: inOrder.map((entry) => entry.name), onMove: move }}
    />
  `
  return html`
    <article className="mdl-card" data-testid="models-service" data-lit=${pointed.value === service.name ? 'true' : undefined}>
      <header className="mdl-card-head">
        <h3>${service.label}</h3>
        <span className="mdl-hint">${billings.join(' · ')}</span>
      </header>
      ${service.undecided && html`
        <div className="mdl-note">
          <p className="mdl-note-text">${say('어느 계정부터 부를지 아직 정하지 않았습니다.', 'Nobody has said which account comes first.')}</p>
          ${editable && canOrder(service) && html`<div className="mdl-note-acts">
            <button type="button" className="btn-primary btn-sm" onClick=${() => { void modelsLine.add(settleAccounts(service)) }}>${say('이 순서로 쓰기', 'Use this order')}</button>
          </div>`}
        </div>
      `}
      ${inOrder.length > 0 && html`<ol ref=${list} className="mdl-accounts">${inOrder.map((account, index) => row(account, index))}</ol>`}
      ${inOrder.length > 1 && !service.undecided && html`<${StartChoice} service=${service} />`}
      ${aside.length > 0 && html`
        <div className="mdl-aside">
          <h4>${service.undecided ? say('꺼 둔 계정', 'Turned off') : say('이름을 적은 순서에서만 씁니다', 'Used only where it is named')}</h4>
          <ul className="mdl-accounts">${aside.map((account) => row(account, null))}</ul>
        </div>
      `}
      ${notes.map((entry) => html`<${EntryNote} key=${entry.id} entry=${entry} />`)}
    </article>
  `
}
