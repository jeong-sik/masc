### Fixed

- 관리자가 지정한 Keeper의 샌드박스 관측은 `POST /api/v1/infra/sandboxes/keeper-probe`에 `keeper`를 보냅니다. 전체 관측 시각은 그대로 유지합니다. 기존 `POST /api/v1/infra/sandboxes/probe`는 본문에 `{"scope":"all"}`을 명시해야 합니다.
