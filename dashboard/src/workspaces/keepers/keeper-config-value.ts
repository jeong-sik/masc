import { KEEPER_NETWORK_FIELD as NETWORK_FIELD, serializeConfigValue, type ConfigFieldSpec } from '../../api/config-schema'
import { configChoiceWord, configFieldChoiceWord, sshInternetWord } from '../../lib/config-choice-words'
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
const MICROVM_FIELD = 'keeper.microvm_backend'
const ENDPOINT_FIELD = 'keeper.remote_endpoint'
export const POLICY_NETWORK = 'policy'

// Retain the operator's text when a list is switched off, including a typed
// empty list. Only the declaration below goes into a patch.
export interface KeeperFieldDraft {
  readonly text: string
  readonly remove: boolean
}

type KeeperDrafts = Readonly<Record<string, KeeperFieldDraft>>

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
  microvm: ['none', 'inherit', POLICY_NETWORK],
  remote_ssh: ['inherit'],
}

/** Resolve an omitted runtime for this choice without adding it to the patch. */
export function networkChoiceFits(
  field: ConfigFieldSpec, profile: string, backend: ConfigFieldSpec | null | undefined, selected: string, choice: string,
): boolean {
  if (choice === POLICY_NETWORK && profile === 'microvm') {
    const runtime = selected || backend?.default_value
    return typeof runtime === 'string' && field.policy_backends?.includes(runtime) === true
  }
  return NETWORK_OF[profile]?.includes(choice) ?? true
}

/** A field and what stands in it now, on the form or else in the file. */
function chosenIn(fields: readonly ConfigFieldSpec[], drafts: KeeperDrafts, key: string) {
  const field = fields.find(({ full_key }) => full_key === key)
  return { field, value: (field && keeperValue(field, drafts[key])) ?? '' }
}

export function choiceFits(
  field: ConfigFieldSpec, choice: string, fields: readonly ConfigFieldSpec[], drafts: KeeperDrafts,
): boolean {
  if (field.full_key !== NETWORK_FIELD) return true
  const backend = chosenIn(fields, drafts, MICROVM_FIELD)
  return networkChoiceFits(field, chosenIn(fields, drafts, PROFILE_FIELD).value, backend.field, backend.value, choice)
}

/** What a choice is called beside what else is chosen. */
export function keeperChoiceWord(
  field: ConfigFieldSpec, choice: string, fields: readonly ConfigFieldSpec[], drafts: KeeperDrafts,
): string {
  if (field.full_key !== NETWORK_FIELD || choice !== 'inherit'
    || chosenIn(fields, drafts, PROFILE_FIELD).value !== 'remote_ssh') return configFieldChoiceWord(field, choice)
  const endpoint = chosenIn(fields, drafts, ENDPOINT_FIELD)
  // A free-text field also covers a runtime file the server could not
  // read. Only a name in its current endpoint list can identify a machine.
  const kind = endpoint.field?.kind
  if (kind?.type !== 'enum' || !endpoint.value || !kind.values.includes(endpoint.value)) {
    return sshInternetWord('unknown')
  }
  return sshInternetWord(endpoint.field?.workspace_pools?.includes(endpoint.value) ? 'pool' : 'machine')
}

/** Whether the Keeper connects only where the operator's list says: as its file has it, or as chosen on the form. */
export function heldToAList(fields: readonly ConfigFieldSpec[], drafts: KeeperDrafts): boolean {
  const network = fields.find(({ full_key }) => full_key === NETWORK_FIELD)
  return network !== undefined && keeperValue(network, drafts[NETWORK_FIELD]) === POLICY_NETWORK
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
  drafts: KeeperDrafts,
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
      if (profile === 'microvm' && !microvm && chosen === POLICY_NETWORK) {
        problems.push({ field, message: '허용 목록을 쓰려면 프록시를 지원하는 microVM 런타임을 선택하세요.' })
        continue
      }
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
