/**
 * A Keeper's chip on the rack: its name, a dot, and what it is doing now with, while a turn runs, how long it
 * has run. The status and the time are the Lanes list's own card for the Keeper (`KeeperNow`), the same card the
 * Keeper's rack card shows. The list reads the Keepers' turns again on every turn change; the patchbay is read again
 * only when the patchbay changes, so its member status can still say "idle" after a cable woke the Keeper, or
 * "busy" after the turn ended. The dot follows the list wherever the list says whether a turn runs
 * (`listTellsTurn`), and falls back on the patchbay's read of a member only where it does not. A Keeper in no
 * group has no such read, so its dot then says nothing.
 */

import type { MouseEvent } from 'react'
import { html } from '../../lib/html'
import { preventRepeatedEnter } from '../../lib/keyboard'
import { KeeperTurnElapsed, type KeeperTurnsObservation } from '../keepers/turn-elapsed'
import { turnText, type KeeperCardFacts } from './patchbay-keeper-card'
import type { PatchbayMemberStatus } from './patchbay-model'
import './patchbay-keeper-progress.css'

/** What a chip's dot says. `unknown` draws the dot without a colour. */
export type KeeperDot = 'busy' | 'idle' | 'warn' | 'unknown'

export function keeperDot(facts: KeeperCardFacts, turn: PatchbayMemberStatus | null): KeeperDot {
  switch (facts.kind) {
    case 'row':
      if (facts.row.statusKind === 'running') return 'busy'
      return facts.row.tone === 'bad' || facts.row.tone === 'warn' ? 'warn' : 'idle'
    case 'quiet':
      return 'idle'
    case 'unread':
    case 'untold':
      if (turn === null) return 'unknown'
      return turn === 'BUSY' ? 'busy' : 'idle'
  }
}

const UNKNOWN_NOW = '지금 하는 일을 알 수 없어요'

/** The chip's title: the Keeper, what it is doing now in the words its dot follows, and that a press opens its card. */
export function keeperChipTitle(name: string, facts: KeeperCardFacts, turn: PatchbayMemberStatus | null): string {
  const now =
    facts.kind === 'row'
      ? `${facts.row.statusLabel} · ${facts.row.whatText}`
      : facts.kind === 'quiet'
        ? turnText('IDLE')
        : turn === null
          ? UNKNOWN_NOW
          : turnText(turn)
  return `${name} · ${now} · 눌러서 자세히 봐요`
}

/**
 * The list's status for the Keeper and the time its turn has run. Nothing while the list has no card for it:
 * the dot and the rack card say why.
 */
export function KeeperProgressTag(props: {
  readonly facts: KeeperCardFacts
  readonly observation: KeeperTurnsObservation | null
  readonly testId: string
}) {
  if (props.facts.kind !== 'row') return null
  const lead = props.facts.row
  const runningSince = lead.statusKind === 'running' ? lead.startedAtMs : null
  return html`
    <span className="pb-keeper-progress" data-testid=${props.testId}>
      <span className="pb-keeper-progress-label">${lead.statusLabel}</span>
      ${runningSince !== null && props.observation !== null && html`
        <${KeeperTurnElapsed}
          startedAt=${runningSince}
          observedAt=${props.observation.observedAt}
          live=${!props.observation.stale}
        />
      `}
    </span>
  `
}

export function keeperDisclosureProps(
  id: string, expanded: boolean, onClick: (event: MouseEvent<HTMLButtonElement>) => void,
) {
  return {
    'aria-controls': expanded ? id : undefined,
    'aria-expanded': expanded,
    onKeyDown: preventRepeatedEnter,
    onClick: (event: MouseEvent<HTMLButtonElement>) => {
      // A pointer click need not focus a button in WebKit. Record the same
      // opener as a keyboard press, including when it has two representations.
      event.currentTarget.focus({ preventScroll: true })
      onClick(event)
    },
  }
}

export interface KeeperChipProps {
  readonly keeperCardId: string
  readonly name: string
  readonly testId: string
  readonly facts: KeeperCardFacts
  /** The patchbay's read of a member's model turn; null for a Keeper in no group. */
  readonly turn: PatchbayMemberStatus | null
  readonly observation: KeeperTurnsObservation | null
  readonly expanded: boolean
  readonly onClick: (event: MouseEvent<HTMLButtonElement>) => void
}

export function KeeperChip(props: KeeperChipProps) {
  const dot = keeperDot(props.facts, props.turn)
  const title = keeperChipTitle(props.name, props.facts, props.turn)
  // The label names the button, so a screen reader does not read the timer's hint in place of its value.
  return html`
    <button
      type="button"
      className="pb-member"
      data-status=${dot}
      data-testid=${props.testId}
      ...${keeperDisclosureProps(props.keeperCardId, props.expanded, props.onClick)}
      aria-label=${title}
      title=${title}
    >
      <span className="pb-dot" data-state=${dot === 'unknown' ? undefined : dot} aria-hidden="true"></span>
      <span className="pb-member-name">${props.name}</span>
      <${KeeperProgressTag} facts=${props.facts} observation=${props.observation} testId=${`${props.testId}-progress`} />
    </button>
  `
}
