/**
 * Built-in domain workflow preset cartridges for the Eurorack Patchbay.
 *
 * Each cartridge bundles concrete Groups (with terse hardware `role` badges,
 * Keeper duty `instructions`, and template Keeper voice names), conditioning
 * Utilities, and 8 strictly valid `operator_authority = false` Patch Cables
 * ready for instant visual preview, `PULSE` simulation, and `APPLY` persistence.
 */

import type { BuiltInCoverSlug, LaneArchetype } from './lane-identity'
import {
  renderPatchToml,
  type PatchbayCable,
  type PatchbayGroup,
  type PatchbayPatch,
  type PatchbayUtility,
} from './patchbay-model'

export interface PresetGroupSpec {
  readonly id: string
  readonly name: string
  readonly role: string
  readonly description: string
  readonly instructions: string
  readonly templateKeepers: readonly string[]
}

export interface PatchbayPreset {
  readonly id: string
  readonly code: string
  readonly shortLabel: string
  readonly name: string
  readonly archetype: LaneArchetype
  readonly cover: BuiltInCoverSlug
  readonly groups: readonly PresetGroupSpec[]
  readonly patch: PatchbayPatch
}

function buildPatch(spec: {
  readonly id: string
  readonly name: string
  readonly description: string
  readonly archetype: LaneArchetype
  readonly cover: BuiltInCoverSlug
  readonly utilities: readonly PatchbayUtility[]
  readonly cables: readonly PatchbayCable[]
}): PatchbayPatch {
  const base: PatchbayPatch = {
    id: spec.id,
    name: spec.name,
    description: spec.description,
    enabled: true,
    operatorAuthority: false,
    archetype: spec.archetype,
    cover: spec.cover,
    toml: '',
    utilities: spec.utilities,
    cables: spec.cables,
    inserts: [],
  }
  return { ...base, toml: renderPatchToml(base) }
}

const IT_DEV_PRESET: PatchbayPreset = {
  id: 'preset-it-studio',
  code: '01',
  shortLabel: 'IT 개발·배포',
  name: 'IT 제품 개발·리뷰·배포',
  archetype: 'pipeline',
  cover: 'it-studio',
  groups: [
    {
      id: 'app-builders',
      name: '앱 개발팀',
      role: '기능 구현·제출',
      description: '기능 구현·제출',
      instructions: '구현 및 태스크 제출',
      templateKeepers: ['fe-sangsu', 'be-minji', 'qa-bot'],
    },
    {
      id: 'code-review',
      name: '코드 리뷰팀',
      role: '교차 검수',
      description: '교차 검수',
      instructions: '자기 PR 제외 work-stealing 리뷰 및 판정',
      templateKeepers: ['rev-jiwon', 'rev-sora'],
    },
    {
      id: 'sre-release',
      name: '배포팀',
      role: '릴리스·정체 대응',
      description: '릴리스·정체 대응',
      instructions: '릴리스 게이트 통과 후 배포 및 정체 에스컬레이션',
      templateKeepers: ['rel-taeho'],
    },
  ],
  patch: buildPatch({
    id: 'preset-it-studio',
    name: 'IT 제품 개발·리뷰·배포',
    description: 'BUILD → REVIEW → MUX/JOIN/VCA → SHIP + STALL escalation',
    archetype: 'pipeline',
    cover: 'it-studio',
    utilities: [
      {
        id: 'verdict-mux',
        kind: 'SWITCH',
        slots: [],
        gate: null,
        branches: ['ok=verdict:approved', 'fix=verdict:rejected'],
        joinProgress: [],
      },
      {
        id: 'ship-join',
        kind: 'JOIN',
        slots: ['review', 'ci'],
        gate: null,
        branches: [],
        joinProgress: [
          {
            subjectKey: 'pr-57828',
            arrivedSlots: ['review'],
            requiredSlots: ['review', 'ci'],
            arrivedCount: 1,
            requiredCount: 2,
          },
        ],
      },
      {
        id: 'deploy-vca',
        kind: 'GATE',
        slots: [],
        gate: 'group_has_idle:sre-release',
        branches: [],
        joinProgress: [],
      },
    ],
    cables: [
      {
        id: 'task-to-review',
        fromJack: 'group:app-builders.out.task_submitted',
        toJack: 'group:code-review.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'has_ref:task',
        excludeActor: true,
        gate: null,
        lastDigest: 'rev-it-1',
      },
      {
        id: 'review-to-mux',
        fromJack: 'group:code-review.out.all',
        toJack: 'utility:verdict-mux.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-it-2',
      },
      {
        id: 'mux-fix-owner',
        fromJack: 'utility:verdict-mux.out.branch:fix',
        toJack: 'group:app-builders.in.route_owner',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
        lastDigest: null,
      },
      {
        id: 'mux-ok-join',
        fromJack: 'utility:verdict-mux.out.branch:ok',
        toJack: 'utility:ship-join.in.slot:review',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-it-3',
      },
      {
        id: 'ci-tool-join',
        fromJack: 'tool:masc_transition.out.succeeded',
        toJack: 'utility:ship-join.in.slot:ci',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-it-4',
      },
      {
        id: 'join-to-vca',
        fromJack: 'utility:ship-join.out.fire',
        toJack: 'utility:deploy-vca.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-it-5',
      },
      {
        id: 'vca-to-sre',
        fromJack: 'utility:deploy-vca.out.fire',
        toJack: 'group:sre-release.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-it-5',
      },
      {
        id: 'stall-to-sre',
        fromJack: 'group:app-builders.out.stalled',
        toJack: 'group:sre-release.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-it-stall',
      },
    ],
  }),
}

const PRESS_PRESET: PatchbayPreset = {
  id: 'preset-publishing-house',
  code: '02',
  shortLabel: '출판·교열',
  name: '출판 원고·교열·조판·인쇄',
  archetype: 'pipeline',
  cover: 'publishing-house',
  groups: [
    {
      id: 'writers-desk',
      name: '집필 데스크',
      role: '원고 집필·개정',
      description: '원고 집필·개정',
      instructions: '원고 초안 및 개정 집필',
      templateKeepers: ['author-yoon', 'reporter-kim'],
    },
    {
      id: 'copy-edit',
      name: '교열·교정팀',
      role: '팩트체크·교정',
      description: '팩트체크·교정',
      instructions: '팩트체크·교정·교열 work-stealing',
      templateKeepers: ['editor-park', 'proof-choi'],
    },
    {
      id: 'art-layout',
      name: '조판·디자인',
      role: '표지·본문 조판',
      description: '표지·본문 조판',
      instructions: '표지·본문 조판 동시 진행',
      templateKeepers: ['typeset-lee', 'cover-jung'],
    },
    {
      id: 'chief-press',
      name: '편집장',
      role: '인쇄 승인·중재',
      description: '인쇄 승인·중재',
      instructions: '최종 인쇄 승인 및 원고 정체 중재',
      templateKeepers: ['chief-han'],
    },
  ],
  patch: buildPatch({
    id: 'preset-publishing-house',
    name: '출판 원고·교열·조판·인쇄',
    description: 'DRAFT Y-split → PROOF + LAYOUT → JOIN/GATE → PRINT',
    archetype: 'pipeline',
    cover: 'publishing-house',
    utilities: [
      {
        id: 'press-join',
        kind: 'JOIN',
        slots: ['proof', 'layout'],
        gate: null,
        branches: [],
        joinProgress: [
          {
            subjectKey: 'ch-04',
            arrivedSlots: ['proof'],
            requiredSlots: ['proof', 'layout'],
            arrivedCount: 1,
            requiredCount: 2,
          },
        ],
      },
      {
        id: 'print-gate',
        kind: 'GATE',
        slots: [],
        gate: 'approval_clear',
        branches: [],
        joinProgress: [],
      },
    ],
    cables: [
      {
        id: 'draft-to-proof',
        fromJack: 'group:writers-desk.out.artifact_published',
        toJack: 'group:copy-edit.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
        lastDigest: 'rev-pr-1',
      },
      {
        id: 'draft-to-layout',
        fromJack: 'group:writers-desk.out.artifact_published',
        toJack: 'group:art-layout.in.broadcast',
        wake: 'AT_TICK',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
        lastDigest: 'rev-pr-1',
      },
      {
        id: 'proof-reject-author',
        fromJack: 'group:copy-edit.out.verdict_rejected',
        toJack: 'group:writers-desk.in.route_owner',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
        lastDigest: null,
      },
      {
        id: 'proof-ok-join',
        fromJack: 'group:copy-edit.out.verdict_approved',
        toJack: 'utility:press-join.in.slot:proof',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-pr-2',
      },
      {
        id: 'layout-ok-join',
        fromJack: 'group:art-layout.out.artifact_published',
        toJack: 'utility:press-join.in.slot:layout',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: null,
      },
      {
        id: 'press-to-gate',
        fromJack: 'utility:press-join.out.fire',
        toJack: 'utility:print-gate.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-pr-3',
      },
      {
        id: 'gate-to-chief',
        fromJack: 'utility:print-gate.out.fire',
        toJack: 'group:chief-press.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-pr-3',
      },
      {
        id: 'writer-stall-chief',
        fromJack: 'group:writers-desk.out.stalled',
        toJack: 'group:chief-press.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-pr-stall',
      },
    ],
  }),
}

const AUDIO_PRESET: PatchbayPreset = {
  id: 'preset-music-studio',
  code: '03',
  shortLabel: '음악 제작',
  name: '음악 스템·믹싱·마스터링',
  archetype: 'pipeline',
  cover: 'music-studio',
  groups: [
    {
      id: 'stem-synths',
      name: '작곡·신스',
      role: '프레이즈·스템',
      description: '프레이즈·스템',
      instructions: '리듬·베이스·하모니 프레이즈 제작',
      templateKeepers: ['beat-kai', 'bass-noah', 'lead-arin'],
    },
    {
      id: 'mix-bus',
      name: '믹싱·이펙트',
      role: '밸런스 믹스',
      description: '밸런스 믹스',
      instructions: '스템 밸런스 및 이펙트 체인 믹싱',
      templateKeepers: ['mix-doyoon', 'fx-sera'],
    },
    {
      id: 'master-qc',
      name: '마스터링 QC',
      role: '2인 합동 검수',
      description: '2인 합동 검수',
      instructions: 'LUFS/헤드룸 2인 합동 마스터링 검수',
      templateKeepers: ['master-jin', 'ears-lena'],
    },
  ],
  patch: buildPatch({
    id: 'preset-music-studio',
    name: '음악 스템·믹싱·마스터링',
    description: 'TOOL stems → JOIN → MIX → QUORUM:2 MASTER → BOUNCE plugin',
    archetype: 'pipeline',
    cover: 'music-studio',
    utilities: [
      {
        id: 'stem-join',
        kind: 'JOIN',
        slots: ['phrase', 'edit'],
        gate: null,
        branches: [],
        joinProgress: [
          {
            subjectKey: 'track-03',
            arrivedSlots: ['phrase'],
            requiredSlots: ['phrase', 'edit'],
            arrivedCount: 1,
            requiredCount: 2,
          },
        ],
      },
      {
        id: 'master-sw',
        kind: 'SWITCH',
        slots: [],
        gate: null,
        branches: ['bounce=verdict:approved', 'remix=verdict:rejected'],
        joinProgress: [],
      },
    ],
    cables: [
      {
        id: 'phrase-tool-join',
        fromJack: 'tool:music_add_phrase.out.succeeded',
        toJack: 'utility:stem-join.in.slot:phrase',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-au-1',
      },
      {
        id: 'edit-tool-join',
        fromJack: 'tool:music_edit_audio.out.succeeded',
        toJack: 'utility:stem-join.in.slot:edit',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-au-2',
      },
      {
        id: 'stems-to-mix',
        fromJack: 'utility:stem-join.out.fire',
        toJack: 'group:mix-bus.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-au-3',
      },
      {
        id: 'mix-to-master-quorum',
        fromJack: 'group:mix-bus.out.artifact_published',
        toJack: 'group:master-qc.in.quorum:2',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
        lastDigest: 'rev-au-4',
      },
      {
        id: 'master-to-sw',
        fromJack: 'group:master-qc.out.all',
        toJack: 'utility:master-sw.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-au-5',
      },
      {
        id: 'sw-remix-owner',
        fromJack: 'utility:master-sw.out.branch:remix',
        toJack: 'group:mix-bus.in.route_owner',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
        lastDigest: null,
      },
      {
        id: 'sw-bounce-plugin',
        fromJack: 'utility:master-sw.out.branch:bounce',
        toJack: 'addon:studio/master-deck.in.refresh',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-au-6',
      },
      {
        id: 'mix-stall-master',
        fromJack: 'group:mix-bus.out.stalled',
        toJack: 'group:master-qc.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-au-stall',
      },
    ],
  }),
}

export const PATCHBAY_PRESETS: readonly PatchbayPreset[] = [
  IT_DEV_PRESET,
  PRESS_PRESET,
  AUDIO_PRESET,
]

export function findPatchbayPreset(id: string): PatchbayPreset | null {
  return PATCHBAY_PRESETS.find((preset) => preset.id === id) ?? null
}

/**
 * Merges a preset's group specs with live server groups for non-destructive preview.
 * When a group already exists on the server its live members are preserved; otherwise
 * clearly flagged template voice slots render so the topology and `PULSE` wave work
 * out of the box.
 */
export function buildPresetPreviewGroups(
  preset: PatchbayPreset,
  liveGroups: readonly PatchbayGroup[],
): {
  readonly groups: readonly PatchbayGroup[]
  readonly roleByGroupId: ReadonlyMap<string, string>
  readonly templateKeeperKeys: ReadonlySet<string>
} {
  const liveById = new Map(liveGroups.map((g) => [g.id, g]))
  const roleByGroupId = new Map<string, string>()
  const templateKeeperKeys = new Set<string>()
  const groups: PatchbayGroup[] = preset.groups.map((spec) => {
    roleByGroupId.set(spec.id, spec.role)
    const live = liveById.get(spec.id)
    if (live !== undefined && live.members.length > 0) {
      return {
        ...live,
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
