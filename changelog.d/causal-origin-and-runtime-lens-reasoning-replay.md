### Added

- Keeper 턴 기록(`Turn_record`), Patchbay 통과 기록(`Patchbay_passage`), 검증 요청(`Verification`), Keeper 채팅 요청(`Keeper_chat_operation_payload`)에 닫힌 합타입 `causal_origin`과 발신 `origin_turn_ref` 선택 필드를 추가했습니다. 정상 완료 턴뿐 아니라 실패·타임아웃·중단으로 끊긴 턴 기록에도 동일한 인과 출처가 남습니다.
- Keeper `runtime-lens` 응답에 `reasoning_replay` 판정 투영을 추가해, 현재 런타임의 `Reasoning_replay_laws` 연속성·투영 판정 결과와 요약 개수를 노출합니다. 판정 대상 런타임이나 체크포인트가 없으면 `unavailable` / `not_applicable`로 안전하게 내려줍니다.
- **하위 호환 및 롤백 안내**: 새로 추가된 `causal_origin`과 `origin_turn_ref`는 선택 필드이며 값이 없을 때는 JSON에서 생략됩니다. 이전 버전이 기록한 JSONL/JSON 레코드는 오류 없이 `None`으로 읽힙니다. 이전 바이너리로 되돌릴 경우 `causal_origin` 또는 `origin_turn_ref`가 포함된 신규 행을 엄격 디코더가 거부할 수 있으므로, 롤백 전에 새 필드가 기록된 일자 파일 백업 또는 정리를 확인하세요.
