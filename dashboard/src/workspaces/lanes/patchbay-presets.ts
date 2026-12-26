/**
 * The template menu: the server templates that carry a card, and the roles they bring.
 *
 * Wiring and cards come exclusively from Query.patchbay.templates. Missing or refused
 * server templates cannot be previewed or applied through a local fallback.
 */

import { LANE_ARCHETYPE_META } from './lane-identity'
import {
  type PatchbayGroup,
  type PatchbayPatch,
  type PatchbayTemplate,
  type PatchbayTemplateCard,
  type PatchbayTemplateCategory,
  type PatchbayTemplateGroup,
} from '../../patchbay/patchbay-model'
import { wiredGroupIds } from './patchbay-rack-scope'

export interface PatchbayPresetCategoryMeta {
  readonly id: PatchbayTemplateCategory
  readonly label: string
}

// Every category the server can send has a section, in the order written here; a category the
// union gains fails to compile until it has one.
const CATEGORY_SECTIONS: { readonly [K in PatchbayTemplateCategory]: { readonly id: K; readonly label: string } } = {
  starter: { id: 'starter', label: '입문 · 1~2선 기본 패치' },
  tools_addons: { id: 'tools_addons', label: '도구 감지 · Add-on 패치' },
  operations: { id: 'operations', label: '운영 · 검증 보고 · Board 순찰' },
  // A category named after a kind uses that kind's one name.
  pipeline: { id: 'pipeline', label: `${LANE_ARCHETYPE_META.pipeline.label} (심화)` },
}

export const PATCHBAY_PRESET_CATEGORIES: readonly PatchbayPresetCategoryMeta[] = Object.values(CATEGORY_SECTIONS)

/** A server template with a card, as the menu lists it. */
export interface PatchbayPreset extends PatchbayTemplateCard {
  readonly id: string
  readonly patch: PatchbayPatch
  /** The groups the template carries. Applying the preset creates the ones
   *  the workspace does not have and uses the others as they are. */
  readonly groups: readonly PatchbayTemplateGroup[]
}

const byCardOrder = (a: PatchbayPreset, b: PatchbayPreset): number =>
  a.order - b.order || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0)

/** The templates that carry a card, in card order. A template with no card is not a preset. */
export function resolvePatchbayPresets(templates: readonly PatchbayTemplate[]): readonly PatchbayPreset[] {
  return templates
    .flatMap((template) => template.card === null
      ? []
      : [{ ...template.card, id: template.templateId, patch: template.patch, groups: template.groups }])
    .sort(byCardOrder)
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
