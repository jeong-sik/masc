### Fixed

- Keeper와 Agent Core의 추적은 공개하지 않는 본문 길이를 `byte_count`와 `codepoint_count`로 구분합니다. 기존 궤적의 `char_count`는 바이트 수로 읽습니다. 이전 행, 잘못된 UTF-8, 제공자가 가린 블록의 코드 포인트 수는 미상입니다. 원문과 서명은 저장하지 않습니다.
- Keeper, Fusion, 공급자 진단에서 `thinking_chars`와 `text_chars`를 각각 바이트와 코드 포인트 항목으로 나눴습니다. 이 값을 사용하는 로그 수집기는 새 단위에 맞춰야 합니다.
