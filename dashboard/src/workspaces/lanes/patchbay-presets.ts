/**
 * Built-in domain workflow preset cartridges for the Eurorack Patchbay.
 *
 * Each cartridge bundles concrete Groups (with terse hardware `role` badges,
 * Keeper duty `instructions`, and template Keeper voice names), conditioning
 * Utilities, and 8 strictly valid `operator_authority = false` Patch Cables
 * ready for instant visual preview, `PULSE` simulation, and `APPLY` persistence.
 */

import { LANE_ARCHETYPE_META, type BuiltInCoverSlug, type LaneArchetype } from './lane-identity'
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

export type PatchbayPresetCategory = 'starter' | 'tools_addons' | 'operations' | 'pipeline'

export interface PatchbayPresetCategoryMeta {
  readonly id: PatchbayPresetCategory
  readonly label: string
}

export const PATCHBAY_PRESET_CATEGORIES: readonly PatchbayPresetCategoryMeta[] = [
  { id: 'starter', label: '입문 · 1~2선 기본 흐름' },
  { id: 'tools_addons', label: '도구 감지 · 플러그인 패치' },
  { id: 'operations', label: '운영 · 합류 보고 · 보드 순찰' },
  // A category named after a kind uses that kind's one name.
  { id: 'pipeline', label: `${LANE_ARCHETYPE_META.pipeline.label} (심화 8선)` },
] as const

export interface PatchbayPreset {
  readonly id: string
  readonly code: string
  readonly category: PatchbayPresetCategory
  readonly shortLabel: string
  readonly name: string
  readonly summary: string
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

const STARTER_HANDOFF_PRESET: PatchbayPreset = {
  id: 'preset-starter-handoff',
  code: '01',
  category: 'starter',
  shortLabel: '입문 · 그룹 바통 터치',
  name: '입문 · 그룹 바통 터치 (2선)',
  summary: '도구 지정 없이 작업 제출 시 빈 리뷰어 1명을 깨우고, 반려 시 원 작성자에게 되돌립니다.',
  archetype: 'pipeline',
  cover: 'design-atelier',
  groups: [
    {
      id: 'builders',
      name: '구현 그룹',
      role: '작업 구현·제출',
      description: '작업 구현·제출',
      instructions: '자율적으로 도구를 선택해 작업을 구현하고 검증에 제출',
      templateKeepers: ['dev-minji', 'dev-jun'],
    },
    {
      id: 'reviewers',
      name: '리뷰 그룹',
      role: '교차 검토',
      description: '교차 검토',
      instructions: '작성자 본인을 제외하고 제출된 작업을 교차 검토',
      templateKeepers: ['rev-sora'],
    },
  ],
  patch: buildPatch({
    id: 'preset-starter-handoff',
    name: '입문 · 그룹 바통 터치 (2선)',
    description: 'BUILD -> REVIEW work-stealing handoff + rejection owner return',
    archetype: 'pipeline',
    cover: 'design-atelier',
    utilities: [],
    cables: [
      {
        id: 'submit-to-review',
        fromJack: 'group:builders.out.task_submitted',
        toJack: 'group:reviewers.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'has_ref:task',
        excludeActor: true,
        gate: null,
        lastDigest: 'rev-st-1',
      },
      {
        id: 'reject-to-builder',
        fromJack: 'group:reviewers.out.verdict_rejected',
        toJack: 'group:builders.in.route_owner',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
        lastDigest: null,
      },
    ],
  }),
}

const SOLO_WORKBENCH_PRESET: PatchbayPreset = {
  id: 'preset-solo-workbench',
  code: '02',
  category: 'starter',
  shortLabel: '단독 · 개인 작업대',
  name: '단독 · 개인 작업대 (2선)',
  summary: '1인 전담 키퍼가 새 작업과 검증 반려 신호만 받아 자율 도구로 처리합니다.',
  archetype: 'solo',
  cover: 'solo-workbench',
  groups: [
    {
      id: 'solo-desk',
      name: '전담 작업대',
      role: '단독 처리',
      description: '단독 처리',
      instructions: '도메인 작업 제출과 검증 반려 신호를 순서대로 단독 처리',
      templateKeepers: ['solo-han'],
    },
  ],
  patch: buildPatch({
    id: 'preset-solo-workbench',
    name: '단독 · 개인 작업대 (2선)',
    description: 'Domain task + verifier rejection -> single-keeper autonomous desk',
    archetype: 'solo',
    cover: 'solo-workbench',
    utilities: [],
    cables: [
      {
        id: 'domain-task-solo',
        fromJack: 'domain:tasks.out.task_submitted',
        toJack: 'group:solo-desk.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'has_ref:task',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-so-1',
      },
      {
        id: 'domain-reject-solo',
        fromJack: 'domain:verifier.out.verdict_rejected',
        toJack: 'group:solo-desk.in.route_owner',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: null,
      },
    ],
  }),
}

const TOOL_TAPOUT_RESCUE_PRESET: PatchbayPreset = {
  id: 'preset-tool-tapout-rescue',
  code: '03',
  category: 'tools_addons',
  shortLabel: '도구 감지 · 실패 구조',
  name: '도구 감지 · 실패 즉시 구조 + 성공 기록 동봉',
  summary: '키퍼의 도구 선택은 강제하지 않고, 도구 실행 실패 시 즉시 구조 그룹을 깨우며 성공 기록은 키퍼를 깨우지 않고 받는 키퍼의 다음 턴에 동봉합니다.',
  archetype: 'watch',
  cover: 'incident-rescue',
  groups: [
    {
      id: 'incident-group',
      name: '장애 구조 그룹',
      role: '실패 즉시 대응',
      description: '실패 즉시 대응',
      instructions: 'masc_lane_act 실패 이벤트 수신 시 원인 점검 및 복구',
      templateKeepers: ['sre-yuna', 'sre-taeho'],
    },
    {
      id: 'ops-chronicle',
      name: '운영 기록 그룹',
      role: '이력 동봉 기록',
      description: '이력 동봉 기록',
      instructions: '상태 전이 성공 신호를 요약 기록',
      templateKeepers: ['ops-mina'],
    },
  ],
  patch: buildPatch({
    id: 'preset-tool-tapout-rescue',
    name: '도구 감지 · 실패 즉시 구조 + 성공 기록 동봉',
    description: 'Tool Tap-Out: failed -> idle GATE -> incident-group (now), succeeded -> ops-chronicle (carry)',
    archetype: 'watch',
    cover: 'incident-rescue',
    utilities: [
      {
        id: 'rescue-gate',
        kind: 'GATE',
        slots: [],
        gate: 'group_has_idle:incident-group',
        branches: [],
        joinProgress: [],
      },
    ],
    cables: [
      {
        id: 'act-fail-gate',
        fromJack: 'tool:masc_lane_act.out.failed',
        toJack: 'utility:rescue-gate.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-tt-1',
      },
      {
        id: 'gate-to-incident',
        fromJack: 'utility:rescue-gate.out.fire',
        toJack: 'group:incident-group.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-tt-2',
      },
      {
        id: 'transition-ok-carry',
        fromJack: 'tool:masc_transition.out.succeeded',
        toJack: 'group:ops-chronicle.in.broadcast',
        wake: 'CARRY',
        whenFilter: 'tool:masc_transition',
        excludeActor: false,
        gate: null,
        lastDigest: null,
      },
    ],
  }),
}

const TOOL_SAFETY_AUDIT_PRESET: PatchbayPreset = {
  id: 'preset-tool-safety-audit',
  code: '04',
  category: 'tools_addons',
  shortLabel: '도구 감사 · 승인 게이트',
  name: '도구 감사 · 주기 수집 + 승인 통과',
  summary: '외부 게시 도구 호출을 주기마다 모아 감사 그룹에 전달하고, 승인 조건 통과 시 배포 데스크로 넘깁니다.',
  archetype: 'watch',
  cover: 'security-vault',
  groups: [
    {
      id: 'security-auditors',
      name: '보안 감사 그룹',
      role: '주기 호출 검수',
      description: '주기 호출 검수',
      instructions: '게시 도구 호출 내역을 주기 단위로 검토하고 판정',
      templateKeepers: ['sec-jihoon', 'sec-erin'],
    },
    {
      id: 'release-desk',
      name: '배포 데스크',
      role: '승인 후 후속',
      description: '승인 후 후속',
      instructions: '감사 승인 및 approval_clear 통과 건 후속 처리',
      templateKeepers: ['rel-seo'],
    },
  ],
  patch: buildPatch({
    id: 'preset-tool-safety-audit',
    name: '도구 감사 · 주기 수집 + 승인 통과',
    description: 'Tool called (at_tick) -> security-auditors -> approval_clear GATE -> release-desk',
    archetype: 'watch',
    cover: 'security-vault',
    utilities: [
      {
        id: 'audit-gate',
        kind: 'GATE',
        slots: [],
        gate: 'approval_clear',
        branches: [],
        joinProgress: [],
      },
    ],
    cables: [
      {
        id: 'board-post-audit',
        fromJack: 'tool:masc_board_post.out.called',
        toJack: 'group:security-auditors.in.dispatch_one',
        wake: 'AT_TICK',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-sa-1',
      },
      {
        id: 'audit-ok-gate',
        fromJack: 'group:security-auditors.out.verdict_approved',
        toJack: 'utility:audit-gate.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-sa-2',
      },
      {
        id: 'gate-to-release',
        fromJack: 'utility:audit-gate.out.fire',
        toJack: 'group:release-desk.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: null,
      },
    ],
  }),
}

const ADDON_BIDIRECTIONAL_PRESET: PatchbayPreset = {
  id: 'preset-addon-bidirectional',
  code: '05',
  category: 'tools_addons',
  shortLabel: '플러그인 · 양방향 관측',
  name: '플러그인 · 이상 감지 → 판정 → 재관측',
  summary: '플러그인 이상 신호로 분석 그룹을 깨우고, 판정 분기에 따라 플러그인 관측을 새로고침하거나 재점검합니다.',
  archetype: 'watch',
  cover: 'data-prism',
  groups: [
    {
      id: 'triage-analysts',
      name: '관측 분석 그룹',
      role: '이상 원인 판정',
      description: '이상 원인 판정',
      instructions: 'metrics-probe 이상 출력 검토 후 승인/반려 판정',
      templateKeepers: ['data-hyejin', 'data-woo'],
    },
  ],
  patch: buildPatch({
    id: 'preset-addon-bidirectional',
    name: '플러그인 · 이상 감지 → 판정 → 재관측',
    description: 'Addon out -> triage-analysts -> SWITCH -> addon in.refresh / recheck owner',
    archetype: 'watch',
    cover: 'data-prism',
    utilities: [
      {
        id: 'obs-switch',
        kind: 'SWITCH',
        slots: [],
        gate: null,
        branches: ['ok=verdict:approved', 'recheck=verdict:rejected'],
        joinProgress: [],
      },
    ],
    cables: [
      {
        id: 'probe-to-triage',
        fromJack: 'addon:telemetry/metrics-probe.out.anomaly_detected',
        toJack: 'group:triage-analysts.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-ab-1',
      },
      {
        id: 'triage-to-switch',
        fromJack: 'group:triage-analysts.out.all',
        toJack: 'utility:obs-switch.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-ab-2',
      },
      {
        id: 'switch-ok-refresh',
        fromJack: 'utility:obs-switch.out.branch:ok',
        toJack: 'addon:telemetry/metrics-probe.in.refresh',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-ab-3',
      },
      {
        id: 'switch-recheck-owner',
        fromJack: 'utility:obs-switch.out.branch:recheck',
        toJack: 'group:triage-analysts.in.route_owner',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: true,
        gate: null,
        lastDigest: null,
      },
    ],
  }),
}

const GOAL_CAMPAIGN_PRESET: PatchbayPreset = {
  id: 'preset-goal-campaign',
  code: '06',
  category: 'operations',
  shortLabel: '합류 보고 · 산출물+검증',
  name: '합류 보고 · 산출물+검증 합류 뒤 리더 알림',
  summary: '목표 연결 작업의 산출물과 검증 승인이 모두 모이면 리더 그룹 전체에 마일스톤 도달을 알립니다.',
  archetype: 'pipeline',
  cover: 'schedule-chronos',
  groups: [
    {
      id: 'campaign-squad',
      name: '합류 실행 그룹',
      role: '목표 작업 수행',
      description: '목표 작업 수행',
      instructions: '목표 참조가 붙은 작업을 실행하고 산출물을 발행',
      templateKeepers: ['goal-sujin', 'goal-hyun'],
    },
    {
      id: 'campaign-leads',
      name: '합류 리더 그룹',
      role: '마일스톤 확인',
      description: '마일스톤 확인',
      instructions: '구현+검증 합류 및 승인 통과 시 최종 목표 진행 확인',
      templateKeepers: ['lead-dong'],
    },
  ],
  patch: buildPatch({
    id: 'preset-goal-campaign',
    name: '합류 보고 · 산출물+검증 합류 뒤 리더 알림',
    description: 'Goal task -> squad artifact + verifier approval JOIN -> approval_clear GATE -> leads broadcast',
    archetype: 'pipeline',
    cover: 'schedule-chronos',
    utilities: [
      {
        id: 'milestone-join',
        kind: 'JOIN',
        slots: ['impl', 'verify'],
        gate: null,
        branches: [],
        joinProgress: [
          {
            subjectKey: 'goal-q4',
            arrivedSlots: ['impl'],
            requiredSlots: ['impl', 'verify'],
            arrivedCount: 1,
            requiredCount: 2,
          },
        ],
      },
      {
        id: 'phase-gate',
        kind: 'GATE',
        slots: [],
        gate: 'approval_clear',
        branches: [],
        joinProgress: [],
      },
    ],
    cables: [
      {
        id: 'goal-task-squad',
        fromJack: 'domain:tasks.out.task_submitted',
        toJack: 'group:campaign-squad.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'has_ref:goal',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-gc-1',
      },
      {
        id: 'squad-impl-join',
        fromJack: 'group:campaign-squad.out.artifact_published',
        toJack: 'utility:milestone-join.in.slot:impl',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-gc-2',
      },
      {
        id: 'verifier-ok-join',
        fromJack: 'domain:verifier.out.verdict_approved',
        toJack: 'utility:milestone-join.in.slot:verify',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: null,
      },
      {
        id: 'join-to-phase-gate',
        fromJack: 'utility:milestone-join.out.fire',
        toJack: 'utility:phase-gate.in.trigger',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: null,
      },
      {
        id: 'phase-gate-leads',
        fromJack: 'utility:phase-gate.out.fire',
        toJack: 'group:campaign-leads.in.broadcast',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: null,
      },
    ],
  }),
}

const WATCH_RADAR_PRESET: PatchbayPreset = {
  id: 'preset-watch-radar',
  code: '07',
  category: 'operations',
  shortLabel: '보드 순찰 · 유휴 갱신',
  name: '보드 순찰 · 유휴 갱신 + 정체 에스컬레이션',
  summary: '보드 글을 주기마다 모아서 순찰하고, 전원 대기 시 피드를 갱신하며 진전 정체 시 당직 리더를 즉시 깨웁니다.',
  archetype: 'pipeline',
  cover: 'radar-telemetry',
  groups: [
    {
      id: 'radar-patrol',
      name: '레이더 순찰 그룹',
      role: '주기 보드 순찰',
      description: '주기 보드 순찰',
      instructions: '새 보드 글을 주기마다 묶어 확인하고 이상 여부 판단',
      templateKeepers: ['watch-ara', 'watch-bin'],
    },
    {
      id: 'duty-leads',
      name: '당직 리더',
      role: '정체 즉시 중재',
      description: '정체 즉시 중재',
      instructions: 'Sample & Hold 정체(stalled) 신호 수신 시 즉시 개입',
      templateKeepers: ['duty-kang'],
    },
  ],
  patch: buildPatch({
    id: 'preset-watch-radar',
    name: '보드 순찰 · 유휴 갱신 + 정체 에스컬레이션',
    description: 'Board (at_tick) -> radar-patrol; all_idle -> feed refresh; stalled -> duty-leads (now)',
    archetype: 'pipeline',
    cover: 'radar-telemetry',
    utilities: [],
    cables: [
      {
        id: 'board-to-patrol',
        fromJack: 'domain:board.out.all',
        toJack: 'group:radar-patrol.in.dispatch_one',
        wake: 'AT_TICK',
        whenFilter: 'has_ref:board_post',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-wr-1',
      },
      {
        id: 'idle-refresh-feed',
        fromJack: 'group:radar-patrol.out.all_idle',
        toJack: 'addon:ops/radar-feed.in.refresh',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: null,
      },
      {
        id: 'patrol-stall-duty',
        fromJack: 'group:radar-patrol.out.stalled',
        toJack: 'group:duty-leads.in.dispatch_one',
        wake: 'NOW',
        whenFilter: 'any',
        excludeActor: false,
        gate: null,
        lastDigest: 'rev-wr-stall',
      },
    ],
  }),
}

const IT_DEV_PRESET: PatchbayPreset = {
  id: 'preset-it-studio',
  code: '08',
  category: 'pipeline',
  shortLabel: 'IT 개발·배포',
  name: 'IT 제품 개발·리뷰·배포',
  summary: '구현→리뷰 판정 분기→리뷰·도구 합류→대기 게이트→배포 및 정체 승격 8선 파이프라인입니다.',
  archetype: 'pipeline',
  cover: 'it-studio',
  groups: [
    {
      id: 'app-builders',
      name: '앱 개발 그룹',
      role: '기능 구현·제출',
      description: '기능 구현·제출',
      instructions: '구현 및 태스크 제출',
      templateKeepers: ['fe-sangsu', 'be-minji', 'qa-bot'],
    },
    {
      id: 'code-review',
      name: '코드 리뷰 그룹',
      role: '교차 검수',
      description: '교차 검수',
      instructions: '자기 PR 제외 work-stealing 리뷰 및 판정',
      templateKeepers: ['rev-jiwon', 'rev-sora'],
    },
    {
      id: 'sre-release',
      name: '배포 그룹',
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
  code: '09',
  category: 'pipeline',
  shortLabel: '출판·교열',
  name: '출판 원고·교열·조판·인쇄',
  summary: '원고 Y-분기(교열+조판)→합류 대기→승인 게이트→편집장 인쇄 및 정체 중재 8선 파이프라인입니다.',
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
      name: '교열·교정 그룹',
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
  code: '10',
  category: 'pipeline',
  shortLabel: '음악 제작',
  name: '음악 스템·믹싱·마스터링',
  summary: '음악 도구 탭아웃 2종 합류→믹싱→2인 합동(quorum:2) 마스터링→분기·바운스 8선 파이프라인입니다.',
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
  STARTER_HANDOFF_PRESET,
  SOLO_WORKBENCH_PRESET,
  TOOL_TAPOUT_RESCUE_PRESET,
  TOOL_SAFETY_AUDIT_PRESET,
  ADDON_BIDIRECTIONAL_PRESET,
  GOAL_CAMPAIGN_PRESET,
  WATCH_RADAR_PRESET,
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
