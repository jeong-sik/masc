### Added

- Keeper 턴 기록(`Turn_record`), Patchbay 통과 기록(`Patchbay_passage`), 검증 요청(`Verification`), Keeper 채팅 요청(`Keeper_chat_operation_payload`)에 닫힌 합타입 `causal_origin`과 발신 `origin_turn_ref` 선택 필드를 추가했습니다. 정상 완료 턴뿐 아니라 실패·타임아웃·중단으로 끊긴 턴 기록에도 동일한 인과 출처가 남습니다.
- Keeper `runtime-lens` 응답에 `reasoning_replay` 판정 투영을 추가해, 선택된 턴의 런타임(모델의 `preserve_thinking` 설정 포함)과 소유 확인된 체크포인트에 대해 `Reasoning_history_projection` / `Reasoning_replay_laws` 연속성·투영 판정 결과와 요약 개수를 노출합니다. 대상 트레이스 미소유·체크포인트 턴 불일치·런타임 미해석·공식 클라이언트 소유 시 `unavailable` / `not_applicable`로 안전하게 내려줍니다.

### Upgrade notes

- **업그레이드(하위 호환)**: 새로 추가된 `causal_origin`과 `origin_turn_ref`는 선택 필드이며 값이 없을 때는 JSON에서 생략됩니다. 이전 버전(v0.96.0 이하)이 기록한 JSONL/JSON 레코드와 SQLite `keeper_chat_operations` 행은 오류 없이 `None`으로 읽히므로 업그레이드 시 별도 마이그레이션이 필요하지 않습니다.
- **v0.96.0 이하로 다운그레이드할 때**:
  - 이 버전에서 Keeper 간 위임으로 적재된 SQLite `keeper_chat_operations`의 `source_json`에는 선택 키 `origin_turn_ref`가 포함됩니다. v0.96.0의 엄격 디코더(`source_of_json`)는 알 수 없는 키를 거부하므로, **다운그레이드 전에 대기 중인 Keeper 위임 채팅 요청이 모두 완료(drain)되도록 기다리거나 대기 중 위임 요청을 취소**해 `origin_turn_ref`가 남은 미처리 행이 SQLite에 없도록 확인하세요.
  - 이 버전에서 기록된 `turn-records`, `patchbay-passages`, `verifications`의 신규 행에는 `causal_origin` 또는 `origin_turn_ref`가 포함됩니다. v0.96.0 이하 바이너리의 엄격 디코더는 해당 키가 포함된 행을 건너뛰거나 거부하므로, 구버전에서 해당 일자 데이터를 그대로 읽어야 한다면 롤백 전에 새 필드가 기록된 일자 파일을 백업하거나 별도로 보관하세요.
