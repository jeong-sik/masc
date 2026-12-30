import { moduleAddrKey, type ParsedModuleAddr } from '../../../lib/patchbay-address'
import { gateText, parseGate, type Gate } from '../../../patchbay/patchbay-gate'
import {
  humanGateLabel,
  humanModuleTitle,
  outEventLabel,
  parseFilterExpr,
  parseInJack,
  parseOutJack,
  portLabelOn,
  shortJackLabel,
  utilityKindLabel,
  verdictBranch,
  wakeModeText,
  type PatchbayCable,
  type PatchbayMemberStatus,
} from '../../../patchbay/patchbay-model'
import { kindLabel } from '../patchbay-hidden-modules'
import { events, type Signal } from '../recipes/catalog'
import type { Availability } from '../recipes/example-paths'
import type { Ports } from '../recipes/ports'
import type { Activity } from './activity'

export type WireVerdict = Activity['rows'][number]['state']

export interface DiagramMember {
  readonly name: string
  readonly status: PatchbayMemberStatus
}

export interface DiagramSocket {
  readonly jack: string
  readonly label: string
  readonly code: string | null
  readonly incoming: boolean
}

export interface DiagramSourceCard {
  readonly key: string
  readonly kindLabel: string
  readonly title: string
  readonly sub: string | null
  readonly isGroup: boolean
  readonly members: readonly DiagramMember[]
  readonly sockets: readonly DiagramSocket[]
}

export interface DiagramConditionBadge {
  readonly kind: 'scope' | 'gate' | 'branch' | 'any'
  readonly label: string
}

export interface DiagramSwitchBranch {
  readonly branch: string
  readonly jack: string
  readonly ruleLabel: string
  readonly wire: DiagramWire
}

export interface DiagramSwitchNode {
  readonly utilityId: string
  readonly address: string
  readonly title: string
  readonly inputCableId: string
  readonly fromJack: string
  readonly scopeLabel: string | null
  readonly inputVerdict: WireVerdict
  readonly branches: readonly DiagramSwitchBranch[]
}

export interface DiagramWire {
  readonly index: number
  readonly cableId: string
  readonly role: string
  readonly fromJack: string
  readonly sourceJack: string
  readonly sourceLabel: string
  readonly toJack: string
  readonly targetKey: string
  readonly targetTitle: string
  readonly viaSwitch: {
    readonly utilityId: string
    readonly branch: string
    readonly branchLabel: string
  } | null
  readonly badges: readonly DiagramConditionBadge[]
  readonly conditionSummary: string
  readonly verdict: WireVerdict
  readonly wakeLabel: string
}

export interface DiagramTargetSocket {
  readonly jack: string
  readonly portLabel: string
  readonly cableIds: readonly string[]
}

export interface DiagramTargetCard {
  readonly key: string
  readonly kind: 'group' | 'keeper'
  readonly kindLabel: string
  readonly title: string
  readonly sub: string
  readonly roleSummary: string
  readonly deliveryLabel: string
  readonly wakeLabel: string
  readonly members: readonly DiagramMember[]
  readonly sockets: readonly DiagramTargetSocket[]
}

export interface LessonDiagramModel {
  readonly patchId: string
  readonly patchTitle: string
  readonly incomingLabel: string
  readonly incomingGoalLabel: string | null
  readonly incomingGoalMissing: boolean
  readonly allBusy: boolean
  readonly hasGroupTarget: boolean
  readonly mentionsGroupCapability: boolean
  readonly sources: readonly DiagramSourceCard[]
  readonly switchNode: DiagramSwitchNode | null
  readonly directWires: readonly DiagramWire[]
  readonly wires: readonly DiagramWire[]
  readonly targets: readonly DiagramTargetCard[]
}

function effectiveMembers(
  groupId: string,
  ports: Ports,
  availability: Availability,
): readonly DiagramMember[] {
  if (availability === 'unknown') return []
  const group = ports.groups.find((item) => item.id === groupId)
  if (!group) return []
  return group.members.map((member) => ({
    name: member.name,
    status: availability === 'busy' ? 'BUSY' : member.status,
  }))
}

function gateConditionLabel(gate: Gate, ports: Ports): string {
  switch (gate.kind) {
    case 'group_has_idle':
      return `${ports.names.get(gate.groupId) ?? gate.groupId}에 쉬는 Keeper 있을 때`
    case 'not':
      if (gate.gate.kind === 'group_has_idle') {
        return `${ports.names.get(gate.gate.groupId) ?? gate.gate.groupId}에 쉬는 Keeper 없을 때`
      }
      return `조건 반대 · ${gateConditionLabel(gate.gate, ports)}`
    case 'all':
      return gate.gates.map((item) => gateConditionLabel(item, ports)).join(' · ')
    default:
      return humanGateLabel(gateText(gate), ports.names)
  }
}

function incomingSignalLabel(from: string, signal: Signal, ports: Ports): string {
  const label = shortJackLabel(from, ports.names)
  return signal === 'reviews' || signal === 'output' || signal === 'acted'
    ? `${events[signal]} · ${label}`
    : label
}

function sourceSocketText(jack: string, ports: Ports): { readonly label: string; readonly code: string | null } {
  const parsed = parseOutJack(jack)
  if (!parsed) return { label: shortJackLabel(jack, ports.names), code: null }
  if (parsed.owner.kind === 'domain' && parsed.owner.source === 'verifier' && parsed.port.kind === 'all') {
    return { label: '모든 검증 판정', code: null }
  }
  if (parsed.port.kind === 'addon_output') {
    if (parsed.port.outputId === 'review_state') {
      return { label: events.reviews, code: parsed.port.outputId }
    }
    return { label: events.output, code: parsed.port.outputId }
  }
  if (parsed.port.kind === 'addon_action_completed') {
    return { label: events.acted, code: parsed.port.actionId }
  }
  return { label: outEventLabel(parsed), code: null }
}

function sourceCardMeta(
  owner: ParsedModuleAddr,
  ports: Ports,
  availability: Availability,
): Omit<DiagramSourceCard, 'key' | 'sockets'> {
  const title = humanModuleTitle(owner, ports.names)
  switch (owner.kind) {
    case 'group':
      return {
        kindLabel: kindLabel(owner),
        title,
        sub: owner.id,
        isGroup: true,
        members: effectiveMembers(owner.id, ports, availability),
      }
    case 'addon':
      return {
        kindLabel: kindLabel(owner),
        title: owner.installationId,
        sub: owner.runId,
        isGroup: false,
        members: [],
      }
    default:
      return {
        kindLabel: kindLabel(owner),
        title,
        sub: null,
        isGroup: false,
        members: [],
      }
  }
}

function deliveryText(cable: PatchbayCable): string {
  const parsed = parseInJack(cable.toJack)
  if (!parsed) return '받음'
  if (parsed.target.kind === 'group') {
    if (parsed.port.kind === 'group_dispatch_one') return '구성원 1명에게 배정'
    if (parsed.port.kind === 'group_quorum') return `${parsed.port.required}명에게 배정`
  }
  return portLabelOn(parsed.target.kind, parsed.portName)
}

function switchBranchLabel(branch: string): string {
  if (branch === verdictBranch.approved) return '승인 판정만'
  if (branch === verdictBranch.rejected) return '반려 판정만'
  return portLabelOn('utility', `branch:${branch}`)
}

function aggregateSwitchVerdict(wires: readonly DiagramWire[]): WireVerdict {
  if (wires.some((wire) => wire.verdict === 'open')) return 'open'
  if (wires.some((wire) => wire.verdict === 'dynamic')) return 'dynamic'
  if (wires.some((wire) => wire.verdict === 'closed')) return 'closed'
  if (wires.some((wire) => wire.verdict === 'outside')) return 'outside'
  return 'other'
}

export function buildLessonDiagram(task: Activity, ports: Ports): LessonDiagramModel {
  const split = task.built.verdictSplit
  const utilities = new Map(task.built.patch.utilities.map((u) => [u.id, u]))
  const splitInputScope = split ? parseFilterExpr(split.input.whenFilter) : null
  const splitScopeLabel = splitInputScope?.kind === 'goal' ? `목표 ${splitInputScope.value}` : null

  const wires: DiagramWire[] = task.rows.map((row, index) => {
    const { cable, role, state } = row
    const parsedOut = parseOutJack(cable.fromJack)
    const parsedIn = parseInJack(cable.toJack)
    const targetKey = parsedIn ? moduleAddrKey(parsedIn.target) : cable.toJack
    const targetTitle = parsedIn?.target.kind === 'group'
      ? humanModuleTitle(parsedIn.target, ports.names, utilities)
      : role

    const isSwitchArm = split !== null
      && parsedOut?.owner.kind === 'utility'
      && parsedOut.owner.id === split.id
      && parsedOut.port.kind === 'switch_branch'

    const viaSwitch = isSwitchArm && parsedOut.port.kind === 'switch_branch'
      ? {
          utilityId: split.id,
          branch: parsedOut.port.branch,
          branchLabel: switchBranchLabel(parsedOut.port.branch),
        }
      : null

    const badges: DiagramConditionBadge[] = []
    if (viaSwitch) {
      badges.push({ kind: 'branch', label: viaSwitch.branchLabel })
      if (splitScopeLabel) badges.push({ kind: 'scope', label: splitScopeLabel })
    } else {
      const scope = parseFilterExpr(cable.whenFilter)
      if (scope.kind === 'goal') badges.push({ kind: 'scope', label: `목표 ${scope.value}` })
    }
    const guard = cable.gate ? parseGate(cable.gate) : null
    if (guard && !(guard.kind === 'const' && guard.open)) {
      badges.push({ kind: 'gate', label: gateConditionLabel(guard, ports) })
    }
    if (badges.length === 0) badges.push({ kind: 'any', label: '모든 신호' })

    const sourceJack = viaSwitch && split ? split.input.fromJack : cable.fromJack
    const sourceLabel = viaSwitch
      ? `${utilityKindLabel('SWITCH')} · ${viaSwitch.branchLabel}`
      : sourceSocketText(cable.fromJack, ports).label

    return {
      index: index + 1,
      cableId: cable.id,
      role,
      fromJack: cable.fromJack,
      sourceJack,
      sourceLabel,
      toJack: cable.toJack,
      targetKey,
      targetTitle,
      viaSwitch,
      badges,
      conditionSummary: badges.map((b) => b.label).join(' · '),
      verdict: state,
      wakeLabel: wakeModeText(cable.wake),
    }
  })

  const directWires = wires.filter((wire) => wire.viaSwitch === null)
  const switchWires = wires.filter((wire) => wire.viaSwitch !== null)

  // Order source jacks: direct wires first, then the Switch input jack last so
  // cables stay parallel with minimal crossings on Switch lessons (06, 45, 55, 63).
  const sourceOrder: string[] = []
  const pushSourceJack = (jack: string) => {
    if (!sourceOrder.includes(jack)) sourceOrder.push(jack)
  }
  for (const wire of directWires) pushSourceJack(wire.fromJack)
  if (split) pushSourceJack(split.input.fromJack)

  const sourceBuckets = new Map<string, { readonly owner: ParsedModuleAddr; readonly jacks: string[] }>()
  for (const jack of sourceOrder) {
    const parsed = parseOutJack(jack)
    if (!parsed) continue
    const key = moduleAddrKey(parsed.owner)
    const bucket = sourceBuckets.get(key)
    if (bucket) {
      if (!bucket.jacks.includes(jack)) bucket.jacks.push(jack)
    } else {
      sourceBuckets.set(key, { owner: parsed.owner, jacks: [jack] })
    }
  }

  const sources: DiagramSourceCard[] = [...sourceBuckets.entries()].map(([key, { owner, jacks }]) => ({
    key,
    ...sourceCardMeta(owner, ports, task.availability),
    sockets: jacks.map((jack) => {
      const text = sourceSocketText(jack, ports)
      return {
        jack,
        label: text.label,
        code: text.code,
        incoming: jack === task.from,
      }
    }),
  }))

  const switchNode: DiagramSwitchNode | null = split && switchWires.length > 0
    ? {
        utilityId: split.id,
        address: moduleAddrKey({ kind: 'utility', id: split.id }),
        title: utilityKindLabel('SWITCH'),
        inputCableId: split.input.id,
        fromJack: split.input.fromJack,
        scopeLabel: splitScopeLabel,
        inputVerdict: aggregateSwitchVerdict(switchWires),
        branches: switchWires.map((wire) => ({
          branch: wire.viaSwitch!.branch,
          jack: wire.fromJack,
          ruleLabel: wire.viaSwitch!.branchLabel,
          wire,
        })),
      }
    : null

  // Order target cards to match Column 2 (direct wires first, then Switch arms)
  // so every cable runs cleanly without crossing over neighbors.
  const orderedWires = [...directWires, ...switchWires]
  const cableById = new Map(task.rows.map((row) => [row.cable.id, row.cable]))
  const targetMap = new Map<string, {
    readonly parsed: ParsedModuleAddr
    readonly roles: string[]
    readonly sockets: Map<string, { readonly portLabel: string; readonly cableIds: string[] }>
    readonly wakeLabel: string
    readonly deliveryLabel: string
  }>()

  for (const wire of orderedWires) {
    const cable = cableById.get(wire.cableId)
    if (!cable) continue
    const parsed = parseInJack(cable.toJack)
    if (!parsed) continue
    const key = moduleAddrKey(parsed.target)
    const portLabel = deliveryText(cable)
    const existing = targetMap.get(key)
    if (existing) {
      if (!existing.roles.includes(wire.role)) existing.roles.push(wire.role)
      const sock = existing.sockets.get(cable.toJack)
      if (sock) sock.cableIds.push(wire.cableId)
      else existing.sockets.set(cable.toJack, { portLabel, cableIds: [wire.cableId] })
    } else {
      const sockets = new Map<string, { readonly portLabel: string; readonly cableIds: string[] }>()
      sockets.set(cable.toJack, { portLabel, cableIds: [wire.cableId] })
      targetMap.set(key, {
        parsed: parsed.target,
        roles: [wire.role],
        sockets,
        wakeLabel: wire.wakeLabel,
        deliveryLabel: portLabel,
      })
    }
  }

  const targets: DiagramTargetCard[] = [...targetMap.entries()].map(([key, entry]) => {
    const isGroup = entry.parsed.kind === 'group'
    const roleSummary = entry.roles.join(' · ')
    return {
      key,
      kind: isGroup ? 'group' : 'keeper',
      kindLabel: isGroup ? '그룹' : 'Keeper',
      title: isGroup ? humanModuleTitle(entry.parsed, ports.names, utilities) : roleSummary,
      sub: isGroup ? entry.parsed.id : entry.parsed.kind === 'keeper' ? entry.parsed.name : key,
      roleSummary,
      deliveryLabel: entry.deliveryLabel,
      wakeLabel: entry.wakeLabel,
      members: isGroup ? effectiveMembers(entry.parsed.id, ports, task.availability) : [],
      sockets: [...entry.sockets.entries()].map(([jack, sock]) => ({
        jack,
        portLabel: sock.portLabel,
        cableIds: sock.cableIds,
      })),
    }
  })

  return {
    patchId: task.built.patch.id,
    patchTitle: task.recipe.title,
    incomingLabel: incomingSignalLabel(task.from, task.signal, ports),
    incomingGoalLabel: task.linked ? (task.goal ? `목표 · ${task.goal}` : '목표 연결 없음') : null,
    incomingGoalMissing: task.linked && !task.goal,
    allBusy: task.availability === 'busy',
    hasGroupTarget: targets.some((target) => target.kind === 'group'),
    mentionsGroupCapability: task.recipe.parts.includes('그룹'),
    sources,
    switchNode,
    directWires,
    wires,
    targets,
  }
}
