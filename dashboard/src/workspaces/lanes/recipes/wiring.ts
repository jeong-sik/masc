import { inJack, moduleAddrKey, outJack, type InPortName } from '../../../lib/patchbay-address'
import { validatePatchSlug } from '../../../lib/patchbay-slug'
import { gateText, parseGate, type Gate, type GateLeaf } from '../../../patchbay/patchbay-gate'
import {
  actorExclusion, canConnectJacks, createEmptyPatch, encodeFilterExpr, GOAL_PHASE_OPTIONS, newCable, parseInJack, parseOutJack,
  nextUniqueSlug, rejectReasonCode, renderPatchToml, verdictBranch, verdictSwitch, wakeOptionsFor,
  type PatchbayCable, type PatchbayPatch, type PatchbayWakeMode,
} from '../../../patchbay/patchbay-model'
import { events, type Recipe, type Signal } from './catalog'
import { selectedPanel, type Panel, type PanelChoice } from './panels'
import type { Ports } from './ports'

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
  /** Until the operator chooses, follow the same event and receiver defaults as a cable plugged by hand. */
  readonly excludeActor: boolean | null
  readonly idleOnly: boolean
  readonly guard: Extract<GateLeaf, { kind: 'approval_clear' | 'goal_phase' }> | null
  /** A different recipient for a *known false* condition. No retry of a failed delivery. */
  readonly otherwise: string | null
}

export function newRoute(key: number, role: string, signal: Signal, ports: Ports): Route {
  const choices = ports.from.get(signal)
  return {
    key, role, signal, included: true, target: '',
    source: choices?.length === 1 ? choices[0]!.value : '',
    delivery: 'dispatch_one', count: '2', wake: 'NOW', idleOnly: false,
    excludeActor: null, guard: null, otherwise: null,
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

function condition(row: Route, groupId: string | undefined): Gate | null {
  const idle: Gate | null = row.idleOnly && groupId ? { kind: 'group_has_idle', groupId } : null
  return row.guard && idle ? { kind: 'all', gates: [row.guard, idle] } : row.guard ?? idle
}

/** An alternate group gets one seat. Never copy another group's quorum,
 * owner or idle rule onto it. */
function alternate(value: string, ports: Ports): string | null {
  const target = ports.targets.get(value)
  return target ? inJack(target.value, target.group ? 'dispatch_one' : 'inbox') : null
}

export type RouteActorExclusion =
  | { readonly kind: 'primary' | 'alternative'; readonly checked: boolean }
  | { readonly kind: 'both'; readonly primaryDefault: boolean; readonly alternativeDefault: boolean }

/**
 * Use the same output and receiver as compose. The alternative gets the
 * original event even when the primary recipient gets a panel result.
 */
export function routeActorExclusion(row: Route, ports: Ports, panel: PanelChoice | null, panels: readonly Panel[]): RouteActorExclusion | null {
  const output = panel?.route === row.key
    ? selectedPanel(panels, panel)?.settled
    : row.source
  if (!output) return null
  const primary = actorExclusion(ports.readSignal(output), destination(row, ports), null)
  const alternative = row.otherwise === null ? null
    : actorExclusion(ports.readSignal(row.source), alternate(row.otherwise, ports), null)
  // A single checkbox cannot express two receiver defaults. Show each
  // default before applying a shared preference to the actual wires.
  if (primary !== null && alternative !== null) {
    return { kind: 'both', primaryDefault: primary, alternativeDefault: alternative }
  }
  if (primary !== null) return { kind: 'primary', checked: row.excludeActor ?? primary }
  if (alternative !== null) return { kind: 'alternative', checked: row.excludeActor ?? alternative }
  return null
}

// A Keeper's or group's verdict is narrower than the workspace stream.
// Only combine the two workspace ports. A stopped rejection also fires
// the separate stopped notification, never a third mutually exclusive arm.
export function branchOf(route: Pick<Route, 'signal' | 'source'>) {
  const jack = parseOutJack(route.source)
  if (jack?.owner.kind !== 'domain' || jack.owner.source !== 'verifier') return null
  if (route.signal === 'pass' && jack.port.kind === 'verdict_approved') return verdictBranch.approved
  if (route.signal === 'reject' && jack.port.kind === 'verdict_rejected') return verdictBranch.rejected
  return null
}

/** A recipe can suggest a pair even when the only verdicts in this workspace
 * come from individual Keepers. Those narrower sources cannot feed a Switch. */
export function offersSplit(ports: Ports) {
  return ports.verdictSource !== null && (['pass', 'reject'] as const).every(signal =>
    ports.from.get(signal)?.some(out => branchOf({ signal, source: out.value }) !== null))
}

/** Use only a counterpart actually offered by the same tool in this read. */
export function pairedToolOutput(row: Route, routes: readonly Route[], ports: Ports) {
  const other = row.signal === 'success' ? 'error' : row.signal === 'error' ? 'success' : null
  if (!row.included || !other || !routes.some(r => r.included && !r.source && r.signal === other)) return null
  const current = ports.from.get(row.signal)?.find(out => out.value === row.source)
  if (!current) return null
  const matches = ports.from.get(other)?.filter(out => out.owner === current.owner)
  return matches?.length === 1 ? { signal: other, source: matches[0]!.value } as const : null
}

/** Apply the choice to the originating event. An output already bound to
 * one goal cannot be retargeted. A split is filtered once at its inlet. */
export function canFilterGoal(ports: Ports, source: string): boolean {
  const fields = ports.readSignal(source)
  return fields?.filters.includes('goal') === true && !fields.goals
}

export function canScopeRoute(row: Route, ports: Ports, split: boolean): boolean {
  if (split && branchOf(row)) return !!ports.verdictSource && canFilterGoal(ports, ports.verdictSource)
  if (row.source) return canFilterGoal(ports, row.source)
  return ports.from.get(row.signal)?.some(choice => canFilterGoal(ports, choice.value)) ?? false
}

export function canSplit(routes: readonly Route[], ports: Ports) {
  const branches = new Set(routes.filter(row => row.included).map(branchOf))
  return ports.verdictSource !== null && branches.has(verdictBranch.approved) && branches.has(verdictBranch.rejected)
}

type RecipientTarget = 'failure' | `${'to' | 'otherwise'}-${number}`
type RecipientCount = `count-${number}`
interface RecipientControls {
  readonly target: RecipientTarget
  readonly count: RecipientCount | null
}
export type RecipientField = RecipientTarget | RecipientCount
export type Field = RecipientField | 'id' | 'goal' | 'panel' | 'panel-route' | 'split'
  | `${'include' | 'from' | 'guard' | 'watch'}-${number}`
export interface Composition {
  readonly ok: true
  readonly patch: PatchbayPatch
  readonly added: readonly PatchbayCable[]
  /** Only for the open sheet. A role is neither a grant nor persisted patch metadata. */
  readonly labels: ReadonlyMap<string, string>
  /** Only cables created here can take a trial back to a recipient field. */
  readonly recipientFields: ReadonlyMap<string, RecipientControls>
  /** Only the Switch built here has these two known branches. */
  readonly verdictSplit: { readonly id: string; readonly input: PatchbayCable } | null
}

export type ComposeResult =
  | { readonly ok: false; readonly reason: string; readonly field?: Field }
  | Composition

export function compose(options: {
  readonly recipe: Recipe
  readonly ports: Ports
  readonly routes: readonly Route[]
  readonly base: PatchbayPatch | null
  readonly id: string
  readonly taken: readonly string[]
  readonly panel: PanelChoice | null
  readonly split?: boolean
  readonly panels: readonly Panel[]
  readonly isAdmin: boolean
  readonly goal?: string
  /** Keep the operator's original restrictions when live port metadata changes. */
  readonly scopedRoutes?: readonly number[]
}): ComposeResult {
  const { ports, recipe, base, id, taken, isAdmin } = options
  const refuse = (reason: string, field?: Field) => ({ ok: false as const, reason, field })
  if (!base && !validatePatchSlug(id)) return refuse('패치 ID에 영문 소문자·숫자와 글자 사이 하이픈을 사용하세요. 최대 64자입니다.', 'id')
  if (!base && taken.includes(id)) return refuse('이미 쓰는 패치 ID입니다. 새 이름을 정하세요.', 'id')
  const routes = options.routes.filter(row => row.included)
  if (!routes.length) return refuse('배선할 연결을 한 개 이상 선택하세요.', 'include-0')
  if (options.goal && !ports.goals.has(options.goal)) return refuse('선택한 목표가 목록에 없습니다. 범위를 다시 정하세요.', 'goal')
  const selected = options.panel
  const panel = selectedPanel(options.panels, selected)
  if (selected && (!isAdmin || base || !panel)) {
    return refuse('선택한 심의를 사용할 수 없습니다. 심의 설정을 다시 확인하세요.', 'panel')
  }
  if (selected && !routes.some(row => row.key === selected.route)) {
    return refuse('심의를 거칠 연결을 고르세요.', 'panel-route')
  }
  const start: PatchbayPatch = base ?? {
    ...createEmptyPatch(id, recipe.title), description: description(recipe),
    archetype: 'pipeline', operatorAuthority: !!panel, utilities: panel?.utilities ?? [],
    mounted: panel ? [panel.address] : [], cables: panel?.inside ?? [],
  }
  if (options.split && !canSplit(routes, ports)) {
    return refuse('전체 검증 승인과 반려 출력을 모두 고르거나 판정 분기를 해제하세요.', 'split')
  }
  if (options.goal) {
    const scoped = routes.filter(row => canScopeRoute(row, ports, !!options.split))
    const lost = routes.find(row => options.scopedRoutes?.includes(row.key) && !scoped.includes(row))
    if (lost || scoped.length === 0) {
      const affected = lost?.role ?? '선택한 출력'
      return refuse(affected + '에 목표 제한을 적용할 수 없습니다. 출력을 다시 고르거나 목표 제한을 해제하세요.', 'goal')
    }
  }
  const split = options.split ? verdictSwitch(nextUniqueSlug('by-verdict', start.utilities.map(u => u.id))) : null
  const address = split && moduleAddrKey({ kind: 'utility', id: split.id })
  const utilities = split ? [...start.utilities, split] : start.utilities
  const cables = [...start.cables]
  const labels = new Map<string, string>()
  const recipientFields = new Map<string, RecipientControls>()
  const add = (label: string, from: string, to: string, rule: Route | null, goal?: string, gate?: Gate | null,
    recipient?: RecipientTarget): string | null => {
    const allowed = canConnectJacks(from, to, utilities, cables, { isAdmin, owned: !!base?.access?.owner })
    if (!allowed.ok) return rejectReasonCode(allowed.reason)
    const whenFilter = goal ? encodeFilterExpr({ kind: 'goal', value: goal, raw: '' }) : 'any'
    if (whenFilter === null) return '연결할 목표를 다시 선택하세요.'
    const fresh = {
      ...newCable(cables, from, to, {
        fields: ports.readSignal(from, { cables, utilities }, whenFilter), excludeActor: rule?.excludeActor ?? null,
      }),
      whenFilter,
      gate: gate ? gateText(gate) : null,
    }
    labels.set(fresh.id, label)
    if (rule === null) {
      cables.push(fresh)
      return null
    }
    if (!wakeOptionsFor(fresh).some(opt => opt.mode === rule.wake)) return '이 경로에 맞는 전달 시점을 고르세요.'
    const input = parseInJack(to)
    if (input?.target.kind === 'group') {
      recipientFields.set(fresh.id, {
        target: recipient ?? `to-${rule.key}`,
        count: input.port.kind === 'group_quorum' && input.port.required > 1 ? `count-${rule.key}` : null,
      })
    }
    cables.push({ ...fresh, wake: rule.wake })
    return null
  }
  let verdictSplit: Composition['verdictSplit'] = null
  if (split && address && ports.verdictSource) {
    const goal = canFilterGoal(ports, ports.verdictSource) ? options.goal : undefined
    const error = add('검증 결과', ports.verdictSource, inJack(address, 'trigger'), null, goal)
    if (error) return refuse(error, 'split')
    verdictSplit = { id: split.id, input: cables[cables.length - 1]! }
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
    const branch = address && branchOf(row)
    const source = address && branch ? outJack(address, `branch:${branch}`) : row.source
    const goal = !branch && canFilterGoal(ports, row.source) ? options.goal : undefined
    const guard = row.guard
    if (guard?.kind === 'goal_phase') {
      const parsed = parseGate(gateText(guard))
      if (!ports.goals.has(guard.goalId) || parsed?.kind !== 'goal_phase' || parsed.goalId !== guard.goalId
        || !GOAL_PHASE_OPTIONS.some(p => p.value === guard.phase)) {
        return refuse(`${row.role} · 조건에 사용할 목표와 단계를 확인하세요.`, `watch-${row.key}`)
      }
    }
    if ((guard?.kind === 'approval_clear' && !isAdmin) || (row.idleOnly && !target.group)) {
      return refuse(`${row.role} · 현재 설정에서 사용할 수 없는 조건입니다.`, `guard-${row.key}`)
    }
    const gate = condition(row, target.group?.id)
    let error: string | null
    if (panel && selected?.route === row.key) {
      const failure = selected.failureTarget === null ? to : alternate(selected.failureTarget, ports)
      if (!failure || selected.failureTarget === row.target) return refuse('심의 실패를 받을 곳을 다시 고르세요.', 'failure')
      error = add(`${row.role} · 심의 요청`, source, panel.input, null, goal, gate)
        ?? add(`${row.role} · 종합 답`, panel.settled, to, row)
        ?? add(`${row.role} · 심의 실패`, panel.degraded, failure, row, undefined, null,
          selected.failureTarget === null ? undefined : 'failure')
    } else {
      error = add(row.role, source, to, row, goal, gate)
    }
    if (error) return refuse(`${row.role} · ${error}`, `include-${row.key}`)
    if (row.otherwise !== null) {
      const fallback = alternate(row.otherwise, ports)
      if (!gate || !fallback || row.otherwise === row.target) {
        return refuse(`${row.role} · 조건이 닫혔을 때 받을 다른 곳을 고르세요.`, `otherwise-${row.key}`)
      }
      // Both arms use the same event scope. Negating the Gate cannot
      // route an unrelated Goal or turn an unread condition into a pass.
      const issue = add(`${row.role} · 대체`, source, fallback, row, goal, { kind: 'not', gate }, `otherwise-${row.key}`)
      if (issue) return refuse(`${row.role} · ${issue}`, `otherwise-${row.key}`)
    }
  }
  const patch = { ...start, layout: undefined, selfRunningLoop: undefined, utilities, cables }
  return { ok: true, patch: { ...patch, toml: renderPatchToml(patch) },
    added: cables.slice(base?.cables.length ?? 0), labels, recipientFields, verdictSplit }
}
