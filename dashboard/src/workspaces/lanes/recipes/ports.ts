/** Only jacks the current reader was offered, never addresses inferred from old cables. */
import type { PlanExample } from '../../../api/patchbay-plan-wire'
import { signalReader } from '../../../patchbay/patchbay-output-fields'
import { moduleAddrKey } from '../../../lib/patchbay-address'
import {
  humanModuleTitle, parseOutJack, outEventLabel, verdictBranch,
  type ParsedOutPort, type PatchbayGroup, type PatchbayGroupCheck, type PatchbaySnapshot,
} from '../../../patchbay/patchbay-model'
import type { Signal } from './catalog'

export type Inventory = Pick<PatchbaySnapshot, 'outJacks' | 'localSignals' | 'groups' | 'refusedGroups' | 'configuredKeeperNames' | 'templates'>
  & Partial<Pick<PatchbaySnapshot, 'availableAddons' | 'availableTools'>>

export interface Choice {
  readonly value: string
  readonly label: string
}

export interface Output extends Choice {
  readonly owner: string
  readonly family: 'workspace' | 'keeper' | 'group' | 'module'
}

export interface Target extends Choice {
  readonly name: string
  readonly group?: PatchbayGroup
}

// An output name narrows the picker. It does not attest to the upstream installation.
export const namedOutputs = [
  { signal: 'reviews', outputId: 'review_state', title: '합의 대조', package: 'review-join' },
  { signal: 'lineage', outputId: 'lineage_state', title: '출처 추적', package: 'source-lineage' },
] as const

export function addonSignal(outputId: string): Signal {
  return namedOutputs.find(output => output.outputId === outputId)?.signal ?? 'output'
}

export function isCheckSignal(kind: Signal) {
  return kind === 'checked' || kind === 'failed' || kind === 'stopped' || kind === 'invalid'
}

export function needsCheckSetup(check: PatchbayGroupCheck) {
  return check.runner === null || check.harnessSha256 === null || check.timeoutSec === null
}

function signal(port: ParsedOutPort): Signal | null {
  switch (port.kind) {
    case 'task_created': return 'create'
    case 'task_claimed': return 'claim'
    case 'task_started': return 'start'
    case 'turn_closed': return 'turn'
    case 'task_submitted': return 'submit'
    case 'task_done': return 'done'
    case 'task_cancelled': return 'cancel'
    case 'verdict_approved': return 'pass'
    case 'verdict_rejected': return 'reject'
    case 'verdict_stopped': return 'stalled'
    case 'approval_requested': return 'ask'
    case 'approval_approved': return 'allow'
    case 'approval_rejected': return 'deny'
    case 'check_passed': return 'checked'
    case 'check_failed': return 'failed'
    case 'check_stopped': return 'stopped'
    case 'check_invalid': return 'invalid'
    case 'group_all_idle': return 'idle'
    case 'tool_succeeded': return 'success'
    case 'tool_failed': return 'error'
    case 'addon_action_completed': return 'acted'
    case 'addon_output': return addonSignal(port.outputId)
    case 'board_event':
      switch (port.event) {
        case 'post_published': return 'post'
        case 'comment_published': return 'comment'
        case 'upvoted': return 'vote'
        default: return null
      }
    case 'goal_event':
      switch (port.event) {
        case 'measured': return 'measured'
        case 'criterion_reviewed': return 'criteria'
        case 'Executing': return 'executing'
        case 'Verifying': return 'verifying'
        case 'Paused': return 'paused'
        case 'Dropped': return 'dropped'
        case 'Awaiting_confirmation': return 'confirm'
        case 'Blocked': return 'block'
        case 'Completed': return 'complete'
        default: return null
      }
    // The host follows connector and tool-input cables on the same Keeper.
    // Schedules have a fixed recipient. None of these is a free notification.
    default: return null
  }
}

export function indexPorts(inventory: Inventory) {
  const { outJacks, groups, refusedGroups, configuredKeeperNames, availableAddons } = inventory
  const readSignal = signalReader(inventory)
  const examples = new Map<string, PlanExample['context']>()
  const tools = inventory.availableTools?.map(t => t.toolName) ?? []
  const from = new Map<Signal, Output[]>()
  const goals = new Set<string>()
  const targets = new Map<string, Target>()
  const names = new Map(groups.map(g => [g.id, g.name]))
  const checks = new Set<string>()
  const addonLabels = new Map(availableAddons?.map(({ runId, installationId, title }) => {
    const key = moduleAddrKey({ kind: 'addon', runId, installationId })
    return [key, title ? `${title} (${key})` : key] as const
  }))
  let verdictSource: string | null = null
  for (const group of groups) {
    const value = moduleAddrKey({ kind: 'group', id: group.id })
    targets.set(value, { value, name: group.name, label: `그룹 · ${group.name} (${group.id})`, group })
    if (group.checks.length) {
      checks.add(value)
      for (const member of group.members) checks.add(moduleAddrKey({ kind: 'keeper', name: member.name }))
    }
  }
  for (const name of configuredKeeperNames ?? []) {
    const value = moduleAddrKey({ kind: 'keeper', name })
    targets.set(value, { value, name, label: `Keeper · ${name}` })
  }
  for (const { jack, produced, exampleInput } of outJacks) {
    if (!produced) continue
    const out = parseOutJack(jack)
    if (!out) continue
    if (exampleInput) examples.set(jack, exampleInput)
    if (out.owner.kind === 'domain' && out.owner.source === 'verifier' && out.port.kind === 'all') {
      const filters = readSignal(jack)?.filters
      if (filters?.includes('verdict_approved') && filters.includes('verdict_rejected')) verdictSource = jack
    }
    if (out.owner.kind === 'goal') goals.add(out.owner.id)
    const kind = signal(out.port)
    if (kind === null) continue
    const owner = moduleAddrKey(out.owner)
    if (isCheckSignal(kind) && !checks.has(owner)) continue
    const workspace = out.owner.kind === 'domain' && !(out.owner.source === 'board' && out.owner.subBoard)
    const family = workspace ? 'workspace' : out.owner.kind === 'keeper' || out.owner.kind === 'group' ? out.owner.kind : 'module'
    const source = workspace
      ? `전체 · ${humanModuleTitle(out.owner)}`
      : targets.get(owner)?.label ?? addonLabels.get(owner) ?? (out.owner.kind === 'addon' || out.owner.kind === 'tool'
        ? owner : humanModuleTitle(out.owner, names))
    const bucket = from.get(kind) ?? []
    bucket.push({ value: jack, owner, family, label: `${source} · ${outEventLabel(out)}` })
    from.set(kind, bucket)
  }
  return { readSignal, examples, tools, from, targets, names, goals, groups, refusedGroups, keepers: configuredKeeperNames ?? [], verdictSource }
}

export type Ports = ReturnType<typeof indexPorts>

/** Only a concrete verifier event can choose an arm. The combined stream
 * and other inputs do not encode a verdict. */
export function sampleBranch(source: string, ports: Ports) {
  const jack = parseOutJack(source)
  if (!ports.verdictSource || jack?.owner.kind !== 'domain' || jack.owner.source !== 'verifier') return null
  switch (jack.port.kind) {
    case 'verdict_approved': return verdictBranch.approved
    case 'verdict_rejected':
    case 'verdict_stopped': return verdictBranch.rejected
    default: return null
  }
}
