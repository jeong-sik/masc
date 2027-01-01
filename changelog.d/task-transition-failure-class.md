### Fixed

- 작업을 인수하거나 상태를 바꿀 때 저장소 장애를 업무 규칙 위반으로 표시하지 않습니다. MCP와 Keeper가 작업 상태 충돌과 저장 여부를 모르는 실패를 구분합니다. OCaml 호출자는 `Masc_domain.claim_next_result`의 `Claim_next_error`에서 `masc_error`를 받습니다.
