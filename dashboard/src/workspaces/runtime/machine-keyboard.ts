// The one keyboard a person plays every shared machine with.
//
// The screen hands it each key that goes down or up and posts what it gives
// back to the machine's press route. A program either watches the keys and is
// told how long each was down, or waits for characters and is given them in
// order. Which of the two is decided here and nowhere else: another machine is
// another entry in [watchesKeys].

import { HeldKeys, type Hand, type KeyMove, type KeyTurn } from './machine-held-keys'
import { isRecord } from '../../lib/type-guards'

/** The body of `POST /api/v1/dos/press`: keys one after another. */
export type TypedMove = { readonly keys: readonly string[] }

// What was done on the keys, and how it goes out.
interface Keys {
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

// For a program that waits for characters, each press call runs until the
// program is ready again, whatever that takes. Keys made while a call is on its
// way go out together in the next one, or each would wait for the answer to the
// one before it.
export class TypedKeys implements Keys {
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

export class MachineKeyboard implements Keys {
  private readonly typed = new TypedKeys()
  private readonly held = new HeldKeys()

  constructor(private watches: boolean) {}

  /** Another program can take keys the other way. What was made for the one
      before it still goes out first, and no key stays down for it. */
  follow(watches: boolean, at: number): void {
    if (watches === this.watches) return
    this.watches = watches
    if (!watches) this.held.letGo(at)
  }

  down(hand: Hand, id: string, key: string, at: number): void {
    if (this.watches) this.held.down(hand, id, key, at)
    else this.typed.down(hand, id, key)
  }

  up(hand: Hand, id: string, at: number): boolean {
    return this.held.up(hand, id, at)
  }

  letGo(at: number, hand?: Hand): boolean {
    return this.held.letGo(at, hand)
  }

  clear(): void {
    this.typed.clear()
    this.held.clear()
  }

  get idle(): boolean {
    return this.typed.idle && this.held.idle
  }

  waiting(): string[] {
    return this.inOrder().flatMap(keys => keys.waiting())
  }

  next(at: number): KeyTurn<KeyMove | TypedMove> {
    const [earlier, later] = this.inOrder()
    return earlier.idle ? later.next(at) : earlier.next(at)
  }

  private inOrder(): readonly [Keys, Keys] {
    return this.watches ? [this.typed, this.held] : [this.held, this.typed]
  }
}

// An MSX program reads the key matrix. A DOS program says which it does with
// each frame, and waits for characters until it has.
const watchesKeys = { dos: false, msx: true } satisfies Record<string, boolean>

export const newKeyboard = (machine: keyof typeof watchesKeys) => new MachineKeyboard(watchesKeys[machine])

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
