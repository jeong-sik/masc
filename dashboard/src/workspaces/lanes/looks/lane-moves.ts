/**
 * What the screen does with a line a hand laid, moved or switched, on behalf of every look.
 *
 * A look says where a line should lead (`LookHand`). `lane-hand.ts` finds out what has to be asked, saves the flow
 * and keeps the way back. `look-frame.ts` draws the question, the words and the undo beside the thing they are about.
 */

import type { ReadonlySignal } from '@preact/signals-react'
import type { LineGrip, LineStart, Thing } from '../../../flow-views/look'
import type { FlowScene } from '../../../flow-views/scene'

/** One question before a save. The frame hangs it beside `at`. */
export interface MoveQuestion {
  readonly at: Thing
  readonly text: string
  /** The button that ends a question with several answers. None is ticked at first. Null when one option is the answer. */
  readonly confirm: string | null
  /** Sender addresses group the options. Two installations may have the same title. */
  readonly options: readonly {
    readonly id: string
    readonly label: string
    readonly detail: string | null
    readonly group?: { readonly key: string; readonly title: string }
  }[]
  readonly answer: (ids: readonly string[]) => void
  readonly cancel: () => void
}

type Option = MoveQuestion['options'][number]

/** Sort and render from the same address grouping. Titles are display text only. */
export function groupOptions(options: readonly Option[]) {
  const groups = new Map<string | null, { sender: Option['group']; options: Option[] }>()
  for (const option of options) {
    const address = option.group?.key ?? null
    const group = groups.get(address)
    if (group) group.options.push(option)
    else groups.set(address, { sender: option.group, options: [option] })
  }
  return [...groups.values()]
}

/** What came of a move, in the screen's words. */
export interface MoveWords {
  /** Stays the same while only the undo goes. */
  readonly id: number
  readonly at: Thing
  /** The flow they are about. Null when the move had not come to one. */
  readonly flow: { readonly id: string; readonly name: string } | null
  readonly text: string
  readonly tone: 'done' | 'refused'
  /** What the server said, in its own language. Null when it said nothing more. */
  readonly why: string | null
  /** Saves the flow as it was before. Null when there is nothing to take back. */
  readonly undo: (() => void) | null
}

export interface LaneMoves {
  readonly laying: ReadonlySignal<FlowScene['laying']>
  readonly question: ReadonlySignal<MoveQuestion | null>
  /** The oldest first, and of each flow the last. */
  readonly words: ReadonlySignal<readonly MoveWords[]>
  readonly dismissWords: (id: number) => void
  /** Where the hand put the switch of a flow, until the server has answered. */
  readonly switching: ReadonlySignal<ReadonlyMap<string, boolean>>
  readonly refusal: (from: LineGrip, keeper: string) => string | null
  readonly connect: (from: LineStart, keeper: string) => void
  readonly move: (flow: string, end: string, keeper: string) => void
  /** Takes what one module of a flow sends to one other (`SceneEnd.key`) out of it. */
  readonly unplug: (flow: string, from: string, to: string) => void
  readonly switchFlow: (flow: string, on: boolean) => void
}
