import { PICTURE_THEMES, THEMES } from '../../src/lib/appearance-names'

// File stems from checkApprovalRoute and checkRackNames, shared by the
// writer and the controls. Each pair is from the same browser run.
export const scenes: readonly { name: string; shots: readonly { id: string; label: string }[] }[] = [
  { name: '그림 테마', shots: PICTURE_THEMES.map(id => ({ id: 'rack-' + id, label: THEMES[id].name.ko })) },
  { name: '랙 배치', shots: [
    { id: 'rack-shelves', label: '상하 배선' },
    { id: 'rack-connected', label: '좌우 배선' },
    { id: 'rack-office', label: '다섯 갈래 배선' },
  ] },
  { name: '모듈 편집', shots: [
    { id: 'rack-all-modules', label: '전체 모듈' },
    { id: 'rack-large-text', label: '좌우 배선 135%' },
    { id: 'rack-goals', label: '목표 검색' },
    { id: 'rack-receivers', label: '받는 잭 검색' },
  ] },
  { name: '신호 추적', shots: [
    { id: 'run-order', label: '실행 순서' },
    { id: 'run-trace', label: '승인 기록' },
    { id: 'run-continuation', label: '후속 실행' },
    { id: 'rack-jacks', label: '잭 구분' },
    { id: 'rack-stages', label: '신호 단' },
    { id: 'rack-diagram', label: '흐름 그림' },
    { id: 'cable-trace', label: '통과 기록' },
    { id: 'wire-settings-closed', label: '설정 닫기' },
    { id: 'rack-names', label: '긴 이름' },
  ] },
  { name: '한 가닥 잇기', shots: [
    { id: 'guided-first-cable', label: '출발점 선택' },
    { id: 'guided-incompatible-jack', label: '연결 거부' },
    { id: 'guided-cable-blocked', label: '조건 차단' },
    { id: 'guided-cable-open', label: '조건 통과' },
    { id: 'rack-preview-stop', label: '사건 확인' },
    { id: 'rack-branches', label: '두 갈래 멈춤' },
  ] },
  { name: '도구 승인', shots: [
    { id: 'approval-route', label: '호출 경로' },
    { id: 'approval-route-rules', label: '승인 범위' },
    { id: 'approval-route-open', label: '자동 판정' },
    { id: 'approval-prompt', label: '공용 지시문' },
    { id: 'approval-route-local', label: '패치 지시문' },
    { id: 'approval-tool-start', label: '전용 심판 만들기' },
    { id: 'approval-tool-branches', label: '작업별 심판 연결' },
    { id: 'approval-tool-pick', label: '선에서 작업 선택' },
    { id: 'approval-tool-split', label: '분리 미리보기' },
    { id: 'approval-tool-separated', label: '작업을 나눈 초안' },
    { id: 'approval-tool-overlap', label: '작업이 겹친 선' },
    { id: 'approval-tool-clear', label: '겹침을 푼 선' },
    { id: 'approval-decision-trace', label: '최근 결정' },
  ] },
  { name: '색상 설정', shots: [
    { id: 'rack-palette', label: '내 팔레트' },
    { id: 'rack-contrast', label: '고대비' },
  ] },
]

export type Screens = Record<string, { desktop: string; phone: string }>
