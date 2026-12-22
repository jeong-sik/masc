/** One account of a service: its place, whether it can answer, what is left of it, and what can be done with it. */

import { useState, type DragEvent, type KeyboardEvent } from 'react'
import { PopoverMenu, type PopoverMenuItem } from '../../components/primitives/popover-menu'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import { settingsSectionPath } from '../../routes/paths'
import { ShellIcon } from '../../shell/icons'
import { canOrder, setAccount, setAside } from './account-edits'
import { dragged, dragProps, isPastMiddle, landing, letGo } from './dragging'
import { hasNote } from './entries'
import { EntryNote } from './entry-note'
import { InlineField, readCount, type Reading } from './inline-field'
import type { ModelAccount, ModelService } from './model-types'
import { modelsLine } from './models-read'
import { useModels } from './models-view'
import { accountWords, askedOf, toneOf } from './standing-words'
import { UsageLines } from './usage-lines'
import { agoWords, say } from './words'

/** Where an account stands among those every step calls. */
export interface AccountPlace {
  readonly index: number
  /** Their names, in the order they are called in. */
  readonly names: readonly string[]
  readonly onMove: (from: number, to: number) => void
}

export interface AccountRowProps {
  readonly service: ModelService
  readonly account: ModelAccount
  /** `null` for an account that answers only a step that names it. */
  readonly place: AccountPlace | null
}

function readName(text: string): Reading<string> {
  const name = text.trim()
  return name === '' ? { ok: false, says: null } : { ok: true, value: name }
}

function menuItems(props: AccountRowProps, onWrite: (field: 'name' | 'count') => void): readonly PopoverMenuItem[] {
  const { service, account, place } = props
  const canMove = place !== null && place.names.length > 1 && canOrder(service)
  return [
    ...(canMove ? [
      { id: 'earlier', label: say('앞으로', 'Earlier'), disabled: place.index === 0, onSelect: () => place.onMove(place.index, place.index - 1) },
      { id: 'later', label: say('뒤로', 'Later'), disabled: place.index === place.names.length - 1, onSelect: () => place.onMove(place.index, place.index + 1) },
    ] : []),
    ...(service.undecided || !canOrder(service) ? [] : [{
      id: 'aside',
      label: place === null ? say(`${service.label} 순서에 넣기`, `Put in the ${service.label} order`) : say('이름을 적은 순서에서만 쓰기', 'Use only where it is named'),
      onSelect: () => { void modelsLine.add(setAside(service, account, place !== null)) },
    }]),
    { id: 'name', label: say('이름 바꾸기', 'Rename'), separatorBefore: true, onSelect: () => onWrite('name') },
    { id: 'count', label: say('한 번에 부르는 수', 'Calls at once'), shortcut: String(account.maxConcurrent ?? ''), onSelect: () => onWrite('count') },
    {
      id: 'enabled',
      label: account.enabled ? say('끄기', 'Turn off') : say('켜기', 'Turn on'),
      separatorBefore: true,
      onSelect: () => { void modelsLine.add(setAccount(account, { kind: 'enabled', enabled: !account.enabled })) },
    },
  ]
}

/** Accounts of the same login share one allowance. It is said once, at the later of them. */
function sharedWith(service: ModelService, account: ModelAccount): readonly string[] {
  const rank = (name: string) => service.accounts.findIndex((entry) => entry.name === name)
  return account.sameLoginAs.flatMap((name) => {
    const other = service.accounts[rank(name)]
    return other && rank(name) < rank(account.name) ? [other.label] : []
  })
}

/** How long ago an account that waits for a person was refused, which tells whether that was before or after the person helped. */
function RefusedAt({ at }: { readonly at: number }) {
  useNowSecondsTicker()
  const ago = agoWords(at, nowSecondsSignal.value)
  return html`<span className="mdl-account-when">${ago ? say(`${ago.ko}에 거절`, `Refused ${ago.en}`) : say('방금 거절', 'Refused just now')}</span>`
}

export function AccountRow(props: AccountRowProps) {
  const { service, account, place } = props
  const { stored, entries, now, editable, onNavigate } = useModels()
  const [writes, setWrites] = useState<'name' | 'count' | null>(null)
  const [drop, setDrop] = useState<'before' | 'after' | null>(null)
  const held = dragged.value
  const isOurs = held?.kind === 'account' && held.service === service.name
  const isHeld = isOurs && held.name === account.name
  const isNumbered = place !== null && place.names.length > 1
  const from = isOurs && !isHeld && place ? place.names.indexOf(held.name) : -1
  const canMove = editable && isNumbered && canOrder(service)
  const takes = canMove && from !== -1
  const tone = toneOf(account.enabled, account.standing)
  const state = resolveCopy(accountWords(stored, service, account, now))
  const shared = sharedWith(service, account)
  const notes = entries.filter((entry) => hasNote(entry) && entry.edit.target.kind === 'account' && entry.edit.target.account === account.name)
  const close = () => setWrites(null)
  const moving = canMove && {
    ...dragProps({ kind: 'account', service: service.name, name: account.name }, account.label),
    onKeyDown: (event: KeyboardEvent) => {
      const by = event.key === 'ArrowUp' ? -1 : event.key === 'ArrowDown' ? 1 : 0
      if (by === 0 || !event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
      event.preventDefault()
      const to = place.index + by
      if (to >= 0 && to < place.names.length) place.onMove(place.index, to)
    },
    onDragOver: (event: DragEvent<HTMLElement>) => {
      if (!takes) return
      event.preventDefault()
      event.dataTransfer.dropEffect = 'move'
      setDrop(isPastMiddle(event, 'down') ? 'after' : 'before')
    },
    onDragLeave: () => setDrop(null),
    onDrop: (event: DragEvent<HTMLElement>) => {
      setDrop(null)
      if (!takes) return
      event.preventDefault()
      letGo()
      const to = landing(from, place.index, isPastMiddle(event, 'down'))
      if (to !== from) place.onMove(from, to)
    },
  }
  return html`
    <li
      className=${isNumbered ? 'mdl-account mdl-account--numbered' : 'mdl-account'} data-testid="models-account" data-account=${account.name}
      data-held=${isHeld ? 'true' : undefined} data-drop=${takes && drop ? drop : undefined} data-off=${account.enabled ? undefined : 'true'}
      ...${moving}
    >
      <div className="mdl-account-line">
        ${isNumbered && html`<span className="mdl-account-no tnum">${place.index + 1}</span>`}
        <span className="mdl-dot" data-tone=${tone} aria-hidden="true" />
        <span className="mdl-account-name" title=${account.login ?? undefined}>${account.label}</span>
        <span className=${account.enabled && account.standing?.state === 'VERIFIED' ? 'sr-only' : 'mdl-account-state'}>
          ${tone === 'bad' && typeof account.accountFactNotedAt === 'number' && html`<${RefusedAt} at=${account.accountFactNotedAt} />${' '}`}
          ${askedOf(service.kind, account)
            ? html`<button type="button" className="mdl-link" onClick=${() => onNavigate(settingsSectionPath('providers'))}>${state}</button>`
            : state}
        </span>
        ${editable && html`
          <${PopoverMenu}
            align="right" fitViewport=${true} items=${menuItems(props, setWrites)}
            ariaLabel=${say(`${service.label} 「${account.label}」 계정 고치기`, `Change the ${service.label} account “${account.label}”`)}
            triggerLabel="" triggerIcon=${html`<${ShellIcon} name="more" size=${15} />`} triggerClassName="mdl-close"
          />
        `}
      </div>
      ${writes === 'name' && html`
        <${InlineField}
          label=${say('계정 이름', 'Name of the account')} first=${account.label} read=${readName} onClose=${close}
          onSave=${(label: string) => { void modelsLine.add(setAccount(account, { kind: 'label', label })) }}
        />
      `}
      ${writes === 'count' && html`
        <${InlineField}
          label=${say('한 번에 부르는 수', 'Calls at once')} head=${say('한 번에', 'At once')} isShort=${true}
          first=${String(account.maxConcurrent ?? '')} read=${readCount} onClose=${close}
          note=${service.kind === 'CLIENT'
            ? say('내부 작업이 이 계정으로 한 번에 부르는 수입니다. Keeper의 답은 세지 않습니다.', 'How many calls internal jobs make on it at once. The answers of your Keepers are not counted.')
            : say('이 계정으로 한 번에 보내는 요청 수입니다.', 'How many requests go out on it at once.')}
          onSave=${(max: number) => { void modelsLine.add(setAccount(account, { kind: 'max_concurrent', max })) }}
        />
      `}
      ${account.enabled && html`<${UsageLines} usage=${account.usage} />`}
      ${shared.length > 0 && html`<p className="mdl-hint">${say(
        `「${shared.join('」, 「')}」 계정과 같은 로그인이라 한도를 나눠 씁니다.`,
        `Same login as “${shared.join('”, “')}”, so they share one allowance.`,
      )}</p>`}
      ${notes.map((entry) => html`<${EntryNote} key=${entry.id} entry=${entry} />`)}
    </li>
  `
}
