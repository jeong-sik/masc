import { moduleAddrKey } from '../../../lib/patchbay-address'
import { parseOutJack, shortJackLabel, type PatchbayCable } from '../../../patchbay/patchbay-model'
import { events, type Signal } from '../recipes/catalog'
import { examplePaths, type Availability, type ExampleState } from '../recipes/example-paths'
import type { Ports } from '../recipes/ports'
import type { Composition, Route } from '../recipes/wiring'

export interface CourseEvent {
  readonly from: string
  readonly signal: Signal
}

export function signalLabel({ from, signal }: CourseEvent, ports: Ports) {
  const label = shortJackLabel(from, ports.names)
  return signal === 'reviews' || signal === 'output' || signal === 'acted' ? `${events[signal]} · ${label}` : label
}

// Also offer sibling signals on the very same example module. Some, such
// as a stalled rejection, can ring a cable without its own dedicated jack.
export function courseEvents(routes: readonly Route[], ports: Ports) {
  const offered = new Map<string, CourseEvent>()
  const owners = new Set<string>()
  for (const { source, signal } of routes) {
    offered.set(source, { from: source, signal })
    owners.add(moduleAddrKey(parseOutJack(source)!.owner))
  }
  for (const [signal, outputs] of ports.from) {
    for (const { value: from } of outputs) {
      if (!offered.has(from) && owners.has(moduleAddrKey(parseOutJack(from)!.owner))) {
        offered.set(from, { from, signal })
      }
    }
  }
  return offered
}

export type PathState = ExampleState | 'other' | 'upstream'

/** Trace one immutable event. The Switch input is a real cable with its
 * own decision. Its arms are answers, the input itself never is. */
export function traceEvent(built: Composition, ports: Ports, event: CourseEvent, goal: string | null, availability: Availability) {
  const paths = examplePaths(built, ports, event.from)
  const decide = paths.decide(availability, new Map())
  const stateOf = (cable: PatchbayCable): PathState => {
    if (!paths.input.includes(cable)) return 'other'
    const entry = paths.parent.get(cable.id)
    if (entry && decide(entry, goal) !== 'open') return 'upstream'
    return decide(cable, goal)
  }
  const entry = built.verdictSplit?.input
  const rows = built.added.filter(c => c.id !== entry?.id).map(cable => ({
    cable, role: built.labels.get(cable.id)!, state: stateOf(cable),
  }))
  return {
    from: event.from, signal: event.signal, goal, availability, rows, linked: paths.linked,
    incoming: new Set(paths.input.map(c => c.fromJack)),
    switchInput: entry ? { cable: entry, state: stateOf(entry) } : null,
  }
}
