export const spaces = [
  ['operations', ['작업 목록', '주간 점검표']],
  ['docs-preview', ['프로젝트 문서', '릴리스 체크리스트', '디자인 검토 노트']],
  ['build-review', ['테스트 결과', '검토 대기 중인 변경']],
  ['design-review', ['모바일 레이아웃', '색상과 간격']],
  ['news-digest', ['기술 소식']],
  ['qa-workspace', []],
] as const

export const schedules = [
  ['review', '오늘의 작업 요약', 9, 0],
  ['release', '릴리스 체크리스트 점검', 11, 30],
  ['review', '문서 변경 사항 검토', 15, 0],
  ['planner', '다음 작업 계획', 16, 0],
  ['review', '지난 주간 보고서', 17, 30, 'cancelled'],
] as const

export const clock = (h: number, m: number) => [h, m].map(n => String(n).padStart(2, '0')).join(':')
