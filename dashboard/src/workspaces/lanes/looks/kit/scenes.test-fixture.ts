/** Small made-up scenes for tests. */

import type { LanesScene, SceneEnd, SceneFlow, SceneKeeper } from '../scene'

export const NOW = 1_800_000_000

export const keeper = (name: string, more: Partial<SceneKeeper> = {}): SceneKeeper => ({
  name, group: null, activity: 'idle', turnStartedAt: null, doing: null, tool: null, task: null, tail: null,
  backlog: 0, queued: [], scheduled: null, contextPct: null, turns: null, ...more,
})
export const working = (name: string, backlog = 0): SceneKeeper => keeper(name, { activity: 'turning', turnStartedAt: NOW - 60, backlog })
export const end = (name: string, keepers: readonly string[] = [name]): SceneEnd => ({ key: `keeper:${name}`, kind: 'keeper', title: name, keepers })

/** A flow that brought so many to each of these Keepers. */
export function flow(id: string, tint: number, reached: readonly (readonly [string, number | null])[]): SceneFlow {
  const passage = (delivered: number | null) => ({ day: null, delivered, lastAt: null, waiting: null, lost: null })
  const sum = reached.reduce((all, [, n]) => all + (n ?? 0), 0)
  return {
    id, name: `flow ${id}`, description: '', on: true, owner: 'shared', canChange: true, holdsRules: false, tint, ...passage(sum),
    lines: reached.map(([name, n]) => ({ id: `${id}/${name}`, from: end('sender'), to: end(name), carries: [], silent: [], wakes: [], ...passage(n) })),
    receivers: reached.map(([name, n]) => ({ end: end(name), ...passage(n) })),
  }
}

export const scene = (keepers: readonly SceneKeeper[], flows: readonly SceneFlow[], more: Partial<LanesScene> = {}): LanesScene => ({
  dayStartsAt: NOW - 86_400, keepers, groups: [], flows, asks: [], diskPct: null, laying: [], ...more,
})
