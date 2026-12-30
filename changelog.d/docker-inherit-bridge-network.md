### Changed

- Docker Keeper의 `network_mode = "inherit"`이 호스트의 네트워크 대신 Docker 기본 네트워크(bridge)를 씁니다. 인터넷은 전처럼 되고, 호스트의 `127.0.0.1`에만 열린 서비스에는 닿지 않습니다. 그런 서비스를 쓰던 Keeper는 접속이 끊깁니다. macOS의 Docker Desktop에서는 `host.docker.internal`로 여전히 호스트에 닿습니다.

### Upgrade notes

- `inherit`으로 돌던 Docker Keeper는 다음 실행에서 새 컨테이너를 받습니다. 호스트 네트워크로 만든 예전 컨테이너는 다시 쓰지 않으며, 그 Keeper를 내릴 때 함께 지웁니다.
