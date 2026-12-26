import { serializeConfigValue, type ConfigFieldSpec } from '../../api/config-schema'
import { configChoiceWord } from '../../lib/config-choice-words'

/** The model order a Keeper goes by, as the schema of a Keeper names it. */
export const KEEPER_ORDER_FIELD = 'runtime.assignments.runtime'

const PROFILE_FIELD = 'keeper.sandbox_profile'
const NETWORK_FIELD = 'keeper.network_mode'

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
    && (field.full_key === PROFILE_FIELD
      || field.full_key === NETWORK_FIELD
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

/** The network each environment can give, as `network_mode_rejection` in `keeper_sandbox_profile_laws.ml` has it. */
const NETWORK_OF: Readonly<Record<string, readonly string[]>> = {
  docker: ['none', 'inherit'],
  microvm: ['none', 'inherit', 'policy'],
  remote_ssh: ['inherit'],
}

/** Whether a choice can go with the environment chosen on the same form. Everything can while none is chosen. */
export function choiceFits(
  field: ConfigFieldSpec, choice: string, fields: readonly ConfigFieldSpec[], drafts: Readonly<Record<string, KeeperFieldDraft>>,
): boolean {
  if (field.full_key !== NETWORK_FIELD) return true
  const profile = fields.find(({ full_key }) => full_key === PROFILE_FIELD)
  return NETWORK_OF[(profile && keeperValue(profile, drafts[PROFILE_FIELD])) ?? '']?.includes(choice) ?? true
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
  const profileField = fields.find((f) => f.full_key === PROFILE_FIELD)
  const profile = profileField && keeperValue(profileField, drafts[profileField.full_key])
  const switching = profileField && changedKeeperField(profileField, drafts[profileField.full_key])
  const problems: KeeperFieldProblem[] = []
  for (const field of fields) {
    const draft = drafts[field.full_key]
    const edited = changedKeeperField(field, draft)
    if (!edited && !switching) continue
    const chosen = keeperValue(field, draft)
    const empty = !chosen?.trim()
    if (field.full_key === 'keeper.instructions' && edited && empty) {
      problems.push({ field, message: '개별 지시문을 비울 수 없습니다.' })
    }
    if (field.full_key === 'keeper.sandbox_image' && (profile === 'docker' || profile === 'microvm') && empty) {
      problems.push({ field, message: 'Docker와 microVM으로 시작하려면 샌드박스 이미지가 필요합니다.' })
    }
    if (profile && chosen !== null && !choiceFits(field, chosen, fields, drafts)) {
      problems.push({ field, message: `실행 환경이 「${configChoiceWord(PROFILE_FIELD, profile)}」이면 「${configChoiceWord(field.full_key, chosen)}」으로 시작할 수 없습니다.` })
    }
    if (field.full_key === 'keeper.remote_endpoint' && profile === 'remote_ssh') {
      const missing = field.kind.type === 'enum' && chosen !== null && !field.kind.values.includes(chosen)
      if (empty || missing) problems.push({ field, message: '원격 SSH로 시작하려면 등록된 연결 이름이 필요합니다.' })
    }
  }
  return problems
}
