/**
 * A Keeper's chip on the rack: its name, a dot, and what it is doing now with, while a turn runs, how long it
 * has run. The status and the time are the Lanes list's own row for the Keeper (`KeeperNow`), the same row the
 * Keeper's card shows. The list reads the Keepers' turns again on every turn change; the patchbay is read again
 * only when the patchbay changes, so its member status can still say "idle" after a cable woke the Keeper. The
 * dot follows the list's row, and falls back on the patchbay's read of a member only while the list has no row
 * for the Keeper. A Keeper in no group has no such read, so its dot then says nothing.
 */

import type { MouseEvent } from 'react'
import { html } from '../../lib/html'
import { KeeperTurnElapsed } from '../keepers/turn-elapsed'
import type { KeeperCardFacts } from './patchbay-keeper-card'
import type { PatchbayMemberStatus } from './patchbay-model'
import './patchbay-keeper-progress.css'

/** When the list last read the Keepers' turns, and whether it still follows them. */
export interface TurnsObservation {
  readonly observedAt: number
  readonly live: boolean
}

/** What a chip's dot says. `unknown` draws the dot without a colour. */
export type KeeperDot = 'busy' | 'idle' | 'warn' | 'unknown'

export function keeperDot(facts: KeeperCardFacts, turn: PatchbayMemberStatus | null): KeeperDot {
  if (facts.kind === 'rows') {
    if (facts.rows.some((row) => row.statusKind === 'running')) return 'busy'
    return facts.rows.some((row) => row.tone === 'bad' || row.tone === 'warn') ? 'warn' : 'idle'
  }
  if (turn === null) return 'unknown'
  return turn === 'BUSY' ? 'busy' : 'idle'
}

/** The words a chip's title gives its dot when the list has no row to name. */
const DOT_TEXT: Readonly<Record<KeeperDot, string>> = {
  busy: '턴 진행 중',
  idle: '진행 중인 턴 없음',
  warn: '확인 필요',
  unknown: '지금 상태를 알 수 없음',
}

/** The chip's title: the Keeper, what it is doing now, and that a press opens its card. */
export function keeperChipTitle(name: string, facts: KeeperCardFacts, dot: KeeperDot): string {
  const lead = facts.kind === 'rows' ? facts.rows[0] : undefined
  const now = lead === undefined ? DOT_TEXT[dot] : `${lead.statusLabel} · ${lead.whatText}`
  return `${name} · ${now} · 눌러서 자세히 봐요`
}

/**
 * The list's status for the Keeper, most urgent row first, and the time its turn has run. Nothing while the
 * list has no row: the dot and the card say why.
 */
export function KeeperProgressTag(props: { readonly facts: KeeperCardFacts; readonly observation: TurnsObservation | null }) {
  const lead = props.facts.kind === 'rows' ? props.facts.rows[0] : undefined
  if (lead === undefined) return null
  const runningSince = lead.statusKind === 'running' ? lead.startedAtMs : null
  return html`
    <span className="pb-keeper-progress" data-tone=${lead.tone} data-testid=${`pb-keeper-progress-${lead.name}`}>
      <span className="pb-keeper-progress-label">${lead.statusLabel}</span>
      ${runningSince !== null && props.observation !== null && html`
        <${KeeperTurnElapsed}
          startedAt=${runningSince}
          observedAt=${props.observation.observedAt}
          live=${props.observation.live}
        />
      `}
    </span>
  `
}

export interface KeeperChipProps {
  readonly name: string
  readonly testId: string
  readonly facts: KeeperCardFacts
  /** The patchbay's read of a member's model turn; null for a Keeper in no group. */
  readonly turn: PatchbayMemberStatus | null
  readonly observation: TurnsObservation | null
  readonly expanded: boolean
  readonly onClick: (event: MouseEvent<HTMLButtonElement>) => void
}

export function KeeperChip(props: KeeperChipProps) {
  const dot = keeperDot(props.facts, props.turn)
  return html`
    <button
      type="button"
      className="pb-member"
      data-status=${dot}
      data-testid=${props.testId}
      aria-expanded=${props.expanded}
      title=${keeperChipTitle(props.name, props.facts, dot)}
      onClick=${props.onClick}
    >
      <span className="pb-dot" data-state=${dot === 'unknown' ? undefined : dot} aria-hidden="true"></span>
      <span className="pb-member-name">${props.name}</span>
      <${KeeperProgressTag} facts=${props.facts} observation=${props.observation} />
    </button>
  `
}
