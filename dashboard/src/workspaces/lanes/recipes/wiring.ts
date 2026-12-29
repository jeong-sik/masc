import { inJack, moduleAddrKey, outJack, type InPortName } from '../../../lib/patchbay-address'
import { validatePatchSlug } from '../../../lib/patchbay-slug'
import { gateText } from '../../../patchbay/patchbay-gate'
import {
  canConnectJacks, createEmptyPatch, encodeFilterExpr, isFusionSeat, newCable, parseInJack, parseOutJack,
  rejectReasonCode, renderPatchToml, wakeOptionsFor,
  type PatchbayCable, type PatchbayPatch, type PatchbayTemplate, type PatchbayWakeMode,
} from '../../../patchbay/patchbay-model'
import { events, type Recipe, type Signal } from './catalog'
import type { Ports } from './ports'

/** Reuse only the inside of a single panel shipped by the server. No sample
 * recipient, approval rule, tool, or unrelated cable can enter the draft. */
export function panelsOf(templates: readonly PatchbayTemplate[]) {
  return templates.flatMap(({ patch, templateId }) => {
    const first = patch.utilities[0]
    if (!isFusionSeat(first) || !patch.utilities.every(u => isFusionSeat(u) && u.fusionPreset === first.fusionPreset)) return []
    const address = moduleAddrKey({ kind: 'fusion', id: first.fusionPreset })
    const seats = new Set(patch.utilities.map(seat => seat.id))
    const inside = patch.cables.filter(cable => {
      const from = parseOutJack(cable.fromJack)?.owner
      const to = parseInJack(cable.toJack)?.target
      return from?.kind === 'utility' && seats.has(from.id) && to?.kind === 'utility' && seats.has(to.id)
    })
    return [{
      templateId, label: patch.name || templateId, address, utilities: patch.utilities, inside,
      input: inJack(address, 'deliberate'),
      settled: outJack(address, 'settled'), degraded: outJack(address, 'degraded'),
    }]
  })
}

export type Panel = ReturnType<typeof panelsOf>[number]
/** Only the initiating task, check or verdict can scope a panel to a Goal.
 * Its result carries the Fusion run, not the Goal. */
export const scopedSignals = new Set<Signal>([
  'create', 'submit', 'done', 'cancel', 'pass', 'reject', 'stalled', 'checked', 'failed', 'stopped', 'invalid',
])
export interface Route {
  readonly key: number
  readonly role: string
  readonly included: boolean
  readonly signal: Signal
  readonly source: string
  readonly target: string
  readonly delivery: 'dispatch_one' | 'route_owner' | 'broadcast' | 'quorum'
  readonly count: string
  readonly wake: PatchbayWakeMode
  /** Until the operator chooses, follow the same receiver default as a cable plugged by hand. */
  readonly excludeActor: boolean | null
  readonly idleOnly: boolean
}

export function newRoute(key: number, role: string, signal: Signal, ports: Ports): Route {
  const choices = ports.from.get(signal)
  return {
    key, role, signal, included: true, target: '',
    source: choices?.length === 1 ? choices[0]!.value : '',
    delivery: 'dispatch_one', count: '2', wake: 'NOW', idleOnly: false,
    excludeActor: null,
  }
}

export function destination(route: Route, ports: Ports): string | null {
  const target = ports.targets.get(route.target)
  if (!target) return null
  if (!target.group) return inJack(target.value, 'inbox')
  const count = Number(route.count)
  if (route.delivery === 'quorum' && (!Number.isSafeInteger(count) || count < 1)) return null
  const port: InPortName = route.delivery === 'quorum' ? `quorum:${count}` : route.delivery
  return inJack(target.value, port)
}

export function description(recipe: Recipe): string {
  return `업무안 ${recipe.id} · ${recipe.when}. ${recipe.stop}. 확인할 증거는 ${recipe.proof}입니다.`
}

type Field = 'id' | 'goal' | 'panel' | `${'include' | 'from' | 'to' | 'count'}-${number}`
export type ComposeResult =
  | { readonly ok: false; readonly reason: string; readonly field?: Field }
  | { readonly ok: true; readonly patch: PatchbayPatch; readonly added: readonly PatchbayCable[] }

export function compose(options: {
  readonly recipe: Recipe
  readonly ports: Ports
  readonly routes: readonly Route[]
  readonly base: PatchbayPatch | null
  readonly id: string
  readonly taken: readonly string[]
  readonly panel: { readonly route: number; readonly templateId: string } | null
  readonly panels: readonly Panel[]
  readonly isAdmin: boolean
  readonly goal?: string
}): ComposeResult {
  const { ports, recipe, base, id, taken, isAdmin } = options
  const refuse = (reason: string, field?: Field) => ({ ok: false as const, reason, field })
  if (!base && !validatePatchSlug(id)) return refuse('패치 ID에 영문 소문자·숫자와 글자 사이 하이픈을 사용하세요. 최대 64자입니다.', 'id')
  if (!base && taken.includes(id)) return refuse('이미 쓰는 패치 ID입니다. 새 이름을 정하세요.', 'id')
  const routes = options.routes.filter(row => row.included)
  if (!routes.length) return refuse('배선할 연결을 한 개 이상 선택하세요.', 'include-0')
  if (options.goal && !ports.goals.has(options.goal)) return refuse('선택한 목표가 목록에 없습니다. 범위를 다시 정하세요.', 'goal')
  const selected = options.panel
  const panel = selected && options.panels.find(candidate => candidate.templateId === selected.templateId)
  if (selected && (!isAdmin || base || !panel || !routes.some(row => row.key === selected.route))) {
    return refuse('선택한 심의를 사용할 수 없습니다. 심의 설정을 다시 확인하세요.', 'panel')
  }
  const start: PatchbayPatch = base ?? {
    ...createEmptyPatch(id, recipe.title), description: description(recipe),
    archetype: 'pipeline', operatorAuthority: !!panel, utilities: panel?.utilities ?? [],
    mounted: panel ? [panel.address] : [], cables: panel?.inside ?? [],
  }
  const cables = [...start.cables]
  const add = (from: string, to: string, rule: Route | null, goal?: string): string | null => {
    const allowed = canConnectJacks(from, to, start.utilities, cables, { isAdmin, owned: !!base?.access?.owner })
    if (!allowed.ok) return rejectReasonCode(allowed.reason)
    const fresh = {
      ...newCable(cables, from, to),
      whenFilter: goal ? encodeFilterExpr({ kind: 'goal', value: goal, raw: '' }) : 'any',
    }
    if (rule === null) {
      cables.push(fresh)
      return null
    }
    if (!wakeOptionsFor(fresh).some(opt => opt.mode === rule.wake)) return '이 경로에 맞는 전달 시점을 고르세요.'
    const group = ports.targets.get(rule.target)?.group
    const gate = rule.idleOnly && group ? gateText({ kind: 'group_has_idle', groupId: group.id }) : null
    cables.push({ ...fresh, wake: rule.wake, excludeActor: rule.excludeActor ?? fresh.excludeActor, gate })
    return null
  }
  for (const row of routes) {
    if (!row.source || !ports.from.get(row.signal)?.some(choice => choice.value === row.source)) {
      return refuse(`${row.role} · ‘${events[row.signal]}’ 출력을 고르거나 연결을 제외하세요.`,
        ports.from.has(row.signal) ? `from-${row.key}` : `include-${row.key}`)
    }
    const target = ports.targets.get(row.target)
    if (!target) return refuse(`${row.role} · 받을 그룹이나 Keeper를 고르세요.`, `to-${row.key}`)
    const to = destination(row, ports)
    if (!to) return refuse(`${row.role} · 합동 인원은 1명 이상의 정수로 정하세요.`, `count-${row.key}`)
    const goal = scopedSignals.has(row.signal) ? options.goal : undefined
    const error = panel && selected?.route === row.key
      ? add(row.source, panel.input, null, goal) ?? add(panel.settled, to, row) ?? add(panel.degraded, to, row)
      : add(row.source, to, row, goal)
    if (error) return refuse(`${row.role} · ${error}`, `include-${row.key}`)
  }
  const patch = { ...start, layout: undefined, selfRunningLoop: undefined, cables }
  return { ok: true, patch: { ...patch, toml: renderPatchToml(patch) }, added: cables.slice(base?.cables.length ?? 0) }
}
