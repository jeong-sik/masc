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
   프록시 외 경로를 차단할 수 없는 `policy` 요청은 거절한다.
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

## 확인할 동작

- 커널, 이미지, KVM, 사용자 권한, shim이 맞지 않으면 준비 단계에서 실패한다.
- 연결 응답이 잘리면 명령을 보내지 않는다. 요청 전송 뒤 응답이 사라져도 다시 실행하지 않는다.
- 다른 작업 공간에 같은 이름의 Keeper가 있어도 서로의 파일을 보거나 지우지 않는다.
- 실제 Linux 호스트에서 쓴 파일을 다음 턴과 재기동 뒤 읽는다.
  비정상 종료 코드와 표준 오류, 게스트 종료도 확인한다.

[운영 호스트 권고](https://github.com/firecracker-microvm/firecracker/blob/main/docs/prod-host-setup.md)에 따른
jailer 운용과 적대적인 다중 사용자 환경의 검증은 따로 필요하다.
여기서는 한 운영자 계정이 관리하는 호스트를 전제한다.
