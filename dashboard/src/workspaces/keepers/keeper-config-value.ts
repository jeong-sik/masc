import { serializeConfigValue, type ConfigFieldSpec } from '../../api/config-schema'
import { configChoiceWord } from '../../lib/config-choice-words'
import { resolveCopy } from '../../lib/copy'

/** The model order a Keeper goes by, as the schema of a Keeper names it. */
export const KEEPER_ORDER_FIELD = 'runtime.assignments.runtime'

export const DOCKER_LIMITS = {
  memory: 'keeper.docker_memory',
  pids: 'keeper.docker_pids_limit',
  nofile: 'keeper.docker_nofile_limit',
  tmpfs: 'keeper.docker_tmpfs_size',
} as const
const dockerLimitKeys: ReadonlySet<string> = new Set(Object.values(DOCKER_LIMITS))

export function isDockerLimit(field: ConfigFieldSpec): boolean {
  return dockerLimitKeys.has(field.full_key)
}

const PROFILE_FIELD = 'keeper.sandbox_profile'
const NETWORK_FIELD = 'keeper.network_mode'
const MICROVM_FIELD = 'keeper.microvm_backend'
/** The network that is held to the operator's list, and the one microVM that can hold it, as `network_modes` in
 *  `sandbox_readiness.ml` has it. The server picks that one where none is chosen, or asks for a choice. */
const HELD_TO_A_LIST = 'policy'
const HOLDS_TO_A_LIST = 'apple_container'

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
  if (isDockerLimit(field)) return true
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
  const chosen = (key: string) => {
    const other = fields.find(({ full_key }) => full_key === key)
    return (other && keeperValue(other, drafts[key])) ?? ''
  }
  const profile = chosen(PROFILE_FIELD)
  const microvm = chosen(MICROVM_FIELD)
  if (choice === HELD_TO_A_LIST && profile === 'microvm' && microvm !== '' && microvm !== HOLDS_TO_A_LIST) return false
  return NETWORK_OF[profile]?.includes(choice) ?? true
}

/** Whether the Keeper connects only where the operator's list says: as its file has it, or as chosen on the form. */
export function heldToAList(fields: readonly ConfigFieldSpec[], drafts: Readonly<Record<string, KeeperFieldDraft>>): boolean {
  const network = fields.find(({ full_key }) => full_key === NETWORK_FIELD)
  return network !== undefined && keeperValue(network, drafts[NETWORK_FIELD]) === HELD_TO_A_LIST
}

export interface KeeperFieldProblem {
  readonly field: ConfigFieldSpec
  readonly message: string
}

// Check the value that the patch would send. A removal has no number to check.
export function keeperNumberProblem(kind: ConfigFieldSpec['kind'], value: number): string | null {
  if (kind.type !== 'integer' && kind.type !== 'float') return null
  const { min, max, min_exclusive, max_exclusive } = kind.range
  if (min !== null && (min_exclusive ? value <= min : value < min)) {
    return min_exclusive
      ? resolveCopy({ ko: `${min}보다 큰 값을 입력하세요.`, en: `Enter a value greater than ${min}.` })
      : resolveCopy({ ko: `${min} 이상으로 입력하세요.`, en: `Enter at least ${min}.` })
  }
  if (max !== null && (max_exclusive ? value >= max : value > max)) {
    return max_exclusive
      ? resolveCopy({ ko: `${max}보다 작은 값을 입력하세요.`, en: `Enter a value below ${max}.` })
      : resolveCopy({ ko: `${max} 이하로 입력하세요.`, en: `Enter at most ${max}.` })
  }
  return null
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
  const microvmField = fields.find((f) => f.full_key === MICROVM_FIELD)
  const microvm = microvmField && keeperValue(microvmField, drafts[MICROVM_FIELD])
  const switchingMicrovm = microvmField && changedKeeperField(microvmField, drafts[MICROVM_FIELD])
  const problems: KeeperFieldProblem[] = []
  for (const field of fields) {
    const draft = drafts[field.full_key]
    const edited = changedKeeperField(field, draft)
    if (!edited && !switching && !(switchingMicrovm && field.full_key === NETWORK_FIELD)) continue
    const chosen = keeperValue(field, draft)
    const empty = !chosen?.trim()
    if (field.full_key === 'keeper.instructions' && edited && empty) {
      problems.push({ field, message: '개별 지시문을 비울 수 없습니다.' })
    }
    if (field.full_key === 'keeper.sandbox_image' && (profile === 'docker' || profile === 'microvm') && empty) {
      problems.push({ field, message: 'Docker와 microVM으로 시작하려면 샌드박스 이미지가 필요합니다.' })
    }
    if (profile && chosen !== null && !choiceFits(field, chosen, fields, drafts)) {
      const environment = profile === 'microvm' && microvm
        ? `microVM 백엔드가 「${configChoiceWord(MICROVM_FIELD, microvm)}」`
        : `실행 환경이 「${configChoiceWord(PROFILE_FIELD, profile)}」`
      problems.push({ field, message: `${environment}이면 「${configChoiceWord(field.full_key, chosen)}」으로 시작할 수 없습니다.` })
    }
    if (field.full_key === 'keeper.remote_endpoint' && profile === 'remote_ssh') {
      const missing = field.kind.type === 'enum' && chosen !== null && !field.kind.values.includes(chosen)
      if (empty || missing) problems.push({ field, message: '원격 SSH로 시작하려면 등록된 연결 이름이 필요합니다.' })
    }
  }
  return problems
}
