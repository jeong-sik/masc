### Added

- GraphQL로 Keeper의 도구 호출을 기간별(`keeperToolCallsBetween`), 실패한 커넥터 호출만(`keeperConnectorFailures`), 끝난 턴별(`keeperTurnToolCalls`)로 읽습니다. 호출마다 그 호출을 한 턴(`turnRef`)과 Task, 모델이 붙고, Slack·Discord에 보낸 글은 접수 번호를 받았는지까지 보입니다.

### Changed

- 대시보드의 도구 호출 상세에 나오는 「Turn #」과 Sandbox 탭의 「턴」 칸은 Keeper의 턴 번호를 보입니다. 지금까지는 모델 실행 안에서만 쓰는 번호를 턴 번호처럼 보였습니다.
- 최근 호출이나 기간을 볼 때 읽지 못하는 기록이 한 줄 섞여 있어도 나머지 호출을 보입니다. 어느 줄이 빠졌는지는 대시보드의 Sandbox 탭과 터미널이 알려 줍니다.

### Removed

- `GET /api/v1/keepers/<이름>/tool-calls`를 지웁니다. 대시보드와 터미널은 같은 기록을 GraphQL에서 읽습니다.

### Upgrade notes

- `/tool-calls`를 직접 부르는 앱은 서버를 업그레이드할 때 함께 GraphQL로 바꿉니다. 새 서버에는 이 주소가 없고, v0.96.0에는 대신 쓸 필드 `keeperToolCallsBetween`, `keeperConnectorFailures`, `keeperTurnToolCalls`와 답의 `turnRef`, `storedOutput`이 없어서 미리 바꿔 둘 수 없습니다. `limit`은 `keeperToolCalls`, `execution_id`와 `execution_ids`는 `keeperToolCallsByExecutionIds`, `from`과 `until`은 `keeperToolCallsBetween`, 여기에 `selection=connector_failures`를 더한 요청은 `keeperConnectorFailures`, `turn_ref`는 `keeperTurnToolCalls`입니다.
- 답의 모양도 다릅니다. `trace_id`와 `keeper_turn_id`는 `turnRef` 하나로 오고, `input`은 JSON 글자로 옵니다. 따로 저장한 결과는 `storedOutput`이 가리킵니다. 파일 변경 내용(`file_change_evidence`)과 첨부 목록(`artifact_refs`)은 오지 않습니다.
