### Removed

- GraphQL에서 대시보드와 터미널이 읽지 않는 필드를 지웁니다. 승인 대기 요청의 `continuationChannel`과 그 타입 아홉 개, `keeperCosts`의 `totalInputTokens`, `totalOutputTokens`, `p50LatencyMs`, `mcpClients`의 `source`입니다.

### Upgrade notes

- GraphQL을 직접 묻는 바깥 앱이 있으면 업그레이드하기 전에 쿼리에서 승인 대기 요청의 `continuationChannel`과 그 타입 이름, `keeperCosts`의 `totalInputTokens`, `totalOutputTokens`, `p50LatencyMs`, `mcpClients`의 `source`를 뺍니다. 남아 있으면 쿼리가 통째로 거절됩니다.
