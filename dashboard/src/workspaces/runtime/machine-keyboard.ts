// The one keyboard a person plays every shared machine with.
//
// The screen hands it each key that goes down or up and posts what it gives
// back to the machine's press route. A program either watches the keys and is
// told how long each was down, or waits for characters and is given them in
// order. Which of the two is decided here and nowhere else: another machine is
// another entry in [machines].

import { hold, type PadLayout } from './machine-gamepad'
import { HeldKeys, type Hand, type KeyMove, type KeyTurn } from './machine-held-keys'
import { isRecord } from '../../lib/type-guards'

/** The body of `POST /api/v1/dos/press`: keys one after another. */
export type TypedMove = { readonly keys: readonly string[] }

// What was done on the keys, and how it goes out.
interface Keys {
  /** [id] names the physical key or button, which a later [up] gives again. */
  down(hand: Hand, id: string, key: string, at: number): void
  /** Each of [keys] down and up again, one after another. */
  inTurn(keys: readonly string[], at: number): void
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

  inTurn(keys: readonly string[]): void {
    this.typed.push(...keys)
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

/** A key that is down with others: the browser's name for it, and the machine's. */
export type Modifier = { readonly name: string; readonly label: string; readonly key: string }

type Machine = {
  /** Whether its programs watch the keys, until a frame says so itself. */
  readonly watchesKeys: boolean
  readonly modifiers: readonly Modifier[]
  /** What a gamepad's buttons stand for in a program that watches the keys and
      has no layout of its own. */
  readonly pad: PadLayout
}

const shift: Modifier = { name: 'Shift', label: 'Shift', key: 'shift' }
const ctrl: Modifier = { name: 'Control', label: 'Ctrl', key: 'ctrl' }

const directions = {
  BTN_DPAD_UP: hold('up'), BTN_DPAD_DOWN: hold('down'), BTN_DPAD_LEFT: hold('left'), BTN_DPAD_RIGHT: hold('right'),
} satisfies PadLayout

const machines = {
  // A DOS program says with each frame how it takes keys. Its games had no
  // button in common, but most use a modifier or the space bar.
  dos: {
    watchesKeys: false, modifiers: [shift, ctrl, { name: 'Alt', label: 'Alt', key: 'alt' }],
    pad: {
      ...directions, BTN_SOUTH: hold('space'), BTN_EAST: hold('alt'), BTN_WEST: hold('ctrl'), BTN_NORTH: hold('up'),
      BTN_TL: hold('shift'), BTN_TR: hold('shift'), BTN_START: hold('return'), BTN_SELECT: hold('esc'),
    },
  },
  // An MSX program reads the key matrix, or the joystick in port 1. The arrows
  // are both at once; a game fires with the space bar or trigger A.
  msx: {
    watchesKeys: true, modifiers: [shift, ctrl, { name: 'Alt', label: 'GRAPH', key: 'graph' }],
    pad: {
      ...directions, BTN_SOUTH: hold('space', 'trigger_a'), BTN_EAST: hold('trigger_b'), BTN_WEST: hold('graph'),
      BTN_TL: hold('shift'), BTN_TR: hold('ctrl'), BTN_START: hold('return'), BTN_SELECT: hold('esc'),
    },
  },
} satisfies Record<string, Machine>

// A program that waits for characters is a menu to walk or a question to answer.
const menuPad: PadLayout = {
  ...directions, BTN_SOUTH: hold('return'), BTN_EAST: hold('esc'), BTN_NORTH: hold('y'), BTN_WEST: hold('n'),
  BTN_START: hold('space'),
}

const noModifiers: readonly Modifier[] = []

export class MachineKeyboard implements Keys {
  private readonly typed = new TypedKeys()
  private readonly held = new HeldKeys()
  private watches: boolean

  constructor(private readonly machine: Machine) {
    this.watches = machine.watchesKeys
  }

  /** The modifiers that are keys of their own: none of them types a character. */
  get modifiers(): readonly Modifier[] {
    return this.watches ? this.machine.modifiers : noModifiers
  }

  /** What a gamepad's buttons stand for when the program has no layout. */
  get pad(): PadLayout {
    return this.watches ? this.machine.pad : menuPad
  }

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

  inTurn(keys: readonly string[], at: number): void {
    if (this.watches) this.held.inTurn(keys, at)
    else this.typed.inTurn(keys)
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

export const newKeyboard = (machine: keyof typeof machines) => new MachineKeyboard(machines[machine])

/** An input can have reached the guest even if its save failed. Never
    replay the confirmed prefix. Null means the reply cannot establish it. */
export type PressResult = {
  taken: number
  saveIssue: 'failed' | 'unconfirmed' | null
}

function accepted(answer: unknown): answer is Record<string, unknown> {
  return isRecord(answer) && answer.ok === true && !('error' in answer)
    && !('effect_disposition' in answer) && !('auth_error_code' in answer)
}

export function controllerReleased(answer: unknown): boolean {
  return accepted(answer) && isRecord(answer.data) && !('error' in answer.data)
    && !('keys_pressed' in answer.data) && answer.data.controller === null
}

function saveIssue(data: Record<string, unknown>, required: boolean): PressResult['saveIssue'] {
  const { unsaved, autosave } = data
  if ((Array.isArray(unsaved) && unsaved.length > 0) || (isRecord(autosave) && autosave.saved === false)) return 'failed'
  if (!Array.isArray(unsaved)) return 'unconfirmed'
  if (autosave === undefined && !required) return null
  return isRecord(autosave) && autosave.saved === true && !('error' in autosave) ? null : 'unconfirmed'
}

export function holdReleaseResult(id: string, answer: unknown): PressResult | null {
  if (!accepted(answer) || !isRecord(answer.data) || 'error' in answer.data
      || answer.data.hold_id !== id || answer.data.keys_pressed !== 0 || answer.data.steps_run !== 0) return null
  return { taken: 0, saveIssue: saveIssue(answer.data, true) }
}

export function pressResult(
  machine: keyof typeof machines, move: KeyMove | TypedMove, answer: unknown, holdId?: string,
): PressResult | null {
  if (!accepted(answer)) return null
  // MSX acknowledges the entire move. DOS reports even a single press.
  if (machine === 'msx') return { taken: move.keys.length, saveIssue: null }
  if (!isRecord(answer.data) || 'error' in answer.data || answer.data.hold_id !== holdId) return null
  const { keys_pressed: taken } = answer.data
  if (typeof taken !== 'number' || !Number.isSafeInteger(taken) || taken < 1 || taken > move.keys.length) return null
  // A timed DOS move is one chord or a sequence committed together.
  // Never retry part of a chord as ordinary text.
  if ('hold_frames' in move && taken !== move.keys.length) return null
  // A continuing hold can defer its autosave, as can a machine that exited.
  return { taken, saveIssue: saveIssue(answer.data, false) }
}
