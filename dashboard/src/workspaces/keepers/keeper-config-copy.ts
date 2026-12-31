import type { ConfigCategorySpec, ConfigFieldSpec } from '../../api/config-schema'
import { currentUiLang, resolveCopy } from '../../lib/copy'
import { ROUTE } from '../../routes/paths'
import type { SettingsPageId } from '../settings/settings-catalog'
import { DOCKER_LIMITS, KEEPER_ORDER_FIELD } from './keeper-config-value'

/** From when a Keeper reads a prompt text that was just saved. A Claude Code session keeps the text it started with
 *  until the client compacts it (`is_carried_on_resume` in keeper_official_client_host.mli). */
const LATER_IN_CLAUDE_CODE = 'Claude Code로 하던 대화는 줄이거나 새로 시작한 뒤부터 씁니다.'
export const PROMPT_USED_FROM = `저장하면 다음 턴부터 씁니다. ${LATER_IN_CLAUDE_CODE}`

// What a person opens a Keeper's settings for, first. The model order has a
// card of its own, where a press is saved at once, and the server also sends
// workspace categories that hold nothing for a Keeper.
const CATEGORY_ORDER = ['keepers_autonomy', 'sandbox_infra', 'runtime_providers']
/** Two small categories of the server are drawn at the end of the group they belong to: the approval of a Keeper's
 *  voice with its tools, and the statistics and the meter a turn carries with its context. */
const JOINED: Readonly<Record<string, string>> = { economy_connectors: 'sandbox_infra', observability_ops: 'runtime_providers' }
/** The card between the model order and the schedules, which stand on the same screen. */
export const SETTINGS_CARD_TITLE = { ko: '지시문 · 동작', en: 'Instructions & Behavior' }
export const INSTRUCTIONS_FIELD = 'keeper.instructions'
/** The tools a client such as Claude Code comes with, and the choice that lets it run commands and change files. */
export const NATIVE_TOOLS_FIELD = 'keeper.tools.native'
export const NATIVE_WITHOUT_LIMITS = 'full'

const placeOf = (category: ConfigCategorySpec): number => {
  const place = CATEGORY_ORDER.indexOf(category.id)
  return place < 0 ? CATEGORY_ORDER.length : place
}

/** The groups the Keeper settings draw, in the order it draws them, with the instructions at the top. */
export function keeperSettingsCategories(categories: readonly ConfigCategorySpec[]): readonly ConfigCategorySpec[] {
  const groups = new Map<string, ConfigCategorySpec>()
  for (const category of categories) {
    const id = JOINED[category.id] ?? category.id
    const group = groups.get(id)
    // The fields a category had of its own go ahead of the ones that join it.
    const fields = id === category.id ? [...category.fields, ...(group?.fields ?? [])] : [...(group?.fields ?? []), ...category.fields]
    groups.set(id, { ...(id === category.id ? category : group ?? category), id, fields })
  }
  return [...groups.values()]
    .map((category) => {
      const fields = category.fields.filter((field) => field.full_key !== KEEPER_ORDER_FIELD)
      const instructions = fields.filter((field) => field.full_key === INSTRUCTIONS_FIELD)
      return { ...category, fields: [...instructions, ...fields.filter((field) => field.full_key !== INSTRUCTIONS_FIELD)] }
    })
    .filter((category) => category.fields.length > 0)
    .sort((a, b) => placeOf(a) - placeOf(b))
}

// The server groups Keeper fields under the same headings as workspace
// settings. Name the narrower choices here without changing those groups.
export function keeperCategoryTitle(category: ConfigCategorySpec): string {
  switch (category.id) {
    case 'runtime_providers': return resolveCopy({ ko: '컨텍스트', en: 'Context' })
    case 'keepers_autonomy': return resolveCopy({ ko: '기본', en: 'Basics' })
    case 'sandbox_infra': return resolveCopy({ ko: '샌드박스 · 도구', en: 'Sandbox & tools' })
    default: return category.title
  }
}

interface FieldCopy {
  readonly label: string
  readonly description: string
}

const keeperFields = new Map<string, FieldCopy>([
  ['keeper.max_context_override', {
    label: '컨텍스트 크기 (토큰)',
    description: '비우면 모델 설정을 따릅니다.',
  }],
  ['keeper.name', { label: 'Keeper 이름', description: '설정 파일의 식별자입니다.' }],
  ['keeper.group', { label: '그룹', description: '그룹에 속하면 개별 지시문 뒤에 그룹 지시문이 붙습니다.' }],
  ['keeper.activation_mode', {
    label: '언제 일하나',
    description: '「직접 켤 때만」을 고르면 서버를 다시 켤 때 함께 켜지지 않습니다. 모든 Keeper의 「스스로 일하기」가 꺼져 있으면 무엇을 골라도 스스로 깨어나지 않습니다.',
  }],
  ['keeper.instructions', { label: '개별 지시문', description: `공유 프롬프트 뒤에 붙습니다. ${LATER_IN_CLAUDE_CODE}` }],
  ['keeper.mention_targets', { label: '멘션 이름', description: 'Board에서 부를 이름을 쉼표로 구분하세요.' }],
  ['keeper.board_interests', {
    label: 'Board 관심 주제',
    description: '멘션 없이도 읽을 주제를 쉼표로 구분하세요. 비우면 주제 검색을 끕니다.',
  }],
  ['keeper.skills.names', {
    label: '스킬',
    description: '「목록으로 제한」을 끄면 모든 스킬이 Keeper에게 보입니다. 켜면 쉼표로 적은 스킬만 보이고, 비워 두면 스킬을 하나도 열 수 없습니다. 하나라도 보이면 목록에 없는 스킬도 정확한 이름으로 열 수 있습니다.',
  }],
  ['keeper.sandbox_profile', { label: '실행 환경', description: 'Docker, microVM 또는 원격 SSH에서 명령을 실행합니다.' }],
  ['keeper.network_mode', {
    label: '인터넷 접근',
    description: '샌드박스에서 실행하는 명령이 인터넷에 나갈 수 있는지 정합니다. 「제한 없음」은 실행 환경의 인터넷을 그대로 쓰고, 「허용한 주소만」은 아래 「접속을 허용한 주소」에 적은 곳만 엽니다. 고르지 않으면 Docker와 microVM은 막습니다. 원격 SSH는 연결한 기기의 인터넷을 그대로 쓰고, 관리형 Firecracker 작업 공간에는 인터넷이 없습니다. 고른 실행 환경에서 되는 것만 나옵니다.',
  }],
  ['keeper.sandbox_image', { label: '샌드박스 이미지', description: 'Docker와 microVM은 등록된 이미지 이름이 필요합니다.' }],
  [DOCKER_LIMITS.memory, {
    label: 'Docker 메모리 한도',
    description: '512m, 2g처럼 단위를 붙여 6m 이상으로 정하세요.',
  }],
  [DOCKER_LIMITS.pids, {
    label: 'Docker PID 한도',
    description: '컨테이너의 프로세스와 스레드 수를 합친 한도입니다.',
  }],
  [DOCKER_LIMITS.nofile, {
    label: 'Docker 프로세스당 열린 파일 수',
    description: '한 프로세스가 동시에 열 수 있는 파일 수입니다.',
  }],
  [DOCKER_LIMITS.tmpfs, {
    label: 'Docker 임시 공간 크기',
    description: '/tmp에 쓸 수 있는 크기를 64m, 1g처럼 적으세요.',
  }],
  ['keeper.microvm_backend', {
    label: 'microVM 백엔드',
    description: 'macOS의 기본값은 Apple 컨테이너입니다. 다른 서버에서는 직접 고르세요. Firecracker는 Linux KVM에서 실행합니다. 「허용한 주소만」은 프록시를 쓰고 「제한 없음」은 전용 TAP이 필요합니다.',
  }],
  ['keeper.microvm_memory', { label: 'microVM 메모리', description: 'microVM 전용입니다. 2g, 512m처럼 적으세요. 비우면 모든 Keeper의 크기를 씁니다.' }],
  ['keeper.microvm_cpus', { label: 'microVM CPU 수', description: 'microVM 전용입니다. 비우면 모든 Keeper의 수를 씁니다.' }],
  ['keeper.observation_run', {
    label: '샌드박스',
    description: '승인 판정 전에 실행할 샌드박스를 선택하세요. Docker에서는 쓸 수 없습니다.',
  }],
  ['keeper.always_allow', {
    label: '도구 승인 생략',
    description: '켜면 이 Keeper가 명령 실행, 파일 고치기, 외부 서비스에 쓰기를 승인 없이 합니다. 다른 도구를 쓰기 전에 묻는 것은 아래 「대화 중 승인」이 정합니다.',
  }],
  ['keeper.remote_endpoint', { label: '원격 SSH 연결', description: '명령을 실행할 때 쓰는 연결입니다. 등록한 SSH 서버에서 고릅니다.' }],
  ['keeper.tools.native', { label: 'CLI 내장 도구', description: 'Claude Code나 Codex가 처음부터 가진 도구입니다.' }],
  ['keeper.tools.masc_enabled', { label: 'MASC 도구 사용', description: '작업 공간 도구에 대한 접근을 허용합니다.' }],
  ['keeper.tools.deny', { label: '차단할 도구', description: '모델에서 숨길 도구 이름을 쉼표로 구분하세요.' }],
  ['keeper.tools.attached_allow', {
    label: '허용할 연동 도구',
    description: '「목록으로 제한」을 끄면 연결된 서비스의 도구를 모두 쓸 수 있습니다. 켜면 쉼표로 적은 도구만 쓰고, 비워 두면 하나도 쓰지 못합니다.',
  }],
  ['keeper.tools.mac_apps', {
    label: '맥 앱 쓰기',
    description: '켜면 이 Keeper가 masc가 도는 맥의 앱을 보고, 누르고, 글을 씁니다. 열려 있는 앱이면 무엇이든 쓸 수 있습니다. 누르고 쓰는 일은 부를 때마다 승인을 거칩니다.',
  }],
  ['keeper.voice_always_allow', {
    label: '음성 출력 승인 생략',
    description: '켜면 승인 없이 재생합니다. 꺼도 「도구 승인 생략」이나 음성 설정 파일의 gate.always_allow가 켜져 있으면 승인 없이 재생합니다. 마이크 권한은 그대로입니다.',
  }],
  ['keeper.telemetry_feedback_enabled', {
    label: '추론 통계를 다음 턴에 포함',
    description: '작업 공간의 모델 오류율, 응답 지연, 토큰 사용량을 요약합니다. 기본 집계 기간은 24시간입니다.',
  }],
  ['keeper.telemetry_feedback_window_hours', { label: '추론 통계 집계 기간 (시간)', description: '추론 통계에 넣을 최근 시간입니다.' }],
  ['keeper.meter', { label: '사용량 표시줄', description: 'Keeper가 한 턴의 요청마다 자기 회차, 토큰, 비용을 봅니다.' }],
])

/** Where the setting for every Keeper stands that one field here goes with: what it is added to, what it takes when it
 *  is empty, what can hold it back, or what registers its choices. */
export const SETTING_FOR_ALL: Readonly<Record<string, { readonly page: SettingsPageId; readonly section?: string }>> = {
  'keeper.activation_mode': { page: 'keepers', section: 'start' },
  'keeper.instructions': { page: 'prompts' },
  'keeper.board_interests': { page: 'system_one' },
  'keeper.skills.names': { page: 'memory', section: 'skills' },
  'keeper.microvm_memory': { page: 'sandbox', section: 'microvm' },
  'keeper.microvm_cpus': { page: 'sandbox', section: 'microvm' },
  'keeper.remote_endpoint': { page: 'sandbox', section: 'ssh' },
}

/** The same for a choice that stands on a screen outside the settings: how approvals are given is chosen beside them. */
export const SCREEN_FOR_ALL: Readonly<Record<string, string>> = {
  'keeper.always_allow': ROUTE.workInbox,
  'keeper.voice_always_allow': ROUTE.workInbox,
}

type NamedField = Pick<ConfigFieldSpec, 'full_key' | 'label' | 'description'>

export function keeperFieldCopy(field: NamedField): FieldCopy {
  const copy = currentUiLang() === 'ko' ? keeperFields.get(field.full_key) : undefined
  return {
    label: field.label ?? copy?.label ?? field.full_key,
    description: copy?.description ?? keeperFieldDescription(field),
  }
}

function keeperFieldDescription(field: NamedField): string {
  switch (field.full_key) {
    case 'keeper.microvm_backend':
      return 'macOS defaults to Apple Container. Choose a backend on other servers. Firecracker requires Linux KVM. It uses a proxy for “Allowed hosts only” and needs a dedicated TAP for “No limit”.'
    case 'keeper.voice_always_allow':
      return 'Skip approval for speech output. Shared approvals still apply when off. Microphone permissions stay unchanged.'
    case 'keeper.telemetry_feedback_enabled':
      return 'Include recent workspace inference error rates, latency and token usage in the next turn. The default window is 24 hours.'
    case 'keeper.board_interests':
      return 'Topics for discovering Board posts without a direct mention. Leave empty to turn off topic discovery.'
    default: return field.description
  }
}
