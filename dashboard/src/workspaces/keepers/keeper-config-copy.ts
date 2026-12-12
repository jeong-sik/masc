import type { ConfigCategorySpec, ConfigFieldSpec } from '../../api/config-schema'
import { currentUiLang, resolveCopy } from '../../lib/copy'

// The server groups Keeper fields under the same headings as workspace
// settings. Name the narrower choices here without changing those groups.
export function keeperCategoryTitle(category: ConfigCategorySpec): string {
  switch (category.id) {
    case 'runtime_providers': return resolveCopy({ ko: '런타임 · 레인', en: 'Runtime & lanes' })
    case 'keepers_autonomy': return resolveCopy({ ko: '기본 동작', en: 'Behavior' })
    case 'sandbox_infra': return resolveCopy({ ko: '샌드박스 · 도구', en: 'Sandbox & tools' })
    case 'economy_connectors': return resolveCopy({ ko: '음성 승인', en: 'Voice approval' })
    case 'observability_ops': return resolveCopy({ ko: '추론 통계', en: 'Inference stats' })
    default: return category.title
  }
}

interface FieldCopy {
  readonly label: string
  readonly description: string
}

const keeperFields = new Map<string, FieldCopy>([
  ['runtime.assignments.runtime', {
    label: '런타임 또는 페일오버 레인',
    description: '이 Keeper가 사용할 런타임 하나를 고르거나, 실패 시 다른 후보를 시도하는 레인을 고르세요. 선택은 runtime.toml에 저장돼요.',
  }],
  ['keeper.max_context_override', {
    label: '컨텍스트 크기 (토큰)',
    description: '이 Keeper에 따로 지정할 컨텍스트 크기예요. 비워 두면 런타임 설정을 따라요.',
  }],
  ['keeper.name', { label: 'Keeper 이름', description: '설정 파일과 연결된 식별자예요.' }],
  ['keeper.group', { label: '그룹', description: '이미 만든 그룹의 ID를 입력하세요. 비우면 그룹에서 나와요.' }],
  ['keeper.activation_mode', {
    label: '활성화 방식',
    description: '수동으로 시작할지, 호출에 응답할지, 스스로도 작업할지 정해요.',
  }],
  ['keeper.instructions', { label: '개별 지시문', description: '공통 프롬프트에 더할 이 Keeper만의 지시문이에요.' }],
  ['keeper.mention_targets', { label: '멘션 이름', description: '보드에서 이 Keeper를 부르는 이름을 쉼표로 구분해 입력하세요.' }],
  ['keeper.board_interests', {
    label: '보드 관심 주제',
    description: '직접 멘션되지 않은 글도 살펴볼 주제를 쉼표로 구분해 입력하세요. 비우면 관심 주제로 글을 찾지 않아요.',
  }],
  ['keeper.skills.names', { label: '스킬', description: '사용할 스킬 패키지 이름을 쉼표로 구분해 입력하세요.' }],
  ['keeper.sandbox_profile', { label: '실행 환경', description: '명령을 실행할 Docker, microVM 또는 원격 SSH 환경을 골라요.' }],
  ['keeper.network_mode', { label: '네트워크 접근', description: '외부 통신을 차단하거나 호스트 설정 또는 허용 정책을 따라요. 원격 SSH에는 inherit을 사용하세요.' }],
  ['keeper.sandbox_image', { label: '샌드박스 이미지', description: 'Docker와 microVM을 시작하려면 등록한 이미지 이름이 필요해요.' }],
  ['keeper.microvm_backend', {
    label: 'microVM 백엔드',
    description: 'microvm에서만 지정하세요. macOS 서버에서는 비워 두면 apple_container를 사용해요. 다른 서버에서는 백엔드를 지정해야 시작할 수 있어요.',
  }],
  ['keeper.remote_endpoint', { label: '원격 SSH 연결', description: 'remote_ssh에서 사용할 연결 이름이에요. runtime.toml에 등록된 이름을 입력하세요.' }],
  ['keeper.tools.native', { label: 'CLI 내장 도구', description: '공식 CLI의 내장 도구를 끄거나 읽기 전용 또는 전체 사용으로 설정해요.' }],
  ['keeper.tools.masc_enabled', { label: 'MASC 도구 사용', description: '이 Keeper가 워크스페이스의 MASC 도구를 사용할 수 있게 해요.' }],
  ['keeper.tools.deny', { label: '차단할 도구', description: '모델에 제공하지 않을 도구 이름을 쉼표로 구분해 입력하세요.' }],
  ['keeper.tools.attached_allow', { label: '허용할 연동 도구', description: '연결한 서비스에서 허용할 도구 이름을 쉼표로 구분해 입력하세요.' }],
  ['keeper.voice_always_allow', {
    label: '음성 출력 승인 생략',
    description: '켜면 이 Keeper가 승인 없이 음성을 재생할 수 있어요. 꺼도 공통 승인 정책에서 허용한 발화는 바로 재생돼요. 마이크 권한은 바뀌지 않아요.',
  }],
  ['keeper.telemetry_feedback_enabled', {
    label: '추론 통계를 다음 턴에 포함',
    description: '워크스페이스의 최근 모델 호출에서 오류율, 응답 지연, 토큰 사용량을 요약해 이 Keeper의 컨텍스트에 넣어요. 기본 집계 기간은 24시간이에요.',
  }],
])

export function keeperFieldCopy(field: ConfigFieldSpec): FieldCopy {
  const copy = currentUiLang() === 'ko' ? keeperFields.get(field.full_key) : undefined
  return {
    label: field.label ?? copy?.label ?? field.full_key,
    description: copy?.description ?? keeperFieldDescription(field),
  }
}

function keeperFieldDescription(field: ConfigFieldSpec): string {
  switch (field.full_key) {
    case 'keeper.microvm_backend':
      return 'For microVM only. macOS servers default to apple_container. Other servers require a backend to start.'
    case 'keeper.voice_always_allow':
      return 'Skip approval for speech output. Shared approvals still apply when off. Microphone permissions stay unchanged.'
    case 'keeper.telemetry_feedback_enabled':
      return 'Include recent workspace inference error rates, latency and token usage in the next turn. The default window is 24 hours.'
    case 'keeper.board_interests':
      return 'Topics for discovering Board posts without a direct mention. Leave empty to turn off topic discovery.'
    default: return field.description
  }
}
