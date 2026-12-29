### Fixed

- `masc_schedule_list`의 `can_request_github_watch`로 GitHub Actions 완료 알림을 요청할 수 있는지 미리 확인할 수 있습니다. 서버의 조회 계정과 Keeper의 GitHub 로그인은 별개입니다. 개별 실행의 접근 권한은 조회 시점에 확인합니다.
- 업데이트 전에 실행 도구나 예약 생성·수정·목록 도구를 제공받는 Codex·ACP Keeper의 대기 중인 승인을 처리하세요. 도구 설명이 바뀌면 승인 대기 중이던 대화를 재개할 수 없습니다. 이미 업데이트했다면 처리 내역을 확인하고 남은 일만 이어 가세요.
