### Removed

- Keeper는 자신의 기억을 `keeper_memory_search`로, 공유 기억을 `keeper_workspace_memory_read`로 조회합니다. `keeper_memory_select`와 도구가 없을 때 공유 기억을 골라 주던 별도 모델 호출을 제거했습니다.
- 업그레이드 전에 `runtime.toml`에서 `[system_one]`의 `workspace_memory_selection_enabled`와 `[system_one.routes]`의 `workspace_memory_selection`을 삭제하세요. `false`인 키도 설정 검증에서 거절합니다. `[typesafeai]`를 쓰던 설치는 다른 용도의 설정만 `[system_one]`으로 옮기세요. 기존 기억과 답변에 연결된 입력 기록은 그대로 둡니다.
