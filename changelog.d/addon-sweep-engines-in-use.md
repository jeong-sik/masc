### Fixed

- Docker로 돌리던 Lane Add-on을 모두 정리한 뒤 Docker를 끄면 「Orphan container sweep did not run」 경고가 대시보드의 구성 문제에 나오지 않아요.
  Docker가 답하지 않은 까닭은 서버 로그에 WARN으로 한 번 남습니다. Docker를 쓰는 선언이나 정리가 안 끝난 기록이 있거나,
  지금 켜진 서버가 컨테이너를 지우지 못했으면 전처럼 경고합니다.
