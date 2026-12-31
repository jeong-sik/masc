### Removed

- GraphQL에서 대시보드와 터미널이 읽지 않는 필드를 지웁니다. 승인 대기 요청의 `continuationChannel`과 그 타입 아홉 개, `keeperCosts`의 `totalInputTokens`, `totalOutputTokens`, `p50LatencyMs`, `mcpClients`의 `source`입니다. 이 필드를 묻는 바깥 앱의 쿼리는 통째로 거절되므로, 업그레이드하기 전에 쿼리에서 뺍니다.
