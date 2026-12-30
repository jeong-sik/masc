### Fixed

- 관리자가 지정한 Keeper의 샌드박스 관측은 `POST /api/v1/infra/sandboxes/keeper-probe`에 `keeper`를 보냅니다. 전체 관측 시각은 그대로 유지합니다. 기존 `POST /api/v1/infra/sandboxes/probe`는 본문에 `{"scope":"all"}`을 명시해야 합니다. 서버, TUI와 대시보드를 함께 갱신하세요.
- TUI에서 선택한 Keeper만 측정한 후 해당 상세를 다시 읽습니다. 전체 요청은 새 측정과 진행 중인 측정을 구분합니다. 서버에 개별 검사 경로가 없으면 전체로 확대하지 않습니다.
