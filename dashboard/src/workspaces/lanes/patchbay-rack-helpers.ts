/** Constants, types, port and wiring helpers, and stateless templates the parts of the rack share. */

import type { SyntheticEvent } from 'react'
import { html } from '../../lib/html'
import { LaneHeadTile, type LaneHeadSize } from './lane-head-tile'
import { LANE_ARCHETYPE_META, parseLaneArchetype, resolvePatchIdentity } from './lane-identity'
import { moduleAddrKey, splitOutJack } from './patchbay-address'
import {
  APPROVAL_CLEAR_LABEL,
  DEFAULT_GOAL_PHASE,
  encodeGateExpr,
  GOAL_PHASE_OPTIONS,
  GROUP_HAS_IDLE_LABEL,
  parseGateExpr,
  parseInJack,
  parseOutJack,
  SILENT_JACK_REASON,
  TOOL_RESULT_PORTS,
  type ParsedFilterKind,
  type ParsedGateKind,
  type PatchbayAddonPort,
  type PatchbayCable,
  type PatchbayCategoryFilter,
  type PatchbayGroup,
  type PatchbayMemberStatus,
  type PatchbayOutJack,
  type PatchbayPatch,
  type PatchbayTemplate,
  type PatchbayToolPort,
} from './patchbay-model'

// One empty list each, so a rack with nothing read yet keeps handing its memos the same value.
export const NO_PATCHES: readonly PatchbayPatch[] = []
export const NO_CABLES: readonly PatchbayCable[] = []
export const NO_UTILITIES: PatchbayPatch['utilities'] = []
export const NO_OUT_JACKS: readonly PatchbayOutJack[] = []

const CIRCLED_NUMS = ['①', '②', '③', '④', '⑤', '⑥', '⑦', '⑧', '⑨', '⑩', '⑪', '⑫'] as const
export const VISIBLE_FLOW_CHIPS_DEFAULT = 4

export const CATEGORY_TABS: readonly { readonly id: PatchbayCategoryFilter; readonly label: string }[] = [
  { id: 'all', label: '전체' },
  { id: 'goals', label: '목표' },
  { id: 'tools', label: '도구' },
  { id: 'plugins', label: 'Add-on' },
  { id: 'groups', label: '그룹' },
]

export const GROUP_DEFAULT_OUT_PORTS: readonly string[] = [
  'task_submitted',
  'task_created',
  'verdict_approved',
  'verdict_rejected',
  'verdict_stopped',
  'approval_requested',
  'approval_approved',
  'approval_rejected',
  'all_idle',
]

export const KEEPER_DEFAULT_OUT_PORTS: readonly string[] = [
  'turn_closed',
  'approval_requested',
  'approval_approved',
  'approval_rejected',
]

/** How a walk ends: with an answer, with its reviewer's refusal, or without either. */
export const WALK_OUT_PORTS: readonly string[] = ['answered', 'blocked', 'failed']

/** A channel message and the Keeper's answer to it. */
export const CONNECTOR_OUT_PORTS: readonly string[] = ['connector_message', 'connector_answer']

/** What only an operator's patch may take from a Keeper: the channel posts that call its app's owner, and its tool
 *  calls. */
export const OPERATOR_OUT_PORTS: readonly string[] = ['owner_mention', 'tool_input']

/** A check's endings. Only a group with check definitions, and its members, list these: a run starts nowhere else. */
export const CHECK_OUT_PORTS: readonly string[] = ['check_passed', 'check_failed', 'check_stopped', 'check_invalid']

export const FILTER_KIND_OPTIONS: readonly { readonly kind: Exclude<ParsedFilterKind, 'custom'>; readonly label: string }[] = [
  { kind: 'any', label: '모든 신호' },
  { kind: 'verdict_approved', label: '승인 판정만' },
  { kind: 'verdict_rejected', label: '반려 판정만' },
  { kind: 'has_ref_task', label: '작업 첨부됨' },
  { kind: 'has_ref_goal', label: '목표 첨부됨' },
  { kind: 'has_ref_verification', label: '검증 첨부됨' },
  { kind: 'has_ref_addon_output', label: 'Add-on 출력' },
  { kind: 'tool', label: '특정 도구' },
  { kind: 'goal', label: '특정 목표' },
]

const GATE_KIND_OPTIONS: readonly { readonly kind: Exclude<ParsedGateKind, 'custom'>; readonly label: string }[] = [
  { kind: 'always_open', label: '항상 통과' },
  { kind: 'group_has_idle', label: GROUP_HAS_IDLE_LABEL },
  { kind: 'approval_clear', label: APPROVAL_CLEAR_LABEL },
  { kind: 'goal_phase', label: '목표 단계 일치' },
  { kind: 'always_closed', label: '항상 차단' },
]

const CABLE_GATE_KIND_OPTIONS: readonly { readonly kind: Exclude<ParsedGateKind, 'custom'>; readonly label: string }[] = [
  { kind: 'always_open', label: '조건 없음' },
  { kind: 'group_has_idle', label: GROUP_HAS_IDLE_LABEL },
  { kind: 'approval_clear', label: APPROVAL_CLEAR_LABEL },
  { kind: 'goal_phase', label: '목표 단계 일치' },
  { kind: 'always_closed', label: '항상 차단' },
]

export type PortTone = 'orange' | 'blue' | 'ochre' | 'green'

/** The key of a group member's status card. */
export const memberCardKey = (groupId: string, name: string) => `${groupId}:${name}`
/** The key of the status card of a Keeper on the 개인 Keeper card. A group id is a slug, so no member key starts with `@`. */
export const directCardKey = (name: string) => `@${name}`

/** A template's tile, drawn with the inputs the rack head uses once the template opens as a patch: the
 *  cover the template names, or else the poster of the id it opens under. */
export function templateTile(patch: PatchbayPatch, size: LaneHeadSize) {
  const identity = resolvePatchIdentity(patch)
  return html`
    <${LaneHeadTile}
      archetype=${identity.archetype}
      seed=${patch.id}
      cover=${identity.cover}
      size=${size}
    />
  `
}

/** The kind the template names; nothing when it names none. */
export function archetypeBadge(patch: PatchbayPatch) {
  const archetype = parseLaneArchetype(patch.archetype ?? null)
  return archetype === null
    ? null
    : html`<span className="pb-pop-badge" data-archetype=${archetype}>${LANE_ARCHETYPE_META[archetype].label}</span>`
}

/** The Keepers the cables send from or deliver to by name, in cable order, with repeats. */
export function keepersWiredBy(cables: readonly PatchbayCable[]): readonly string[] {
  const names: string[] = []
  for (const c of cables) {
    const out = parseOutJack(c.fromJack)
    if (out?.owner.kind === 'keeper') names.push(out.owner.name)
    const inp = parseInJack(c.toJack)
    if (inp?.target.kind === 'keeper') names.push(inp.target.name)
  }
  return names
}

export type OpenPopover = 'head' | 'preset' | 'walkthrough' | 'add' | 'filter' | 'modules' | null

/** The list summarizes stored activity without any transient pulse. */
export const NO_PULSE: ReadonlySet<string> = new Set()

export const REFRESH_KEPT_EDITS_NOTICE = '목록을 다시 읽었습니다. 저장하지 않은 변경은 그대로 두었습니다.'

/** Why a jack does not pick up a cable while the rack shows the patch in 보기. */
export const VIEW_MODE_EDIT_NOTE = '보기 중입니다. 연결을 바꾸려면 「편집 시작」을 누르세요.'

/** Why a jack nothing rings shows no 통과 미리보기: a signal from it cannot happen. */
export const SILENT_PULSE_NOTE = `${SILENT_JACK_REASON}. 통과 미리보기도 없습니다.`

export type NewPatchForm = { readonly suggestion: string; readonly slug: string }

export function hasNewPatchInput(form: NewPatchForm | null): boolean {
  return form !== null && form.slug !== form.suggestion
}

// A group belongs to the workspace. Closing the patch editor may hide its
// form, but only a cancel, a matching save or lost authority clears the input.
export type GroupForm = {
  readonly open: boolean
  readonly fields: { readonly id: string; readonly name: string; readonly goals: string }
}

export function hasGroupInput(fields: GroupForm['fields']): boolean {
  return !!(fields.id || fields.name || fields.goals)
}

export function hideGroupForm(form: GroupForm | null): GroupForm | null {
  if (form === null || !form.open) return form
  return hasGroupInput(form.fields) ? { open: false, fields: form.fields } : null
}

/** A step that would replace the edited patch on the rack. It waits until the
 *  reader says what happens to the edits. */
export type PendingMove =
  | { readonly kind: 'open'; readonly patchId: string }
  | { readonly kind: 'new'; readonly patch: PatchbayPatch }
  /** The id the template opens under is chosen when it is put on the rack. */
  | { readonly kind: 'template'; readonly template: PatchbayTemplate }
  | { readonly kind: 'revert' }

/** What the reader is asked before `move`, about the patch whose edits it
 *  would replace. */
export function pendingMoveQuestion(move: PendingMove, patch: Pick<PatchbayPatch, 'id' | 'name'>): string {
  const patchName = patch.name || patch.id
  switch (move.kind) {
    case 'revert':
      return `서버에서 목록을 다시 불러오고 ‘${patch.id}’의 초안을 버리시겠습니까? 서버에 없는 내용은 먼저 복사해 두세요.`
    case 'open':
      return `${patchName}에 저장하지 않은 변경이 있습니다. 다른 패치를 열기 전에 어떻게 하시겠습니까?`
    case 'new':
      return `${patchName}에 저장하지 않은 변경이 있습니다. 새 패치를 만들기 전에 어떻게 하시겠습니까?`
    case 'template':
      return `${patchName}에 저장하지 않은 변경이 있습니다. 템플릿을 새 패치로 열기 전에 어떻게 하시겠습니까?`
  }
}

export interface BayPort {
  readonly jack: string
  /** The event word (턴 종료, 성공). With `owner`, the jack's name is `owner label`. */
  readonly label: string
  /** The Keeper or tool the jack belongs to, when one card holds jacks of many of them. */
  readonly owner?: string
  readonly tone: PortTone
  readonly wired: boolean
  readonly dir: 'in' | 'out'
}

export function epochSecNow(): number {
  return Math.floor(Date.now() / 1000)
}

/** A disk failure on the server is not a fault in the patch, so the rack says so before the reason. */
export function storageFailureMessage(reason: string): string {
  return `서버 디스크 오류로 바뀐 것이 없습니다: ${reason}`
}

export function circledIndex(index: number): string {
  return CIRCLED_NUMS[index - 1] ?? `${index}.`
}

export function formatSlugTitle(slug: string): string {
  return slug
    .split(/[-_]+/)
    .filter(Boolean)
    .map((part) => (part.length <= 2 ? part.toUpperCase() : `${part[0]!.toUpperCase()}${part.slice(1)}`))
    .join(' ')
}

/** Each group's name by its id. A group with no name is called by its id, spaced out. */
export function groupNames(groups: readonly PatchbayGroup[]): ReadonlyMap<string, string> {
  return new Map(groups.map((g) => [g.id, g.name || formatSlugTitle(g.id)]))
}

/** The button that opens or folds the jacks a card keeps behind it. */
export function foldLabel(expanded: boolean, hidden: number): string {
  return expanded ? '접기' : `+${hidden} 잭`
}

export const keeperKey = (name: string) => moduleAddrKey({ kind: 'keeper', name })
export const walkKey = (id: string) => moduleAddrKey({ kind: 'walk', id })
export const groupKey = (id: string) => moduleAddrKey({ kind: 'group', id })
export const utilityKey = (id: string) => moduleAddrKey({ kind: 'utility', id })
export const fusionKey = (id: string) => moduleAddrKey({ kind: 'fusion', id })
export const scheduleKey = (id: string) => moduleAddrKey({ kind: 'schedule', id })
export const toolKey = (tool: PatchbayToolPort) => moduleAddrKey({ kind: 'tool', name: tool.toolName })
export const addonKey = (addon: Pick<PatchbayAddonPort, 'runId' | 'installationId'>) =>
  moduleAddrKey({ kind: 'addon', runId: addon.runId, installationId: addon.installationId })

export function wiredOutPortsFor(moduleKey: string, cables: readonly PatchbayCable[]): readonly string[] {
  const ports = cables.flatMap((cable) => {
    const from = splitOutJack(cable.fromJack)
    return from?.module === moduleKey ? [from.port] : []
  })
  return [...new Set(ports)]
}

export function mergeUnique(base: readonly string[], extra: readonly string[]): readonly string[] {
  if (extra.length === 0) return base
  const out = [...base]
  for (const item of extra) {
    if (!out.includes(item)) out.push(item)
  }
  return out
}

/** A card lists a tool's events one by one, so `all`, which stands for every one of them, is left out. */
export function defaultPortsForTool(tool: PatchbayToolPort): readonly string[] {
  return tool.outPorts.filter((port) => port !== 'all')
}

export function mergeWiredTools(
  catalog: readonly PatchbayToolPort[],
  cables: readonly PatchbayCable[],
): readonly PatchbayToolPort[] {
  const byName = new Map(catalog.map((t) => [t.toolName, t]))
  for (const cable of cables) {
    const out = parseOutJack(cable.fromJack)
    if (out?.owner.kind !== 'tool') continue
    if (!byName.has(out.owner.name)) {
      byName.set(out.owner.name, {
        toolName: out.owner.name,
        category: 'wired',
        outPorts: TOOL_RESULT_PORTS,
      })
    }
  }
  return [...byName.values()]
}

export function mergeWiredAddons(
  catalog: readonly PatchbayAddonPort[],
  cables: readonly PatchbayCable[],
): readonly PatchbayAddonPort[] {
  const byKey = new Map<string, {
    runId: string
    installationId: string
    outputs: Set<string>
    actions: Set<string>
    inPorts: Set<string>
    outPorts: Set<string>
    /** What the server offers. An Add-on known only from a cable has none, so whether its jacks ring is not known. */
    outJacks: PatchbayOutJack[]
  }>()
  const ensure = (runId: string, installationId: string) => {
    const key = addonKey({ runId, installationId })
    let entry = byKey.get(key)
    if (!entry) {
      entry = {
        runId,
        installationId,
        outputs: new Set(),
        actions: new Set(),
        inPorts: new Set(['refresh']),
        outPorts: new Set(),
        outJacks: [],
      }
      byKey.set(key, entry)
    }
    return entry
  }

  for (const a of catalog) {
    const entry = ensure(a.runId, a.installationId)
    for (const o of a.outputs) entry.outputs.add(o)
    for (const act of a.actions) entry.actions.add(act)
    for (const ip of a.inPorts) entry.inPorts.add(ip)
    for (const op of a.outPorts) entry.outPorts.add(op)
    entry.outJacks.push(...a.outJacks)
  }

  for (const cable of cables) {
    const out = parseOutJack(cable.fromJack)
    if (out?.owner.kind === 'addon') {
      const entry = ensure(out.owner.runId, out.owner.installationId)
      if (out.port.kind === 'addon_output') entry.outputs.add(out.port.outputId)
      else if (out.port.kind === 'addon_action_completed') entry.actions.add(out.port.actionId)
      else if (out.port.kind === 'all') entry.outPorts.add('all')
    }
    const inp = parseInJack(cable.toJack)
    if (inp?.target.kind === 'addon') {
      const entry = ensure(inp.target.runId, inp.target.installationId)
      if (inp.port.kind === 'addon_act') {
        entry.actions.add(inp.port.actionId)
        entry.inPorts.add(`act:${inp.port.actionId}`)
      } else if (inp.port.kind === 'addon_refresh') {
        entry.inPorts.add('refresh')
      }
    }
  }

  return [...byKey.values()].map((e) => ({
    runId: e.runId,
    installationId: e.installationId,
    outputs: [...e.outputs],
    actions: [...e.actions],
    inPorts: [...e.inPorts],
    outPorts: [...e.outPorts],
    outJacks: e.outJacks,
  }))
}

export function extractQuorumPorts(groupId: string, cables: readonly PatchbayCable[], preferredK: number): readonly number[] {
  const ks = new Set<number>()
  for (const cable of cables) {
    const to = parseInJack(cable.toJack)
    if (to?.target.kind !== 'group' || to.target.id !== groupId || to.port.kind !== 'group_quorum') continue
    if (Number.isSafeInteger(to.port.required) && to.port.required >= 1) ks.add(to.port.required)
  }
  ks.add(Math.max(1, preferredK))
  return [...ks].sort((a, b) => a - b)
}

export function clonePatch(patch: PatchbayPatch): PatchbayPatch {
  return {
    ...patch,
    editBase: patch.editBase ?? { current: patch.revision ? patch : null },
    archetype: patch.archetype ?? null,
    cover: patch.cover ?? null,
    mounted: [...(patch.mounted ?? [])],
    bays: (patch.bays ?? []).map((bay) => ({ ...bay, modules: [...bay.modules] })),
    utilities: patch.utilities.map((u) => ({ ...u, branches: [...u.branches] })),
    walks: patch.walks.map((w) => ({ ...w, tools: [...w.tools] })),
    cables: patch.cables.map((c) => ({ ...c })),
  }
}

export function mergeGroupAndRoleProgress(
  prevGroups: readonly PatchbayGroup[],
  createdGroups: readonly PatchbayGroup[],
  assignedPairs: readonly { readonly keeperName: string; readonly groupId: string }[],
): readonly PatchbayGroup[] {
  const baseGroups = [
    ...prevGroups,
    ...createdGroups.filter((cg) => !prevGroups.some((g) => g.id === cg.id)),
  ]
  const statusMap = new Map<string, PatchbayMemberStatus>()
  for (const g of baseGroups) {
    for (const m of g.members) statusMap.set(m.name, m.status)
  }
  const movedSet = new Map(assignedPairs.map((p) => [p.keeperName, p.groupId]))
  return baseGroups.map((g) => {
    const kept = g.members.filter((m) => !movedSet.has(m.name) || movedSet.get(m.name) === g.id)
    const additions = assignedPairs
      .filter((p) => p.groupId === g.id && !kept.some((m) => m.name === p.keeperName))
      .map((p) => ({ name: p.keeperName, status: statusMap.get(p.keeperName) ?? ('IDLE' as const) }))
    return additions.length > 0 || kept.length !== g.members.length
      ? { ...g, members: [...kept, ...additions] }
      : g
  })
}

/** The groups after `keeperName` was put in `groupId`, or taken out of every
 *  group when `groupId` is null. A Keeper is in one group at most. */
export function moveKeeperBetweenGroups(
  groups: readonly PatchbayGroup[],
  keeperName: string,
  groupId: string | null,
): readonly PatchbayGroup[] {
  if (groupId !== null) return mergeGroupAndRoleProgress(groups, [], [{ keeperName, groupId }])
  return groups.map((g) =>
    g.members.some((m) => m.name === keeperName)
      ? { ...g, members: g.members.filter((m) => m.name !== keeperName) }
      : g,
  )
}

/** Why a Keeper cannot be put in a group, shown beside its name. */
export const KEEPER_WITHOUT_PROFILE_NOTE = '설정 파일이 없어 그룹에 넣을 수 없음'

export function formatPartialAppliedSuffix(createdCount: number, assignedCount: number): string {
  const parts: string[] = []
  if (createdCount > 0) parts.push(`그룹 생성 ${createdCount}개`)
  if (assignedCount > 0) parts.push(`Keeper 배정 ${assignedCount}명`)
  return parts.length > 0 ? ` — 이미 반영됨: ${parts.join(', ')}` : ''
}

export const DOMAIN_CARD_TITLE = '기본 이벤트'
export const TOOLS_CARD_TITLE = '도구 실행'
export const KEEPERS_CARD_TITLE = '직접 받은함'

/**
 * The jack as a reader names it: its module, then its event word. A card that holds many Keepers
 * or tools names each jack by its own Keeper or tool, so two cards never give one name to two jacks.
 */
export function jackName(port: BayPort, module: string): string {
  return `${port.owner ?? module} ${port.label}`
}

export function filterBayPorts(
  allPorts: readonly BayPort[],
  expanded: boolean,
  armedOutJack: string | null,
  isCompatibleIn: (jack: string) => boolean,
  keepOnePrimaryWhenEmpty: boolean,
  pinnedJack?: string | null,
): { readonly visible: readonly BayPort[]; readonly hiddenCount: number } {
  if (expanded) return { visible: allPorts, hiddenCount: 0 }
  const kept: BayPort[] = []
  for (const port of allPorts) {
    if (port.wired) {
      kept.push(port)
    } else if (armedOutJack !== null && port.dir === 'in' && isCompatibleIn(port.jack)) {
      kept.push(port)
    } else if (armedOutJack !== null && port.dir === 'out' && port.jack === armedOutJack) {
      kept.push(port)
    } else if (pinnedJack !== null && pinnedJack !== undefined && port.jack === pinnedJack) {
      kept.push(port)
    }
  }
  if (kept.length === 0 && keepOnePrimaryWhenEmpty && allPorts.length > 0) {
    kept.push(allPorts[0]!)
  }
  return {
    visible: kept,
    hiddenCount: Math.max(0, allPorts.length - kept.length),
  }
}

function isParsedGateKind(raw: string): raw is ParsedGateKind {
  return (
    raw === 'always_open'
    || raw === 'always_closed'
    || raw === 'approval_clear'
    || raw === 'group_has_idle'
    || raw === 'goal_phase'
    || raw === 'custom'
  )
}

export function isParsedFilterKind(raw: string): raw is ParsedFilterKind {
  return (
    raw === 'any'
    || raw === 'verdict_approved'
    || raw === 'verdict_rejected'
    || raw === 'has_ref_task'
    || raw === 'has_ref_goal'
    || raw === 'has_ref_verification'
    || raw === 'has_ref_addon_output'
    || raw === 'tool'
    || raw === 'goal'
    || raw === 'custom'
  )
}

/** What a gate can be written about. */
export interface GateBuilderContext {
  readonly groups: readonly PatchbayGroup[]
  readonly goalFilterIds: readonly string[]
  readonly goalTitleById: ReadonlyMap<string, string>
}

interface GateBuilderOptions {
  readonly idPrefix: string
  readonly optional: boolean
  readonly disabled: boolean
  readonly compact: boolean
}

/** Structured Korean gate-expression builder (zero raw code DSL). */
export function renderPatchbayGateBuilder(
  rawGate: string | null,
  onChange: (next: string | null) => void,
  ctx: GateBuilderContext,
  opts: GateBuilderOptions,
) {
  const { groups, goalFilterIds, goalTitleById } = ctx
  const parsed = parseGateExpr(rawGate)
  const kindOptions = opts.optional ? CABLE_GATE_KIND_OPTIONS : GATE_KIND_OPTIONS
  const defaultGroupId = groups[0]?.id ?? ''
  const defaultGoalId = goalFilterIds[0] ?? ''
  const showNegate = parsed.kind === 'group_has_idle' || parsed.kind === 'approval_clear' || parsed.kind === 'goal_phase'

  const handleKindChange = (nextRaw: string) => {
    if (!isParsedGateKind(nextRaw)) return
    onChange(
      encodeGateExpr(
        {
          kind: nextRaw,
          negated: nextRaw === 'always_open' || nextRaw === 'always_closed' ? false : parsed.negated,
          groupId: parsed.groupId || defaultGroupId,
          goalId: parsed.goalId || defaultGoalId,
          phase: parsed.phase || DEFAULT_GOAL_PHASE,
          raw: parsed.raw,
        },
        opts.optional,
      ),
    )
  }

  return html`
    <div className=${`pb-dsl-builder ${opts.compact ? 'pb-dsl-builder--compact' : 'pb-dsl-builder--stack'}`}>
      <select
        className="pb-dsl-select"
        data-testid=${`${opts.idPrefix}-kind`}
        aria-label="통과 조건 종류"
        disabled=${opts.disabled}
        value=${parsed.kind}
        title=${rawGate ?? '항상 통과'}
        onChange=${(e: SyntheticEvent<HTMLSelectElement>) => handleKindChange(e.currentTarget.value)}
      >
        ${kindOptions.map((opt) => html`
          <option key=${opt.kind} value=${opt.kind}>${opt.label}</option>
        `)}
        ${parsed.kind === 'custom' && html`
          <option value="custom">사용자 지정 조건</option>
        `}
      </select>

      ${parsed.kind === 'group_has_idle' && html`
        <select
          className="pb-dsl-select"
          data-testid=${`${opts.idPrefix}-group`}
          aria-label="대상 그룹"
          disabled=${opts.disabled}
          value=${parsed.groupId}
          onChange=${(e: SyntheticEvent<HTMLSelectElement>) =>
            onChange(encodeGateExpr({ ...parsed, groupId: e.currentTarget.value }, opts.optional))}
        >
          ${!groups.some((g) => g.id === parsed.groupId) && parsed.groupId && html`
            <option value=${parsed.groupId}>${parsed.groupId}</option>
          `}
          ${groups.map((g) => html`
            <option key=${g.id} value=${g.id}>${g.name || g.id}</option>
          `)}
        </select>
      `}

      ${parsed.kind === 'goal_phase' && html`
        <select
          className="pb-dsl-select"
          data-testid=${`${opts.idPrefix}-goal`}
          aria-label="대상 목표"
          disabled=${opts.disabled}
          value=${parsed.goalId}
          onChange=${(e: SyntheticEvent<HTMLSelectElement>) =>
            onChange(encodeGateExpr({ ...parsed, goalId: e.currentTarget.value }, opts.optional))}
        >
          ${!goalFilterIds.includes(parsed.goalId) && parsed.goalId && html`
            <option value=${parsed.goalId}>${goalTitleById.get(parsed.goalId) ?? parsed.goalId}</option>
          `}
          ${goalFilterIds.length === 0 && !parsed.goalId && html`
            <option value="">목표 없음</option>
          `}
          ${goalFilterIds.map((gid) => html`
            <option key=${gid} value=${gid}>${goalTitleById.get(gid) ?? gid}</option>
          `)}
        </select>
        <select
          className="pb-dsl-select"
          data-testid=${`${opts.idPrefix}-phase`}
          aria-label="목표 단계"
          disabled=${opts.disabled}
          value=${parsed.phase}
          onChange=${(e: SyntheticEvent<HTMLSelectElement>) =>
            onChange(encodeGateExpr({ ...parsed, phase: e.currentTarget.value }, opts.optional))}
        >
          ${GOAL_PHASE_OPTIONS.map((p) => html`
            <option key=${p.value} value=${p.value}>${p.label}</option>
          `)}
        </select>
      `}

      ${parsed.kind === 'custom' && html`
        <span className="pb-custom-badge" title=${parsed.raw}>복합 조건</span>
      `}

      ${showNegate && html`
        <button
          type="button"
          className="pb-neg-btn"
          data-testid=${`${opts.idPrefix}-neg`}
          disabled=${opts.disabled}
          aria-pressed=${parsed.negated}
          title="조건을 반대로 적용합니다"
          onClick=${() => onChange(encodeGateExpr({ ...parsed, negated: !parsed.negated }, opts.optional))}
        >
          ${parsed.negated ? '조건 반전됨' : '조건 반전'}
        </button>
      `}
    </div>
  `
}

/** The owner line may be cut short; the event line under it stays whole, so jacks of one long name differ. */
export function renderPortLabel(port: BayPort, module: string) {
  return html`
    <span className="pb-port-label" title=${jackName(port, module)}>
      ${port.owner !== undefined && html`<span className="pb-port-owner">${port.owner}</span>`}
      <span className="pb-port-event">${port.label}</span>
    </span>
  `
}
