/** One account of a service: its place, whether it can answer, what is left of it, and what can be done with it. */

import { useState, type DragEvent, type KeyboardEvent } from 'react'
import { PopoverMenu, type PopoverMenuItem } from '../../components/primitives/popover-menu'
import { html } from '../../lib/html'
import { resolveCopy } from '../../lib/copy'
import { nowSecondsSignal, useNowSecondsTicker } from '../../lib/now-signal'
import { ShellIcon } from '../../shell/icons'
import { canOrder, setAccount, setAside } from './account-edits'
import { AccountRemoval } from './account-removal'
import { Answers } from './answers'
import { costWords, isAsking, useAsking, type Asking } from './asking'
import { ProgramKey } from './connect/connect-parts'
import { openConnect } from './connect/opening'
import { stepToAsk } from './connect/step-to-ask'
import { dragged, dragProps, isPastMiddle, landing, letGo, moveByKeys } from './dragging'
import type { Edit } from './edit'
import { InlineField } from './inline-field'
import { areRanked, type ModelAccount, type ModelService } from './model-types'
import { useModels, type ModelsView } from './models-view'
import { readCount, type Reading } from './readings'
import { CardNote } from './save-note'
import { accountWords, askedOf, hasNoProgram, toneOf } from './standing-words'
import { UsageLines } from './usage-lines'
import { wayInWords } from './way-in'
import { accountName, agoWords, say } from './words'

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
  /** Whether a link on another screen led to it. */
  readonly isHidden: boolean
  readonly isLinked?: boolean
}

function readName(text: string): Reading<string> {
  const name = text.trim()
  return name === '' ? { ok: false, says: null } : { ok: true, value: name }
}

/** What is open under the line of an account. */
type Open = 'name' | 'count' | 'removal'

/** Asks the account whether it answers. One that is off is not called, so there is nothing to see. */
function askItem({ account }: AccountRowProps, { stored }: ModelsView, asking: Asking): readonly PopoverMenuItem[] {
  if (!account.enabled) return []
  const step = stepToAsk(stored, account.name, null)
  return [{
    id: 'ask', label: say('연결 테스트', 'Test'),
    description: step ? costWords(1, [account.billing]) : say('테스트할 모델이 아직 없습니다', 'There is no model to ask yet'),
    disabled: step === null || isAsking(asking), onSelect: () => { if (step) asking.ask([step]) },
  }]
}

function menuItems(props: AccountRowProps, view: ModelsView, asking: Asking, onOpen: (what: Open) => void): readonly PopoverMenuItem[] {
  const { service, account, place } = props
  const { canChange, change } = view
  const canMove = place !== null && place.names.length > 1 && canOrder(service)
  const saves = (edit: Edit) => ({ disabled: !canChange, onSelect: () => { change(edit) } })
  const moves = (to: number) => ({
    disabled: !canChange || !place?.names[to], onSelect: () => place?.onMove(place.index, to),
  })
  // A server of one's own mostly goes without a key. When it asks for one, the line of the account opens the window.
  const wayIn = account.enabled && account.billing !== 'LOCAL' ? wayInWords(service, account) : null
  const answering = [
    ...askItem(props, view, asking),
    ...(wayIn === null ? [] : [{ id: 'let_in', label: wayIn, onSelect: () => openConnect(service.name, account.name) }]),
  ]
  return [
    ...answering,
    ...(canMove ? [
      { id: 'earlier', label: say('한 칸 앞으로', 'Earlier'), separatorBefore: answering.length > 0, ...moves(place.index - 1) },
      { id: 'later', label: say('한 칸 뒤로', 'Later'), ...moves(place.index + 1) },
    ] : []),
    ...(service.undecided || !canOrder(service) ? [] : [{
      id: 'aside',
      separatorBefore: !canMove && answering.length > 0,
      ...(place === null
        ? { label: say(`${service.label} 계정 순서에 포함`, `Include in ${service.label} account order`) }
        : { label: say(`${service.label} 계정 순서에서 제외`, `Exclude from ${service.label} account order`), description: say('이 계정을 직접 고른 단계에서만 호출합니다', 'Only steps that name it call it') }),
      ...saves(setAside(service, account, place !== null)),
    }]),
    { id: 'name', label: say('이름 변경', 'Rename'), separatorBefore: true, onSelect: () => onOpen('name') },
    { id: 'count', label: say('동시 호출 제한', 'Concurrency limit'), shortcut: String(account.maxConcurrent ?? ''), onSelect: () => onOpen('count') },
    {
      id: 'enabled',
      ...(account.enabled
        ? { label: say('끄기', 'Turn off'), description: say('설정은 두고 호출하지 않습니다', 'Keeps its settings, and is not called') }
        : { label: say('켜기', 'Turn on') }),
      separatorBefore: true,
      ...saves(setAccount(account, { kind: 'enabled', enabled: !account.enabled })),
    },
    {
      id: 'disconnect', label: say('연결 끊기', 'Disconnect'), description: say('설정에서 제거합니다', 'Takes it out of the settings'), danger: true,
      onSelect: () => onOpen('removal'),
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
  return html`<span className="mdl-account-when">${ago ? say(`${ago.ko}에 제공자가 거절`, `Refused by the provider ${ago.en}`) : say('방금 제공자가 거절', 'Refused by the provider just now')}</span>`
}

export function AccountRow(props: AccountRowProps) {
  const { service, account, place } = props
  const view = useModels()
  const { stored, now, mayChange, canChange } = view
  const [open, setOpen] = useState<Open | null>(null)
  const asking = useAsking(stored.revision)
  const [drop, setDrop] = useState<'before' | 'after' | null>(null)
  const held = dragged.value
  const isOurs = held?.kind === 'account' && held.service === service.name
  const isHeld = isOurs && held.name === account.name
  const isNumbered = place !== null && areRanked(service)
  const from = isOurs && !isHeld && place ? place.names.indexOf(held.name) : -1
  const canMove = mayChange && place !== null && place.names.length > 1 && canOrder(service)
  const takes = canMove && canChange && from !== -1
  const tone = toneOf(account.enabled, account.standing)
  const state = resolveCopy(accountWords(stored, service, account, now))
  const shared = sharedWith(service, account)
  const name = accountName(stored, account.name)
  const close = () => setOpen(null)
  const asked = askedOf(service.kind, account)
  const isKeptOutside = asked !== null && wayInWords(service, account) === null
  const moving = canMove && {
    ...dragProps({ kind: 'account', service: service.name, name: account.name }, account.label, canChange),
    onKeyDown: (event: KeyboardEvent) => moveByKeys(event, 'down', place.index, place.names.length, place.onMove),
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
      className=${isNumbered ? 'mdl-account mdl-account--numbered' : 'mdl-account'} data-testid="models-account" hidden=${props.isHidden} data-account=${account.name} data-linked=${props.isLinked ? 'true' : undefined}
      data-held=${isHeld ? 'true' : undefined} data-drop=${takes && drop ? drop : undefined} data-off=${account.enabled ? undefined : 'true'}
      ...${moving}
    >
      <div className="mdl-account-line">
        ${isNumbered && html`<span className="mdl-account-no tnum">${place.index + 1}</span>`}
        <span className="mdl-dot" data-tone=${tone} aria-hidden="true" />
        <div className="mdl-account-words">
          <span className="mdl-account-name">${account.label}</span>
          ${account.login && account.login !== account.label && html`<span className="mdl-account-login" title=${account.login}>${account.login}</span>`}
          <span className=${account.enabled && account.standing?.state === 'VERIFIED' ? 'sr-only' : 'mdl-account-state'}>
            ${tone === 'bad' && typeof account.accountFactNotedAt === 'number' && html`<${RefusedAt} at=${account.accountFactNotedAt} />${' '}`}
            ${(asked !== null && !isKeptOutside) || hasNoProgram(account)
              ? html`<button type="button" className="mdl-link" disabled=${!mayChange} onClick=${() => openConnect(service.name, account.name)}>${state}</button>`
              : state}
          </span>
        </div>
        ${mayChange && html`
          <${PopoverMenu}
            align="right" fitViewport=${true} items=${menuItems(props, view, asking, setOpen)}
            ariaLabel=${say(`${name.ko} 계정 고치기`, `Change the ${name.en}`)}
            triggerLabel="" triggerIcon=${html`<${ShellIcon} name="more" size=${15} />`} triggerClassName="mdl-close"
          />
        `}
      </div>
      ${isKeptOutside && html`<${ProgramKey} />`}
      ${open === 'name' && html`
        <${InlineField}
          label=${say('계정 이름', 'Name of the account')} first=${account.label} read=${readName} onClose=${close}
          onSave=${(label: string, save: (edit: Edit) => void) => save(setAccount(account, { kind: 'label', label }))}
        />
      `}
      ${open === 'count' && html`
        <${InlineField}
          label=${say('동시 호출 제한', 'Concurrency limit')} head=${say('최대', 'Max')} isShort=${true}
          first=${String(account.maxConcurrent ?? '')} read=${readCount} onClose=${close}
          note=${service.kind === 'CLIENT'
            ? say('내부 작업이 이 계정으로 동시에 실행할 수 있는 최대 호출 수입니다. Keeper 응답은 포함되지 않습니다.', 'Maximum concurrent calls internal jobs can make on this account. Keeper responses are not counted.')
            : say('이 계정으로 동시에 보낼 수 있는 최대 요청 수입니다.', 'Maximum concurrent requests sent on this account.')}
          onSave=${(max: number, save: (edit: Edit) => void) => save(setAccount(account, { kind: 'max_concurrent', max }))}
        />
      `}
      ${open === 'removal' && html`<${AccountRemoval} service=${service} account=${account} onClose=${close} />`}
      <${Answers} asking=${asking} namesAccount=${false} />
      ${account.enabled && html`<${UsageLines} usage=${account.usage} />`}
      ${shared.length > 0 && html`<p className="mdl-hint">${say(
        `「${shared.join('」, 「')}」 계정과 같은 로그인이라 한도를 나눠 씁니다.`,
        `Same login as “${shared.join('”, “')}”, so they share one allowance.`,
      )}</p>`}
      <${CardNote} spot=${`account ${account.name}`} />
    </li>
  `
}
