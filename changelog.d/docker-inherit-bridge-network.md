### Changed

- Docker Keeper의 `network_mode = "inherit"`이 호스트의 네트워크 대신 Docker 기본 네트워크(bridge)를 씁니다. 호스트의 `127.0.0.1`에만 열린 서비스에는 닿지 않습니다. 호스트가 다른 주소로도 연 서비스에는 여전히 닿고, macOS의 Docker Desktop에서는 `host.docker.internal`로 호스트에 닿습니다. 인터넷 접속은 Docker Desktop에서 확인했습니다.

### Upgrade notes

- Linux에서 `inherit`으로 돌던 Docker Keeper는 세 가지가 달라집니다. 호스트의 `127.0.0.1`에 있는 서비스, 프록시, DNS를 쓸 수 없습니다. Keeper가 컨테이너 안에 띄운 서버를 호스트의 `127.0.0.1`로 열 수 없습니다. 접속이 끊기면 그 서비스를 Docker bridge 주소로도 열고, Keeper에는 그 주소를 알려 주세요.
- 그 Keeper는 다음 실행에서 새 컨테이너를 받습니다. 호스트 네트워크로 만든 예전 컨테이너는 그 안의 프로그램과 함께 Keeper를 내릴 때까지 계속 돕니다. 바로 지우려면 턴이 돌지 않을 때 `masc_keeper_sandbox_stop`에 Keeper 이름과 `container_kind = "all"`을 주세요. 새 컨테이너도 지워지지만 다음 실행에서 다시 만들어집니다.
