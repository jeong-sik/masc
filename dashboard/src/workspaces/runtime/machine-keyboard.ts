// The one keyboard a person plays every shared machine with.
//
// The screen hands it each key that goes down or up and posts what it gives
// back to the machine's press route. How a machine takes keys is decided here
// and nowhere else: another machine is another entry in [keyboards].

import { HeldKeys, type Hand, type KeyMove, type KeyTurn } from './machine-held-keys'
import { isRecord } from '../../lib/type-guards'

/** The body of `POST /api/v1/dos/press`: keys one after another. */
export type TypedMove = { readonly keys: readonly string[] }

export interface MachineKeyboard {
  /** [id] names the physical key or button, which a later [up] gives again. */
  down(hand: Hand, id: string, key: string, at: number): void
  /** Whether the key going up leaves something to send. */
  up(hand: Hand, id: string, at: number): boolean
  /** Every key [hand] holds goes up; without a hand, every key. Answers as [up]. */
  letGo(at: number, hand?: Hand): boolean
  /** Forgets what was not sent, and the keys still down with it. */
  clear(): void
  readonly idle: boolean
  /** The presses of which nothing went out yet, oldest first. */
  waiting(): string[]
  /** What to send at [at]. A move is taken: the next call goes on after it. */
  next(at: number): KeyTurn<KeyMove | TypedMove>
}

// [max_items] of masc_dos_press's keys.
const CALL_KEYS = 64

// The DOS press route takes keys without a length. Those made while a call is
// on its way go out together in the next one, or each would wait for the
// answer to the one before it.
export class TypedKeys implements MachineKeyboard {
  private typed: string[] = []

  down(_hand: Hand, _id: string, key: string): void {
    this.typed.push(key)
  }

  up(): boolean {
    return false
  }

  letGo(): boolean {
    return false
  }

  clear(): void {
    this.typed = []
  }

  get idle(): boolean {
    return this.typed.length === 0
  }

  waiting(): string[] {
    return [...this.typed]
  }

  next(): KeyTurn<TypedMove> {
    if (this.idle) return { kind: 'idle' }
    return { kind: 'move', move: { keys: this.typed.splice(0, CALL_KEYS) } }
  }
}

const keyboards = {
  dos: () => new TypedKeys(),
  msx: () => new HeldKeys(),
} satisfies Record<string, () => MachineKeyboard>

export const newKeyboard = (machine: keyof typeof keyboards): MachineKeyboard => keyboards[machine]()

/** An input can have reached the guest even if its save failed. Never
    replay the confirmed prefix. Null means the reply cannot establish it. */
export type PressResult = {
  taken: number
  saveIssue: 'failed' | 'unconfirmed' | null
}

export function pressResult(move: KeyMove | TypedMove, answer: unknown): PressResult | null {
  if (!isRecord(answer) || answer.ok !== true) return null
  // MSX acknowledges the entire move. DOS reports even a single press.
  if ('hold_frames' in move) return { taken: move.keys.length, saveIssue: null }
  if (!isRecord(answer.data)) return null
  const { keys_pressed: taken, unsaved, autosave } = answer.data
  if (typeof taken !== 'number' || !Number.isSafeInteger(taken) || taken < 1 || taken > move.keys.length) return null
  if ((Array.isArray(unsaved) && unsaved.length > 0) || (isRecord(autosave) && autosave.saved === false)) {
    return { taken, saveIssue: 'failed' }
  }
  // No autosave is attempted once the program has exited.
  if (!Array.isArray(unsaved) || (autosave !== undefined && !(isRecord(autosave) && autosave.saved === true))) {
    return { taken, saveIssue: 'unconfirmed' }
  }
  return { taken, saveIssue: null }
}
