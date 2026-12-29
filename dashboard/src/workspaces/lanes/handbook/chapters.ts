/** The chapter order is shared by the table of contents, search and previous/next navigation. */
import start from '../../../../docs/patchbay/start.md?raw'
import rack from '../../../../docs/patchbay/rack.md?raw'
import delivery from '../../../../docs/patchbay/delivery.md?raw'
import studio from '../../../../docs/patchbay/studio.md?raw'
import tools from '../../../../docs/patchbay/tools.md?raw'
import channel from '../../../../docs/patchbay/channel.md?raw'
import approval from '../../../../docs/patchbay/approval.md?raw'
import judges from '../../../../docs/patchbay/judges.md?raw'
import overlap from '../../../../docs/patchbay/overlap.md?raw'
import save from '../../../../docs/patchbay/save.md?raw'
import trace from '../../../../docs/patchbay/trace.md?raw'
import assistant from '../../../../docs/patchbay/assistant.md?raw'
import events from '../../../../docs/patchbay/events.md?raw'
import fusion from '../../../../docs/patchbay/fusion.md?raw'
import toml from '../../../../docs/patchbay/toml.md?raw'
import recipes from '../../../../docs/patchbay/recipes.md?raw'
import trouble from '../../../../docs/patchbay/trouble.md?raw'
import resources from '../../../../docs/patchbay/resources.md?raw'

export const chapters = [
  {
    id: 'start', title: '첫 두 선 잇기', body: start,
    lead: '새 작업은 구현팀, 제출된 결과는 다른 리뷰어 한 명에게 보냅니다.',
    route: ['작업 생성', '구현 한 명이 작업을 제출', '리뷰 한 명'],
  },
  {
    id: 'rack', title: '랙에 한 가닥 잇기', body: rack,
    lead: '작업 제출을 누른 뒤 디자인 검수팀을 선택하고 제출 신호 보내기를 누르세요.',
    route: ['작업 제출', '통과 조건', '검수팀'],
  },
  {
    id: 'delivery', title: '전달 조건과 인원', body: delivery,
    lead: '바쁜 사람에게도 일을 남길지, 전송을 멈출지 결정합니다.',
    route: ['그룹에 제출', '후보와 인원 확인', '각자 대기열'],
  },
  {
    id: 'studio', title: '승인·반려 분기', body: studio,
    lead: '배포 요청이 막힌 곳을 IT 개발·배포 템플릿에서 찾습니다.',
    route: ['구현자의 결과', '승인 분기와 유휴 조건', '배포 요청'],
  },
  {
    id: 'tools', title: '도구 성공과 실패', body: tools,
    lead: '실패는 바로 알리고 성공 기록은 다음 자율 턴에 동봉합니다.',
    route: ['도구 실행 후', '실패 또는 성공', '구조팀 또는 기록팀'],
  },
  {
    id: 'channel', title: '손님 요청과 답장', body: channel,
    lead: '글이 들어온 선과 마지막 답장이 나갈 선을 한 Keeper에서 맞춥니다.',
    route: ['채널 메시지', '같은 Keeper의 턴', '채널로 답장'],
  },
  {
    id: 'approval', title: '공용 승인과 규칙', body: approval,
    lead: '다른 대화에 게시만 해제한 뒤 예시 저장 전후에 같은 신호를 시험하세요.',
    route: ['도구 호출', '요청자와 출처', '사람 또는 공용 Judge'],
  },
  {
    id: 'judges', title: '작업별 심판 배선', body: judges,
    lead: '코드 실행만 떼어 낸 뒤 두 게시 작업은 기존 심판에 남는지 눌러 봅니다.',
    route: ['한 Keeper', '작업 범위 선택', '패치 전용 심판'],
  },
  {
    id: 'overlap', title: '작업 겹침 풀기', body: overlap,
    lead: '항상 차단해도 두 선의 작업이 겹칠 수 있습니다. 범위를 나눈 뒤 조건도 살핍니다.',
    route: ['두 선의 범위', '한쪽에서 작업 해제', '한 선에만 남김'],
  },
  {
    id: 'save', title: '저장·적용·복원', body: save,
    lead: '초안과 저장본, 그룹 배정이 각각 언제 바뀌는지 확인합니다.',
    route: ['초안', '변경 검토와 저장', '다음 사건에 적용'],
  },
  {
    id: 'trace', title: '승인 뒤 신호 추적', body: trace,
    lead: '예시 기록을 고르고 승인 Gate와 결과를 눌러 당시 판정 이유를 확인하세요.',
    route: ['사건 한 건', '승인과 후속 턴', '호출별 결과'],
  },
  {
    id: 'assistant', title: 'AI로 연결 제안받기', body: assistant,
    lead: '두 가지 요구를 한 줄씩 적고 요청하지 않은 시작 알림을 시험합니다.',
    route: ['계획 대조', '선택 검사와 사건 시험', '초안에 반영'],
  },
  {
    id: 'events', title: '예약·보드·웹훅·검사', body: events,
    lead: '사건이 나오지 않은 경우와 전송 후 대기 중인 경우를 구분합니다.',
    route: ['발신 기록', '출력과 필터', '통과 기록'],
  },
  {
    id: 'fusion', title: 'Fusion 패널 심의', body: fusion,
    lead: '세 자리가 낸 답과 최종 심판을 잇고 답이 모자란 경우도 처리합니다.',
    route: ['새 질문', '패널 → 최종 심판', '확정 또는 저하'],
  },
  {
    id: 'toml', title: '배선 파일 일곱 가지', body: toml,
    lead: '꺼진 예제 파일을 펼쳐 내보냄과 받음, 필터와 전달 시점을 대조합니다.',
    route: ['from', 'when · gate', 'to · wake'],
  },
  {
    id: 'recipes', title: '업무별 배선 예시', body: recipes,
    lead: '업무 조합 01과 55에서 수신 경로를 시험하고 목표, 디자인, 출판 사례를 배선으로 옮겨 봅니다.',
    route: ['업무 사건', '조건과 대상', '기대하는 변화'],
  },
  {
    id: 'trouble', title: '증상별 문제 해결', body: trouble,
    lead: '마지막으로 확인한 기록 다음 단계부터 원인을 좁힙니다.',
    route: ['발생했나', '누가 받았나', '무엇을 실행했나'],
  },
  {
    id: 'resources', title: '실습 다시 찾기', body: resources,
    lead: '바꿀 수 있는 예시와 실제 편집을 구별하고 필요한 연습으로 바로 갑니다.',
    route: ['예상', '조건 하나 변경', '결과 비교'],
  },
] as const

export type Chapter = typeof chapters[number]
export type Topic = Chapter['id']
