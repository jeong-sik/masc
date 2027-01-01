import { moduleAddrKey } from '../../../lib/patchbay-address'
import { gateLeaves } from '../../../patchbay/patchbay-gate'
import { recipes, type Recipe, type Signal } from '../recipes/catalog'
import type { Selections } from '../recipes/composer'
import { exampleGoal, exampleInventory } from '../recipes/example-inventory'
import { indexPorts } from '../recipes/ports'
import { canScopeRoute, canSplit, compose, newRoute } from '../recipes/wiring'
import { lessons } from './syllabus'
import { courseEvents, traceEvent } from './trace'

// An exercise may name a recipient on the wire. Other roles get separate fictional desks.
const desks = Array.from({ length: Math.max(...recipes.map(recipe => recipe.wires.length)) }, (_, i) => `desk-${i + 1}`)
export const ports = indexPorts({
  ...exampleInventory,
  configuredKeeperNames: [...(exampleInventory.configuredKeeperNames ?? []), ...desks],
})

export function activity(recipe: Recipe) {
  const lesson = lessons.find(item => item.id === recipe.id)
  const routes = recipe.wires.map(([signal, role, recipient], index) => {
    const target = moduleAddrKey(recipient ?? { kind: 'keeper', name: desks[index]! })
    const alternate = recipient?.kind === 'group' && recipient.whenBusy
    const row = newRoute(index, role, signal, ports)
    // Only exercises can resolve an ambiguous signal to its unique workspace output.
    const workspace = ports.from.get(signal)?.filter(output => output.family === 'workspace')
    const source = workspace?.length === 1 ? workspace[0]!.value : row.source
    return {
      ...row, source, target,
      idleOnly: !!alternate, otherwise: alternate ? moduleAddrKey(alternate) : null,
    }
  })
  const split = canSplit(routes, ports)
  const scope = routes.some(row => canScopeRoute(row, ports, split)) ? exampleGoal : ''
  const selections: Selections = {
    id: 'practice-' + recipe.id, append: false, scope, routes, panel: null, split,
  }
  const built = compose({ recipe, ports, ...selections, base: null, taken: [], goal: scope, panels: [], isAdmin: false })
  if (!built.ok) return built
  const start = lesson ? routes.find(row => row.signal === lesson.signal) : routes[0]
  if (!start?.source) return { ok: false as const, reason: '이 예제의 시작 신호를 찾을 수 없습니다.' }
  const goal = recipe.practice?.eventGoal === 'unlinked' ? '' : scope
  const availability = recipe.practice?.roster ?? 'current'
  const idleGroups = new Set(built.added.flatMap(cable => gateLeaves(cable.gate)
    .flatMap(gate => gate.kind === 'group_has_idle' ? [gate.groupId] : [])))
  return {
    ok: true as const, recipe, lesson, selections, built, idleGroups, events: courseEvents(routes, ports),
    ...traceEvent(built, ports, { signal: start.signal, from: start.source }, goal, availability),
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
    case 'lineage': return '출처를 대조한 결과가 바뀌었습니다. 어떤 자료를 다시 볼지는 원장의 판본과 누락 내역에서 확인하세요.'
    case 'allow': return '호출을 허용한 단계입니다. 실행 성공은 별도 신호입니다.'
    case 'invalid': return '검사에서 판정을 내리지 못했습니다. 실패와 구분합니다.'
    default: return '같은 사건에서 출발하는 선은 각각 조건을 확인합니다.'
  }
}
