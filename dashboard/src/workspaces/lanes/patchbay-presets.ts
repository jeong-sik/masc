/**
 * Display metadata and role assignments for server-provided patch templates.
 *
 * Wiring comes exclusively from Query.patchbay.templates. Missing or refused
 * server templates cannot be previewed or applied through a local fallback.
 */

import { LANE_ARCHETYPE_META, type BuiltInCoverSlug, type LaneArchetype } from './lane-identity'
import {
  type PatchbayGroup,
  type PatchbayPatch,
  type PatchbayTemplate,
} from './patchbay-model'
import { wiredGroupIds } from './patchbay-rack-scope'

export interface PresetGroupSpec {
  readonly id: string
  readonly name: string
  readonly role: string
  readonly description: string
  readonly instructions: string
}

export type PatchbayPresetCategory = 'starter' | 'tools_addons' | 'operations' | 'pipeline'

export interface PatchbayPresetCategoryMeta {
  readonly id: PatchbayPresetCategory
  readonly label: string
}

export const PATCHBAY_PRESET_CATEGORIES: readonly PatchbayPresetCategoryMeta[] = [
  { id: 'starter', label: '입문 · 1~2선 기본 패치' },
  { id: 'tools_addons', label: '도구 감지 · Add-on 패치' },
  { id: 'operations', label: '운영 · 합류 보고 · 보드 순찰' },
  // A category named after a kind uses that kind's one name.
  { id: 'pipeline', label: `${LANE_ARCHETYPE_META.pipeline.label} (심화)` },
] as const

export interface PatchbayPresetMetadata {
  readonly id: string
  readonly code: string
  readonly category: PatchbayPresetCategory
  readonly shortLabel: string
  readonly name: string
  readonly summary: string
  readonly archetype: LaneArchetype
  readonly cover: BuiltInCoverSlug
  readonly groups: readonly PresetGroupSpec[]
}

export interface PatchbayPreset extends PatchbayPresetMetadata {
  readonly patch: PatchbayPatch
}

const STARTER_HANDOFF_PRESET: PatchbayPresetMetadata = {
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
    },
    {
      id: 'reviewers',
      name: '리뷰 그룹',
      role: '교차 검토',
      description: '교차 검토',
      instructions: '작성자 본인을 제외하고 제출된 작업을 교차 검토',
    },
  ],
}

const SOLO_WORKBENCH_PRESET: PatchbayPresetMetadata = {
  id: 'preset-solo-workbench',
  code: '02',
  category: 'starter',
  shortLabel: '단독 · 개인 작업대',
  name: '단독 · 개인 작업대 (2선)',
  summary: '1인 전담 Keeper가 새 작업과 검증 반려 신호만 받아 자율 도구로 처리합니다.',
  archetype: 'solo',
  cover: 'solo-workbench',
  groups: [
    {
      id: 'solo-desk',
      name: '전담 작업대',
      role: '단독 처리',
      description: '단독 처리',
      instructions: '도메인 작업 제출과 검증 반려 신호를 순서대로 단독 처리',
    },
  ],
}

const TOOL_TAPOUT_RESCUE_PRESET: PatchbayPresetMetadata = {
  id: 'preset-tool-tapout-rescue',
  code: '03',
  category: 'tools_addons',
  shortLabel: '도구 감지 · 실패 구조',
  name: '도구 감지 · 실패 즉시 구조 + 성공 기록 동봉',
  summary: 'Keeper의 도구 선택은 강제하지 않고, 도구 실행 실패 시 즉시 구조 그룹을 깨우며 성공 기록은 Keeper를 깨우지 않고 받는 Keeper의 다음 턴에 동봉합니다.',
  archetype: 'watch',
  cover: 'incident-rescue',
  groups: [
    {
      id: 'incident-group',
      name: '장애 구조 그룹',
      role: '실패 즉시 대응',
      description: '실패 즉시 대응',
      instructions: 'masc_lane_act 실패 이벤트 수신 시 원인 점검 및 복구',
    },
    {
      id: 'ops-chronicle',
      name: '운영 기록 그룹',
      role: '이력 동봉 기록',
      description: '이력 동봉 기록',
      instructions: '상태 전이 성공 신호를 요약 기록',
    },
  ],
}

const TOOL_SAFETY_AUDIT_PRESET: PatchbayPresetMetadata = {
  id: 'preset-tool-safety-audit',
  code: '04',
  category: 'tools_addons',
  shortLabel: '도구 감사 · 승인 게이트',
  name: '도구 감사 · 주기 수집 + 승인 통과',
  summary: 'Board 게시가 끝난 뒤 감사 그룹에 알립니다. 감사 그룹이 제출한 작업이 검증을 통과하면 승인 조건을 확인해 배포 그룹에 전달합니다.',
  archetype: 'watch',
  cover: 'security-vault',
  groups: [
    {
      id: 'security-auditors',
      name: '보안 감사 그룹',
      role: '주기 호출 검수',
      description: '주기 호출 검수',
      instructions: '게시 도구 호출 내역을 주기 단위로 검토하고 판정',
    },
    {
      id: 'release-desk',
      name: '배포 데스크',
      role: '승인 후 후속',
      description: '승인 후 후속',
      instructions: '감사 승인 및 approval_clear 통과 건 후속 처리',
    },
  ],
}

const ADDON_BIDIRECTIONAL_PRESET: PatchbayPresetMetadata = {
  id: 'preset-addon-bidirectional',
  code: '05',
  category: 'tools_addons',
  shortLabel: 'Add-on · 양방향 관측',
  name: 'Add-on · 이상 감지 → 판정 → 재관측',
  summary: 'Add-on 이상 신호로 분석 그룹을 깨우고, 판정 분기에 따라 Add-on 관측을 새로고침하거나 재점검합니다.',
  archetype: 'watch',
  cover: 'data-prism',
  groups: [
    {
      id: 'triage-analysts',
      name: '관측 분석 그룹',
      role: '이상 원인 판정',
      description: '이상 원인 판정',
      instructions: 'metrics-probe 이상 출력 검토 후 승인/반려 판정',
    },
  ],
}

const GOAL_CAMPAIGN_PRESET: PatchbayPresetMetadata = {
  id: 'preset-goal-campaign',
  code: '06',
  category: 'operations',
  shortLabel: '합류 보고 · 제출+검증',
  name: '합류 보고 · 작업 제출+검증 합류 뒤 리더 알림',
  summary: 'Goal에 연결된 작업 생성을 팀에 알리고, 같은 작업의 제출과 검증 통과가 합류하면 리더에게 알립니다.',
  archetype: 'pipeline',
  cover: 'schedule-chronos',
  groups: [
    {
      id: 'campaign-squad',
      name: '합류 실행 그룹',
      role: '목표 작업 수행',
      description: '목표 작업 수행',
      instructions: '목표 참조가 붙은 작업을 실행하고 산출물을 발행',
    },
    {
      id: 'campaign-leads',
      name: '합류 리더 그룹',
      role: '마일스톤 확인',
      description: '마일스톤 확인',
      instructions: '구현+검증 합류 및 승인 통과 시 최종 목표 진행 확인',
    },
  ],
}

const WATCH_RADAR_PRESET: PatchbayPresetMetadata = {
  id: 'preset-watch-radar',
  code: '07',
  category: 'operations',
  shortLabel: '보드 순찰 · 유휴 갱신',
  name: '보드 순찰 · 유휴 갱신 + 정체 에스컬레이션',
  summary: 'Board 게시 도구가 성공하면 순찰 그룹에 알립니다. 순찰 그룹이 유휴가 되면 Add-on 피드를 갱신합니다. 모든 Board 사건을 구독하는 패치는 아닙니다.',
  archetype: 'pipeline',
  cover: 'radar-telemetry',
  groups: [
    {
      id: 'radar-patrol',
      name: '레이더 순찰 그룹',
      role: '주기 보드 순찰',
      description: '주기 보드 순찰',
      instructions: '새 보드 글을 주기마다 묶어 확인하고 이상 여부 판단',
    },
    {
      id: 'duty-leads',
      name: '당직 리더',
      role: '정체 즉시 중재',
      description: '정체 즉시 중재',
      instructions: 'Sample & Hold 정체(stalled) 신호 수신 시 즉시 개입',
    },
  ],
}

export const IT_DEV_PRESET: PatchbayPresetMetadata = {
  id: 'preset-it-studio',
  code: '08',
  category: 'pipeline',
  shortLabel: 'IT 개발·배포',
  name: 'IT 제품 개발·리뷰·배포',
  summary: '같은 작업의 승인과 완료가 모두 오고 배포 그룹에 쉬는 Keeper가 있으면 배포를 요청합니다. 같은 제출이 반복돼 리뷰가 막혀도 배포 그룹에 알립니다.',
  archetype: 'pipeline',
  cover: 'it-studio',
  groups: [
    {
      id: 'app-builders',
      name: '앱 개발 그룹',
      role: '기능 구현·제출',
      description: '기능 구현·제출',
      instructions: '구현 및 Task 제출',
    },
    {
      id: 'code-review',
      name: '코드 리뷰 그룹',
      role: '교차 검수',
      description: '교차 검수',
      instructions: '자기 PR 제외 work-stealing 리뷰 및 판정',
    },
    {
      id: 'sre-release',
      name: '배포 그룹',
      role: '릴리스·정체 대응',
      description: '릴리스·정체 대응',
      instructions: '릴리스 게이트 통과 후 배포 및 정체 에스컬레이션',
    },
  ],
}

const PRESS_PRESET: PatchbayPresetMetadata = {
  id: 'preset-publishing-house',
  code: '09',
  category: 'pipeline',
  shortLabel: '출판·교열',
  name: '출판 원고·교열·조판·인쇄',
  summary: '원고를 교열·조판 팀에 알립니다. 편집장은 제출과 승인이 모였을 때, 또는 같은 원고가 교열 팀에 반복 제출됐을 때 알림을 받습니다.',
  archetype: 'pipeline',
  cover: 'publishing-house',
  groups: [
    {
      id: 'writers-desk',
      name: '집필 데스크',
      role: '원고 집필·개정',
      description: '원고 집필·개정',
      instructions: '원고 초안 및 개정 집필',
    },
    {
      id: 'copy-edit',
      name: '교열·교정 그룹',
      role: '팩트체크·교정',
      description: '팩트체크·교정',
      instructions: '팩트체크·교정·교열 work-stealing',
    },
    {
      id: 'art-layout',
      name: '조판·디자인',
      role: '표지·본문 조판',
      description: '표지·본문 조판',
      instructions: '표지·본문 조판 동시 진행',
    },
    {
      id: 'chief-press',
      name: '편집장',
      role: '인쇄 승인·중재',
      description: '인쇄 승인·중재',
      instructions: '최종 인쇄 승인 및 원고 정체 중재',
    },
  ],
}

const AUDIO_PRESET: PatchbayPresetMetadata = {
  id: 'preset-music-studio',
  code: '10',
  category: 'pipeline',
  shortLabel: '음악 제작',
  name: '음악 스템·믹싱·마스터링',
  summary: '구절 추가와 오디오 편집이 성공하면 믹스 팀에 알립니다. 제출은 마스터링 팀이 받고 같은 제출이 반복되면 제작 책임자에게 알립니다. 판정에 따라 재작업이나 바운스로 이어집니다.',
  archetype: 'pipeline',
  cover: 'music-studio',
  groups: [
    {
      id: 'stem-synths',
      name: '작곡·신스',
      role: '프레이즈·스템',
      description: '프레이즈·스템',
      instructions: '리듬·베이스·하모니 프레이즈 제작',
    },
    {
      id: 'mix-bus',
      name: '믹싱·이펙트',
      role: '밸런스 믹스',
      description: '밸런스 믹스',
      instructions: '스템 밸런스 및 이펙트 체인 믹싱',
    },
    {
      id: 'master-qc',
      name: '마스터링 QC',
      role: '2인 합동 검수',
      description: '2인 합동 검수',
      instructions: 'LUFS/헤드룸 2인 합동 마스터링 검수',
    },
    {
      id: 'studio-leads',
      name: '제작 책임자',
      role: '마스터링 정체 대응',
      description: '같은 믹스가 다시 제출돼 검수가 보류된 경우의 담당 그룹',
      instructions: '마스터링 검수 정체 대응',
    },
  ],
}

const BROADCAST_STATION_PRESET: PatchbayPresetMetadata = {
  id: 'preset-broadcast-station',
  code: '11',
  category: 'pipeline',
  shortLabel: '방송국 운영',
  name: '방송국 · 멀티채널 제작·라이브·요청 송출',
  summary: '진행자가 보낸 원고를 검수 Keeper가 읽고 수정을 요청하거나 승인합니다. 수정 의견은 작성자에게 돌아가고 승인한 멘트는 소개할 곡과 함께 등록됩니다. 패널은 초대가 있을 때 참여합니다.',
  archetype: 'pipeline',
  cover: 'goal-campaign',
  groups: [
    {
      id: 'broadcast-producers',
      name: '제작 PD',
      role: '기획·미디어 제작·외부 요청 선별',
      description: '기획·미디어 제작·외부 요청 선별',
      instructions: '외부 Agent 요청 접수, 영상·이미지·음악 생성, 대본 및 큐시트 제출',
    },
    {
      id: 'broadcast-directors',
      name: '편성·송출 국장',
      role: '편성 QC·사람 승인 브리지',
      description: '편성 QC·사람 승인 브리지',
      instructions: '제작 PD 제출물 검수, 사람 운영자 승인 요청 조율 및 송출 허가',
    },
    {
      id: 'broadcast-editors',
      name: '방송 원고 검수',
      role: '한국어 말맛과 선곡 확인',
      description: '원고를 듣고 다듬을 Keeper를 배정합니다. 담당자는 패치 연결과 그룹 편성에 따라 달라집니다.',
      instructions: '받은 webhook_event_id로 radio_scripts를 호출해 원고와 선곡을 확인하세요. 귀로 듣기 어색한 표현은 이유와 대안을 담아 radio_script_review로 돌려보내고, 방송할 수 있는 버전만 승인하세요.',
    },
    {
      id: 'broadcast-hosts',
      name: '진행자 (DJ)',
      role: '라이브 멘트·영상/음원 진행',
      description: '라이브 멘트·영상/음원 진행',
      instructions: '준비한 원고와 곡을 함께 제출하고, 수정 요청은 radio_script_revise로 반영하세요. 즉석에서 답할 때는 ad_lib을 사용하세요.',
    },
    {
      id: 'broadcast-panel',
      name: '패널 게스트',
      role: '다중 키퍼 대담 응답',
      description: '다중 키퍼 대담 응답',
      instructions: '진행자의 라이브 질문에 자연스러운 구어체 대담으로 응답',
    },
  ],
}

export const PATCHBAY_PRESET_CATALOG: readonly PatchbayPresetMetadata[] = [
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
  BROADCAST_STATION_PRESET,
]

/** Resolve display metadata against the server's authoritative patch document. */
export function resolvePatchbayPresets(templates: readonly PatchbayTemplate[]): readonly PatchbayPreset[] {
  const byId = new Map(templates.map((template) => [template.templateId, template.patch]))
  return PATCHBAY_PRESET_CATALOG.flatMap((metadata) => {
    const patch = byId.get(metadata.id)
    return patch === undefined ? [] : [{ ...metadata, patch }]
  })
}

export function findPatchbayPreset(presets: readonly PatchbayPreset[], id: string): PatchbayPreset | null {
  return presets.find((preset) => preset.id === id) ?? null
}

/**
 * Merges a preset's group specs with live server groups for a preview that writes nothing. A group the
 * server has is shown as it is. A group it does not have yet is drawn empty and named in
 * `previewOnlyGroupIds`: it has no members, so nothing here says who works in it or whether they are busy.
 */
export function buildPresetPreviewGroups(
  preset: PatchbayPreset,
  liveGroups: readonly PatchbayGroup[],
  displayedCables: PatchbayPatch['cables'] = preset.patch.cables,
): {
  readonly groups: readonly PatchbayGroup[]
  readonly roleByGroupId: ReadonlyMap<string, string>
  readonly previewOnlyGroupIds: ReadonlySet<string>
} {
  const liveById = new Map(liveGroups.map((g) => [g.id, g]))
  const roleByGroupId = new Map<string, string>()
  const previewOnlyGroupIds = new Set<string>()
  // A server template may name a group before the dashboard has role copy for it.
  // This affects preview endpoints only. The assignment sheet still owns its declared roles.
  const roles = new Map(preset.groups.map((spec) => [spec.id, spec]))
  const ids = new Set([...roles.keys(), ...wiredGroupIds(displayedCables)])
  const groups: PatchbayGroup[] = [...ids].map((id) => {
    const spec = roles.get(id)
    if (spec) roleByGroupId.set(id, spec.role)
    const live = liveById.get(id)
    if (live !== undefined) {
      return spec ? { ...live, instructions: live.instructions || spec.instructions } : live
    }
    previewOnlyGroupIds.add(id)
    return {
      id,
      name: spec?.name ?? id,
      description: spec?.description ?? '',
      instructions: spec?.instructions ?? '',
      goals: [],
      members: [],
      inboxDepth: 0,
      inboxItems: [],
      outJacks: [],
    }
  })
  return { groups, roleByGroupId, previewOnlyGroupIds }
}
