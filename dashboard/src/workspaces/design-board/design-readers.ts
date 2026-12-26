/** The Keepers that may read and change a design: the one that made it, and those that a person let in. */

import { useRef, useState } from 'react'
import './design-readers.css'
import { fetchKeeperRosterRowsGql, mapRelayKeeperRosterNames } from '../../api/keeper-roster-names'
import { html } from '../../lib/html'
import type { Board } from './design-board'
import type { Design } from './design-store'

/** The Keepers there are, asked for when somebody is about to let one in. */
type Keepers =
  | { readonly kind: 'unasked' | 'reading' }
  | { readonly kind: 'here'; readonly names: readonly string[] }
  | { readonly kind: 'failed'; readonly say: string }

export function DesignReaders({ board: { line, store }, design: { design, owner, readers } }: { board: Board; design: Design }) {
  const [keepers, setKeepers] = useState<Keepers>({ kind: 'unasked' })
  /** The Keeper that is on its way in or out. */
  const [moving, setMoving] = useState<string | null>(null)
  const [trouble, setTrouble] = useState('')
  const door = useRef<HTMLButtonElement>(null)

  const open = async () => {
    setKeepers({ kind: 'reading' })
    const page = await fetchKeeperRosterRowsGql()
    const names = page.ok ? mapRelayKeeperRosterNames(page.value.keepers) : page
    // Closed again meanwhile, it stays closed.
    setKeepers(had => (had.kind !== 'reading' ? had
      : names.ok ? { kind: 'here', names: [...names.value].sort((one, other) => one.localeCompare(other)) }
        : { kind: 'failed', say: `Keeper 목록을 읽지 못했습니다. ${names.error.message}` }))
  }

  const move = async (keeper: string, enabled: boolean) => {
    if (moving !== null) return
    // The button that was pressed goes away with the Keeper.
    door.current?.focus()
    setMoving(keeper)
    setTrouble('')
    const became = await line.act('reader', { design, keeper, enabled })
    if (became.kind === 'done') {
      store.amend(design, had => ({ ...had, readers: became.value.readers }))
    } else {
      // After a lost answer the design itself says whether it was done.
      if (became.kind === 'lost') await store.readDesign(design)
      const now = store.design(design).peek()
      if (now.kind !== 'known' || now.value.readers.includes(keeper) !== enabled) setTrouble(became.say)
    }
    setMoving(null)
  }

  const inside = moving === null || readers.includes(moving) ? readers : [...readers, moving]
  const outside = keepers.kind === 'here' ? keepers.names.filter(name => name !== owner && !inside.includes(name)) : []
  const asked = keepers.kind !== 'unasked'
  return html`
    <section className="db-readers" aria-label="이 디자인을 고칠 수 있는 Keeper">
      <p className="db-quiet">고칠 수 있는 Keeper</p>
      <ul className="db-names" aria-live="polite">
        <li>${owner} <small>만든 Keeper</small></li>
        ${inside.map(keeper => html`
          <li key=${keeper} data-way=${keeper === moving ? 'sending' : undefined}>
            ${keeper}
            <button type="button" aria-label=${`${keeper} 빼기`} title="빼기" onClick=${() => { void move(keeper, false) }}>
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m7 7 10 10M17 7 7 17" /></svg>
            </button>
          </li>`)}
      </ul>
      <button
        ref=${door} type="button" className="db-let-in" aria-expanded=${asked}
        onClick=${() => { if (asked) setKeepers({ kind: 'unasked' }); else void open() }}
      >${asked ? '접기' : 'Keeper 들이기'}</button>
      ${trouble !== '' && html`<p role="alert">${trouble}</p>`}
      ${keepers.kind === 'reading' && html`<p role="status">Keeper 목록을 읽고 있습니다.</p>`}
      ${keepers.kind === 'failed' && html`<p role="alert">${keepers.say}</p>`}
      ${keepers.kind === 'here' && (outside.length === 0
        ? html`<p role="status">들일 Keeper가 더 없습니다.</p>`
        : html`
          <div className="db-names db-untied" role="group" aria-label="들일 Keeper">
            ${outside.map(keeper => html`<button key=${keeper} type="button" onClick=${() => { void move(keeper, true) }}>${keeper}</button>`)}
          </div>`)}
    </section>`
}
