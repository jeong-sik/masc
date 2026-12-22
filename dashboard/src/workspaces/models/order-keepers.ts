/** The Keepers that walk an order. One can be dragged to another order, or pressed to read why it is answered the way it is. */

import { useLayoutEffect, useRef, useState } from 'react'
import { html } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'
import { dragged, dragProps, landed } from './dragging'
import { KeeperReason } from './keeper-reason'
import { isStuck, type ModelKeeper } from './model-types'
import { modelsLine } from './models-read'
import { isUsable, useModels } from './models-view'
import { useInSight } from './use-in-sight'
import { assignKeepers } from './who-uses-edits'
import { say } from './words'

/** How many names a card shows before the rest are asked for. */
const NAMES_SHOWN = 8

/** Moves one Keeper, and has the card it lands in show it. */
export function moveKeeper(name: string, order: string, focus: boolean): void {
  landed.value = { keeper: name, focus }
  void modelsLine.add(assignKeepers([name], order))
}

/** The one that just landed, then those nobody answers, then the rest: the first ones are what a person looks for. */
function inShownOrder(keepers: readonly ModelKeeper[], first: string | undefined, stuck: ReadonlySet<string>): readonly ModelKeeper[] {
  const rank = ({ name }: ModelKeeper) => (name === first ? 0 : stuck.has(name) ? 1 : 2)
  return [...keepers].sort((a, b) => rank(a) - rank(b))
}

function KeeperPanel({ keeper, onClose }: { readonly keeper: ModelKeeper; readonly onClose: () => void }) {
  const view = useModels()
  const { shown, editable } = view
  const others = shown.orders.filter((order) => order.name !== keeper.order && isUsable(view, order.name))
  const panel = useInSight<HTMLDivElement>()
  return html`
    <div ref=${panel} className="mdl-why" role="group" aria-label=${keeper.name} data-testid="models-keeper-reason">
      <div className="mdl-why-head">
        <b>${keeper.name}</b>
        <button type="button" className="mdl-close" aria-label=${say('닫기', 'Close')} onClick=${onClose}><${ShellIcon} name="x" size=${13} /></button>
      </div>
      <${KeeperReason} name=${keeper.name} />
      ${editable && others.length > 0 && html`
        <div className="mdl-why-move">
          <span>${say('다른 순서로 옮기기', 'Move to another order')}</span>
          <div className="mdl-toggles">
            ${others.map((order) => html`
              <button key=${order.name} type="button" className="mdl-toggle" onClick=${() => moveKeeper(keeper.name, order.name, true)}>${order.name}</button>
            `)}
          </div>
        </div>
      `}
    </div>
  `
}

export function OrderKeepers({ keepers, jobs }: {
  readonly keepers: readonly ModelKeeper[]
  /** How many internal jobs go by the same order. Each says so itself, so they are only counted here. */
  readonly jobs: number
}) {
  const { stored, editable } = useModels()
  const [open, setOpen] = useState<string | null>(null)
  const [all, setAll] = useState(false)
  const chips = useRef(new Map<string, HTMLElement>())
  const arrived = landed.value
  const lands = arrived !== null && keepers.some((keeper) => keeper.name === arrived.keeper)
  useLayoutEffect(() => {
    if (!lands || !arrived.focus) return
    chips.current.get(arrived.keeper)?.focus({ preventScroll: true })
    landed.value = { ...arrived, focus: false }
  }, [arrived, lands])

  if (keepers.length + jobs === 0) return null
  // Read off what the server said: a Keeper on its way to this order has no next turn yet, and is not stuck for that.
  const stuck = new Set(stored.keepers.filter(isStuck).map((keeper) => keeper.name))
  const sorted = inShownOrder(keepers, arrived?.keeper, stuck)
  const listed = all ? sorted : sorted.slice(0, NAMES_SHOWN)
  const opened = sorted.find((keeper) => keeper.name === open)
  const held = dragged.value
  return html`
    <div className="mdl-keepers">
      <span className="mdl-keepers-count tnum">${[
        ...(keepers.length > 0 ? [`Keeper ${keepers.length}`] : []),
        ...(jobs > 0 ? [say(`내부 작업 ${jobs}`, `Internal jobs ${jobs}`)] : []),
      ].join(' · ')}</span>
      ${listed.map((keeper) => html`
        <button
          key=${keeper.name}
          ref=${(element: HTMLElement | null) => {
            if (element) chips.current.set(keeper.name, element)
            else chips.current.delete(keeper.name)
          }}
          type="button"
          className="mdl-keeper"
          data-testid="models-keeper"
          data-stuck=${stuck.has(keeper.name) ? 'true' : undefined}
          data-held=${held?.kind === 'keeper' && held.name === keeper.name ? 'true' : undefined}
          aria-expanded=${keeper.name === open ? 'true' : 'false'}
          title=${editable
            ? say('눌러서 까닭을 보고, 끌어서 다른 순서로 옮깁니다.', 'Press to see why, drag to another order.')
            : undefined}
          onClick=${() => setOpen(keeper.name === open ? null : keeper.name)}
          ...${editable ? dragProps({ kind: 'keeper', name: keeper.name }, keeper.name) : {}}
        >${keeper.name}</button>
      `)}
      ${sorted.length > NAMES_SHOWN && html`
        <button type="button" className="mdl-more" aria-expanded=${all ? 'true' : 'false'} onClick=${() => setAll(!all)}>
          ${all ? say('접기', 'Show fewer') : say(`외 ${sorted.length - NAMES_SHOWN}명`, `${sorted.length - NAMES_SHOWN} more`)}
        </button>
      `}
    </div>
    ${opened && html`<${KeeperPanel} key=${opened.name} keeper=${opened} onClose=${() => {
      setOpen(null)
      chips.current.get(opened.name)?.focus({ preventScroll: true })
    }} />`}
  `
}
