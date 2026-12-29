### Fixed

- `masc keeper-github logout`은 로그인한 실행 환경에서 해당 Keeper의 저장 정보만 제거합니다. 원격 SSH Keeper도 같은 위치에서 결과를 확인합니다. GitHub CLI가 `--no-revoke`를 지원하지 않으면 로그아웃을 거절합니다.
