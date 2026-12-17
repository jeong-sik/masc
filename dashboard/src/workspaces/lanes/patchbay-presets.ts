/**
 * Display metadata and role assignments for server-provided patch templates.
 *
 * Wiring comes exclusively from Query.patchbay.templates. Missing or refused
 * server templates cannot be previewed or applied through a local fallback.
 */

import { LANE_ARCHETYPE_META } from './lane-identity'
import {
  type PatchbayGroup,
  type PatchbayPatch,
  type PatchbayTemplate,
  type PatchbayTemplateGroup,
} from './patchbay-model'
import { wiredGroupIds } from './patchbay-rack-scope'

export type PatchbayPresetCategory = 'starter' | 'tools_addons' | 'operations' | 'pipeline'

export interface PatchbayPresetCategoryMeta {
  readonly id: PatchbayPresetCategory
  readonly label: string
}

export const PATCHBAY_PRESET_CATEGORIES: readonly PatchbayPresetCategoryMeta[] = [
  { id: 'starter', label: '입문 · 1~2선 기본 패치' },
  { id: 'tools_addons', label: '도구 감지 · Add-on 패치' },
  { id: 'operations', label: '운영 · 검증 보고 · 보드 순찰' },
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
  readonly outputBinding?: 'radio-studio'
}

export interface PatchbayPreset extends PatchbayPresetMetadata {
  readonly patch: PatchbayPatch
  /** The groups the template carries. Applying the preset creates the ones
   *  the workspace does not have and uses the others as they are. */
  readonly groups: readonly PatchbayTemplateGroup[]
}

const STARTER_HANDOFF_PRESET: PatchbayPresetMetadata = {
  id: 'preset-starter-handoff',
  code: '01',
  category: 'starter',
  shortLabel: '입문 · 그룹 바통 터치',
  name: '입문 · 그룹 바통 터치 (2선)',
  summary: '도구 지정 없이 작업 제출 시 빈 리뷰어 1명을 깨우고, 반려 시 원 작성자에게 되돌립니다.',
}

const SOLO_WORKBENCH_PRESET: PatchbayPresetMetadata = {
  id: 'preset-solo-workbench',
  code: '02',
  category: 'starter',
  shortLabel: '단독 · 개인 작업대',
  name: '단독 · 개인 작업대 (2선)',
  summary: '1인 전담 Keeper가 새 작업과 검증 반려 신호만 받아 자율 도구로 처리합니다.',
}

const TOOL_TAPOUT_RESCUE_PRESET: PatchbayPresetMetadata = {
  id: 'preset-tool-tapout-rescue',
  code: '03',
  category: 'tools_addons',
  shortLabel: '도구 감지 · 실패 구조',
  name: '도구 감지 · 실패 즉시 구조 + 성공 기록 동봉',
  summary: 'Keeper의 도구 선택은 강제하지 않고, 도구 실행 실패 시 즉시 구조 그룹을 깨우며 성공 기록은 Keeper를 깨우지 않고 받는 Keeper의 다음 턴에 동봉합니다.',
}

const TOOL_SAFETY_AUDIT_PRESET: PatchbayPresetMetadata = {
  id: 'preset-tool-safety-audit',
  code: '04',
  category: 'tools_addons',
  shortLabel: '도구 감사 · 승인 게이트',
  name: '도구 감사 · 주기 수집 + 승인 통과',
  summary: 'Board 게시가 끝난 뒤 감사 그룹에 알립니다. 감사 그룹이 제출한 작업이 검증을 통과하면 승인 조건을 확인해 배포 그룹에 전달합니다.',
}

const ADDON_BIDIRECTIONAL_PRESET: PatchbayPresetMetadata = {
  id: 'preset-addon-bidirectional',
  code: '05',
  category: 'tools_addons',
  shortLabel: 'Add-on · 양방향 관측',
  name: 'Add-on · 이상 감지 → 판정 → 재관측',
  summary: 'Add-on 이상 신호로 분석 그룹을 깨우고, 판정 분기에 따라 Add-on 관측을 새로고침하거나 재점검합니다.',
}

const GOAL_CAMPAIGN_PRESET: PatchbayPresetMetadata = {
  id: 'preset-goal-campaign',
  code: '06',
  category: 'operations',
  shortLabel: '검증 보고 · 승인 알림',
  name: '검증 보고 · 작업 검증 승인 뒤 리더 알림',
  summary: 'Goal에 연결된 작업 생성을 팀에 알리고, 팀의 작업이 검증을 통과하면 리더에게 알립니다.',
}

const WATCH_RADAR_PRESET: PatchbayPresetMetadata = {
  id: 'preset-watch-radar',
  code: '07',
  category: 'operations',
  shortLabel: '보드 순찰 · 유휴 갱신',
  name: '보드 순찰 · 유휴 갱신',
  summary: 'Board 게시 도구가 성공하면 순찰 그룹에 알립니다. 순찰 그룹이 유휴가 되면 Add-on 피드를 갱신합니다. 모든 Board 사건을 구독하는 패치는 아닙니다.',
}

export const IT_DEV_PRESET: PatchbayPresetMetadata = {
  id: 'preset-it-studio',
  code: '08',
  category: 'pipeline',
  shortLabel: 'IT 개발·배포',
  name: 'IT 제품 개발·리뷰·배포',
  summary: '작업 제출을 리뷰 그룹에 전달합니다. 작업이 승인되고 배포 그룹에 쉬는 Keeper가 있으면 배포를 요청합니다.',
}

const PRESS_PRESET: PatchbayPresetMetadata = {
  id: 'preset-publishing-house',
  code: '09',
  category: 'pipeline',
  shortLabel: '출판·교열',
  name: '출판 원고·교열·조판·인쇄',
  summary: '원고 작업 제출을 교열·레이아웃 팀에 알리고, 원고가 검증을 통과하면 편집장에게 전달합니다. 레이아웃 완료는 기다리지 않습니다.',
}

const AUDIO_PRESET: PatchbayPresetMetadata = {
  id: 'preset-music-studio',
  code: '10',
  category: 'pipeline',
  shortLabel: '음악 제작',
  name: '음악 스템·믹싱·마스터링',
  summary: '구절 추가와 오디오 편집이 성공하면 믹스 팀에 알립니다. 제출은 마스터링 팀이 받습니다. 판정에 따라 재작업이나 바운스로 이어집니다.',
}

const BROADCAST_STATION_PRESET: PatchbayPresetMetadata = {
  id: 'preset-broadcast-station',
  code: '11',
  category: 'pipeline',
  shortLabel: '방송국 운영',
  name: '방송국 · 멀티채널 제작·라이브·요청 송출',
  summary: '진행자가 보낸 원고를 검수 Keeper가 읽고 수정을 요청하거나 승인합니다. 수정 의견은 작성자에게 돌아가고 승인한 멘트는 소개할 곡과 함께 등록됩니다. 패널은 초대가 있을 때 참여합니다.',
}

const RADIO_STUDIO_PRESET: PatchbayPresetMetadata = {
  id: 'preset-radio-studio',
  code: '12',
  category: 'pipeline',
  shortLabel: '비공개 청음실',
  name: '방송국 · 비공개 청음실',
  summary: '진행·패널·검토 그룹을 설치된 역할 출력에 연결합니다. 초대를 받은 Keeper가 참여와 인계를 정하고, 방송국 청음 믹서에서 함께 듣습니다.',
  outputBinding: 'radio-studio',
}

const TABLE_TOP_GAME_PRESET: PatchbayPresetMetadata = {
  id: 'preset-trpg-table',
  code: '13',
  category: 'pipeline',
  shortLabel: 'TRPG 탁자',
  name: 'TRPG 탁자 · 파티·겜마',
  summary: '장면이 나오면 파티 그룹 전원이 깨어 각자 행동을 선언합니다. 파티가 모두 놀면 겜마 그룹이 깨어 라운드를 닫고 다음 장면을 부릅니다. 주사위는 탁자 Add-on이 굴립니다.',
}

const CONCEPT_PAGE_WORKSHOP_PRESET: PatchbayPresetMetadata = {
  id: 'concept-page-workshop',
  code: '14',
  category: 'pipeline',
  shortLabel: '개념 페이지 제작소',
  name: '개념 설명 페이지 · 접수·설계·그림·확인·게시',
  summary: '게시판 요청을 접수 책상이 받아 페이지의 Goal과 설계 Task를 만듭니다. 설계와 그림 책상은 그룹이 정한 검사를 통과한 뒤 제출하고, 승인되면 다음 책상이 깨어납니다. 멈춘 검사와 줄지 않는 반려는 책임 책상이 사람에게 묻습니다. 사람이 Goal을 확인하면 게시 책상이 Cloudflare에 내보냅니다.',
}

const OP_ED_DESK_PRESET: PatchbayPresetMetadata = {
  id: 'op-ed-desk',
  code: '15',
  category: 'pipeline',
  shortLabel: '기고문 편집국',
  name: '기고문 · 제안·초고·사실 확인·편집·게재',
  summary: '게시판에 올라온 기고 제안을 편집 책상이 받아 Goal과 초고 Task를 만듭니다. 필자 책상은 사실 확인 검사를 통과한 뒤 초고를 제출하고, 편집 판정이 승인하면 편집 책상이 사람 확인을 요청합니다. 멈춘 검사와 줄지 않는 반려도 편집 책상이 사람에게 묻습니다. 사람이 Goal을 확인하면 게재 책상이 GitHub의 블로그 저장소에 올립니다.',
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
  RADIO_STUDIO_PRESET,
  TABLE_TOP_GAME_PRESET,
  CONCEPT_PAGE_WORKSHOP_PRESET,
  OP_ED_DESK_PRESET,
]

/** Resolve display metadata against the server's authoritative patch document. */
export function resolvePatchbayPresets(templates: readonly PatchbayTemplate[]): readonly PatchbayPreset[] {
  const byId = new Map(templates.map((template) => [template.templateId, template]))
  return PATCHBAY_PRESET_CATALOG.flatMap((metadata) => {
    const template = byId.get(metadata.id)
    return template === undefined ? [] : [{ ...metadata, patch: template.patch, groups: template.groups }]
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
  // A cable drawn on the preview may name a group the template does not carry.
  // This affects preview endpoints only. The assignment sheet lists the carried groups.
  const roles = new Map(preset.groups.map((spec) => [spec.id, spec]))
  const ids = new Set([...roles.keys(), ...wiredGroupIds(displayedCables)])
  const groups: PatchbayGroup[] = [...ids].map((id) => {
    const spec = roles.get(id)
    const live = liveById.get(id)
    if (spec) roleByGroupId.set(id, live?.description ?? spec.description)
    if (live !== undefined) return live
    previewOnlyGroupIds.add(id)
    return {
      id,
      name: spec?.name ?? id,
      description: spec?.description ?? '',
      instructions: spec?.instructions ?? '',
      goals: spec === undefined ? [] : [...spec.goals],
      members: [],
      requiredIdentities: spec === undefined ? [] : [...spec.requiredIdentities],
      outJacks: [],
      checks: spec === undefined ? [] : [...spec.checks],
      checkRuns: null,
    }
  })
  return { groups, roleByGroupId, previewOnlyGroupIds }
}
