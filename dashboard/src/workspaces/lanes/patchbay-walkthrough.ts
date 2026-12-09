/**
 * Pure interactive hands-on walkthrough ("따라해보기") tracks for the Patchbay.
 *
 * Each track opens an isolated, unsaved, disabled (`enabled = false`) sandbox
 * draft with dedicated template group slots and tool ports so learners can
 * practice wiring cables, expanding optional `tool:*` tap-out ports, toggling
 * `exclude_actor` / `CARRY` wake modes, assembling a `JOIN` utility, and running
 * `신호 흘려보기` (`PULSE`) without touching live workspace patches or requiring
 * pre-existing server groups/tools.
 */

import type { BuiltInCoverSlug, LaneArchetype } from './lane-identity'
import {
  nextUniqueSlug,
  parseInJack,
  parseOutJack,
  renderPatchToml,
  type ParsedModuleAddr,
  type PatchbayCable,
  type PatchbayGroup,
  type PatchbayPatch,
  type PatchbayToolPort,
  type PatchbayUtility,
} from './patchbay-model'
import type { PresetGroupSpec } from './patchbay-presets'

export type WalkthroughTrackId =
  | 'track-basic-handoff'
  | 'track-tools-tapout'
  | 'track-logic-join'
  | 'track-verdict-loop'

export interface WalkthroughStep {
  readonly id: string
  readonly title: string
  readonly instruction: string
  readonly rationale: string
}

export interface WalkthroughTrack {
  readonly id: WalkthroughTrackId
  readonly code: string
  readonly title: string
  readonly shortLabel: string
  readonly durationLabel: string
  readonly summary: string
  readonly archetype: LaneArchetype
  readonly cover: BuiltInCoverSlug
  readonly patchId: string
  readonly patchName: string
  readonly patchDescription: string
  readonly groups: readonly PresetGroupSpec[]
  readonly sandboxTools: readonly PatchbayToolPort[]
  readonly steps: readonly WalkthroughStep[]
}

export interface WalkthroughEvalInput {
  readonly draft: PatchbayPatch | null
  readonly armedOutJack: string | null
  readonly selectedCableId: string | null
  readonly openPopover: string | null
  readonly expandedStrips: ReadonlySet<string>
  readonly pulsedAfterWiring: boolean
}

export interface WalkthroughProgress {
  readonly completedSteps: readonly boolean[]
  readonly activeStepIndex: number | null
  readonly allDone: boolean
  readonly targetTestId: string | null
  readonly wiringReadyForPulse: boolean
  readonly pulseCableId: string | null
  readonly pulseFromJack: string | null
}

export type WalkthroughPulseRequest =
  | { readonly kind: 'cable'; readonly cableId: string }
  | { readonly kind: 'jack'; readonly fromJack: string }

export interface WalkthroughAutofillResult {
  readonly nextDraft: PatchbayPatch | null
  readonly armedOutJack?: string | null
  readonly selectedCableId?: string | null
  readonly expandStripKey?: string
  readonly closePopover?: boolean
  readonly triggerPulse?: WalkthroughPulseRequest
}

const BASIC_HANDOFF_TRACK: WalkthroughTrack = {
  id: 'track-basic-handoff',
  code: '01',
  title: '코스 1 · 첫 그룹 바통 터치 꽂기',
  shortLabel: '첫 그룹 바통 터치',
  durationLabel: '약 2분 · 4단계',
  summary: '도구 지정 없이 작업 제출 신호를 구현 그룹 → 리뷰 그룹으로 넘기고 본인 제외와 신호 흐름을 확인합니다.',
  archetype: 'pipeline',
  cover: 'design-atelier',
  patchId: 'walkthrough-basic-handoff',
  patchName: '연습 · 첫 그룹 바통 터치',
  patchDescription: 'Task submitted -> builders -> reviewers handoff with exclude_actor',
  groups: [
    {
      id: 'builders',
      name: '구현 그룹',
      role: '작업 구현·제출',
      description: '작업 구현·제출',
      instructions: '자율적으로 도구를 선택해 작업을 구현하고 검증에 제출합니다',
      templateKeepers: ['dev-minji', 'dev-jun'],
    },
    {
      id: 'reviewers',
      name: '리뷰 그룹',
      role: '교차 검토',
      description: '교차 검토',
      instructions: '작성자 본인을 제외하고 제출된 작업을 교차 검토합니다',
      templateKeepers: ['rev-sora'],
    },
  ],
  sandboxTools: [],
  steps: [
    {
      id: 'arm-task-submitted',
      title: '출력 포트 집기',
      instruction: '상단「기본 이벤트」카드의 작업 제출 출력(↑) 잭을 누른 채 끌기 시작하세요. 눌렀다 떼면 잭이 집힙니다.',
      rationale: '패치 케이블은 항상 내보냄(↑) 잭에서 시작해 받음(↓) 잭으로 연결됩니다.',
    },
    {
      id: 'wire-builders',
      title: '구현 그룹에 연결',
      instruction: '하단「구현 그룹」카드의 빈 담당 1명 입력(↓) 잭에 놓아 첫 신호선을 꽂으세요. 집은 잭이 있으면 그 잭을 눌러도 됩니다.',
      rationale: 'dispatch_one은 쉬고 있는 키퍼 1명만 깨워 중복 작업을 막습니다.',
    },
    {
      id: 'wire-reviewers-excl',
      title: '리뷰 그룹 교차 검토 + 본인 제외',
      instruction: '「구현 그룹」작업 제출(↑) 잭을 「리뷰 그룹」빈 담당 1명(↓) 잭으로 끌어 잇고, 작성자 본인 제외가 켜져 있는지 확인하세요.',
      rationale: 'exclude_actor = true를 켜면 작업을 제출한 키퍼가 스스로 리뷰하는 루프를 차단합니다.',
    },
    {
      id: 'pulse-basic',
      title: '신호 흘려보기',
      instruction: '상단 두 번째 바의「신호 흘려보기」를 누르거나 작업 제출(↑)을 Shift+클릭하세요.',
      rationale: '실제 키퍼를 깨우지 않고도 어느 케이블과 그룹으로 신호가 전파되는지 즉시 시뮬레이션합니다.',
    },
  ],
}

const TOOLS_TAPOUT_TRACK: WalkthroughTrack = {
  id: 'track-tools-tapout',
  code: '02',
  title: '코스 2 · Tools 이벤트 감지 패치',
  shortLabel: 'Tools 이벤트 감지',
  durationLabel: '약 2분 · 4단계',
  summary: '키퍼의 도구 선택을 강제하지 않고, 도구 실패·성공 결과만 출력 전용(↑)으로 감지해 구조·기록 그룹에 연결합니다.',
  archetype: 'watch',
  cover: 'incident-rescue',
  patchId: 'walkthrough-tools-tapout',
  patchName: '연습 · Tools 이벤트 감지',
  patchDescription: 'Output-only tool tap-out: a failure wakes the rescue group, a success rides the next turn',
  groups: [
    {
      id: 'incident-group',
      name: '장애 구조 그룹',
      role: '실패 즉시 대응',
      description: '실패 즉시 대응',
      instructions: '도구 실행 실패 신호를 받으면 원인을 진단하고 복구합니다',
      templateKeepers: ['ops-han'],
    },
    {
      id: 'ops-chronicle',
      name: '운영 기록 그룹',
      role: '성공 이력 적재',
      description: '성공 이력 적재',
      instructions: '상태 전이 성공 결과를 모아 회고 기록을 남깁니다',
      templateKeepers: ['log-yuna'],
    },
  ],
  sandboxTools: [
    {
      toolName: 'masc_lane_act',
      category: 'lane',
      outPorts: ['succeeded', 'failed', 'all'],
    },
    {
      toolName: 'masc_transition',
      category: 'task',
      outPorts: ['succeeded', 'failed', 'all'],
    },
  ],
  steps: [
    {
      id: 'expand-tools',
      title: '도구 포트 펼치기',
      instruction: '상단「도구 실행」카드의 +포트 펼치기 버튼을 클릭하세요.',
      rationale: 'tool:* 모듈은 출력 전용(↑) 탭아웃입니다. 키퍼의 도구 선택은 자율이며, 실행이 끝난 결과(성공·실패) 신호만 감지합니다.',
    },
    {
      id: 'wire-tool-failed',
      title: '실패 신호 → 장애 구조 그룹',
      instruction: 'lane_act 실패(↑) 잭을 하단「장애 구조 그룹」빈 담당 1명(↓) 잭으로 끌어 이으세요.',
      rationale: '실패 이벤트에만 NOW(즉시) 케이블을 달아 정상 실행 때는 방해하지 않고 이상 시에만 대응 그룹을 깨웁니다.',
    },
    {
      id: 'wire-tool-carry',
      title: '성공 신호 → 기록 그룹 (CARRY)',
      instruction: 'transition 성공(↑) 잭을 「운영 기록 그룹」그룹 전체(↓) 잭으로 끌어 이은 뒤 전달 시점을「다음 턴에 동봉」으로 바꾸세요.',
      rationale: 'CARRY(carry) 모드는 따로 턴을 깨우지 않습니다. 받는 키퍼의 다음 턴에 무슨 일이 있었는지 한 문장으로 싣습니다.',
    },
    {
      id: 'pulse-tools',
      title: '신호 흘려보기',
      instruction: '「신호 흘려보기」버튼이나 tool 출력(↑) Shift+클릭으로 실패·성공 분기 경로를 확인하세요.',
      rationale: '실제 도구 호출 없이도 감지 대상과 깨움 경로가 올바르게 이어졌는지 검증합니다.',
    },
  ],
}

const LOGIC_JOIN_TRACK: WalkthroughTrack = {
  id: 'track-logic-join',
  code: '03',
  title: '코스 3 · 합류 대기(JOIN) 조립',
  shortLabel: '합류 대기(JOIN)',
  durationLabel: '약 2분 · 3단계',
  summary: '작업 제출과 승인 판정이 모두 도착한 뒤에만 배포 그룹을 깨우는 JOIN 동기화 장치를 직접 조립합니다.',
  archetype: 'pipeline',
  cover: 'it-studio',
  patchId: 'walkthrough-logic-join',
  patchName: '연습 · 합류 대기(JOIN)',
  patchDescription: 'Join task_submitted and verdict_approved before waking release-group',
  groups: [
    {
      id: 'builders',
      name: '구현 그룹',
      role: '작업 제출',
      description: '작업 제출',
      instructions: '구현을 마치면 작업을 검증에 제출합니다',
      templateKeepers: ['dev-minji'],
    },
    {
      id: 'release-group',
      name: '배포 그룹',
      role: '합류 후 배포',
      description: '합류 후 배포',
      instructions: '산출물과 검증 승인이 모두 모이면 배포를 진행합니다',
      templateKeepers: ['rel-tae'],
    },
  ],
  sandboxTools: [],
  steps: [
    {
      id: 'add-join',
      title: '합류 대기(JOIN) 추가',
      instruction: '상단「+ 추가 ▾」메뉴를 열고「합류 대기」를 선택하세요.',
      rationale: 'JOIN 유틸리티는 같은 subject_key로 필요한 슬롯 신호가 모두 도착할 때까지 다음 단계를 보류합니다.',
    },
    {
      id: 'wire-join-slots',
      title: '두 입력 슬롯 연결',
      instruction: '「구현 그룹」작업 제출(↑) → 첫째 슬롯(↓), 「기본 이벤트」승인(↑) → 둘째 슬롯(↓)으로 각각 끌어 꽂으세요.',
      rationale: '어느 쪽이 먼저 끝나더라도 나머지 한쪽이 도착하기 전에는 배포 그룹이 조기 기동되지 않습니다.',
    },
    {
      id: 'wire-join-fire-and-pulse',
      title: '배포 그룹 연결 + 신호 흘려보기',
      instruction: 'JOIN 통과(↑) 잭을 「배포 그룹」빈 담당 1명(↓) 잭으로 끌어 이은 뒤「신호 흘려보기」로 확인하세요.',
      rationale: '모두 모였을 때만 fire 출력이 열리며, 통과 경로를 미리 시뮬레이션해 볼 수 있습니다.',
    },
  ],
}

/** Course 4's loop: the writer's rejected verdict wakes the writer again. */
const WRITER_REJECTED = 'keeper:writer.out.verdict_rejected'
const WRITER_INBOX = 'keeper:writer.in.inbox'

const VERDICT_LOOP_TRACK: WalkthroughTrack = {
  id: 'track-verdict-loop',
  code: '04',
  title: '코스 4 · 글이 통과할 때까지',
  shortLabel: '글이 통과할 때까지',
  durationLabel: '약 2분 · 3단계',
  summary:
    'writer 가 쓴 릴리스 노트 한 문단을 Task 검증기(LLM)가 두 기준으로 판정합니다. 처음 보는 사람이 무엇이 바뀌었는지 아는지, 과장 표현이 없는지입니다. 반려되면 writer 를 다시 깨워 고치게 하고, 통과하면 케이블이 울리지 않아 고리가 닫힙니다.',
  archetype: 'solo',
  cover: 'publishing-house',
  patchId: 'walkthrough-verdict-loop',
  patchName: '연습 · 글이 통과할 때까지',
  patchDescription: 'A rejected verdict wakes the writer again until the Task verifier approves',
  groups: [
    {
      id: 'writers',
      name: '글쓰기 그룹',
      role: '연습용 글쓴이',
      description: '연습용 글쓴이',
      instructions: '릴리스 노트 한 문단을 쓰고 검증에 제출합니다',
      templateKeepers: ['writer'],
    },
  ],
  sandboxTools: [],
  steps: [
    {
      id: 'expand-keepers',
      title: 'writer 의 포트 펼치기',
      instruction: '「개인 키퍼」카드의 +포트 펼치기 버튼을 누르세요. writer 의 반려(↑) 잭이 보입니다.',
      rationale: '판정은 그 Task 를 만든 Keeper 에게 돌아갑니다. writer 가 쓴 글이 반려되면 writer 의 반려 잭이 울립니다. writer 는 연습용 「글쓰기 그룹」에 들어 있지만, 케이블은 그룹이 아니라 writer 에게 바로 꽂습니다.',
    },
    {
      id: 'wire-verdict-loop',
      title: '반려 → writer 받은함',
      instruction: 'writer 반려(↑) 잭을 끌어 writer 받은함(↓) 잭에 놓으세요. 전달 시점은 즉시(now)로 둡니다.',
      rationale: '반려되면 writer 가 바로 깨어납니다. 깨움에는 그 판정의 검증 id 를 가리키는 포인터가 실리고, writer 는 그 id 로 반려 이유를 읽어 글을 고친 뒤 다시 제출합니다. 통과하면 이 케이블은 울리지 않아 고리가 닫힙니다.',
    },
    {
      id: 'pulse-verdict-loop',
      title: '신호 흘려보기',
      instruction: '「신호 흘려보기」를 누르거나 writer 반려(↑) 잭을 Shift+클릭하세요.',
      rationale: '검증기가 계속 반려하고 writer 가 매번 다르게 고치면, 그것은 진척이라서 브레이크가 멈추지 않습니다. 이 고리는 끝나지 않을 수 있습니다. 이 패치에는 횟수 한도가 없습니다.',
    },
  ],
}

export const PATCHBAY_WALKTHROUGH_TRACKS: readonly WalkthroughTrack[] = [
  BASIC_HANDOFF_TRACK,
  TOOLS_TAPOUT_TRACK,
  LOGIC_JOIN_TRACK,
  VERDICT_LOOP_TRACK,
]

export function findWalkthroughTrack(id: string): WalkthroughTrack | null {
  return PATCHBAY_WALKTHROUGH_TRACKS.find((track) => track.id === id) ?? null
}

export function buildWalkthroughSandboxGroups(
  track: WalkthroughTrack,
  liveGroups: readonly PatchbayGroup[],
): {
  readonly groups: readonly PatchbayGroup[]
  readonly roleByGroupId: ReadonlyMap<string, string>
  readonly templateKeeperKeys: ReadonlySet<string>
} {
  const liveById = new Map(liveGroups.map((g) => [g.id, g]))
  const roleByGroupId = new Map<string, string>()
  const templateKeeperKeys = new Set<string>()
  const groups: PatchbayGroup[] = track.groups.map((spec) => {
    roleByGroupId.set(spec.id, spec.role)
    const live = liveById.get(spec.id)
    if (live !== undefined && live.members.length > 0) {
      return {
        ...live,
        name: live.name || spec.name,
        instructions: live.instructions || spec.instructions,
      }
    }
    for (const k of spec.templateKeepers) templateKeeperKeys.add(`${spec.id}:${k}`)
    return {
      id: spec.id,
      name: spec.name,
      description: spec.description,
      instructions: spec.instructions,
      goals: live?.goals ?? [],
      members: spec.templateKeepers.map((name, idx) => ({
        name,
        status: idx === 0 && spec.templateKeepers.length > 1 ? 'BUSY' : 'IDLE',
      })),
      inboxDepth: live?.inboxDepth ?? 0,
      inboxItems: live?.inboxItems ?? [],
    }
  })
  return { groups, roleByGroupId, templateKeeperKeys }
}

/**
 * The groups a practice patch wires that the workspace does not have yet, in the
 * order the cables first name them. The server saves a patch without checking
 * that the groups it names exist, so a patch kept without them is stored but
 * reaches no one, and the rack stops drawing the cables that end at them.
 */
export function missingWalkthroughGroupIds(
  draft: PatchbayPatch | null,
  liveGroups: readonly PatchbayGroup[],
): readonly string[] {
  if (draft === null) return []
  const live = new Set(liveGroups.map((group) => group.id))
  const missing: string[] = []
  const note = (addr: ParsedModuleAddr | undefined): void => {
    if (addr === undefined || addr.kind !== 'group') return
    if (!live.has(addr.id) && !missing.includes(addr.id)) missing.push(addr.id)
  }
  for (const cable of draft.cables) {
    note(parseOutJack(cable.fromJack)?.owner)
    note(parseInJack(cable.toJack)?.target)
  }
  return missing
}

/** The practice patch is a sandbox, so the cover picker does not offer the AI cover request. */
export const WALKTHROUGH_AI_COVER_NOTE = '연습 중에는 AI 커버를 만들 수 없습니다. 연습을 마친 뒤에 만들 수 있습니다.'

/** Why 「연습 패치 남기기」 is off: the groups the practice patch wires do not exist yet. */
export function walkthroughKeepBlockedCopy(groupIds: readonly string[], isAdmin: boolean): string {
  const next = isAdmin
    ? '「연습 종료」로 이전 작업 상태로 돌아간 뒤 「새 그룹」으로 그룹을 만들고 다시 연습하면 남길 수 있습니다.'
    : '그룹은 관리자가 만들 수 있습니다. 「연습 종료」를 누르면 이전 작업 상태로 돌아갑니다.'
  return `이 작업공간에 없는 그룹이 있어 연습 패치를 남길 수 없습니다: ${groupIds.join(', ')}. 남겨서 저장하면 그 그룹에 닿지 않고 케이블도 그려지지 않습니다. ${next}`
}

export function mergeWalkthroughTools(
  catalog: readonly PatchbayToolPort[],
  track: WalkthroughTrack | null,
): readonly PatchbayToolPort[] {
  if (track === null || track.sandboxTools.length === 0) return catalog
  const byName = new Map(catalog.map((t) => [t.toolName, t]))
  for (const tool of track.sandboxTools) {
    const existing = byName.get(tool.toolName)
    if (existing === undefined) {
      byName.set(tool.toolName, tool)
    } else {
      const mergedPorts = [...new Set([...existing.outPorts, ...tool.outPorts])]
      byName.set(tool.toolName, { ...existing, outPorts: mergedPorts })
    }
  }
  return [...byName.values()]
}

export function createWalkthroughSandboxPatch(
  track: WalkthroughTrack,
  existingPatchIds: readonly string[],
): PatchbayPatch {
  const id = nextUniqueSlug(track.patchId, existingPatchIds)
  const base: PatchbayPatch = {
    id,
    name: track.patchName,
    description: track.patchDescription,
    enabled: false,
    operatorAuthority: false,
    archetype: track.archetype,
    cover: track.cover,
    toml: '',
    utilities: [],
    cables: [],
    inserts: [],
  }
  return { ...base, toml: renderPatchToml(base) }
}

function findCable(
  cables: readonly PatchbayCable[],
  fromJack: string,
  toJack: string,
): PatchbayCable | undefined {
  return cables.find((c) => c.fromJack === fromJack && c.toJack === toJack)
}

function appendCable(
  draft: PatchbayPatch,
  spec: {
    readonly fromJack: string
    readonly toJack: string
    readonly wake?: PatchbayCable['wake']
    readonly excludeActor?: boolean
  },
): { readonly nextDraft: PatchbayPatch; readonly cableId: string } {
  const existing = findCable(draft.cables, spec.fromJack, spec.toJack)
  if (existing !== undefined) {
    const nextWake = spec.wake ?? existing.wake
    const nextExcl = spec.excludeActor ?? existing.excludeActor
    if (existing.wake === nextWake && existing.excludeActor === nextExcl) {
      return { nextDraft: draft, cableId: existing.id }
    }
    const updated: PatchbayPatch = {
      ...draft,
      cables: draft.cables.map((c) =>
        c.id === existing.id ? { ...c, wake: nextWake, excludeActor: nextExcl } : c,
      ),
    }
    return { nextDraft: { ...updated, toml: renderPatchToml(updated) }, cableId: existing.id }
  }
  const id = nextUniqueSlug('cable', draft.cables.map((c) => c.id))
  const created: PatchbayCable = {
    id,
    fromJack: spec.fromJack,
    toJack: spec.toJack,
    wake: spec.wake ?? 'NOW',
    whenFilter: 'any',
    excludeActor: spec.excludeActor
      ?? (spec.toJack.includes('.in.dispatch_one') || spec.toJack.includes('.in.route_owner')),
    gate: null,
    lastDigest: null,
    lastSubjectKey: null,
    lastFiredAt: null,
  }
  const updated: PatchbayPatch = {
    ...draft,
    cables: [...draft.cables, created],
  }
  return { nextDraft: { ...updated, toml: renderPatchToml(updated) }, cableId: id }
}

/** The builders' task submission: course 3's first JOIN slot. */
const BUILDERS_SUBMITTED = 'group:builders.out.task_submitted'

function findJoinUtility(utilities: readonly PatchbayUtility[]): PatchbayUtility | undefined {
  return utilities.find((u) => u.kind === 'JOIN' && u.slots.length >= 2)
}

function findWiredJoinSlotCables(
  cables: readonly PatchbayCable[],
  util: PatchbayUtility,
): {
  readonly submittedCable: PatchbayCable | undefined
  readonly approvedCable: PatchbayCable | undefined
  readonly slot0: string
  readonly slot1: string
} {
  const slot0 = util.slots[0]!
  const slot1 = util.slots[1]!
  const approvedFrom = 'domain:verifier.out.verdict_approved'
  const slotPrefix = `utility:${util.id}.in.slot:`
  const submittedCable = cables.find(
    (c) => c.fromJack === BUILDERS_SUBMITTED && c.toJack.startsWith(slotPrefix),
  )
  const approvedCable = cables.find(
    (c) =>
      c.fromJack === approvedFrom
      && c.toJack.startsWith(slotPrefix)
      && (submittedCable === undefined || c.toJack !== submittedCable.toJack),
  )
  return { submittedCable, approvedCable, slot0, slot1 }
}

export function evaluateWalkthroughProgress(
  track: WalkthroughTrack,
  input: WalkthroughEvalInput,
): WalkthroughProgress {
  const cables = input.draft?.cables ?? []
  const utilities = input.draft?.utilities ?? []

  switch (track.id) {
    case 'track-basic-handoff': {
      const src1 = 'domain:tasks.out.task_submitted'
      const dst1 = 'group:builders.in.dispatch_one'
      const src2 = 'group:builders.out.task_submitted'
      const dst2 = 'group:reviewers.in.dispatch_one'
      const c1 = findCable(cables, src1, dst1)
      const c2 = findCable(cables, src2, dst2)

      const s1 = c1 !== undefined || input.armedOutJack === src1
      const s2 = c1 !== undefined
      const s3 = c2 !== undefined && c2.excludeActor === true
      const wiringReadyForPulse = s2 && s3
      const s4 = wiringReadyForPulse && input.pulsedAfterWiring

      const completedSteps = [s1, s2, s3, s4] as const
      const activeIdx = completedSteps.findIndex((done) => !done)
      const activeStepIndex = activeIdx === -1 ? null : activeIdx

      let targetTestId: string | null = null
      if (activeStepIndex === 0) {
        targetTestId = `pb-jack-${src1}`
      } else if (activeStepIndex === 1) {
        targetTestId = input.armedOutJack === src1 ? `pb-jack-${dst1}` : `pb-jack-${src1}`
      } else if (activeStepIndex === 2) {
        if (c2 === undefined) {
          targetTestId = input.armedOutJack === src2 ? `pb-jack-${dst2}` : `pb-jack-${src2}`
        } else {
          targetTestId = input.selectedCableId === c2.id ? 'pb-cable-excl' : `pb-jack-${src2}`
        }
      } else if (activeStepIndex === 3) {
        targetTestId = input.selectedCableId !== null ? 'pb-cable-pulse' : `pb-jack-${src1}`
      }

      return {
        completedSteps,
        activeStepIndex,
        allDone: activeStepIndex === null,
        targetTestId,
        wiringReadyForPulse,
        pulseCableId: c1?.id ?? c2?.id ?? null,
        pulseFromJack: src1,
      }
    }

    case 'track-tools-tapout': {
      const srcFail = 'tool:masc_lane_act.out.failed'
      const dstFail = 'group:incident-group.in.dispatch_one'
      const srcOk = 'tool:masc_transition.out.succeeded'
      const dstOk = 'group:ops-chronicle.in.broadcast'
      const cFail = findCable(cables, srcFail, dstFail)
      const cOk = findCable(cables, srcOk, dstOk)

      const toolsExpanded = input.expandedStrips.has('tools')
      const s1 = toolsExpanded || cFail !== undefined || cOk !== undefined
      const s2 = cFail !== undefined
      const s3 = cOk !== undefined && cOk.wake === 'CARRY'
      const wiringReadyForPulse = s2 && s3
      const s4 = wiringReadyForPulse && input.pulsedAfterWiring

      const completedSteps = [s1, s2, s3, s4] as const
      const activeIdx = completedSteps.findIndex((done) => !done)
      const activeStepIndex = activeIdx === -1 ? null : activeIdx

      let targetTestId: string | null = null
      if (activeStepIndex === 0) {
        targetTestId = 'pb-expand-tools'
      } else if (activeStepIndex === 1) {
        targetTestId = input.armedOutJack === srcFail ? `pb-jack-${dstFail}` : `pb-jack-${srcFail}`
      } else if (activeStepIndex === 2) {
        if (cOk === undefined) {
          targetTestId = input.armedOutJack === srcOk ? `pb-jack-${dstOk}` : `pb-jack-${srcOk}`
        } else {
          targetTestId = input.selectedCableId === cOk.id ? 'pb-wake-CARRY' : `pb-jack-${srcOk}`
        }
      } else if (activeStepIndex === 3) {
        targetTestId = input.selectedCableId !== null ? 'pb-cable-pulse' : `pb-jack-${srcFail}`
      }

      return {
        completedSteps,
        activeStepIndex,
        allDone: activeStepIndex === null,
        targetTestId,
        wiringReadyForPulse,
        pulseCableId: cFail?.id ?? cOk?.id ?? null,
        pulseFromJack: srcFail,
      }
    }

    case 'track-logic-join': {
      const joinUtil = findJoinUtility(utilities)
      const s1 = joinUtil !== undefined
      const slotInfo = joinUtil ? findWiredJoinSlotCables(cables, joinUtil) : null
      const s2 = slotInfo !== null
        && slotInfo.submittedCable !== undefined
        && slotInfo.approvedCable !== undefined
      const fireJack = joinUtil ? `utility:${joinUtil.id}.out.fire` : null
      const releaseIn = 'group:release-group.in.dispatch_one'
      const cFire = fireJack !== null ? findCable(cables, fireJack, releaseIn) : undefined
      const wiringReadyForPulse = s1 && s2 && cFire !== undefined
      const s3 = wiringReadyForPulse && input.pulsedAfterWiring

      const completedSteps = [s1, s2, s3] as const
      const activeIdx = completedSteps.findIndex((done) => !done)
      const activeStepIndex = activeIdx === -1 ? null : activeIdx

      let targetTestId: string | null = null
      if (activeStepIndex === 0) {
        targetTestId = input.openPopover === 'add' ? 'pb-add-join' : 'pb-add-menu-btn'
      } else if (activeStepIndex === 1 && joinUtil && slotInfo) {
        const approvedFrom = 'domain:verifier.out.verdict_approved'
        const targetSlotForSubmitted = `utility:${joinUtil.id}.in.slot:${slotInfo.slot0}`
        const takenSlot = slotInfo.submittedCable?.toJack
        const fallbackSlot =
          takenSlot === targetSlotForSubmitted
            ? `utility:${joinUtil.id}.in.slot:${slotInfo.slot1}`
            : targetSlotForSubmitted
        if (slotInfo.submittedCable === undefined) {
          targetTestId = input.armedOutJack === BUILDERS_SUBMITTED
            ? `pb-jack-${targetSlotForSubmitted}`
            : `pb-jack-${BUILDERS_SUBMITTED}`
        } else {
          targetTestId = input.armedOutJack === approvedFrom
            ? `pb-jack-${fallbackSlot}`
            : `pb-jack-${approvedFrom}`
        }
      } else if (activeStepIndex === 2 && fireJack !== null) {
        if (cFire === undefined) {
          targetTestId = input.armedOutJack === fireJack
            ? `pb-jack-${releaseIn}`
            : `pb-jack-${fireJack}`
        } else {
          targetTestId = input.selectedCableId !== null ? 'pb-cable-pulse' : `pb-jack-${fireJack}`
        }
      }

      return {
        completedSteps,
        activeStepIndex,
        allDone: activeStepIndex === null,
        targetTestId,
        wiringReadyForPulse,
        pulseCableId: cFire?.id ?? null,
        pulseFromJack: BUILDERS_SUBMITTED,
      }
    }

    case 'track-verdict-loop': {
      const loop = findCable(cables, WRITER_REJECTED, WRITER_INBOX)
      const s1 = input.expandedStrips.has('keepers') || input.armedOutJack === WRITER_REJECTED || loop !== undefined
      const s2 = loop !== undefined && loop.wake === 'NOW' && !loop.excludeActor
      const wiringReadyForPulse = s2
      const s3 = wiringReadyForPulse && input.pulsedAfterWiring

      const completedSteps = [s1, s2, s3] as const
      const activeIdx = completedSteps.findIndex((done) => !done)
      const activeStepIndex = activeIdx === -1 ? null : activeIdx

      let targetTestId: string | null = null
      if (activeStepIndex === 0) {
        targetTestId = 'pb-expand-keepers'
      } else if (activeStepIndex === 1) {
        targetTestId = input.armedOutJack === WRITER_REJECTED ? `pb-jack-${WRITER_INBOX}` : `pb-jack-${WRITER_REJECTED}`
      } else if (activeStepIndex === 2) {
        targetTestId = input.selectedCableId !== null ? 'pb-cable-pulse' : `pb-jack-${WRITER_REJECTED}`
      }

      return {
        completedSteps,
        activeStepIndex,
        allDone: activeStepIndex === null,
        targetTestId,
        wiringReadyForPulse,
        pulseCableId: loop?.id ?? null,
        pulseFromJack: WRITER_REJECTED,
      }
    }
  }
}

export function applyWalkthroughStepAutofill(
  track: WalkthroughTrack,
  input: WalkthroughEvalInput,
): WalkthroughAutofillResult {
  const draft = input.draft
  if (draft === null) return { nextDraft: null }
  const progress = evaluateWalkthroughProgress(track, input)
  if (progress.activeStepIndex === null) return { nextDraft: null }

  switch (track.id) {
    case 'track-basic-handoff': {
      const src1 = 'domain:tasks.out.task_submitted'
      const dst1 = 'group:builders.in.dispatch_one'
      const src2 = 'group:builders.out.task_submitted'
      const dst2 = 'group:reviewers.in.dispatch_one'
      if (progress.activeStepIndex === 0) {
        return {
          nextDraft: null,
          armedOutJack: src1,
          selectedCableId: null,
          closePopover: true,
        }
      }
      if (progress.activeStepIndex === 1) {
        const { nextDraft, cableId } = appendCable(draft, {
          fromJack: src1,
          toJack: dst1,
          wake: 'NOW',
          excludeActor: true,
        })
        return {
          nextDraft,
          armedOutJack: null,
          selectedCableId: cableId,
          closePopover: true,
        }
      }
      if (progress.activeStepIndex === 2) {
        const { nextDraft, cableId } = appendCable(draft, {
          fromJack: src2,
          toJack: dst2,
          wake: 'NOW',
          excludeActor: true,
        })
        return {
          nextDraft,
          armedOutJack: null,
          selectedCableId: cableId,
          closePopover: true,
        }
      }
      return {
        nextDraft: null,
        triggerPulse: { kind: 'jack', fromJack: src1 },
      }
    }

    case 'track-tools-tapout': {
      const srcFail = 'tool:masc_lane_act.out.failed'
      const dstFail = 'group:incident-group.in.dispatch_one'
      const srcOk = 'tool:masc_transition.out.succeeded'
      const dstOk = 'group:ops-chronicle.in.broadcast'
      if (progress.activeStepIndex === 0) {
        return {
          nextDraft: null,
          expandStripKey: 'tools',
          closePopover: true,
        }
      }
      if (progress.activeStepIndex === 1) {
        const { nextDraft, cableId } = appendCable(draft, {
          fromJack: srcFail,
          toJack: dstFail,
          wake: 'NOW',
          excludeActor: true,
        })
        return {
          nextDraft,
          armedOutJack: null,
          selectedCableId: cableId,
          expandStripKey: 'tools',
          closePopover: true,
        }
      }
      if (progress.activeStepIndex === 2) {
        const { nextDraft, cableId } = appendCable(draft, {
          fromJack: srcOk,
          toJack: dstOk,
          wake: 'CARRY',
          excludeActor: false,
        })
        return {
          nextDraft,
          armedOutJack: null,
          selectedCableId: cableId,
          expandStripKey: 'tools',
          closePopover: true,
        }
      }
      return {
        nextDraft: null,
        triggerPulse: { kind: 'jack', fromJack: srcFail },
      }
    }

    case 'track-logic-join': {
      if (progress.activeStepIndex === 0) {
        const id = nextUniqueSlug('join', draft.utilities.map((u) => u.id))
        const util: PatchbayUtility = {
          id,
          kind: 'JOIN',
          slots: ['impl', 'verify'],
          gate: null,
          branches: [],
          joinProgress: [],
        }
        const updated: PatchbayPatch = { ...draft, utilities: [...draft.utilities, util] }
        return {
          nextDraft: { ...updated, toml: renderPatchToml(updated) },
          closePopover: true,
        }
      }
      const joinUtil = findJoinUtility(draft.utilities)
      if (joinUtil === undefined) return { nextDraft: null }
      if (progress.activeStepIndex === 1) {
        const slotInfo = findWiredJoinSlotCables(draft.cables, joinUtil)
        const s0 = `utility:${joinUtil.id}.in.slot:${slotInfo.slot0}`
        const s1 = `utility:${joinUtil.id}.in.slot:${slotInfo.slot1}`
        let cur = draft
        let lastCableId: string | null = null
        if (slotInfo.submittedCable === undefined) {
          const target = slotInfo.approvedCable?.toJack === s0 ? s1 : s0
          const res = appendCable(cur, {
            fromJack: BUILDERS_SUBMITTED,
            toJack: target,
            wake: 'NOW',
            excludeActor: false,
          })
          cur = res.nextDraft
          lastCableId = res.cableId
        }
        const refreshed = findWiredJoinSlotCables(cur.cables, joinUtil)
        if (refreshed.approvedCable === undefined) {
          const target = refreshed.submittedCable?.toJack === s0 ? s1 : s0
          const res = appendCable(cur, {
            fromJack: 'domain:verifier.out.verdict_approved',
            toJack: target,
            wake: 'NOW',
            excludeActor: false,
          })
          cur = res.nextDraft
          lastCableId = res.cableId
        }
        return {
          nextDraft: cur,
          armedOutJack: null,
          selectedCableId: lastCableId,
          closePopover: true,
        }
      }
      const fireJack = `utility:${joinUtil.id}.out.fire`
      const releaseIn = 'group:release-group.in.dispatch_one'
      const res = appendCable(draft, {
        fromJack: fireJack,
        toJack: releaseIn,
        wake: 'NOW',
        excludeActor: false,
      })
      return {
        nextDraft: res.nextDraft === draft ? null : res.nextDraft,
        armedOutJack: null,
        selectedCableId: res.cableId,
        closePopover: true,
        triggerPulse: { kind: 'cable', cableId: res.cableId },
      }
    }

    case 'track-verdict-loop': {
      if (progress.activeStepIndex === 0) {
        return { nextDraft: null, expandStripKey: 'keepers', closePopover: true }
      }
      if (progress.activeStepIndex === 1) {
        // The writer is the actor of its own verdict, so leaving it out of the wake would wake no one.
        const { nextDraft, cableId } = appendCable(draft, {
          fromJack: WRITER_REJECTED,
          toJack: WRITER_INBOX,
          wake: 'NOW',
          excludeActor: false,
        })
        return {
          nextDraft,
          armedOutJack: null,
          selectedCableId: cableId,
          expandStripKey: 'keepers',
          closePopover: true,
        }
      }
      return {
        nextDraft: null,
        triggerPulse: { kind: 'jack', fromJack: WRITER_REJECTED },
      }
    }
  }
}
