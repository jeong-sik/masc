import type { PromptBlockId } from '../../api/dashboard-turn-records'

/** What each injection site carries (`Prompt_block_id`, `keeper_context_assembly.ml`). */
export const BLOCK_NAMES: Readonly<Record<PromptBlockId, { readonly label: string; readonly what: string }>> = {
  keeper_instructions: { label: 'Keeper 지시문', what: '렌더한 Keeper 기본 지시문. System observation을 붙이기 전입니다' },
  dynamic_context: { label: '턴 맥락', what: '이어 받기 스냅샷, skill 경로, worktree, 턴 지시, 최근 실패 기억 같은 나머지 맥락' },
  active_goals: { label: '진행 중 Goal', what: 'Goal 스냅샷과 지금 기준·측정값' },
  direct_input_source: { label: '직접 작업 출처', what: '받아들인 직접 작업의 출처. 권한을 주지 않습니다' },
  completion_authority: { label: '완료 승인 기록', what: 'Task 승인·반려 사건과 그 연결 키' },
  goals_awaiting_proof: { label: '증명 기다리는 Goal', what: '검증자가 판정 중인(Verifying) Goal' },
  constitution_amendments: { label: '세계 조항', what: 'System을 렌더한 뒤 바뀐 조항, 또는 그 턴이 실은 지금 조항 전체' },
  available_skills: { label: '보이는 스킬', what: 'Keeper에게 보이는 스킬 이름과 설명. 이어 쓰는 대화에는 목록이 바뀔 때만 다시 보냅니다' },
  temporal_summary: { label: '시간 요약', what: '공유 맥락의 시간 요약' },
  memory_os_recall: { label: 'Memory 회상', what: 'Memory OS가 이 턴에 꺼낸 사실' },
  librarian_working_context: { label: '사서 작업 맥락', what: '작은 작업 맥락 자료 색인' },
  recalled_memory: { label: '불러온 기억', what: '회상 판정이 가져온 기억 본문' },
  recalled_memory_status: { label: '회상 판정', what: '판정 결과, 그 턴, 가져온 id' },
  operator_note: { label: '운영자가 전한 말', what: '운영자가 이 턴에 한 번 전한 말' },
  arrived_stimuli: { label: '턴 중 도착', what: '턴이 시작된 뒤 대기열에 들어온 항목. 도구 결과 뒤 라운드에만 실립니다' },
  meter: { label: '계기판', what: '시작할 수 있는 대화가 있으면 대기 건수를 표시합니다. 사용량 표시를 켜면 요청 순번, 직전 요청 크기, 토큰·비용과 경과 시간도 보입니다.' },
}

export const MEMORY_BLOCK_IDS: ReadonlySet<PromptBlockId> = new Set([
  'memory_os_recall',
  'recalled_memory',
  'recalled_memory_status',
  'librarian_working_context',
])
