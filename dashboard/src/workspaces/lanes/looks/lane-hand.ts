/**
 * Lays, moves and switches the lines of the Lanes screen for whichever look is on.
 *
 * `lane-plan.ts` works out what a pull would save, and `lane-save.ts` saves it. This file asks what the plan does not
 * know, holds the line while the server has not answered, and keeps the way back.
 *
 * There is one keeper of moves for each transport and signed-in person, and it lives outside React. A room joins it
 * while a look is on the stage, and tells it what was read. A save that ends without a room is told by the shell.
 */

import { batch, signal } from '@preact/signals-react'
import { authSession, currentSessionEpoch, isEpochCurrent } from '../../../core/auth'
import { unsavedPatch } from '../../../patchbay/patchbay-drafts'
import type { PatchbayPatch } from '../../../patchbay/patchbay-model'
import { clonePatch } from '../patchbay-rack-helpers'
import type { PatchbayTransport } from '../../../patchbay/patchbay-relay'
import type { LaneFacts } from './lane-line'
import type { LaneMoves, MoveQuestion, MoveWords } from './lane-moves'
import { CHANGED_ELSEWHERE, planConnect, planMove, planSwitch, planUnplug, type Answers, type Plan, type PlanSave } from './lane-plan'
import { createFlowSaves, type SaveEnd } from './lane-save'
import { createLaneWords, type UndoOver } from './lane-words'
import type { LineGrip, Thing } from '../../../flow-views/look'
import type { FlowScene } from '../../../flow-views/scene'

/** What a room has read, for the plans. */
export type LaneKnown = Pick<LaneFacts, 'patches' | 'isAdmin' | 'canWrite' | 'keeperOwners' | 'keepers'>

export interface KeptMoves extends LaneMoves {
  readonly know: (known: LaneKnown) => void
  /** A look is on the stage until the answer is called. `reread` resolves when the newest flows were told to `know`. */
  readonly join: (reread: () => Promise<void>) => () => void
}

/** One pull or press, made into a plan again after each answer. */
interface Move {
  readonly at: Thing
  /** The Keeper the line leads to. Null for a switch, and for a line that is taken out. */
  readonly keeper: string | null
  /** Null while the move has not come to one. */
  readonly flow: string | null
  /** Held while the move is saved, besides the flow: a sender's second pull would make a second new flow. */
  readonly sender: string | null
  /** Where a move of the switch puts it. Null for every other move. */
  readonly switchTo: boolean | null
  readonly plan: (facts: LaneFacts, answers: Answers) => Plan
}

/** The preview and the action must ask about the very same line. */
function lineMove(from: LineGrip, keeper: string): Move {
  const at = { kind: 'keeper', id: keeper } as const
  if (from.kind === 'end') return {
    at, keeper, flow: from.flow, sender: null, switchTo: null,
    plan: (now, answers) => planMove(now, from.flow, from.end, keeper, answers),
  }
  return {
    at, keeper, switchTo: null,
    ...(from.kind === 'flow' ? { flow: from.id, sender: null } : { flow: null, sender: from.key }),
    plan: (now, answers) => planConnect(now, from, keeper, answers),
  }
}

interface Stage {
  readonly reread: () => Promise<void>
  readonly gone: Promise<'gone'>
}

const SAVING = '앞의 변경을 저장하고 있습니다'
const NOTHING_KNOWN: LaneKnown = { patches: null, isAdmin: false, canWrite: false, keeperOwners: new Map(), keepers: new Set() }
const nameOf = (flow: PatchbayPatch) => flow.name.trim() || flow.id

export function createLaneMoves(transport: PatchbayTransport, reader: string | null): KeptMoves {
  const known = signal(NOTHING_KNOWN)
  const laying = signal<FlowScene['laying']>([])
  const question = signal<MoveQuestion | null>(null)
  const switching = signal<ReadonlyMap<string, boolean>>(new Map())
  let stage: Stage | null = null
  /** Stays after its look went: the list and the rack show what the tab holds. */
  let askTab: (() => void) | null = null
  /** Ids of flows, and keys of senders whose first flow is being made. */
  const saving = new Set<string>()
  /** The flows that were told last. `known` can be ahead of them by what was saved and could not be read again. */
  let told: LaneKnown['patches'] = null
  const refusedIds = new Set<string>()

  const flowNow = (id: string) => known.peek().patches?.patches.find((patch) => patch.id === id)

  const { words, canUndo, say, unsay, dismiss, clear } = createLaneWords(
    () => known.value.canWrite ? known.value.patches : null, () => stage !== null,
  )
  const flowOf = (patch: PatchbayPatch): NonNullable<MoveWords['flow']> => ({ id: patch.id, name: nameOf(patch) })
  const refuse = (at: Thing, text: string, id: string | null) => {
    const flow = id === null ? undefined : flowNow(id)
    say({ at, text, why: null, tone: 'refused', undo: null, flow: flow === undefined ? null : flowOf(flow) })
  }

  const facts = (): LaneFacts => {
    const draft = unsavedPatch()
    return { ...known.peek(), reader, takenIds: [...refusedIds, ...saving, ...(draft === undefined ? [] : [draft.patch.id])] }
  }

  /** Why nothing may be saved over this flow right now. */
  const heldBack = (key: string): string | null => {
    if (saving.has(key)) return SAVING
    return unsavedPatch()?.patch.id === key ? '랙에 저장하지 않은 편집이 있습니다' : null
  }

  const lay = (flow: string, keeper: string): (() => void) => {
    const line = { flow, keeper }
    laying.value = [...laying.peek(), line]
    return () => { laying.value = laying.peek().filter((other) => other !== line) }
  }

  /** The room reads for everybody on the page. When it goes before it has read, or is not there, this reads itself. */
  const readAgain = async (): Promise<boolean> => {
    const epoch = currentSessionEpoch()
    // The look goes with the person, and what the next one may read is not for these moves.
    while (isEpochCurrent(epoch)) {
      const room = stage
      if (room !== null) {
        const { patches: before } = known.peek()
        if (await Promise.race([room.reread(), room.gone]) === 'gone') continue
        const { patches } = known.peek()
        return patches !== null && patches !== before
      }
      // The tab reads for the list, and for the look that comes back. This one is for the words of the shell.
      askTab?.()
      const read = await transport.loadSnapshot(new AbortController().signal)
      // A room that came meanwhile may show older flows than these, so it reads too.
      if (stage !== null) continue
      if (read.ok) known.value = { ...known.peek(), patches: read.value }
      return read.ok
    }
    return false
  }

  const keep = (saved: PatchbayPatch) => {
    const { patches } = known.peek()
    if (patches === null) return
    const held = patches.patches.some(({ id }) => id === saved.id)
    const flows = held ? patches.patches.map((patch) => (patch.id === saved.id ? saved : patch)) : [...patches.patches, saved]
    known.value = { ...known.peek(), patches: { ...patches, patches: flows } }
  }
  const { save, remove } = createFlowSaves({ transport, flowNow, readAgain, keep })

  const switched = (flow: string, on: boolean | null) => {
    const next = new Map(switching.peek())
    if (on === null) next.delete(flow)
    else next.set(flow, on)
    switching.value = next
  }
  /** After a save, what the hand did to the switch meanwhile. `saved` is where the save itself put it, if it did. */
  const switchOn = (flow: string, saved: boolean | null) => {
    const on = switching.peek().get(flow)
    if (on === undefined) return
    if (on === (saved ?? flowNow(flow)?.enabled)) switched(flow, null)
    else start(switchMove(flow, on), {})
  }

  /** Says what was done, with the save that takes it back. */
  const sayDone = (at: Thing, text: string, before: PatchbayPatch | null, saved: PatchbayPatch) => {
    const { revision } = saved
    const flow = flowOf(saved)
    if (revision === undefined) { say({ at, flow, text, why: null, tone: 'done', undo: null }); return }
    const undoOver: UndoOver = { flow: saved.id, revision, needs: before === null ? 'deletable' : 'editable' }
    const undo = () => {
      if (!canUndo(undoOver)) return
      const again = (reason: string, why: string | null) => say({ at, flow, text: reason, why, tone: 'refused', undo }, undoOver)
      const held = heldBack(saved.id)
      if (held !== null) { again(held, null); return }
      saving.add(saved.id)
      unsay(saved.id)
      const back = before === null
        ? remove(saved, revision)
        : save({ ...clonePatch(before), editBase: { current: saved } }, false, revision)
      void back.finally(() => { saving.delete(saved.id) }).then((end) => batch(() => {
        if (end.kind === 'saved') {
          say({ at, flow, text: '되돌렸습니다.', why: null, tone: 'done', undo: null })
          switchOn(saved.id, null)
          return
        }
        switched(saved.id, null)
        if (end.kind === 'refused') again(end.words, end.why)
      }))
    }
    say({ at, flow, text, why: null, tone: 'done', undo }, undoOver)
  }

  const carryOut = async (move: Move, answers: Answers, plan: PlanSave) => {
    const { before, next, done } = plan
    const locks = before === null && move.sender !== null ? [next.id, move.sender] : [next.id]
    for (const key of locks) saving.add(key)
    // A new flow is not in the scene yet, so there is nothing for the line to leave from.
    const release = before !== null && move.keeper !== null ? lay(next.id, move.keeper) : null
    unsay(next.id)
    let end: SaveEnd = { kind: 'left' }
    try {
      end = await save(next, before === null, before?.revision)
    } finally {
      for (const key of locks) saving.delete(key)
      batch(() => {
        release?.()
        if (end.kind === 'saved') {
          sayDone(move.at, done, before, end.patch)
          switchOn(next.id, move.switchTo)
          return
        }
        // Nothing more is tried over a flow that could not be saved: the switch goes back, and the words say why.
        switched(next.id, null)
        if (end.kind === 'refused') say({ at: move.at, flow: flowOf(next), text: end.words, why: end.why, tone: 'refused', undo: null })
      })
    }
    if (end.kind === 'id_taken') {
      refusedIds.add(end.id)
      start(move, answers)
    }
  }

  const start = (move: Move, answers: Answers) => {
    const no = (why: string, flow: string | null) => {
      if (move.switchTo !== null && flow !== null) switched(flow, null)
      refuse(move.at, why, flow)
    }
    // While a save of this flow runs, a plan made from what was read before it would say what is no longer so.
    const busy = move.flow === null ? null : heldBack(move.flow)
    if (busy !== null) { no(busy, move.flow); return }
    const plan = move.plan(facts(), answers)
    if (plan.kind === 'no') { no(plan.words, move.flow); return }
    const flow = plan.kind === 'ask' ? plan.flow : plan.before?.id ?? null
    const key = flow ?? move.sender
    const held = key === null ? null : heldBack(key)
    if (held !== null) { no(held, flow); return }
    if (plan.kind === 'save') { void carryOut(move, answers, plan); return }
    // Every answer was given before the look went. Another question means that the flows are others by now.
    if (stage === null) { no(CHANGED_ELSEWHERE, flow); return }

    const release = plan.flow !== null && move.keeper !== null ? lay(plan.flow, move.keeper) : null
    const close = (): boolean => {
      if (question.peek() !== asked) return false
      question.value = null
      release?.()
      return true
    }
    const asked: MoveQuestion = {
      at: move.at, text: plan.text, confirm: plan.confirm, options: plan.options,
      answer: (ids) => batch(() => { if (close() && ids.length > 0) start(move, { ...plan.answers, [plan.key]: ids }) }),
      cancel: () => batch(close),
    }
    question.value = asked
  }

  const switchMove = (flow: string, on: boolean): Move => ({
    at: { kind: 'flow', id: flow }, keeper: null, flow, sender: null, switchTo: on, plan: (now) => planSwitch(now, flow, on),
  })

  /** A new pull puts the open question away: the hand has moved on. */
  const begin = (move: Move) => batch(() => {
    question.peek()?.cancel()
    start(move, {})
  })

  let asked: { readonly from: LaneKnown; readonly refusals: Map<string, string | null> } | null = null
  const refusal: LaneMoves['refusal'] = (from, keeper) => {
    const now = known.peek()
    if (asked === null || asked.from !== now) asked = { from: now, refusals: new Map() }
    const origin = from.kind === 'flow' ? from.id : from.kind === 'end' ? from.flow : from.key
    const key = JSON.stringify([from.kind, origin, from.kind === 'end' ? from.end : null, keeper])
    let answer = asked.refusals.get(key)
    if (answer === undefined) {
      const plan = lineMove(from, keeper).plan(facts(), {})
      answer = plan.kind === 'no' ? plan.words : null
      asked.refusals.set(key, answer)
    }
    return heldBack(origin) ?? answer
  }

  return {
    laying, question, words, switching, refusal,
    know: (next) => {
      known.value = next.patches === told ? { ...next, patches: known.peek().patches } : next
      told = next.patches
    },
    join: (reread) => {
      let leave = () => {}
      const mine: Stage = { reread, gone: new Promise((resolve) => { leave = () => resolve('gone') }) }
      stage = mine
      askTab = () => { void reread() }
      return () => {
        leave()
        if (stage !== mine) return
        stage = null
        batch(() => {
          question.peek()?.cancel()
          clear()
        })
      }
    },
    dismissWords: dismiss,
    connect: (from, keeper) => begin(lineMove(from, keeper)),
    move: (flow, end, keeper) => begin(lineMove({ kind: 'end', flow, end }, keeper)),
    unplug: (flow, from, to) => begin({
      at: { kind: 'flow', id: flow }, keeper: null, flow, sender: null, switchTo: null,
      plan: (now, answers) => planUnplug(now, flow, from, to, answers),
    }),
    switchFlow: (flow, on) => batch(() => {
      switched(flow, on)
      // The switch stands where the hand put it, and the save that runs is followed by the one it asks for.
      if (saving.has(flow)) question.peek()?.cancel()
      else begin(switchMove(flow, on))
    }),
  }
}

const kept = new WeakMap<PatchbayTransport, { readonly epoch: number; readonly moves: KeptMoves }>()

/** The moves of the person who is signed in now. Another person, role or workspace begins with none. */
export function laneMovesFor(transport: PatchbayTransport): KeptMoves {
  const epoch = currentSessionEpoch()
  const now = kept.get(transport)
  if (now?.epoch === epoch) return now.moves
  const session = authSession.peek()
  const moves = createLaneMoves(transport, session.kind === 'signed_in' ? session.accountId : null)
  kept.set(transport, { epoch, moves })
  return moves
}
