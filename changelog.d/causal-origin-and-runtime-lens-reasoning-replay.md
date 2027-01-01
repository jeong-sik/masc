### Added

- Keeper 턴 기록(`Turn_record`), Patchbay 통과 기록(`Patchbay_passage`), 검증 요청(`Verification`), Keeper 채팅 요청(`Keeper_chat_operation_payload`)에 닫힌 합타입 `causal_origin`과 발신 `origin_turn_ref` 선택 필드를 추가했습니다. 정상 완료 턴뿐 아니라 실패·타임아웃·중단으로 끊긴 턴 기록에도 동일한 인과 출처가 남습니다.
- Keeper `runtime-lens` 응답에 `reasoning_replay` 판정 투영을 추가해, 선택된 턴의 런타임(모델의 `preserve_thinking` 설정 포함)과 소유·턴 일치가 확인된 저장 체크포인트에 대해 `Reasoning_history_projection` / `Reasoning_replay_laws` 연속성·투영 판정 결과와 요약 개수를 노출합니다. 저장 체크포인트 재평가임(`evaluation_scope = "checkpoint_recomputed"`, `tools_present_source = "checkpoint_tools"`)을 응답에 명시하며, 대상 트레이스 미소유·체크포인트 턴 불일치·런타임 미해석·공식 클라이언트 소유 시 `unavailable` / `not_applicable`로 안전하게 내려줍니다.

### Upgrade notes

- **업그레이드(하위 호환)**: 새로 추가된 `causal_origin`과 `origin_turn_ref`는 선택 필드이며 값이 없을 때는 JSON에서 생략됩니다. 이전 버전(v0.97.0 이하)이 기록한 JSONL/JSON 레코드와 Keeper별 SQLite `operations` 테이블 행은 오류 없이 `None`으로 읽히므로 업그레이드 시 별도 마이그레이션이 필요하지 않습니다.
- **v0.97.0 이하로 다운그레이드할 때**:
  - **Keeper별 SQLite `operations` 테이블 (`operations.source_json`)**: 이 버전에서 Keeper 간 위임으로 적재된 행의 `operations.source_json`에는 선택 키 `origin_turn_ref`가 포함됩니다. 다운그레이드할 때는 반드시 **새 Keeper 간 위임을 먼저 중지(pause/stop) → 대기 중(pending) 위임 행이 0건인지 확인 → 즉시 서버를 중지**하는 순서로 전환하세요.
  - **완료된 위임 행의 영향**: 이미 완료된 위임 행의 `operations.source_json`에도 `origin_turn_ref`가 남아 있으므로, v0.97.0으로 되돌리면 해당 위임의 상태 조회가 `Source_unreadable`로 실패하고 Keeper 간 직접 요청 이력 페이지(`Keeper_direct_request_history.read_covered`)가 `direct request source could not establish its sender` 오류로 실패할 수 있습니다.
  - **턴 기록(`turn-records`)**: 이 버전의 새 턴에는 `causal_origin`이 없어도 `prompt_capture_id`가 `null`로라도 들어가고, v0.97.0은 두 필드를 모두 거절합니다. 이런 행이 해당 Keeper의 최근 200건 안에 단 1건이라도 남아 있는 동안 v0.97.0 대시보드는 그 Keeper의 대화 기록을 열지 못합니다. 이 버전에서 남긴 턴의 상세와 프롬프트는 200건이 지난 뒤에도 v0.97.0에서 열리지 않으므로, 롤백이 필요하면 해당 일자 파일을 백업·보관하세요.
  - **Patchbay 통과 기록(`patchbay-passages`) 및 검증 요청(`verifications`)**: `patchbay-passages`에서 `origin_turn_ref`가 기록된 행은 v0.97.0의 엄격 디코더가 읽지 못하고 unreadable 라인으로 집계됩니다. 반면 `verifications` 레코드는 v0.97.0 디코더가 알 수 없는 선택 키를 안전하게 무시하므로 별도 조치 없이 읽힙니다.
