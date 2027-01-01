// A physical gamepad played on a shared machine.
//
// Every gamepad has the same buttons here, those of the masc pad
// (lib/machine_pad_layout), whatever its maker prints on them. Which keys a
// button stands for is the machine's, or the loaded program's own layout.

import { isRecord } from '../../lib/type-guards'

const padButtons = [
  'BTN_SOUTH', 'BTN_EAST', 'BTN_WEST', 'BTN_NORTH', 'BTN_TL', 'BTN_TR', 'BTN_SELECT', 'BTN_START',
  'BTN_DPAD_UP', 'BTN_DPAD_DOWN', 'BTN_DPAD_LEFT', 'BTN_DPAD_RIGHT',
] as const

export type PadButton = typeof padButtons[number]

/** What a button does: [hold] keeps its keys down together for as long as it
    is down, [type] presses them one after another when it goes down. */
export type PadPress = { readonly kind: 'hold' | 'type'; readonly keys: readonly string[] }

export const hold = (...keys: string[]): PadPress => ({ kind: 'hold', keys })

/** What each button does. A button that is not here does nothing. */
export type PadLayout = Readonly<Partial<Record<PadButton, PadPress>>>

// W3C Gamepad, "Remapping": where the standard mapping has each button.
const standardMapping: ReadonlyArray<readonly [index: number, button: PadButton]> = [
  [0, 'BTN_SOUTH'], [1, 'BTN_EAST'], [2, 'BTN_WEST'], [3, 'BTN_NORTH'], [4, 'BTN_TL'], [5, 'BTN_TR'],
  [8, 'BTN_SELECT'], [9, 'BTN_START'],
  [12, 'BTN_DPAD_UP'], [13, 'BTN_DPAD_DOWN'], [14, 'BTN_DPAD_LEFT'], [15, 'BTN_DPAD_RIGHT'],
]

// How far the left stick leans before it is a direction. Past half way a
// diagonal is two of them, and a worn stick at rest is none.
const STICK_LEAN = 0.5

type Pad = Pick<Gamepad, 'mapping' | 'axes'> & { readonly buttons: ReadonlyArray<Pick<GamepadButton, 'pressed'>> }

/** The buttons down on any of [pads]. A pad in another mapping is not read:
    nothing says which of its buttons is which. */
export function buttonsDown(pads: ReadonlyArray<Pad | null>): ReadonlySet<PadButton> {
  const down = new Set<PadButton>()
  for (const pad of pads) {
    if (pad === null || pad.mapping !== 'standard') continue
    for (const [index, button] of standardMapping) if (pad.buttons[index]?.pressed) down.add(button)
    const [across = 0, along = 0] = pad.axes
    if (across < -STICK_LEAN) down.add('BTN_DPAD_LEFT')
    if (across > STICK_LEAN) down.add('BTN_DPAD_RIGHT')
    if (along < -STICK_LEAN) down.add('BTN_DPAD_UP')
    if (along > STICK_LEAN) down.add('BTN_DPAD_DOWN')
  }
  return down
}

const isKeyList = (value: unknown): value is string[] =>
  Array.isArray(value) && value.length > 0 && value.every(key => typeof key === 'string')

/** The layout `GET /api/v1/play/pad` answers; null when it cannot be read. The
    keys of one button are pressed in order, as `POST /api/v1/play/pad` does:
    「0」 and then Enter. */
export function decodePadLayout(value: unknown): PadLayout | null {
  if (!isRecord(value) || !Array.isArray(value.buttons)) return null
  const layout: Partial<Record<PadButton, PadPress>> = {}
  for (const entry of value.buttons as unknown[]) {
    if (!isRecord(entry) || !isKeyList(entry.keys)) return null
    const button = padButtons.find(name => name === entry.button)
    if (button === undefined) return null
    layout[button] = entry.keys.length === 1 ? hold(...entry.keys) : { kind: 'type', keys: entry.keys }
  }
  return layout
}
