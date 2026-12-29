/** The same two presses as on the rack, with a searchable list of jacks. */
import { useEffect, useMemo, useRef, useState, type SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { rejectReasonCode, SILENT_JACK_REASON } from '../../patchbay/patchbay-model'
import type { RackJacks } from './patchbay-jack-bay'
import { RackMenu, type OpenMenuControl } from './patchbay-rack-menus'
import { inactiveOutput } from './patchbay-rack-status'

interface WirePickerProps {
  readonly menu: OpenMenuControl
  readonly jacks: RackJacks
  readonly options: (direction: 'in' | 'out') => Iterable<string>
  readonly label: (jack: string) => string
  readonly begin: (jack: string) => boolean
  readonly connect: (from: string, to: string) => boolean
  readonly drop: () => void
  readonly openShelves: () => void
}

function WireOptions({ menu, jacks, options, label, begin, connect, drop, openShelves, close }: WirePickerProps & { close: () => void }) {
  const [query, search] = useState('')
  const field = useRef<HTMLInputElement>(null)
  const from = jacks.armed
  const title = from === null ? '내보낼 잭 검색' : '받는 잭 검색'
  // The dialog focuses its container in a layout effect when opening from the keyboard.
  useEffect(() => { field.current?.focus({ preventScroll: true }) }, [from])
  const term = query.trim().normalize().toLowerCase()
  const choices = useMemo(() => [...new Set(options(from === null ? 'out' : 'in'))]
    .map(jack => {
      const text = label(jack)
      const check = jacks.checkTarget(jack)
      const refusal = check && !check.ok ? rejectReasonCode(check.reason)
        : from === null && inactiveOutput(jack, jacks.producedByJack) ? SILENT_JACK_REASON : null
      return { jack, text, refusal, searchText: `${text} ${jack}`.normalize().toLowerCase() }
    }).sort((a, b) => Number(a.refusal !== null) - Number(b.refusal !== null)), [from, jacks, label, options])
  const matches = term ? choices.filter(option => option.searchText.includes(term)) : choices
  const pick = (jack: string) => {
    if (from === null) {
      // Picking up a cable closes the rack's other menus. Keep this one for its second step.
      if (begin(jack)) menu.onOpenChange('connect', true)
    } else if (connect(from, jack)) close()
  }
  return html`
    ${from !== null && html`
      <div className="pb-goal-filter-head">
        <span className="pb-pop-title">${label(from)}</span>
        <button className="pb-btn pb-btn--quiet" type="button" onClick=${drop}>다시 선택</button>
      </div>
    `}
    <input className="pb-quiet-input" type="search" ref=${field} aria-label=${title} placeholder=${title}
      value=${query} onInput=${(e: SyntheticEvent<HTMLInputElement>) => search(e.currentTarget.value)} />
    <div className="pb-goal-options pb-port-options" role="group" aria-label=${from === null ? '내보냄' : '받음'}>
      ${matches.map(({ jack, text, refusal }) => html`
        <button type="button" key=${jack} title=${jack} className="pb-pop-item" disabled=${refusal !== null}
          data-testid=${`pb-wire-option-${jack}`} onClick=${() => pick(jack)}>
          ${text}
          <small className="pb-pop-desc">${jack}</small>
          ${refusal !== null && html`<small className="pb-port-refusal">${refusal}</small>`}
        </button>
      `)}
      ${matches.length === 0 && html`<p role="status" className="pb-pop-desc">일치하는 잭이 없습니다.</p>`}
    </div>
    <button type="button" className="pb-btn pb-btn--quiet" onClick=${openShelves}>전체 모듈 펼치기</button>
  `
}

export function WirePicker(props: WirePickerProps) {
  const from = props.jacks.armed
  const label = from === null ? '연결 추가' : '받는 모듈 찾기'
  return html`
    <${RackMenu} menu=${props.menu} name="connect" role="dialog" align="right"
      triggerClassName="pb-btn" triggerTestId="pb-connect-search" triggerLabel=${label} ariaLabel=${label}
      popoverClassName="pb-popover pb-popover--wide pb-popover--filter">
      ${({ close }: { close: () => void }) => html`<${WireOptions} key=${from ?? ''} ...${props} close=${close} />`}
    <//>
  `
}
