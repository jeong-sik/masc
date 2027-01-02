/** The Keepers that may read and change a design: the one that made it, and those that it or a person let in. */

import type { ReadonlySignal } from '@preact/signals-react'
import { useEffect, useRef, useState } from 'react'
import './design-readers.css'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { isPersonKeeper } from '../keepers/keeper-access'
import { loadKeeperRosterSource, readKeeperRosterSources } from '../keepers/keeper-roster-read'
import type { KeeperRosterItem } from '../keepers/types'
import type { ProjectPage } from './design-answers'
import type { Board } from './design-board'
import type { Became } from './design-line'
import type { RequestState, Writing } from './design-request'
import { latestIn, type Design, type DesignStore, type Known } from './design-store'

/** The Keepers that a design can be opened to, beside these. A personal one is left out: its name is for its owner. */
export const guestsFor = (rows: readonly KeeperRosterItem[], beside: readonly string[]): readonly KeeperRosterItem[] => rows
  .filter(({ name, ownership }) => !isPersonKeeper(ownership) && !beside.includes(name))
  .sort((one, other) => one.name.localeCompare(other.name))

const validList = (names: readonly string[]) =>
  new Set(names).size === names.length && names.every(name => name.trim() !== '' && name.trim() === name)

// A failed refresh can retain an old view. It cannot vouch for
// the recipients of a new message or confirm an unanswered change.
async function fresh<T>(reading: Promise<void>, known: ReadonlySignal<Known<T>>): Promise<T | null> {
  await reading
  return latestIn(known.peek())
}
async function freshDesign(store: DesignStore, name: string): Promise<Design | null> {
  const now = await fresh(store.readDesign(name), store.design(name))
  return now !== null && now.design === name && validList(now.readers) ? now : null
}

/** Reads the design just before a message about it goes, and says why that cannot go as the design is now. */
export async function lookAgain(store: DesignStore, name: string, trouble: (now: Design) => string | null): Promise<string | null> {
  const now = await freshDesign(store, name).catch(() => null)
  return now === null ? '이 디자인의 최신 Keeper 명단을 확인하지 못했습니다.' : trouble(now)
}
export const notFor = (keeper: string) => `${keeper}에게는 이 디자인을 보낼 수 없습니다.`

interface Change<T> {
  readonly act: () => Promise<Became<T>>
  readonly isDone: (now: T) => boolean
  readonly keep: (now: T) => void
  /** Who is inside now, where no answer came. */
  readonly read: () => Promise<T | null>
  /** What somebody hears where that is not to be read either. */
  readonly unsure: string
}

/** Changes who is inside, and says why if that was not done, or not for certain. */
async function change<T>({ act, isDone, keep, read, unsure }: Change<T>): Promise<string | null> {
  try {
    const became = await act()
    if (became.kind === 'refused' || (became.kind === 'lost' && became.discardPrevious)) return became.say
    if (became.kind === 'done') {
      if (!isDone(became.value)) return '응답의 Keeper 명단이 요청한 변경과 일치하지 않습니다.'
      keep(became.value)
      return null
    }
    const now = await read()
    if (now === null) return `${became.say} ${unsure}`
    return isDone(now) ? null : became.say
  } catch {
    return 'Keeper 권한을 변경하지 못했습니다.'
  }
}

const mayBeIn = (keeper: string) => `${keeper}도 이미 들어왔을 수 있습니다.`

/** Lets a Keeper in to a design or takes it out. */
export const admit = ({ line, store }: Pick<Board, 'line' | 'store'>, design: string, keeper: string, enabled: boolean) =>
  change<Pick<Design, 'readers'>>({
    act: () => line.act('reader', { design, keeper, enabled }),
    isDone: ({ readers }) => validList(readers) && readers.includes(keeper) === enabled,
    keep: ({ readers }) => store.amend(design, had => ({ ...had, readers })),
    read: () => freshDesign(store, design),
    unsure: enabled ? mayBeIn(keeper) : '아직 빠지지 않았을 수 있습니다.',
  })

/** Lets a Keeper in to every design that the project has by now. */
export const admitToProject = ({ line, store }: Pick<Board, 'line' | 'store'>, project: string, keeper: string) =>
  change<Pick<ProjectPage, 'keepers'>>({
    act: () => line.act('let_in', { project, keeper }),
    isDone: ({ keepers }) => validList(keepers) && keepers.includes(keeper),
    keep: ({ keepers }) => store.amendProject(project, had => ({ ...had, keepers })),
    read: () => fresh(store.readProject(project), store.project(project)),
    unsure: mayBeIn(keeper),
  })

/** What a Keeper comes in to, and where somebody takes it out again. */
const PLACES = {
  design: { changes: '이 디자인을', leaves: '내력' },
  project: { changes: '이 프로젝트의 디자인을 모두', leaves: '각 디자인 내력' },
} as const
type Place = keyof typeof PLACES

const canChange = (when: string, keepers: readonly string[], place: Place) => html`
  <p className="db-quiet" role="status">${when} ${keepers.join(', ')}도 ${PLACES[place].changes} 고칠 수 있습니다. 빼는 곳은 ${PLACES[place].leaves}의 「고칠 수 있는 Keeper」입니다.</p>`

/** What somebody hears before a request lets a Keeper in. */
export const comesIn = (keeper: string, place: Place = 'design') => canChange('보내면', [keeper], place)

/** What somebody hears of those that it let in, while its message has not arrived and they are still there. */
export function cameIn(state: RequestState<Writing>, inside: readonly string[], place: Place = 'design') {
  const names = state.kind === 'writing' ? state.cameIn : state.kind === 'unconfirmed' ? state.original.cameIn : undefined
  const there = inside.filter(name => names?.includes(name))
  return there.length > 0 && canChange('이제', there, place)
}

/** The Keepers that could be let in, read when somebody is about to. */
function Others({ inside, busy, onLetIn }: { inside: readonly string[]; busy: boolean; onLetIn: (keeper: string) => void }) {
  useEffect(() => { void loadKeeperRosterSource('listing', 'mount') }, [])
  const { roster } = readKeeperRosterSources()
  switch (roster.kind) {
    case 'loading': return html`<p role="status">Keeper 목록을 읽고 있습니다.</p>`
    case 'failed': return html`<p role="alert">Keeper 목록을 읽지 못했습니다. ${roster.error.message}</p>`
    case 'absent':
    case 'unreported': return html`<p role="alert">${roster.reason ?? '서버가 Keeper 목록을 알려 주지 않았습니다.'}</p>`
    case 'value': {
      const guests = guestsFor(roster.data.rows, inside)
      return guests.length === 0
        ? html`<p role="status">들일 Keeper가 더 없습니다.</p>`
        : html`
          <div className="db-names db-untied" role="group" aria-label="들일 Keeper">
            ${guests.map(({ name }) => html`
              <button key=${name} type="button" disabled=${busy} onClick=${() => onLetIn(name)}>${name}</button>`)}
          </div>`
    }
  }
}

export function DesignReaders({ board, design: { design, owner, readers } }: { board: Board; design: Design }) {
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
    const said = await admit(board, startDesign, keeper, enabled)
    if (moveGenRef.current !== runId) return
    movingRef.current = false
    if (!mountedRef.current || designRef.current !== startDesign) return
    setMoving(null)
    setTrouble(said ?? '')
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
