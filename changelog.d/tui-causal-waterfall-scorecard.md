### Added
- TUI Pulse 화면에 `Query.reliabilityScorecard` 기반 신뢰성 스코어카드 카드를 추가했습니다. 공식 외부(`Official External`)와 내부 스모크(`Internal Smoke`) 계층을 혼합하지 않고 분리 표시하며, `UNAVAILABLE`·미측정 비율(`—`)을 정직하게 노출하고 안전 위반(`safety_violations > 0`)을 강조합니다.
- TUI Keepers › Trace에 영속 인과 트리(`Trace_causal`, `Query.causalWaterfall`) 섹션을 추가했습니다. 권한 범위 고정 안내 배너, 허용된 범위 내 `GAP(MISSING/UNREADABLE)` 및 `truncated` 표시, 순환 안전 트리 렌더링, 턴·generation·epoch stale 응답 차단 및 권한/계정 전환 시 캐시 초기화를 지원합니다.
