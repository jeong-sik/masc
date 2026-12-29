/** The Keepers that may read and change a design: the one that made it, and those that it or a person let in. */

import { useEffect, useRef, useState } from 'react'
import './design-readers.css'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { isPersonKeeper } from '../keepers/keeper-access'
import { loadKeeperRosterSource, readKeeperRosterSources } from '../keepers/keeper-roster-read'
import type { Board } from './design-board'
import type { Design } from './design-store'

/** The Keepers that could be let in, read when somebody is about to. A personal one is left out: its name is for its owner. */
function Others({ inside, busy, onLetIn }: { inside: readonly string[]; busy: boolean; onLetIn: (keeper: string) => void }) {
  useEffect(() => { void loadKeeperRosterSource('listing', 'mount') }, [])
  const { roster } = readKeeperRosterSources()
  switch (roster.kind) {
    case 'loading': return html`<p role="status">Keeper 목록을 읽고 있습니다.</p>`
    case 'failed': return html`<p role="alert">Keeper 목록을 읽지 못했습니다. ${roster.error.message}</p>`
    case 'absent':
    case 'unreported': return html`<p role="alert">${roster.reason ?? '서버가 Keeper 목록을 알려 주지 않았습니다.'}</p>`
    case 'value': {
      const names = roster.data.rows
        .flatMap(({ name, ownership }) => (isPersonKeeper(ownership) || inside.includes(name) ? [] : [name]))
        .sort((one, other) => one.localeCompare(other))
      return names.length === 0
        ? html`<p role="status">들일 Keeper가 더 없습니다.</p>`
        : html`
          <div className="db-names db-untied" role="group" aria-label="들일 Keeper">
            ${names.map(keeper => html`
              <button key=${keeper} type="button" disabled=${busy} onClick=${() => onLetIn(keeper)}>${keeper}</button>`)}
          </div>`
    }
  }
}

export function DesignReaders({ board: { line, store }, design: { design, owner, readers } }: { board: Board; design: Design }) {
  /** Somebody is about to let a Keeper in. */
  const [asked, setAsked] = useState(false)
  /** The Keeper that is on its way in or out. Until it is there no other one can be moved. */
  const [moving, setMoving] = useState<string | null>(null)
  const busy = moving !== null
  const [trouble, setTrouble] = useState('')
  const door = useRef<HTMLButtonElement>(null)
  const mountedRef = useRef(true)
  const designRef = useRef(design)
  const movingRef = useRef(false)
  const moveGenRef = useRef(0)
  designRef.current = design

  useEffect(() => {
    mountedRef.current = true
    return () => { mountedRef.current = false }
  }, [])

  useEffect(() => {
    designRef.current = design
    moveGenRef.current += 1
    movingRef.current = false
    setMoving(null)
    setTrouble('')
    setAsked(false)
  }, [design])

  const move = async (keeper: string, enabled: boolean) => {
    if (movingRef.current) return
    const startDesign = design
    const runId = ++moveGenRef.current
    movingRef.current = true
    // The button that was pressed goes away with the Keeper.
    door.current?.focus()
    setMoving(keeper)
    setTrouble('')
    try {
      const became = await line.act('reader', { design: startDesign, keeper, enabled })
      if (became.kind === 'done') {
        store.amend(startDesign, had => ({ ...had, readers: became.value.readers }))
      } else {
        // After a lost answer the design itself says whether it was done.
        if (became.kind === 'lost') await store.readDesign(startDesign)
        if (!mountedRef.current || designRef.current !== startDesign || moveGenRef.current !== runId) return
        const now = store.design(startDesign).peek()
        if (now.kind !== 'known' || now.value.readers.includes(keeper) !== enabled) setTrouble(became.say)
      }
    } catch {
      if (mountedRef.current && designRef.current === startDesign && moveGenRef.current === runId) {
        setTrouble('Keeper 권한을 변경하지 못했습니다.')
      }
    } finally {
      if (moveGenRef.current === runId) {
        movingRef.current = false
        if (mountedRef.current && designRef.current === startDesign) setMoving(null)
      }
    }
  }

  const inside = moving === null || readers.includes(moving) ? readers : [...readers, moving]
  return html`
    <section className="db-readers" aria-label="이 디자인을 고칠 수 있는 Keeper">
      <p className="db-quiet">고칠 수 있는 Keeper</p>
      <ul className="db-names" aria-live="polite">
        <li>${owner} <small>만든 Keeper</small></li>
        ${inside.map(keeper => html`
          <li key=${keeper} data-way=${keeper === moving ? 'sending' : undefined}>
            ${keeper}
            <button type="button" aria-label=${`${keeper} 빼기`} title="빼기" disabled=${busy}
              onKeyDown=${preventRepeatedEnter}
              onClick=${() => { void move(keeper, false) }}>
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m7 7 10 10M17 7 7 17" /></svg>
            </button>
          </li>`)}
      </ul>
      <button
        ref=${door} type="button" className="db-let-in" aria-expanded=${asked} onClick=${() => setAsked(!asked)}
      >${asked ? '접기' : 'Keeper 들이기'}</button>
      ${trouble !== '' && html`<p role="alert">${trouble}</p>`}
      ${asked && html`<${Others} inside=${[owner, ...inside]} busy=${busy} onLetIn=${(keeper: string) => { void move(keeper, true) }} />`}
    </section>`
}
