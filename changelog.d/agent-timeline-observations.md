### Fixed

- `masc_agent_timeline`은 실제 세션 기록이 있을 때만 연결 시각을 표시합니다. 명단의 출처와 읽기 실패는 `session_observation`에 남깁니다.
- 표시한 턴에서 입력·출력 토큰이나 비용을 빠짐없이 관측하지 못했으면 해당 `summary.total_*` 값은 `null`입니다. 필드별 부분합은 `summary.usage_coverage`의 `observed_sum`과 측정·누락·무효 건수로 확인할 수 있습니다.
