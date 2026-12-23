/** The Keepers that walk an order. One can be pressed to read why it is answered the way it is. */

import { useRef, useState } from 'react'
import { html } from '../../lib/html'
import { ShellIcon } from '../../shell/icons'
import { KeeperReason } from './keeper-reason'
import { haltOf, hasNoModel, isStuck, type ModelKeeper } from './model-types'
import { useModels } from './models-view'
import { useInSight } from './use-in-sight'
import { say } from './words'

/** How many names a card shows before the rest are asked for. */
const NAMES_SHOWN = 8

function KeeperPanel({ keeper, onClose }: { readonly keeper: ModelKeeper; readonly onClose: () => void }) {
  const panel = useInSight<HTMLDivElement>()
  return html`
    <div ref=${panel} className="mdl-why" role="group" aria-label=${keeper.name} data-testid="models-keeper-reason">
      <div className="mdl-why-head">
        <b>${keeper.name}</b>
        <button type="button" className="mdl-close" aria-label=${say('닫기', 'Close')} onClick=${onClose}><${ShellIcon} name="x" size=${13} /></button>
      </div>
      <${KeeperReason} name=${keeper.name} />
    </div>
  `
}

export function OrderKeepers({ keepers, jobs }: {
  readonly keepers: readonly ModelKeeper[]
  /** How many internal jobs go by the same order. Each says so itself, so they are only counted here. */
  readonly jobs: number
}) {
  const [open, setOpen] = useState<string | null>(null)
  const [all, setAll] = useState(false)
  const chips = useRef(new Map<string, HTMLElement>())
  const isHalted = haltOf(useModels().stored) !== null
  if (keepers.length + jobs === 0) return null
  const isUnanswered = (keeper: ModelKeeper) => (isHalted ? !hasNoModel(keeper) : isStuck(keeper))
  // Those nobody answers, then the rest: the first ones are what a person looks for.
  const sorted = [...keepers].sort((a, b) => Number(isUnanswered(b)) - Number(isUnanswered(a)))
  const listed = all ? sorted : sorted.slice(0, NAMES_SHOWN)
  const opened = sorted.find((keeper) => keeper.name === open)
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
          data-stuck=${isUnanswered(keeper) ? 'true' : undefined}
          aria-expanded=${keeper.name === open ? 'true' : 'false'}
          onClick=${() => setOpen(keeper.name === open ? null : keeper.name)}
        >${isUnanswered(keeper) && html`<span className="mdl-dot" data-tone="bad" aria-hidden="true" />`}${keeper.name}${isUnanswered(keeper) && html`<span className="sr-only">${say(' 지금 답할 수 없음', ' cannot answer now')}</span>`}</button>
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
