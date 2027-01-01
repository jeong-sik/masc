import { receiverOf, senderOf, type ParsedModuleAddr } from '../lib/patchbay-address'
import type { PatchbayCable } from './patchbay-model'

/** Keep an undecided cable visible without assigning it to any named Goal. */
export const unreadGroupGoals = Symbol('unread group goals')
export type FilterGoal = string | typeof unreadGroupGoals

/** A null entry means a signal with no Goal also uses this cable. Hiding all named Goals must leave it. */
export type SignalGoal = FilterGoal | null

/** Follow signals forward inside one patch. A Keeper or group can send unrelated events, so only
 * utility outputs without an explicit Goal forward what came in. Visit each utility once per Goal,
 * even when several paths converge or a cable leads back to an earlier gate. */
export function followCableGoals(
  cables: readonly PatchbayCable[],
  selections: ReadonlyMap<PatchbayCable, readonly FilterGoal[]>,
  related?: (cable: PatchbayCable, from: ParsedModuleAddr | null, to: ParsedModuleAddr | null) => readonly string[],
): ReadonlyMap<PatchbayCable, readonly SignalGoal[]> {
  type Output = { readonly to: ParsedModuleAddr | null; readonly goals: SignalGoal[] }
  const outputs = new Map<string, Output[]>()
  const seen = new Map<string, Set<SignalGoal>>()
  const pending: { at: string; goal: SignalGoal }[] = []
  function receive(to: ParsedModuleAddr | null, goal: SignalGoal) {
    if (to?.kind !== 'utility') return
    const known = seen.get(to.id) ?? new Set<SignalGoal>()
    if (known.has(goal)) return
    known.add(goal)
    seen.set(to.id, known)
    pending.push({ at: to.id, goal })
  }
  function add(source: string | null, to: ParsedModuleAddr | null, goals: SignalGoal[]) {
    if (source !== null) {
      const next = outputs.get(source) ?? []
      next.push({ to, goals })
      outputs.set(source, next)
    } else if (goals.length === 0) receive(to, null)
    for (const goal of goals) receive(to, goal)
  }
  function follow() {
    // New arrivals extend this queue. Collect every output first so file order never affects reach.
    for (const { at, goal } of pending) {
      for (const { to, goals } of outputs.get(at) ?? []) {
        if (!goals.includes(goal)) goals.push(goal)
        receive(to, goal)
      }
    }
  }
  const links = new Map<PatchbayCable, SignalGoal[]>()
  for (const cable of cables) {
    const from = senderOf(cable.fromJack), to = receiverOf(cable.toJack)
    const ids = selections.get(cable) ?? (from?.kind === 'goal' ? [from.id] : undefined)
    const goals: SignalGoal[] = ids ? [...ids] : Array.from(related?.(cable, from, to) ?? [])
    // An explicitly empty selector must not inject a goal-less event.
    if (!ids || ids.length > 0) add(from?.kind === 'utility' && !ids ? from.id : null, to, goals)
    links.set(cable, goals)
  }
  follow()
  return links
}
