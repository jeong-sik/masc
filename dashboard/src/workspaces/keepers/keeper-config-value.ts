import { serializeConfigValue, type ConfigFieldSpec } from '../../api/config-schema'

/** The model order a Keeper goes by, as the schema of a Keeper names it. */
export const KEEPER_ORDER_FIELD = 'runtime.assignments.runtime'

// Retain the operator's text when a list is switched off, including a typed
// empty list. Only the declaration below goes into a patch.
export interface KeeperFieldDraft {
  readonly text: string
  readonly remove: boolean
}

export function usesAllowList(field: ConfigFieldSpec): boolean {
  return field.kind.type === 'string_list'
    && (field.full_key === 'keeper.skills.names' || field.full_key === 'keeper.tools.attached_allow')
}

// null means an omitted declaration. An empty string is a value (e.g. []).
export function keeperValue(field: ConfigFieldSpec, draft?: KeeperFieldDraft): string | null {
  if (draft) return draft.remove ? null : draft.text
  // The schema projects docker, none and [] for omitted keys. Boot requires
  // an explicit profile, network defaults follow that profile and an omitted
  // allow list means the full catalog. Compare drafts against the declaration.
  if (field.provenance === 'default'
    && (field.full_key === 'keeper.sandbox_profile'
      || field.full_key === 'keeper.network_mode'
      || usesAllowList(field))) return null
  return field.current_value === null ? null : serializeConfigValue(field.current_value)
}

export function changedKeeperField(field: ConfigFieldSpec, draft?: KeeperFieldDraft): boolean {
  return field.writable && draft !== undefined && keeperValue(field, draft) !== keeperValue(field)
}

// A disabled allow list can have text waiting for the next toggle, even
// when its declaration is unchanged and there is nothing to submit.
export function hasHiddenListEdit(field: ConfigFieldSpec, draft?: KeeperFieldDraft): boolean {
  return !!draft?.remove && usesAllowList(field) && draft.text !== serializeConfigValue(field.current_value)
}

export function optionalKeeperScalar(field: ConfigFieldSpec): boolean {
  switch (field.full_key) {
    case 'keeper.group':
    case 'keeper.max_context_override':
    case 'keeper.sandbox_image':
    case 'keeper.microvm_backend':
    case 'keeper.microvm_memory':
    case 'keeper.microvm_cpus':
    case 'keeper.network_mode':
    case 'keeper.remote_endpoint':
    case 'keeper.observation_run':
    case 'keeper.telemetry_feedback_window_hours':
    case 'keeper.tools.native':
      return true
    default: return false
  }
}

export interface KeeperFieldProblem {
  readonly field: ConfigFieldSpec
  readonly message: string
}

// The patch endpoint accepts incomplete profiles for staged setup. Check only
// the boot requirements affected by this edit, using the *new* environment.
export function keeperBootProblems(
  fields: readonly ConfigFieldSpec[],
  drafts: Readonly<Record<string, KeeperFieldDraft>>,
): KeeperFieldProblem[] {
  const profileField = fields.find((f) => f.full_key === 'keeper.sandbox_profile')
  const profile = profileField && keeperValue(profileField, drafts[profileField.full_key])
  const switching = profileField && changedKeeperField(profileField, drafts[profileField.full_key])
  const problems: KeeperFieldProblem[] = []
  for (const field of fields) {
    const draft = drafts[field.full_key]
    const edited = changedKeeperField(field, draft)
    if (!edited && !switching) continue
    const empty = !keeperValue(field, draft)?.trim()
    if (field.full_key === 'keeper.instructions' && edited && empty) {
      problems.push({ field, message: '개별 지시문을 비울 수 없습니다.' })
    }
    if (field.full_key === 'keeper.sandbox_image' && (profile === 'docker' || profile === 'microvm') && empty) {
      problems.push({ field, message: 'Docker와 microVM으로 시작하려면 샌드박스 이미지가 필요합니다.' })
    }
    if (field.full_key === 'keeper.remote_endpoint' && profile === 'remote_ssh' && empty) {
      problems.push({ field, message: '원격 SSH로 시작하려면 등록된 연결 이름이 필요합니다.' })
    }
  }
  return problems
}
