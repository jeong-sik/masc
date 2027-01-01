### Fixed

- Keeper 질문을 등록하거나 답변·철회한 뒤 원장을 다시 읽을 수 없으면 남은 질문 수를 `null`로 알립니다. 정상적으로 확인한 0건과 구분되며 답변이 이미 기록된 사실은 유지합니다. HTTP의 `open_remaining`과 MCP의 `open_count`·`open_remaining`을 읽는 클라이언트는 이 값을 허용해야 합니다.
