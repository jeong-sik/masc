import { moduleAddrKey, outJack } from '../../../lib/patchbay-address'
import type { PatchbayCable } from '../../../patchbay/patchbay-model'
import { recipes, type Recipe, type Signal } from '../recipes/catalog'
import type { Selections } from '../recipes/composer'
import { exampleInventory } from '../recipes/example-inventory'
import { examplePaths, type Availability, type ExampleState } from '../recipes/example-paths'
import { indexPorts } from '../recipes/ports'
import { canSplit, compose, newRoute, scopedSignals } from '../recipes/wiring'
import { lessons } from './syllabus'

// Each role gets its own fictional desk. Case 01 uses two
// named departments to illustrate the difference between false and unknown.
const desks = Array.from({ length: Math.max(...recipes.map(recipe => recipe.wires.length)) }, (_, i) => `desk-${i + 1}`)
export const ports = indexPorts({
  ...exampleInventory,
  configuredKeeperNames: [...(exampleInventory.configuredKeeperNames ?? []), ...desks],
})
const contract = ['group:legal', 'group:finance', 'keeper:coordinator']

interface Answer {
  readonly cable: PatchbayCable
  readonly role: string
  readonly state: ExampleState | 'other'
}

export function activity(recipe: Recipe) {
  const lesson = lessons.find(item => item.id === recipe.id)
  const routes = recipe.wires.map(([signal, role], index) => {
    const target = recipe.id === '01' ? contract[index] : moduleAddrKey({ kind: 'keeper', name: desks[index]! })
    const gated = target === 'group:legal'
    const row = newRoute(index, role, signal, ports)
    // The exercise starts with the given workspace event. Live recipes have no preselected source when several exist.
    const source = signal === 'submit' ? outJack('domain:tasks', 'task_submitted') : row.source
    return {
      ...row, source, target: target ?? '',
      idleOnly: gated, otherwise: gated ? 'keeper:auditor' : null,
    }
  })
  const scope = routes.some(row => scopedSignals.has(row.signal)) ? 'rollout' : ''
  const selections: Selections = {
    id: 'practice-' + recipe.id, append: false, scope, routes, panel: null, split: canSplit(routes, ports),
  }
  const built = compose({ recipe, ports, ...selections, base: null, taken: [], goal: scope, panels: [], isAdmin: false })
  if (!built.ok) return built
  const signal = lesson?.signal ?? routes[0]!.signal
  const from = routes.find(row => row.signal === signal)?.source
  if (!from) return { ok: false as const, reason: '이 예제의 시작 신호를 찾을 수 없습니다.' }
  const goal = recipe.id === '82' ? '' : scope
  const availability: Availability = recipe.id === '01' ? 'busy' : 'current'
  const paths = examplePaths(built, ports, from)
  const decide = paths.decide(availability, new Map())
  // The Switch trigger is internal. Count each end of a wire, including
  // multiple matches of the same event and any complementary Gate.
  const outgoing = built.added.filter(cable => cable.id !== built.verdictSplit?.input.id)
  const rows = outgoing.map<Answer>(cable => ({
    cable, role: built.labels.get(cable.id)!,
    state: paths.input.includes(cable) ? decide(cable, goal) : 'other',
  }))
  return {
    ok: true as const, recipe, lesson, selections, built, rows, signal, goal, availability,
    linked: paths.linked, from,
  }
}

export type Activity = Extract<ReturnType<typeof activity>, { ok: true }>

export function grade(task: Activity, selected: ReadonlySet<string>, none: boolean, answer: number | null) {
  const open = task.rows.filter(row => row.state === 'open')
  const match = open.length === 0
    ? none && selected.size === 0
    : !none && selected.size === open.length && open.every(row => selected.has(row.cable.id))
  const judgment = !task.lesson || task.lesson.answer === answer
  return { match, judgment, passed: match && judgment }
}

export function signalNote(signal: Signal) {
  switch (signal) {
    case 'stalled': return '진척 없는 반려는 일반 반려 선에도 해당합니다.'
    case 'reviews': return '합의 대조의 상태가 바뀌었습니다. 합의 여부는 별도로 확인합니다.'
    case 'allow': return '호출을 허용한 단계입니다. 실행 성공은 별도 신호입니다.'
    case 'invalid': return '검사에서 판정을 내리지 못했습니다. 실패와 구분합니다.'
    default: return '같은 사건에서 출발하는 선은 각각 조건을 확인합니다.'
  }
}
