/** Opens the connect window over the Models screen, from wherever on it an account is asked for, and keeps what it could no longer say. */

import { signal, type ReadonlySignal } from '@preact/signals-react'
import { sessionEpoch } from '../../../core/auth'
import type { RowOutcome } from './row-state'

export interface Opening {
  /** The service whose row is unfolded to begin with. */
  readonly service: string | null
  /** The account to let in again, first in that row, whether it waits for that or not. */
  readonly account: string | null
}

/** Something that was begun in the window, and came to nothing after that was closed. */
export interface Missed {
  /** As people call it, `null` for an account or a server that is known by another name. */
  readonly service: string | null
  readonly outcome: RowOutcome
}

const open = signal<Opening | null>(null)
const missed = signal<Missed | null>(null)

/** `null` while the window is closed. */
export const connectOpening: ReadonlySignal<Opening | null> = open
export const connectMissed: ReadonlySignal<Missed | null> = missed

export function openConnect(service: string | null = null, account: string | null = null): void {
  missed.value = null
  open.value = { service, account }
}
export function closeConnect(): void {
  open.value = null
}
export function tellMissed(what: Missed): void {
  missed.value = what
}
export function dismissMissed(): void {
  missed.value = null
}

sessionEpoch.subscribe(dismissMissed)
