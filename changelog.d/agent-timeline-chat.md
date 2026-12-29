### Fixed

- `masc_agent_timeline`은 권한이 있는 Keeper 대화를 요청 범위까지 여러 페이지에 걸쳐 읽습니다. 같은 시각의 메시지 순서를 보존하며, `chat_observation`에 정상·제한·부분 실패·읽기 실패·범위 밖을 구별해 표시합니다. `limit_exceeded`는 읽은 이벤트가 요청 상한을 넘으면 참이고 대화의 나머지를 확인하지 못해 판단할 수 없으면 `null`입니다.
