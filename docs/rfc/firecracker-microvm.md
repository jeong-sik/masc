# Keeper가 Linux에서 Firecracker 게스트를 직접 쓴다

`sandbox_profile = "microvm"`에 `microvm_backend = "firecracker"`를 지정한다.
기본값은 바꾸지 않는다. 로컬 Linux/KVM에서만 기동한다.
Kata의 런타임 ID는 그대로 둔다.

## 부팅과 요청을 나눈다

[RFC-0405](RFC-0405-microvm-backends.md)는 컨테이너 명령을 조합한다.
Firecracker에는 컨테이너 exec나 디렉터리 마운트가 없다.
[공식 부팅 절차](https://github.com/firecracker-microvm/firecracker/blob/main/docs/getting-started.md)에 따라
호스트에서 `masc-firecracker`를 호출한다.
이 프로그램이 Firecracker에 JSON 설정과 API 소켓을 넘긴다.
이미지 설치, 디스크 준비, 프로세스 확인과 종료도 여기서 맡는다.
실행할 Keeper 명령을 호스트 프로그램에 넘기지 않는다.

1. Keeper 설정과 이미지 카탈로그에서 기기 사양과 이미지 참조를 읽는다.
   설치한 커널과 ext4 루트가 한 빌드다. 같은 참조를 덮어쓰지 않는다.
2. 작업 공간과 Keeper가 같은 작업 디스크를 한 번만 연다.
   호스트에서 작업 디스크를 마운트하지 않는다.
   루트 디스크와 이번 부팅용 shim·설정·계정 디스크는 읽기 전용이다.
   게스트의 첫 프로세스가 작업 디스크와 임시 파일시스템을 마운트한다.
   작업 경로를 확인하기 전에는 요청을 받지 않는다.
3. 네트워크 기본값 `none`에서는 가상 NIC를 주지 않는다.
   `inherit`는 운영자가 준비한 전용 TAP과 게스트 주소가 있어야 한다.
   `policy`는 가상 NIC 없이 해당 Keeper의 프록시로만 연결한다.
4. 게스트가 [vsock](https://github.com/firecracker-microvm/firecracker/blob/main/docs/vsock.md)을 연다.
   shim은 권한을 내려놓고 기존 Relay hello를 보낸다.
   호스트는 연결 응답과 hello를 차례로 읽는다.
   사용자·그룹, 권한, 프로토콜, 빌드 출처를 확인한 뒤 요청을 한 번 보낸다.
   명령, 파일, 대화형 입력은 같은 경로를 쓴다.
   [Firecracker 연결 구현](https://github.com/firecracker-microvm/firecracker/blob/main/src/vmm/src/devices/virtio/vsock/csm/connection.rs)은
   호스트 소켓의 입력 종료를 양방향 종료로 알린다. 대화형 요청은
   `V` 뒤에 2바이트 길이(네트워크 바이트 순서)와 입력을 보낸다.
   길이 0은 입력 끝을 뜻한다. 소켓은 남은 출력과 종료 상태를 받을 때까지 연다.
5. 같은 기동 조건이면 게스트를 다시 쓴다.
   서버나 게스트가 바뀌면 이전 연결이 새 게스트에 닿지 않아야 한다.
   중지한 뒤에는 부팅 자료를 회수하고 작업 디스크를 보존한다.
   [인스턴스 API](https://github.com/firecracker-microvm/firecracker/blob/main/src/firecracker/swagger/firecracker.yaml)에서
   상태와 신원을 확인할 수 없으면 기동과 제거를 멈춘다.

## 전용 TAP을 확인하는 시점

[Firecracker의 TAP 열기](https://github.com/firecracker-microvm/firecracker/blob/v1.19.0/src/vmm/src/devices/virtio/net/tap.rs)는
단일 큐를 요청한다. [Linux의 TUN/TAP 드라이버](https://github.com/torvalds/linux/blob/v6.18/drivers/net/tun.c)는
큐 설정이나 지정한 사용자·그룹이 맞지 않으면 연결을 거절한다.
이 실패를 게스트 교체 전에 알 수 있도록 런처가 장치의 상태와 권한을 읽는다.
디스크를 준비하는 사이 같은 이름으로 다른 장치를 만들었을 수도 있다.
기존 게스트를 내리기 직전에 인터페이스 번호와 연결 조건을 다시 확인한다.
호스트 장치를 만들거나 설정을 바꾸는 일은 운영자에게 맡긴다.

같은 계정에서 두 Keeper의 기동이 겹칠 수 있다. 런처는 네트워크 네임스페이스와
인터페이스 번호로 TAP을 구분하고 디스크 준비 전에 잠금을 얻는다.
`tap-locks` 디렉터리 잠금은 소유자 확인과 잠금 전환에만 쓴다.
TAP별 파일에 배타 잠금을 얻으면 이전 기록은 효력이 없다.
이번 작업 디스크의 식별자를 쓰고 공유 잠금으로 바꾼다.
이미 잠긴 파일은 같은 작업 디스크를 이어받는 런처만 공유한다.
기존 디스크 잠금은 두 VM이 디스크를 동시에 열지 못하게 한다.
Firecracker가 파일 디스크립터를 물려받는다. 마지막 프로세스가 종료되면
잠금은 커널이 해제한다. 잠금 파일이 남아 있어도 사용 중이라는 뜻은 아니다.
다른 계정과 별도 프로그램의 점유는 운영자가 관리한다.

## 허용 목록을 쓰는 게스트

`policy`에서 게스트에 TAP을 주면 프록시를 거치지 않고도 패킷을 보낼 수 있다.
그래서 게스트의 네트워크 장치는 루프백 하나만 둔다.
[Firecracker의 게스트 발신 연결](https://github.com/firecracker-microvm/firecracker/blob/v1.19.0/docs/vsock.md)을 사용한다.

1. Keeper를 시작할 때 MASC가 전용 Unix 소켓을 연다.
   경로와 인증값은 리스너를 열 때마다 새로 만들고 한 번에 공개한다.
   각 CONNECT 요청에는 기존 프록시의 인증과 목적지 검사를 적용한다.
   해당 작업 공간의 `runtime.toml`에서 이 Keeper의 허용 목록을 읽는다.
2. 런처는 이 소켓이 열려 있는지 확인한다.
   게스트의 vsock 소켓 옆에 이 경로를 가리키는 `v_1022` 링크 하나를 둔다.
   프록시 주소는 표준 입력으로 받아 일회용 읽기 전용 디스크에 넣는다.
   명령 인자와 게스트 목록에 인증값을 쓰지 않는다.
3. 게스트의 첫 프로세스는 권한을 내리기 전에 `127.0.0.1:1022`를 연다.
   권한을 내린 뒤 각 연결을 호스트 CID 2의 포트 1022로 중계한다.
   shim은 명령에 프록시 환경 변수를 제공한다.
   포트 1023은 호스트가 게스트에 명령을 보낼 때만 쓴다.
4. 리스너가 닫히면 이전 턴과 파일 읽기 경로로 게스트에 다시 붙을 수 없다.
   다음 턴은 새 리스너에 맞춰 같은 작업 디스크로 부팅한다.
   준비가 끝나지 않은 네트워크로 바꾸려 하면 기존 게스트를 보존한다.

## 확인할 동작

- 커널, 이미지, KVM, 사용자 권한, shim이 맞지 않으면 준비 단계에서 실패한다.
- 연결 응답이 잘리면 명령을 보내지 않는다. 요청 전송 뒤 응답이 사라져도 다시 실행하지 않는다.
- 다른 작업 공간에 같은 이름의 Keeper가 있어도 서로의 파일을 보거나 지우지 않는다.
- 실제 Linux 호스트에서 쓴 파일을 다음 턴과 재기동 뒤 읽는다.
  비정상 종료 코드와 표준 오류, 게스트 종료도 확인한다.
- 전용 TAP에서 호스트와 게스트가 데이터를 주고받는다.
  이 시험은 호스트의 포워딩과 방화벽을 바꾸지 않는다.
- `policy`에서 인증과 허용 목록을 모두 통과한 터널로 데이터를 보낸다.
  허용하지 않은 목적지와 인증이 없는 요청은 거절한다.
  게스트와 리스너가 다시 시작되면 이전 경로가 닫히는지 확인한다.

[운영 호스트 권고](https://github.com/firecracker-microvm/firecracker/blob/main/docs/prod-host-setup.md)에 따른
jailer 운용과 적대적인 다중 사용자 환경의 검증은 따로 필요하다.
여기서는 한 운영자 계정이 관리하는 호스트를 전제한다.
