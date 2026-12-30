### Changed

- Keeper 설정 → 「서비스」의 「서비스 추가」가 서비스를 대화 · 메일 · 회의, 일정 · 할 일, 문서 · 파일처럼 종류별로 묶어 보여 줍니다. 「결제」처럼 묶음 이름으로도 찾습니다. 서비스 선언(`config/identity/<id>.toml`)에 `category`를 적으며, 적지 않은 서비스는 마지막 「기타」에 나옵니다. 이전 판은 `category`가 든 선언을 읽지 못합니다. 이전 판으로 돌아갈 때는 `.masc/config/identity-overrides/`의 선언과 `.masc/config/identity/`에 직접 만든 선언에서 그 줄을 지우세요.
