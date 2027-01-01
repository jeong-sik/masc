### Changed

- `GET /api/v1/git/blame`은 Git 작성자를 Keeper로 표시하지 않습니다. 커밋된 범위는 `kind: "commit"`과 `hash`, `author`, `timestamp_ms`를 보내고 작업 중인 줄은 `kind: "uncommitted"`를 보냅니다. 기존 `keeper_id`를 읽는 클라이언트와 TUI는 서버와 함께 갱신해야 합니다.

### Fixed

- 같은 작성자의 서로 다른 커밋이 하나의 시각으로 합쳐지거나, 줄별 이력 조회가 실패했는데 빈 목록으로 표시되는 문제를 고쳤습니다.
