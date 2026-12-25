/** What is lit. Pointing at a thing leaves only what touches it. */

import type { Thing } from '../look'
import type { LanesScene, SceneAsk } from '../scene'
import { flowOf, type Pull } from './hand'

export interface Lighting {
  /** Nothing is pointed at: everything is lit. */
  readonly whole: boolean
  readonly flow: (id: string) => boolean
  readonly keeper: (name: string) => boolean
  /** A line of this flow to a module where these Keepers stand. */
  readonly line: (flow: string, keepers: readonly string[]) => boolean
  readonly ask: (ask: SceneAsk) => boolean
  /** The Keeper that the line in the hand would lead to. */
  readonly near: string | null
}

const always = () => true
const WHOLE: Lighting = { whole: true, flow: always, keeper: always, line: always, ask: always, near: null }

export function lightingOf(scene: LanesScene, lit: Thing | null, pull: Pull | null): Lighting {
  if (pull !== null) {
    const { over, takes } = pull, flow = flowOf(pull.grip)
    return {
      whole: false, flow: (id) => id === flow, line: (id) => id === flow, keeper: (name) => takes.has(name), ask: () => false,
      near: over !== null && takes.has(over) ? over : null,
    }
  }
  if (lit === null) return WHOLE
  if (lit.kind === 'flow') {
    const reached = new Set(scene.flows?.find((f) => f.id === lit.id)?.receivers.flatMap((r) => r.end.keepers))
    return { whole: false, flow: (id) => id === lit.id, line: (id) => id === lit.id, keeper: (name) => reached.has(name), ask: (a) => reached.has(a.keeper), near: null }
  }
  const name = lit.kind === 'keeper' ? lit.id : scene.asks?.find((a) => a.id === lit.id)?.keeper
  if (name === undefined) return WHOLE
  const flows = new Set([
    ...(scene.flows ?? []).filter((f) => f.receivers.some((r) => r.end.keepers.includes(name))).map((f) => f.id),
    ...scene.laying.filter((l) => l.keeper === name).map((l) => l.flow),
  ])
  return {
    whole: false, flow: (id) => flows.has(id), line: (id, keepers) => flows.has(id) && keepers.includes(name), keeper: (other) => other === name,
    ask: (a) => lit.kind === 'ask' ? a.id === lit.id : a.keeper === name,
    near: null,
  }
}
