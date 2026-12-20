/** Display text only. The worker schema defines the actual variants, fields and values. */
type Json = Record<string, unknown>
const commands = new Map<string, readonly [string, string]>([
  ['operator-quiz/compose', ['질문 만들기', '작업 기록을 바탕으로 질문을 만듭니다. 답변은 승인 화면에서 받습니다.']],
  ['operator-quiz/dispute', ['채점 이의 제기', '이미 답한 문항을 지정하고 채점이 잘못된 이유를 남깁니다.']],
  ['operator-quiz/export', ['기록 내보내기', '퀴즈 기록을 요청합니다. 결과는 실행 내역에서 확인하세요.']],
  ['camera/direct', ['이 기기에서 제어', '미리보기를 요청하거나 연결을 끊습니다. 영상 표시는 이 기기의 허용이 필요합니다.']],
  ['camera/cabled', ['연결 이벤트로 제어', 'Patchbay에서 전달받은 이벤트를 직접 지정하는 고급 작업입니다.']],
  ['trpg-table/open', ['캠페인 시작', '이야기의 배경과 참가자, 사용할 규칙을 정합니다.']],
  ['trpg-table/declare', ['행동 선택', '참가자 한 명이 장면에서 할 행동과 그 의도를 정합니다.']],
  ['trpg-table/resolve', ['라운드 마감', '현재 라운드의 선택을 확정하고 결과를 계산합니다.']],
  ['trpg-table/sit', ['참가자 등록', '자리를 정하고 이름과 능력치를 등록합니다.']],
  ['trpg-table/then', ['종료 후 진행 설정', '캠페인이 끝나면 이어서 진행할지 정합니다.']],
  ['trpg-table/end', ['캠페인 종료', '현재 캠페인을 끝냅니다. 설정한 다음 단계가 시작될 수 있습니다.']],
  ['trpg-table/export', ['플레이 기록 가져오기', '선택한 캠페인의 진행 기록을 요청합니다.']],
  ['trpg-table/cabled', ['연결 이벤트로 라운드 마감', 'Patchbay에서 전달받은 이벤트로 라운드를 마감합니다.']],
  ['workshop/open', ['세부 조건으로 의뢰', '직접 경로와 알림을 지정합니다. 비용과 제출 범위는 실행 전에 다시 확인합니다.']],
  ['workshop/abandon', ['작업 중단', '진행 중인 작업을 중단하고 실패로 기록합니다.']],
  ['workshop/release', ['담당자 배정 해제', '해당 배정을 풀어 다른 담당자가 이어받을 수 있게 합니다.']],
  ['workshop/reopen', ['검수 다시 열기', '막힌 검수 기록을 지정해 다시 진행합니다.']],
  ['workshop/poll', ['실행 중인 작업 조회', '워커가 처리 중인 작업 목록을 요청합니다.']],
  ['collect', ['자료 수집', '이 수집기에 설정된 자료를 가져옵니다.']],
])

const fields = new Map<string, readonly [string, string?]>([
  ['questions', ['질문 수', '한 번에 만들 질문의 개수입니다.']],
  ['ask_id', ['답변한 요청 ID']], ['question_id', ['문항 ID']], ['note', ['채점을 다시 봐야 하는 이유']],
  ['action_id', ['할 일']], ['revision', ['현재 변경 순서', '최근 상태에 표시된 변경 순서를 입력하세요.']],
  ['refs', ['참조 목록']], ['source_event_id', ['원본 이벤트 ID']], ['patch_id', ['패치 ID']],
  ['subject_key', ['대상 키']], ['cable_id', ['연결 ID']],
  ['since', ['수집 시작일', '처음 가져올 날짜를 YYYY-MM-DD로 입력하세요. 이미 자료가 있다면 마지막 지점부터 이어집니다.']],
  ['slug', ['주소에 쓸 이름']], ['topic', ['설명할 주제']], ['notify', ['알림 설정']],
  ['discord_message_id', ['원래 Discord 메시지 ID']], ['reference_run', ['참고할 작업 ID']],
  ['reason', ['변경 이유']], ['run', ['작업 ID']], ['prompt_id', ['배정된 요청 ID']], ['seq', ['검수 기록 순번']],
  ['premise', ['이야기의 배경', '캠페인의 배경을 한 문단으로 적으세요.']],
  ['goal', ['목표', '참가자들이 무엇을 해내야 하는지 한 줄로 적으세요.']],
  ['design', ['시나리오 제안 ID', '제안 목록에서 고른 번호를 입력하세요. 예를 들어 4-2입니다.']],
  ['then', ['캠페인이 끝나면', '생략하면 이번 캠페인에서 멈춥니다.']],
  ['language', ['진행 언어', '한국어로 진행하려면 ko를 입력하세요.']],
  ['theme', ['화면 테마', '기본값은 클래식입니다.']], ['ruleset', ['규칙', '기본 규칙을 사용합니다.']],
  ['party', ['참가자 목록', '자리, 이름, 운영자 여부와 능력치를 담은 배열을 입력하세요.']],
  ['seat', ['자리 ID']], ['name', ['이름']], ['option', ['선택지 번호', '첫 번째 선택지는 1입니다.']],
  ['intent', ['행동 의도', '이 행동을 어떻게 할지 적으세요.']],
  ['round', ['라운드 번호', '이미 다음 라운드로 넘어갔다면 요청이 거절됩니다.']],
  ['abilities', ['능력치', '각 능력의 ID와 점수를 한 번씩 입력하세요.']], ['campaign', ['캠페인 번호']],
])

const choices = new Map([
  ['action_id/request_preview', '미리보기 요청'], ['action_id/disconnect', '연결 끊기'],
  ['theme/classic', '클래식'], ['theme/dungeon', '던전'], ['theme/sea', '바다'], ['theme/space', '우주'],
  ['ruleset/basic', '기본'], ['then/next', '다음 캠페인 시작'], ['then/design', '새 시나리오로 시작'], ['then/stop', '종료'],
])

function text(value: unknown) {
  return typeof value === 'string' ? value.trim() : ''
}

export function fixedCommand(properties: Json) {
  for (const key of ['kind', 'action_id']) {
    const prop = properties[key]
    if (!prop || typeof prop !== 'object') continue
    const spec = prop as Json
    const fixed = text(spec.const) || (Array.isArray(spec.enum) && spec.enum.length === 1 ? text(spec.enum[0]) : '')
    if (fixed) return { key, fixed }
  }
  return null
}

export function actionGuide(addon: string, variant: Json, index: number, workshop: boolean) {
  const props = variant.properties as Json
  const fixed = fixedCommand(props)
  const kind = fixed?.fixed
  const key = addon === 'camera' && props.action_id
    ? props.cable_id ? 'camera/cabled' : props.revision ? 'camera/direct' : ''
    : addon === 'trpg-table' && props.cable_id && kind === 'resolve' ? 'trpg-table/cabled'
      : workshop ? `workshop/${kind}`
        : kind === 'collect' && !text(variant.title) ? 'collect' : `${addon}/${kind}`
  const guide = commands.get(key)
  const title = guide?.[0] || text(variant.title) || kind || `작업 ${index + 1}`
  const hint = guide?.[1] || text(variant.description)
  return { title, hint, fixed, translated: !!guide }
}

export function fieldGuide(name: string, property: Json, translated: boolean) {
  const guide = translated ? fields.get(name) : undefined
  const label = guide?.[0] || text(property.title) || name
  const hint = guide ? guide[1] : text(property.description)
  const shape = property.type === 'array' ? 'JSON 배열' : property.type === 'object' ? 'JSON 객체'
    : property.type === 'integer' ? '정수' : property.type === 'number' ? '숫자' : ''
  const format = [shape, typeof property.minimum === 'number' && `${property.minimum} 이상`,
    typeof property.maximum === 'number' && `${property.maximum} 이하`,
    typeof property.maxLength === 'number' && `최대 ${property.maxLength}자`].filter(Boolean).join(' · ')
  return { label, hint, format }
}

export function choiceLabel(name: string, value: unknown, translated: boolean) {
  if (typeof value === 'boolean') return value ? '예' : '아니오'
  return (translated && choices.get(`${name}/${String(value)}`)) || String(value)
}
