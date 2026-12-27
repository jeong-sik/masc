/**
 * The Keepers that walk an order, and the patches that call it. A Keeper can be dragged to another order, or pressed to
 * read why it is answered the way it is. A patch is changed where it is drawn, so its name leads there.
 */

import { useLayoutEffect, useRef, useState } from 'react'
import { html } from '../../lib/html'
import { patchbayPath } from '../../routes/paths'
import { ShellIcon } from '../../shell/icons'
import { dragged, dragProps, landed } from './dragging'
import { KeeperReason } from './keeper-reason'
import { haltOf, isStuck, walksAnOrder, type ModelKeeper, type ModelPatch } from './model-types'
import { modelsLine } from './models-read'
import { useModels } from './models-view'
import { OrderToggles } from './order-toggles'
import { hasWords, sought } from './sought'
import { useInSight } from './use-in-sight'
import { assignKeepers } from './who-uses-edits'
import { say } from './words'

/** How many names a card shows before the rest are asked for. */
const NAMES_SHOWN = 8

/** Moves one Keeper, and has the card it lands in show it. */
export function useMoveKeeper(): (name: string, order: string, focus: boolean) => void {
  const { change } = useModels()
  return (keeper, order, focus) => { if (change(assignKeepers([keeper], order))) landed.value = { keeper, focus } }
}

/** The one that just landed, then those that are looked for, then those nobody answers: the first ones are what a person comes for. */
function inShownOrder(keepers: readonly ModelKeeper[], first: string | undefined, found: ReadonlySet<string>, unanswered: ReadonlySet<string>): readonly ModelKeeper[] {
  const rank = ({ name }: ModelKeeper) => (name === first ? 0 : found.has(name) ? 1 : unanswered.has(name) ? 2 : 3)
  return [...keepers].sort((a, b) => rank(a) - rank(b))
}

function KeeperPanel({ keeper, onNewOrder, onClose }: {
  readonly keeper: ModelKeeper
  readonly onNewOrder: (keeper: string) => void
  readonly onClose: () => void
}) {
  const { stored, shown, mayChange, canChange } = useModels()
  const moveKeeper = useMoveKeeper()
  const hasOthers = shown.orders.some((order) => order.name !== keeper.order)
  const panel = useInSight<HTMLDivElement>()
  // The server takes no order before there is a default one, and the first is everybody's.
  const canStandAlone = typeof stored.defaultOrder === 'string'
  return html`
    <div ref=${panel} className="mdl-why" role="group" aria-label=${keeper.name} data-testid="models-keeper-reason">
      <div className="mdl-why-head">
        <b>${keeper.name}</b>
        <button type="button" className="mdl-close" aria-label=${say('닫기', 'Close')} onClick=${onClose}><${ShellIcon} name="x" size=${13} /></button>
      </div>
      <${KeeperReason} name=${keeper.name} />
      ${mayChange && (hasOthers || canStandAlone) && html`
        <div className="mdl-why-move">
          ${hasOthers && html`<span>${say('다른 순서로 옮기기', 'Move to another order')}</span>`}
          <${OrderToggles} without=${keeper.order} onPick=${(order: string) => moveKeeper(keeper.name, order, true)}>
            ${canStandAlone && html`
              <button type="button" className="mdl-toggle" aria-disabled=${!canChange} onClick=${() => { if (canChange) onNewOrder(keeper.name) }}>
                <${ShellIcon} name="plus" size=${12} />${say('새 순서로 따로 정하기', 'Give it an order of its own')}
              </button>
            `}
          <//>
        </div>
      `}
    </div>
  `
}

export function OrderKeepers({ keepers, jobs, patches, onNewOrder }: {
  readonly keepers: readonly ModelKeeper[]
  /** How many internal jobs go by the same order. Each says so itself, so they are only counted here. */
  readonly jobs: number
  readonly patches: readonly ModelPatch[]
  /** Opens the form of a new order that is for one Keeper alone. */
  readonly onNewOrder: (keeper: string) => void
}) {
  const { stored, mayChange, canChange } = useModels()
  const isOut = modelsLine.now.value !== null
  const [open, setOpen] = useState<string | null>(null)
  const [all, setAll] = useState(false)
  const chips = useRef(new Map<string, HTMLElement>())
  const isHalted = haltOf(stored) !== null
  const arrived = landed.value
  const lands = arrived !== null && keepers.some((keeper) => keeper.name === arrived.keeper)
  // One that could not be moved is back in the card it came from, and has the focus there.
  useLayoutEffect(() => {
    if (!lands || !arrived.focus) return
    if (document.activeElement === document.body) chips.current.get(arrived.keeper)?.focus({ preventScroll: true })
    if (!isOut) landed.value = { ...arrived, focus: false }
  }, [arrived, lands, isOut])

  if (keepers.length + jobs + patches.length === 0) return null
  // Read off what the server said: a Keeper on its way to this order has no next turn yet, and is not stuck for that.
  const unanswered = new Set(stored.keepers.filter((keeper) => (isHalted ? walksAnOrder(keeper) : isStuck(keeper))).map(({ name }) => name))
  const looks = sought.value
  const found = new Set(looks === null ? [] : keepers.filter(({ name }) => hasWords(looks, [name])).map(({ name }) => name))
  const sorted = inShownOrder(keepers, arrived?.keeper, found, unanswered)
  const short = Math.max(NAMES_SHOWN, found.size)
  const listed = all ? sorted : sorted.slice(0, short)
  const opened = sorted.find((keeper) => keeper.name === open)
  const held = dragged.value
  return html`
    <div className="mdl-keepers">
      <span className="mdl-keepers-count tnum">${say('쓰는 곳', 'Used by')}: ${[
        ...(keepers.length > 0 ? [`Keeper ${keepers.length}`] : []),
        ...(jobs > 0 ? [say(`내부 작업 ${jobs}`, `Internal jobs ${jobs}`)] : []),
        ...(patches.length > 0 ? [say(`패치 ${patches.length}`, `Patches ${patches.length}`)] : []),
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
          data-stuck=${unanswered.has(keeper.name) ? 'true' : undefined}
          data-found=${found.has(keeper.name) ? 'true' : undefined}
          data-held=${held?.kind === 'keeper' && held.name === keeper.name ? 'true' : undefined}
          aria-expanded=${keeper.name === open ? 'true' : 'false'}
          title=${mayChange
            ? say('눌러서 원인을 보고, 끌어서 다른 순서로 옮깁니다.', 'Press to see why, drag to another order.')
            : undefined}
          onClick=${() => setOpen(keeper.name === open ? null : keeper.name)}
          ...${mayChange && dragProps({ kind: 'keeper', name: keeper.name }, keeper.name, canChange)}
        >${unanswered.has(keeper.name) && html`<span className="mdl-dot" data-tone="bad" aria-hidden="true" />`}${keeper.name}${unanswered.has(keeper.name) && html`<span className="sr-only">${say(' 지금 응답할 수 없음', ' cannot answer now')}</span>`}</button>
      `)}
      ${sorted.length > short && html`
        <button type="button" className="mdl-more" aria-expanded=${all ? 'true' : 'false'} onClick=${() => setAll(!all)}>
          ${all ? say('접기', 'Show fewer') : say(`외 ${sorted.length - short}명`, `${sorted.length - short} more`)}
        </button>
      `}
      ${patches.map(({ id, name }) => html`
        <a
          key=${`patch ${id}`} className="mdl-keeper" href=${`#${patchbayPath(id)}`}
          aria-label=${say(`${name} 패치 열기`, `Open the patch ${name}`)}
          data-found=${looks !== null && hasWords(looks, [name]) ? 'true' : undefined}
        >${name} →</a>
      `)}
    </div>
    ${opened && html`<${KeeperPanel} key=${opened.name} keeper=${opened} onNewOrder=${onNewOrder} onClose=${() => {
      setOpen(null)
      chips.current.get(opened.name)?.focus({ preventScroll: true })
    }} />`}
  `
}
