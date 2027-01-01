# Keeper의 Firecracker 작업 공간

Mac에서 새 Keeper의 기본 환경을 설정하려면 [Mac 설치와 새 Keeper](#mac-설치와-새-keeper)를
따른다. Linux에서 MASC를 직접 실행한다면 [호스트 준비](#호스트-준비)로 이동한다.

한 Keeper에 게스트 한 대를 할당한다. MASC와 Firecracker는 같은 Linux
호스트에서 같은 일반 사용자로 실행한다. 기본 구성에는 네트워크 카드가 없다.
명령과 파일은 [vsock](https://github.com/firecracker-microvm/firecracker/blob/main/docs/vsock.md)으로 오간다.
이 구성에는 Docker 데몬, containerd, Kata, SSH 서버가 필요 없다.
macOS에서 직접 실행하는 microVM의 기본값은 `apple_container`다.

Mac에서 Linux 워커에 작업 공간을 맡길 때는
[요청 시 열리는 SSH 작업 공간](../../addons/compute/README.md#give-a-keeper-a-persistent-working-directory-on-demand)을
사용할 수 있다. Keeper의 파일과 명령은 같은 작업 디스크를 쓰고, 마지막 명령이
끝나면 워커가 유휴 설정과 다른 요청에 따라 VM을 반납한다. 기존 SSH 작업
공간과 디스크는 서로 독립적이다.

## Mac 설치와 새 Keeper

**Mac → Lima Linux 워커 → Keeper별 Firecracker 게스트** 순서로 연결한다.
워커에는 CPU 2개와 디스크 16 GiB를 지정한다. 게스트는 1 vCPU씩 최대 두 대가 함께 실행된다.
작업 디스크는 Keeper마다 2 GiB다. 게스트가 모두 꺼져도 Linux 워커는 유지된다.

워커 메모리는 `runtime.toml`의 `sandbox.firecracker_worker_memory`가 정한다.
Linux가 1 GiB를 쓰고 게스트 두 대가 나머지를 반씩 쓴다. 기본값인 3 GiB면 게스트가
1 GiB씩, `"4g"`면 1.5 GiB씩 받는다. 2 GiB보다 작은 값은 거절한다.

```toml
[sandbox]
firecracker_worker_memory = "4g"
```

- **이미 있는 워커:** 작업 공간의 `runtime.toml`에 이 줄이 있을 때만 따라 바뀐다. **실행 점검**을 누르거나,
  꺼져 있던 워커를 서버가 켤 때 적용한다.
- **실행 점검으로 바꿀 때:** 켜진 게스트가 있으면 시작하지 않는다. 작업 공간 서비스를 닫고 워커를 껐다 켜므로
  그동안 이 풀을 쓰는 새 요청은 실패한다. 게스트의 몫만 다르면 워커는 켜 둔 채 서비스만 다시 시작한다.
- **줄을 지우면:** 이미 있는 워커는 지금 크기로 남는다. 새로 만드는 워커는 기본값을 쓴다.
  새 작업 공간에는 처음부터 기본값이 적혀 있다.
- **중간에 실패하면:** 원인을 고친 뒤 **실행 점검**을 다시 누른다. 닫힌 서비스를 켜고 남은 일을 이어서 한다.
- **Mac이 그 크기를 줄 수 없으면:** 워커는 꺼진 채 이전 크기로 돌아간다. 값을 줄이거나 줄을 지우고
  **실행 점검**을 누른다. `limactl list`에 `Broken`으로 나오면 이전 크기로 자동 복구되지 않는다.
  더 작은 값을 적고 `limactl stop --force 워커이름`으로 끈 뒤 **실행 점검**을 누른다.
- **이전 버전으로 되돌릴 때:** 이 줄을 먼저 지운다. 이전 버전은 모르는 설정이 있으면 시작하지 않는다.

### 대시보드에서 설정하기

관리자로 로그인해 **설정 → 샌드박스 → Firecracker 설정과 자원 모니터 열기**를 누른다.
**관측 → 인프라 → 샌드박스**에서도 같은 화면이 열린다. 접속한 브라우저가 아니라
MASC 서버를 실행하는 Mac에서 중첩 가상화, Lima 2 이상, 설치된 실행 파일을 확인한다.

1. **새 Keeper 기본으로 설정**을 누른다. 이전에 설치가 중단됐다면 **이어서 설정**을 누른다.
2. Linux 워커 사양을 확인한다. 처음에는 **설치하고 기본값 저장**,
   기존 워커가 있으면 **점검 후 기본값 저장**을 누른다.
3. 다운로드와 게스트 검증 과정을 확인한다. 창을 닫아도 서버가 계속 실행 중이면
   같은 화면에서 진행 상황을 다시 볼 수 있다. 완료 후 **새 Keeper 기본**을 확인한다.
   기존 Keeper의 환경은 바뀌지 않는다.

이미 연결한 워커에서 **실행 점검**은 워커를 켜고 점검용 게스트에서 명령을 실행한다.
게스트 실행 파일은 교체하지 않는다. **기본 배정 끄기 → 자동 배정만 끄기**는
새 Keeper의 자동 연결만 해제한다. 워커를 끄거나 작업 디스크를 삭제하지 않는다.
직접 지정한 다른 기본 풀은 보호한다.

화면을 여는 것만으로 워커나 게스트를 켜지는 않는다. 관리 워커가 실행 중이면
Linux의 CPU 사용률과 메모리·디스크 사용량, 실행 중인 게스트와 Keeper 이름을 표시한다.
CPU는 짧은 구간의 사용률이다. 메모리와 디스크는 전체 용량에서 사용 가능한 양을 뺀 값이다.
**기본 크기 최대**는 풀 한도를 기본 VM 한 대의 CPU·메모리로 나눈 값이다.
실행 중인 VM이 없어도 Linux 자체가 사용 중인 자원은 표시된다.
VM 기동으로 목록 조회가 늦어지면 VM 수는 **집계 중**으로 표시하고 다른 수치를 계속 갱신한다.
터미널에서 설치나 워커 시작을 진행 중이면 완료를 기다렸다가 **상태 확인**을 누른다.
검토 중 기본 배정이나 관리 워커 기록이 바뀌면 적용을 멈춘다. 포트를 그대로 둔 채
워커만 바꿔도 새 상태에서 다시 확인해야 한다.
터미널에서 직접 해제를 선택했다면 잠금을 얻은 시점의 관리 풀에서 자동 배정을 끈다.
짧은 작업이 측정 사이에 끝날 수 있다. **자동 측정 일시정지**는 화면 갱신만 멈춘다.
**상태 확인**으로 워커만, **다시 재기**로 전체 샌드박스를 다시 측정한다.

### 추가 Lima 워커의 측정 범위

관리자 화면에서는 기본 풀 외에 이 작업 공간의 `[exec.ssh.endpoints]`에 등록한
로컬 Lima 워커도 조회한다. 실행 중인 인스턴스의 실제 `127.0.0.1` 포트와 로그인
사용자가 일치해야 한다. 테넌트 연결과 일반 원격 서버는 조회하지 않는다.
서버는 `.masc/ssh` 아래 등록된 호스트 키 파일에서 해당 주소의 단일 Ed25519 키를
확인한다. 그 키를 제시한 워커에만 Lima 로그인 키로 접속한다. 키를 새로 등록하거나
바꾸지 않는다. 같은 워커를 가리키는 여러 이름은 한 번만 센다.
Lima 홈이 다른 볼륨을 가리키는 링크이면 실제 위치를 확인한다. 키 디렉터리와
개인 키 파일에는 링크를 허용하지 않는다. 추가 워커는 같은 시간 제한 안에서 함께 읽는다.
집계에서 빠진 연결 옆에 표시되는 원인을 확인하고 **상태 확인**을 누른다.

추가 워커에서는 해당 Linux 계정의 MASC Firecracker 목록을 읽는다. 여러 작업 공간이
있을 수 있으므로 VM의 Keeper 이름만 보고 이 서버의 작업으로 단정할 수 없다.
관리 워커의 조회 대상은 작업 공간 풀이다. 조회는 게스트에 접속하거나 작업을 시작하지
않는다. VM별 CPU는 측정 구간에 Firecracker 프로세스가 쓴 코어 수, RSS는 이 프로세스의
상주 메모리다. 게스트에 할당한 용량이나 게스트 안의 애플리케이션 사용량과 다를 수 있다.
요청 수와 유휴 종료까지 남은 시간은 관리 서비스가 같은 VM 세대의 정보를 제공할 때만
알 수 있다. 종료 예정 시각은 다음 요청이나 다른 작업의 자원 수요에 따라 달라질 수 있다.

### 지금 켜져 있는 VM 찾기

1. **실행 중인 VM**에서 집계한 대수를 본다. **기본 풀 VM**에서 이 풀의
   실행 대수를 확인한다. **추가 워커 VM**에는 별도로 등록한 Lima의 게스트가 나온다.
   읽지 못한 워커가 있으면 확인한 최소 대수 또는 **미확인**이 표시된다.
2. **실행 중**으로 좁히거나 워커, Keeper, VM 이름, Goal·Task ID, 도구 이름을 검색한다. 검색과 정렬은 위의
   전체 집계를 바꾸지 않는다. 메모리순이나 CPU순을 선택하면 사용량이 큰 VM부터 볼 수 있다.
3. 워커 안에서 **배정 Keeper** 이름을 누르면 해당 Keeper의 샌드박스 설정이 열린다.
   **배정 확인 필요**는 이 서버의 요청자와 연결할 수 없는 VM을 모아 보여준다.
   **상세**에서 실행 세대와 할당량을 확인한다. 종료 기록은 대수에서 제외한다.
4. **최근 5분**을 누르면 이 화면을 연 동안의 측정 시각별 워커와 VM 목록이 나온다.
   샌드박스 표를 검색하는 동안에도 VM 필터와 기록은 유지된다. 화면을 닫거나 관리 워커
   설정이 바뀌면 기록은 사라진다. Linux에서 직접 관리하는 Firecracker 게스트는
   샌드박스 측정 시각과 함께 별도로 표시한다.

### 누가 어떤 작업으로 연결했는지 확인하기

VM 아래에 **처리 중** 또는 **마지막 실행 연결**이 보이면 Goal과 Task를 눌러 작업 내용을
연다. Task와 도구, 직접 요청·자율 실행 구분은 요청 당시 기록이다. Goal은 조회 시점에
그 Task에 연결된 항목이다. Task가 없는 요청도 있다. 표시한 연결은 실행 결과나 VM을
처음 켠 원인을 보장하지 않는다.

관리 풀에서 워커가 같은 실행 세대에 허용한 연결과 서버가 보낸 요청의 임의 식별자가
맞을 때만 경로를 표시한다. 이 기능은 도구 입력이나 작업 내용을 전송하지 않는다.
서버는 진행 중인 요청과 마지막으로 전송한 요청만 메모리에 둔다. 서버 재시작, 게스트
교체 뒤 또는 구형 서비스·추가 워커에서는 **요청 경로 미확인**일 수 있다.

### 실행 중인 VM의 터미널 열기

1. 관리자로 로그인해 **설정 → 샌드박스 → Firecracker 설정과 자원**을 연다. 관리 워커에
   배정된 운영자 소유 Keeper를 찾고 실행 중인 VM 행에서 **터미널**을 누른다.
   처음에는 Keeper의 명령 출력만 실시간으로 표시한다. 이전 VM의 기록도 포함될 수 있다.
   이 단계에서는 새 셸을 열거나 VM의 유휴 종료를 늦추지 않는다.
2. 셸이 필요하면 **직접 입력**을 누른다. 위쪽에서 Keeper와 워커, VM 이름과 실행 세대를
   확인한다. **이 VM에서 입력 허용**을 누르면 게스트 안에 별도 셸이 열린다. Keeper와
   작업 디스크를 공유하므로 먼저 `pwd`로 위치를 확인한다. 파일 변경은 셸을 닫아도 남는다.
   셸에서 바꾼 파일은 셸을 닫거나 VM을 반납할 때 디스크에 저장된다.
   셸이 읽고 쓸 수 있는 폴더는 Keeper의 명령과 같다. `/`나 `/var`의 목록은 보이지 않는다.
3. 모바일에서는 화면 아래의 **Ctrl+C**, **Tab**, **Esc**, **Enter**를 사용할 수 있다.
   **연결 종료**로 출력 보기에 돌아가거나 **닫기**로 창을 닫는다. 키보드에서
   **Shift+Esc**로 종료 버튼에 이동한 뒤 **Enter**를 누를 수도 있다. 연결 중에는 해당 VM이
   유지되고 VM마다 한 명만 접속할 수 있다. 한 번의 연결은 최대 1시간이다.
   연결이 끊기면 마지막 명령의 결과를 확인하고 필요할 때만 새로 연결한다.

추가 워커, 개인 소유 Keeper, 배정이 확인되지 않은 VM에서는 직접 입력할 수 없다.
워커 측정이나 배정 조회가 일시적으로 실패해도 이미 연결한 셸은 유지한다. 이때 새 연결은
최신 상태를 확인한 뒤에 연다. 같은 워커의 **실행 점검**은 열린 셸을 끊지 않는다.
유휴 종료되거나 교체된 VM을 자동으로 켜거나 다른 VM에 입력을 넘기지 않는다.
**상태 확인**으로 워커와 게스트 버전, 연결 중인 운영자 터미널 유무를 확인한다.
서버를 업데이트한 뒤 버전이 다르면 관리 워커 설정에서 **워커 서비스와 게스트 업데이트**를
진행한다. 업데이트가 실행 중인 작업에 미치는 영향을 먼저 확인한다.

브라우저와 같은 출처의 로그인 세션이 필요하다. 리버스 프록시를 쓴다면
`/api/v1/infra/sandboxes/workspace-pool/terminal`의 WebSocket 업그레이드와 원래 요청
호스트를 전달해야 한다. 운영 감사 로그에는 접속 주체, 대상과 연결 결과를 남긴다.
직접 입력한 키와 화면 출력은 이 로그에 남기지 않는다. 게스트 프로그램 자체가 기록하는
파일이나 로그는 별개다.

### 새 VM을 더 켤 수 있는지와 유휴 시간 확인하기

1. **관리 풀 · 추가 기동 가능**에서 기본 크기로 새로 켤 수 있는 대수를 읽는다. CPU와
   메모리 여유 중 먼저 소진되는 자원이 기준이다. 사용·유휴·반환 중인 VM과 계산 작업의
   예약, 대기 작업의 우선 배정분이 반영된다. 기존 디스크의 사양은 다를 수 있다.
   실행 중 1대, 최대 2대여도 다른 작업에 자원이 예약돼 있으면 추가 기동 가능 대수는 0이다.
   **VM 배정 대기**는 새 VM이 필요해 자리를 기다리는 Keeper 수와 한도다. 예를 들어
   두 자리를 모두 쓰는 중에 세 번째 Keeper가 여러 명령을 요청해도 한 명이 대기한다. 한 VM의 마지막
   연결이 끝나면 워커는 유휴 시간이 다 지나기 전에도 디스크를 저장하고 VM을 종료한다.
   반환을 확인하면 원래 요청에 자리를 배정한다. 같은 Keeper의 여러 연결은 한 VM을 함께 쓴다.
   연결이 끊기거나 호출자의 응답 대기 시간이 끝나면 그 요청이 빠진다. 마지막 요청이 빠질 때
   대기 자리를 돌려준다. 명령을 다시 보내지 않는다.
   새 SSH 연결이나 기존 연결의 재점검에서 워커가 도구 실행 예고를 받으면, 폴더와 도구,
   디스크 점검을 거쳐 실제 명령 채널이 준비될 때까지 같은 VM을 유지한다. 취소나 연결 종료 시
   해제하며 전환이 멈춰도 워커는 설정한 유휴 시간 한 번까지만 기다린다. 기존 연결의 임시 점검 채널에는
   응답 후 `answer_timeout_sec`(기본 120초)도 적용하므로 두 기한 중 먼저 끝나는 쪽을 따른다.
   상태 조회만으로 VM을 붙잡지 않는다. 점검 세션이 거절되거나 응답이 없으면 다음 호출은
   새 SSH 연결을 연다. 기존 연결에서 실행 중인 다른 명령은 끝까지 진행할 수 있다.
   **계산 작업 대기**는 별도다. 배정 가능한 계산 작업이 우선이고, 남은 CPU와 메모리에 맞는
   Keeper를 요청 순서대로 배정한다. 구버전 워커에서 배정 대기가 미확인으로 보이면
   **관리 워커 설정**에서 서비스를 업데이트한다.
   **SSH 동시 요청 한도**는 풀 전체에서 동시에 실행할 명령 수를 제한한다. VM의 준비를
   기다리는 동안은 Keeper별 SSH 연결에 같은 한도를 적용하고 공용 실행 자리를 비워 둔다.
2. **관리 워커 사용 기록**에서 **24시간** 또는 **7일**을 고른다. 슬라이더를 움직이거나
   방향키를 눌러 해당 구간의 기동, 실행·점검 연결 수, 연결 대기와 유휴 시간을 확인한다.
   현재 진행 중인 시간을 포함해 최근 24개 또는 168개 시간대를 묶어 현지 시각으로 표시한다.
3. 유휴 비율은 준비된 VM들의 사용·유휴 시간 합계 중 유휴 시간의 비율이다. 같은 VM의
   동시 연결은 시간을 한 번만 센다. 사용·기동에는 점검도 포함된다. 연결 대기는 워커가
   요청을 받아 실행 채널을 넘기기까지의 시간이며 기동이 필요하면 그 시간도 포함한다.
   평균의 분모는 허용된 실행 연결 수다. 점검과 연결 실패는 평균에서 제외한다.
   운영자 터미널 연결은 VM 사용 시간에 포함하고 Keeper 실행 연결 수나 평균 대기에서는 제외한다.

서비스는 상태 디렉터리의 `workspace-usage.sqlite3`에 시간별 합계와 기록 시작·중단
정보만 보관한다. 워커와 브라우저를 다시 열어도 기록이 남는다. 빗금은 기록 시작 전이고
저장 실패나 시계 보정으로 중단 경고가 있는 구간은 일부 사용량이 빠질 수 있다.
시계가 보관 기간보다 크게 뒤로 보정되면 보정한 시점부터 새로 기록한다. 이때 먼 미래의
잘못된 날짜까지 경고를 연장하지 않는다.
저장에 실패하면 다음 시간대의 첫 기록에서 다시 연다. 조회만으로는 재시도하지 않는다.
계속 기록을 읽을 수 없다면 아래의 서비스 로그에서 디스크 공간과 데이터베이스 오류를 확인한다.
서비스가 자원 정보를 보고하지 않으면 가용 대수는 미확인이다. 이 경우 아래의
서비스 버전을 먼저 확인한다.

### 워커와 서버 빌드가 다를 때

**관리 워커 설정**에서 실행 중인 서버의 빌드·시작 시각·PID와 이 브라우저에 열린 화면을
대조한다. 다르면 새로고침 후 설치본을 확인한다. 워커 서비스는 저장된 패키지를 서버
제공본과 SHA-256으로 비교한다. 게스트 설정은 다음에 켤 실행 파일이다. **마지막 게스트 점검 응답**은
과거 기록이므로 다음 게스트 응답이 올 때까지 이전 빌드가 남을 수 있다.

1. 서버와 같은 빌드의 ARM64 게스트 실행 파일이 Mac에 설치되어 있어야 한다.
   관리 워커가 켜져 있고 점검용 VM을 포함한 모든 게스트가 정리되면
   서비스가 다른 경우 **워커 서비스와 게스트 업데이트**, 게스트 설정만 다른 경우
   **게스트 실행 파일 업데이트**가 나타난다. 조회나 새로고침은 업데이트하지 않는다.
2. 워커 서비스가 전환되는 동안 새 요청이 잠시 실패할 수 있다. 작업이 없는 시간에
   대상을 확인하고 **워커와 게스트 업데이트 후 점검** 또는 **업데이트 후 점검**을 누른다.
   Mac과 Linux에서 워커 상태와 소유권을 다시 확인한다.
   이미 사용 중인 VM이 있으면 교체를 보류한다.
3. 작업 디스크, SSH 키, Keeper 배정을 유지한다. 게스트 이미지를 만드는 파일이 바뀐
   빌드라면 새 이미지도 만들어 함께 바꾼다. 운영자가 `compute.toml`에 직접 적은 이미지는
   그대로 둔다. 서비스 교체 시에는
   새 서비스의 연결 식별 기능과 자원 보고도 확인한다.
   서비스가 켜지지 않거나 점검용 게스트가 새 빌드로 응답하지 않으면 이전 설정으로
   복구를 시도한다. Mac에서 다시 연결해 명령까지 실행한 뒤에만 완료가 표시된다.

**업데이트 실패 · 이전 서비스 복구 확인**은 Linux에서 이전 파일과 서비스의 직접 응답을
확인하고 Mac에서 같은 워커의 패키지와 게스트 설정을 다시 대조한 경우다. 교체 전에
가용 자원을 보고하던 워커는 복구 뒤에도 자원 보고를 확인한다.
이전 서비스의 기동 확인에는 `[sandbox] answer_timeout_sec`까지 쓴다. 소켓이 늦게 열리면 남은 시간 안에
상태만 다시 읽는다. 교체나 게스트 명령을 반복하지 않는다.
게스트 명령 성공 여부는 **실행 점검**에서 따로 확인한다. 서비스 상태 확인이 필요하다는
안내가 나오면 복구 결과를 아직 확정할 수 없다.

연결이 끊기거나 점검에 실패했다면 **상태 확인**을 먼저 누른다. 이미 빌드가 일치하면
**실행 점검**으로 다시 확인한다. 새 실행 파일 교체가 자동으로 반복되지는 않는다.
서비스가 다시 켜진 직후 다른 Keeper가 모든 자리를 먼저 사용하면 점검도 실패하고
이전 설정으로 돌아갈 수 있다. 이때는 작업이 끝난 뒤 다시 시도한다.
새 이미지를 만들지 못하면 서비스를 바꾸기 전에 멈추므로 쓰던 서비스와 이미지가 그대로
남는다. 이미지를 새로 만들 때는 Debian 저장소에서 패키지를 받아 몇 분 걸린다.

이미지는 최소 구성의 Debian 전체에 `curl`, `git`, Python 3, `ripgrep`을 더한 것이다.
Node.js 같은 언어 도구와 컴파일러는 없다. 인터넷이 켜져 있으면 Keeper가 공식 Linux arm64
빌드를 작업 디스크에 받아 쓴다. VM 안에는 관리자 권한이 없어 `apt install`은 되지 않는다.
이미지 하나가 600MB쯤 쓰니 워커의 디스크 여유를 먼저 본다.

#### 워커 서비스 점검과 복구

점검 직후 새 작업이 들어오면 Linux에서 그 작업의 종료와 디스크 기록을 기다린다.
Mac의 대기 시간이 지나도 Linux에서 전환이 계속될 수 있다. 워커를 강제로 끄지 않는다.
MASC 작업 공간 폴더에서 아래 명령으로 관리 워커 이름을 읽고 화면에 나온 이름과 대조한다.

```sh
worker=$(python3 -c 'import json; print(json.load(open(".masc/ssh/firecracker/worker.json"))["name"])')
limactl list "$worker"
limactl shell "$worker" -- systemctl status --no-pager masc-pool.service masc-pool-shim-update.service
limactl shell "$worker" -- sudo -n journalctl -n 80 --no-pager -u masc-pool.service -u masc-pool-shim-update.service
```

`masc-pool-shim-update.service`는 전환할 때만 존재한다. 이 작업이 끝나고
`masc-pool.service`가 실행 중이면 **상태 확인**에서 빌드를 다시 본다.
이전 설정으로 복구된 경우 기존 버전으로 **실행 점검**을 먼저 한다.
서비스가 꺼져 있다면 로그에서 디스크 부족, 파일 권한과 직전 복구 결과를 확인한다.
원인을 해결한 뒤 **실행 점검**을 누르거나
`limactl shell "$worker" -- sudo -n systemctl start masc-pool.service`로 시작할 수 있다. 워커 삭제나 디스크 재생성은 필요하지 않다.
`/opt/masc-pool/compute.previous.toml`은 마지막 교체 직전에 보존한 설정이고,
서비스 교체 시 `/opt/masc-pool/worker.previous.pyz`에 이전 서비스도 보존한다.
복구에 사용한 뒤에는 남아 있지 않을 수 있다.

직접 관리하는 Linux 워커는 작업이 모두 끝난 뒤 SSH 강제 명령과 `compute-serve`를 같은
패키지로 함께 갱신하고 서비스를 다시 시작한다. 두 프로세스가 서로 다른 소켓 요청 형식을
쓰면 실행 요청이 거절될 수 있다. 관리 워커는 대시보드의 **워커 서비스와 게스트 업데이트**로
이 절차를 진행한다.

로그에 `workspace-usage.sqlite3` 손상이 반복해서 보고되면 작업과 업데이트가 끝난 뒤
새 요청을 잠시 멈추고 관리 워커의 `masc-pool.service`를 중지한다. 서비스가 멈췄는지
확인한 뒤 `/home/masc-pool/state`에서 `workspace-usage.sqlite3`와 함께 남아 있는
`workspace-usage.sqlite3-wal`, `workspace-usage.sqlite3-shm`만 별도 보관 폴더로 함께
옮긴다. `jobs.sqlite3`와 작업 디스크는 그대로 둔다. 서비스를 다시 시작하면 새 사용
기록이 시작된다. 이전 통계는 보관한 파일에만 남는다.

별도로 제출한 계산 작업과 결과 파일은 해당 워커의 **Lanes → Add-on → Compute jobs**에서
확인한다. 완료 알림을 전달하는 Webhook과 구분한다.

### 1. 설치본과 작업 공간 확인

아래 명령은 `$HOME/me/.masc`를 쓰는 경우다. 다른 작업 공간은 `base`만 바꾼다.

```sh
base="$HOME/me"
masc build-commit
masc setup --help
limactl --version
```

도움말에 `--workspace-pool`이 없으면 이 기능이 포함된 MASC를 설치한다.
실행 중인 서버는 설치 전 빌드를 계속 쓸 수 있다. 서버 교체가 필요하면
진행 중인 작업을 확인하고 `masc restart --base-path "$base"`로 새 설치본을 시작한다.
버전 숫자가 같아도 빌드 커밋은 다를 수 있다.

중첩 가상화를 지원하는 Apple Silicon Mac에 Lima 2와 같은 빌드의 Linux ARM64
실행 파일이 있으면 설치 프로그램이 전용 Linux 워커를 준비한다. 설치할 때
`--workspace-pool off`로 생략할 수 있다. `--workspace-pool firecracker`를 지정하면
실제 게스트 검증에 실패했을 때 설치 프로그램이 실패를 알린다. 이 단계는 MASC
바이너리를 설치한 뒤에 실행한다. 자세한 조건은 [설치 안내](../INSTALL.md#firecracker-workspaces-on-apple-silicon)를 본다.

### 2. 현재 선택을 확인하고 필요하면 활성화

```sh
masc setup --base-path "$base" --workspace-pool status
```

| 확인한 값 | 의미와 다음 행동 |
| --- | --- |
| `default_endpoint`가 `masc-firecracker` | 관리 워커가 새 Keeper의 기본값이다. 3단계로 이동한다. |
| 다른 이름 | 직접 등록한 기본 풀이 있다. 설치 프로그램은 이 선택을 유지한다. |
| `null`이고 `automatic_disabled`가 `true` | 자동 배정을 꺼 둔 상태다. 원할 때 아래 명령으로 다시 켠다. |
| `null`이고 `automatic_disabled`가 `false` | 기본 풀이 없다. 아래 명령으로 워커를 준비한다. |
| `guest_checked`가 `false` | 상태 조회는 VM을 깨우지 않는다. 검증 실패를 뜻하지 않는다. |

```sh
masc setup --base-path "$base" --workspace-pool firecracker
masc setup --base-path "$base" --workspace-pool status
```

`status`는 저장된 기본 연결을 읽는다. `firecracker`는 Linux 서비스와 게스트를
직접 확인한다. `.masc/ssh/firecracker/worker.json`에 해당 Lima 인스턴스 이름과
포트가 있다. 호스트 키가 달라지면 설치를 중단한다. 작업 디스크가 있는
인스턴스와 고정한 키가 맞는지 먼저 확인한다.

### 3. 대시보드 또는 CLI로 새 Keeper 만들기

서버가 실행 중인 Mac에서 `masc dashboard --base-path "$base"`를 실행한다.
관리자 화면에서 **관측 → 인프라 → 샌드박스**를 열고 **다시 재기**를 누른다.
Firecracker 작업 공간의 **새 Keeper 기본** 표시와 풀 이름을 확인한다.
**직접 선택**은 해당 풀을 명시한 Keeper만 사용한다는 뜻이다.
SSH 응답은 워커에 대한 관측이다. 배정된 Keeper 수나 동시 요청 한도로
현재 실행 중인 게스트 수를 판단할 수 없다.

**최근 실행**에는 현재 배정된 Keeper 중 이 서버가 마지막으로 기록한 명령의
결과와 시각이 나온다. 서버를 다시 시작한 직후에는 기록이 비어 있을 수 있다.
파일을 읽은 뒤 MASC가 Git 저장소를 확인할 때는 원래 명령의 기록을 유지한다.
예를 들어 Git 저장소 밖의 파일을 정상적으로 읽었다면 읽기 성공이 표시된다.
여러 명령을 묶은 도구의 전체 결과는 해당 Keeper의 대화에서 확인한다.
한 Keeper가 성공한 뒤에도 다른 Keeper의 마지막 명령이 실패했다면
**Keeper별 마지막 실패 및 확인 필요**를 펼쳐 이름과 시각을 볼 수 있다.
**마지막 게스트 점검 응답**은 게스트 실행 파일이 응답한 시각이다.
**마지막 점검에서 본 빌드**는 그때 게스트와 서버를 같은 소스에서 만들었는지
알려준다. 서버만 업그레이드했다면 명령이 정상 종료돼도 빌드 불일치가
표시될 수 있다. 점검과 명령은 서로 다른 Keeper의 기록일 수 있으며
점검한 게스트가 종료되거나 교체된 뒤에도 최근 기록은 남는다.

**Keepers → 새 Keeper 만들기**에서 실행 환경 **원격 SSH**와
`masc-firecracker · Firecracker VM`을 확인한다. 이름과 역할을
적고 생성한다. **언제 일하나**에서 **직접 켤 때만**을 선택했다면 생성 후
**켜기**를 누른다. 대화에서 파일 읽기를 요청하고 샌드박스 화면을 다시 재면
최근 실행과 응답을 구분해 볼 수 있다.

CLI를 쓰면 샌드박스 옵션을 모두 생략한다. 같은 이름이 이미
있으면 생성을 거절한다.

```sh
masc keeper-create --base-path "$base" --name review-local \
  --activation-mode manual --instructions '요청한 로컬 파일을 읽고 요약하세요.'
```

`.masc/config/keepers/review-local.toml`의 `sandbox_profile`은 `remote_ssh`,
`remote_endpoint`는 `masc-firecracker`다. 모델을 연결한 뒤 Keeper에게
작업 파일을 읽도록 요청한다. 도구 승인이 필요하면 대기 중인 요청과 인자를
검토한다. 게스트가 켜져도 승인이 필요한 명령은 대기할 수 있다.

### 다른 SSH 환경의 Keeper가 한 번만 쓰기

샌드박스가 `remote_ssh`인 Keeper는 환경을 옮기지 않고도 이 작업 공간을 쓴다.
`Execute`, `Read`, `Write`, `Edit`, `Grep`의 `endpoint`에 `masc-firecracker`를 적으면
그 호출만 Keeper 전용 VM에서 실행된다. VM은 호출이 들어올 때 켜지고 유휴 시간이
지나면 꺼진다. 파일은 그 Keeper의 작업 디스크에 남고 원래 환경의 파일과 섞이지 않는다.
Keeper는 `keeper_lane_status`의 `kind`가 `firecracker_vm`인 이름을 보고 고른다.
Docker나 microVM을 쓰는 Keeper의 호출은 다른 환경을 지정할 수 없다.

### 4. 자동 배정 끄기

```sh
masc setup --base-path "$base" --workspace-pool off
masc setup --base-path "$base" --workspace-pool status
```

`off`는 이후 자동 배정만 끄고 기존 선언과 디스크를 보존한다.
`.masc/workspace-pool.disabled`에 선택을 기록해 다음 설치도 이 선택을
따른다. `--workspace-pool firecracker`로 검증과 설정 저장을 마치면 표시를 지운다.
`network_mode = "inherit"`은 이 연결의 네트워크를 따른다.

### VM이 뜨기를 기다리는 시간

쉬던 VM은 Keeper의 다음 명령에서 다시 켜진다. MASC는 VM이 살아 있는 동안
기다리고, VM이 꺼지면 바로 실패로 답한다. 켜져 있는데 끝내 답하지 않는 VM은
워커에 접속한 뒤 120초가 지나면 포기한다. 이 시간은 `runtime.toml`에서 바꾼다. 다른 SSH 서버와
MASC가 직접 켜는 microVM에도 같은 값을 쓴다.

```toml
[sandbox]
answer_timeout_sec = 300.0
```

VM을 켜는 데는 워커가 따로 정한 시간이 없다. MASC가 포기하면 워커가 뜨다 만
VM을 끈다. 이미 켜진 VM이 조용할 때는 워커의 `compute.toml`에 있는
`answer_timeout_sec`만큼 기다린다. 설치와 워커 서비스 업데이트가 위의 값을 여기에 적는다.
`runtime.toml`에서 바꾼 값은 다음 워커 서비스 업데이트 때 워커에 들어간다. 업데이트 단추는
워커가 지금 MASC에 든 것과 다를 때만 나오므로, 워커가 이미 같으면 워커가 바뀐 다음 MASC를
설치할 때까지 앞 값을 쓴다.

프로필의 `timeout_sec`은 계산 작업 하나가 돌 수 있는 시간이다. VM이 뜨거나 답하는 시간과는
상관이 없다.

설치와 업데이트, **실행 점검**, 상태 화면은 `[sandbox] answer_timeout_sec`을 쓴다. 이미지를
만들거나 앞선 작업이 끝나기를 기다리는 일에는 제한이 없다. 그동안 MASC가 이 시간마다 워커에
말을 걸어 보고, 워커가 답하지 않으면 그만둔다. 내려받기는 받는 것이 이 시간 동안 하나도 없을
때만 끊는다.

### VM 인터넷 켜고 끄기

**긴급 차단**이 필요하면 관리자 대시보드 상단의 **VM 인터넷**을 누르고,
풀 이름을 확인한 뒤 **긴급 차단**을 누른다. 열린 외부 연결도 끊긴다.
바로가기와 명령 팔레트(⌘K에서 `긴급 차단` 검색)는 화면만 연다.
**관측 → 인프라 → 샌드박스 → Firecracker 작업 공간**에서도 같은 설정이 맨 위에 있다.

처음에는 막혀 있다. 다시 허용하려면 **VM 인터넷** 스위치를 누른다.
차단을 요청한 뒤에는 **차단 적용**을 확인한다. 처리 중이거나 확인에 실패한 경우에는
저장된 설정과 실제 연결이 다를 수 있다. **상태 확인**으로 다시 읽는다.
**적용 확인 필요**가 남아 있다면 저장값이 차단이어도 **긴급 차단**으로 다시 끊을 수 있다.
**실행 점검**은 저장값이 허용이면 인터넷을 다시 연다.

- 표시된 관리 풀의 모든 VM에 바로 적용한다. VM이나 돌고 있는 명령을 다시 시작하지 않아도 된다.
  별도 관리하는 워커, Apple VM, 서버의 웹 검색 도구에는 영향을 주지 않는다.
- 워커가 바꿨다고 답한 뒤에만 저장한다. 답이 없으면 스위치는 그대로고, 워커에도 저장된
  값을 다시 알린다. 그 답도 없으면 화면에 확인이 필요하다고 표시한다.
- 워커는 이 값을 디스크에 적어 두고 다시 시작해도 따른다. **실행 점검**은 켜짐이든 꺼짐이든
  저장된 값을 워커에 다시 알린다.
- `https_proxy`를 따르는 프로그램이 공개 인터넷에 연결한다. `curl`, `git`과
  대부분의 패키지 관리자가 해당한다. `http://` 주소와 프록시를 쓰지 않는 프로그램은
  연결할 수 없다. IPv6 전용 주소도 지원하지 않는다.
- 이 Mac, Linux 워커, 집이나 회사 내부망의 주소는 켜도 막는다.
- 어느 Keeper의 VM이 어디에 연결했는지는 워커에서 `journalctl -u masc-pool`로 본다.
- VM 안에서 띄운 서버는 `localhost`로 바로 연결한다. 프록시를 거치지 않는다.
- 이 스위치가 없던 빌드에서 만든 워커는 **워커 서비스와 게스트 업데이트**를 한 번 해야 한다.

켜져 있으면 `.masc/config/runtime.toml`의 `[exec.ssh.endpoints.masc-firecracker]`에
`internet = true`가 있고, 끄면 그 줄을 지운다. 이 줄을 직접 고쳤으면 **실행 점검**을 눌러야
워커에 전해진다.

이 스위치가 없던 버전으로 되돌릴 때는 먼저 끈다. 켜 둔 채 되돌리면 서버가 `internet` 키를
모른다며 설정을 거절한다. 그 줄을 지우면 서버는 뜨지만 **VM 인터넷은 열린 채로 남는다**.
워커를 직접 닫는다. 종료 코드 0이면 닫혔고 열린 연결도 끊었다. `port`는 같은 표에 있다.

```sh
ssh -F none -i "$base/.masc/ssh/firecracker/id_ed25519" -p "$port" \
  -o IdentitiesOnly=yes -o UserKnownHostsFile="$base/.masc/ssh/firecracker/known_hosts" \
  masc-pool@127.0.0.1 masc-internet off
```

서버가 요청을 받을 준비를 마치면 이미 설치된 Linux 워커를 다시 켠다.
설치가 끝난 워커의 패키지와 shim은 이 재개 과정에서 갱신되지 않는다.
내부 게스트는 작업이 들어오면 시작하며 두 자리가 모두 사용 중이면 새 요청을 거절한다. 유휴
게스트는 30초 뒤 또는 다른 요청을 처리해야 할 때 먼저 회수한다.
Linux 워커 자체는 계속 켜져 있다. 아래 섹션들은 Linux에서 MASC가 직접
Firecracker를 실행하는 경우에 해당한다.

### Mac에서 관리 워커 제거

먼저 `masc setup --base-path "$base" --workspace-pool off`를 실행해 다음
설치에서도 자동 준비를 끈다. 이 연결을 쓰는 Keeper를 다른 환경으로 옮기고,
MASC 서버와 워커 세션을 중지한 뒤 필요한 작업 데이터를 백업한다.
`.masc/ssh/firecracker/worker.json`에서 이 작업 공간의
`base`와 `name`을 확인한다. `limactl list`에서 해당 `masc-fc-…`
인스턴스를 대조한 후, 정확한 이름을 넣어 `limactl stop NAME`과
`limactl delete NAME`을 실행한다. 삭제하면 VM에 있는 Keeper 작업 디스크와
백업하지 않은 데이터도 사라진다.

작업 공간을 계속 쓸 경우 `runtime.toml`의
`[exec.ssh.endpoints.masc-firecracker]`를 제거하기 전에 이 연결을 쓰는
Keeper를 다른 작업 공간으로 옮긴다. 워커 삭제 뒤
`.masc/ssh/firecracker`의 설치 기록, 전용 키, 호스트 핀을 제거할 수 있다.
`--uninstall --purge-data`는 작업 공간의 설치 기록을 지우지만 Lima
인스턴스는 남긴다. 기록을 지우기 전에 인스턴스 이름을 보관한다.

## 호스트 준비

- x86_64 또는 aarch64 Linux에서 KVM과 pidfd를 쓸 수 있어야 한다.
  MASC 계정에는 `/dev/kvm` 읽기·쓰기 권한이 필요하다.
  게스트를 종료한 뒤에도 권한이 남아 있어야 한다.
  [Firecracker 설치 안내](https://github.com/firecracker-microvm/firecracker/blob/main/docs/getting-started.md)를 따라
  호스트 아키텍처에 맞는 `firecracker`와 게스트 커널을 준비한다.
- Python 3.11 이상, GNU coreutils, e2fsprogs(`mke2fs`)가 필요하다.
  아래 명령은 MASC 소스 루트에서 실행한다. 서버 프로세스의 `PATH`에도
  설치한 두 실행 파일과 `mke2fs`가 있어야 한다. 절대 경로로 지정한다.
- 운영자가 신뢰하는 커널과 루트 파일시스템을 쓴다. 게스트 커널은
  virtio block·vsock, ext4, devtmpfs 자동 마운트, tmpfs, procfs, sysfs,
  devpts와 Landlock ABI 3 이상을 부팅 시점부터 지원해야 한다.
  네트워크를 쓰면 virtio-net도 필요하다.
- 전용 사용자 계정에서 실행한다. 이 구성이 `jailer`나 호스트 방화벽을
  설치하지는 않는다. 신뢰 범위가 다른 사용자를 한 계정에서 함께 운영하기
  전에 [운영 호스트 권고](https://github.com/firecracker-microvm/firecracker/blob/main/docs/prod-host-setup.md)를 검토한다.

```bash
mkdir -p "$HOME/.local/bin"
python3 -m zipapp tools/firecracker -p '/usr/bin/env -S python3 -I' \
  -o "$HOME/.local/bin/masc-firecracker"
export PATH="$HOME/.local/bin:/usr/sbin:$PATH"
masc-firecracker check
masc sandbox-catalog --backend firecracker
```

MASC 서버를 업데이트하면 `masc-firecracker`도 같은 소스로 다시 만든다. 서버가 넘기는
옵션을 옛 파일이 모르면 VM을 켜거나 지울 수 없다.

`{"ready": true}`는 호스트의 실행 조건을 확인했다는 뜻이다.
게스트 부팅, shim, 네트워크 연결은 별도로 확인한다.
저장소는 로그인 계정 홈 아래 `.local/share/masc/firecracker`다.
`HOME`을 바꿔도 이동하지 않는다. 저장소는 소유자만 접근할 수 있어야 한다.
홈부터 저장소까지 다른 계정이 쓸 수 있는 디렉터리나 심볼릭 링크가
있으면 실행을 거절한다. 홈 경로가 길면 Unix 소켓 경로 제한도 확인한다.

## 이미지 설치

`base`에는 MASC 서버와 같은 절대 경로를 쓴다. 끝의 슬래시는 제외한다.
새 작업 공간이라면 먼저 `masc init`으로 설정 디렉터리를 만든다.

```bash
base="$HOME/masc-workspace"
masc init --base-path "$base" --config-only
workspace=$(printf %s "$base" | md5sum | cut -d' ' -f1)
store="$(getent passwd "$(id -u)" | cut -d: -f6)/.local/share/masc/firecracker"
```

서버와 같은 소스에서 빌드한 Linux용 `masc-exec-shim`을
[shim 설치 절차](../MICROVM-REMOTE-RUNBOOK.md#shim-받기)에 따라
`<base>/.masc/microvm/shim/`에 둔다. 실행 파일과 호스트의 빌드 출처가
다르면 게스트를 시작할 수 없다. 릴리스 바이너리는 함께 받은 SHA-256
파일도 설치한다. 게스트의 CPU 아키텍처에 맞춰 설치한다.

아래는 일반적인 `base` 이미지 예다. `kernel`은 실제 절대 경로로
바꾼다. 루트 파일시스템은 한 번만 만든다. 준비 단계에서만 rootless
Podman을 사용한다. 이미 펼쳐 놓은 Linux 디렉터리가 있다면 두 Podman
단계 대신 `sh scripts/firecracker/build-rootfs.sh --tree /path/to/root-tree "$rootfs"`를 실행한다.

```bash
kernel="$HOME/images/vmlinux"
rootfs="$HOME/images/keeper-v1.ext4"
ref=keeper-fc:v1
podman build -t localhost/keeper-fc:v1 sandbox-images/base
sh scripts/firecracker/build-rootfs.sh localhost/keeper-fc:v1 "$rootfs"
masc-firecracker image import "$ref" --kernel "$kernel" --rootfs "$rootfs"
masc-firecracker image inspect "$ref"
masc sandbox-image promote --base-path "$base" --runtime firecracker base "$ref"
```

`build-rootfs.sh`는 새 루트에 `/sbin/masc-init`과 마운트 지점을 넣는다.
사용자 이미지에는 `sh`, coreutils, `cmp`, `mount`, `flock`, `ip`, `git`, `rg`와
실제 명령에 필요한 프로그램을 넣는다. Podman의 환경 변수나 진입점은
전달하지 않는다. `config/sandbox-images.toml`에 있는 이름에 맞춰
실행 파일과 도구 디렉터리를 배치한다.

커널과 루트 디스크는 한 태그로 복사한다. 같은 태그는 덮어쓸 수 없다.
`masc-firecracker image list`로 태그를 확인한다.
업데이트할 때는 새 태그를 가져와 `promote`한다. 되돌리려면 이전 태그를
다시 지정한다. 처음 설치할 때는 여기까지 마친 뒤 다음 설정 명령을 실행한다.

```bash
masc setup --base-path "$base" --sandbox-profile microvm --microvm-backend firecracker
```

## Keeper 선언과 확인

[실제 부팅 시험에 쓰는 설정](../../scripts/firecracker/keeper.toml)을
`<base>/.masc/config/keepers/linux-worker.toml`에 저장한다.

```toml
[keeper]
activation_mode = "manual"
sandbox_profile = "microvm"
microvm_backend = "firecracker"
sandbox_image = "base"
network_mode = "none"
microvm_memory = "2g"
microvm_cpus = 2
instructions = "Inspect the assigned files and report the result."
```

대시보드의 Keeper 생성 화면이나 `masc keeper-create`에서도
`--sandbox-profile microvm --microvm-backend firecracker --sandbox-image base --network-mode none`을
선택할 수 있다. Linux에서는 백엔드를 명시한다.
게스트를 쓸 첫 턴에 부팅한다. `Execute`로 `pwd`와 `id -u`를 실행한다.
작업 경로는 `/masc-work/linux-worker`이고 UID는 MASC 계정의 UID다.
`printf 'hello\n' > proof.txt`를 실행한 뒤 `Read`로 같은 파일을 읽는다.
Keeper를 일시정지했다가 다시 시작한다. 이전 파일은 남고 `/tmp`는 비어 있어야 한다.
정지한 게스트를 읽기 요청만으로 부팅하지 않는다.

게스트는 세 디스크를 쓴다.

| 장치 | 내용 | 수명 |
|---|---|---|
| `/dev/vda` | 읽기 전용 루트 | 이미지 태그 |
| `/dev/vdb` | `/masc-work`에 붙이는 쓰기 가능한 ext4 | 작업 공간과 Keeper 이름 |
| `/dev/vdc` | 읽기 전용 shim, 설정, 이번 부팅의 계정 자료와 선택한 프록시 | 게스트 한 번의 부팅 |

작업 디스크는 `<base>/.masc/config/runtime.toml`의
`[sandbox] microvm_work_volume_size`만큼 주소 공간을 잡는 sparse 파일이다.
새로 만들기 전에 정한다. 기존 크기나 소유권이 다르면 디스크를 보존하고
기동을 거절한다. 파일이 커지면 실제 호스트 디스크도 그만큼 필요하다.
서버가 바뀌면 기존 서버가 종료됐는지 확인한 뒤 같은 작업 디스크로 새로
부팅한다. 일시 정지와 재기동은 작업 디스크를 보존한다.

VM은 명령이 끝날 때 그때까지 쓴 파일을 작업 디스크에 저장하고, 저장한 뒤에 명령이
끝났다고 답한다. 저장하지 못하면 그 명령은 이유와 함께 실패한다.

명령이 끝나면 `&`로 띄운 프로그램도 함께 끝난다. `setsid`로 따로 떼어 둔 프로그램만
남는다. 그런 프로그램이 쓴 파일은 다음 명령이 끝날 때나 MASC가 VM을 끄기 전에 저장한다.
끄기 전에 저장하지 못하면 VM은 그대로 끄고 로그에 이유를 남긴다. 직접 띄운 VM은 MASC 서버
로그에, 관리 작업 공간은 워커 서비스 로그에 남는다. 답이 없다고 방금 확인한 VM에는
저장을 부탁하지 않고 바로 끈다. 작업 디스크는 그대로 남는다.

관리 작업 공간의 VM이 켜져 있는데 답하지 않으면 `compute.toml`의 `answer_timeout_sec`까지
기다린 뒤 새 VM으로 바꾼다. 요청이 그 전에 포기하고 떠나도 기다린 시간은 다음 요청에
이어서 센다. 한 번이라도 답하면 처음부터 다시 센다. 바꿀 때 기다리던 요청은 새 VM에서
실행된다.

VM이나 호스트가 갑자기 꺼지거나 워커 서비스가 다시 시작하면 아직 저장하지 않은 파일을
잃을 수 있다.
Keeper 해산 시에는 게스트를 제거한 뒤 소유권과 사용 여부를 확인해
작업 디스크까지 지운다. 필요한 파일은 해산 전에 백업한다.
정리 중 오류가 나도 해산은 끝날 수 있다. 로그와
`$store/volumes/$workspace/linux-worker.ext4`의 잔존 여부를 확인한다.
백엔드 자체를 바꾸기 전에는 Keeper를 일시정지하고 이전 게스트가
내려갔는지 확인한다.

## 네트워크를 쓰는 경우

기본값 `none`에서는 루프백만 켠다. 명령과 파일은 vsock을 쓴다.

### 허용한 목적지에만 연결할 때

Keeper 설정에서 `network_mode = "policy"`를 선택한다.
`<base>/.masc/config/runtime.toml`에 접속을 허용할 주소를 적는다.
대시보드에서는 Keeper 설정의 **접속을 허용한 주소**에서 편집한다.

```toml
[egress.keepers.linux-worker]
allow = ["github.com", "api.github.com"]
```

- TAP과 게스트 DNS는 필요 없다. 게스트에는 루프백만 있다.
  shim이 `127.0.0.1:1022`에서 받은 요청을 vsock으로 보낸다.
  호스트에서는 해당 Keeper 전용 Unix 소켓이 요청을 받는다.
- 게스트 프로그램은 HTTP CONNECT를 지원해야 한다.
  shim이 `http_proxy`, `https_proxy`와 대문자 변수 두 개를 설정한다.
  주소에 인증값이 들어 있다. 환경 변수나 `curl -v` 출력을 공유하지 않는다.
  프록시를 쓰지 않는 프로그램은 외부에 연결할 수 없다.
- 포트를 생략하면 443을 허용한다. 빈 목록은 모든 요청을 거절한다.
  호스트 프록시가 목적지를 조회한다. 사설 주소로 가는 연결은 거절한다.
  허용 목록을 바꾸면 다음 CONNECT부터 다시 판단한다.
  [허용 목록과 요청 로그](../operations/egress-policy-runbook.md)를 참고한다.
- 대시보드와 터미널은 서버가 프록시를 열 수 있는 런타임에만 `policy`를 제안한다.
  Linux에서는 먼저 Firecracker를 선택한다. macOS에서 백엔드를 비우면
  Apple Container 기본값을 쓰고 Keeper 파일에 백엔드를 추가하지 않는다.
  TOML에 Kata나 Microsandbox와 함께 저장해도 부팅 단계에서 거절한다.
  서버와 설정 화면은 같은 버전을 사용한다.
- 모드를 바꾸기 전에 Keeper를 일시정지하고 저장한 뒤 다시 시작한다.
  프록시가 열리지 않으면 작업 공간의 `runtime.toml`, Keeper 시작 로그,
  MASC와 같은 소스에서 만든 게스트 shim을 확인한다.
  리스너를 다시 열면 다음 턴이 작업 디스크를 유지한 채 새로 부팅한다.

### 전용 TAP으로 연결할 때

`inherit`를 쓰려면 운영자가 [TAP과 라우팅](https://github.com/firecracker-microvm/firecracker/blob/main/docs/network-setup.md)을 먼저 준비한다.
Keeper마다 겹치지 않는 IPv4 주소와 단일 큐 전용 TAP 하나가 필요하다.
먼저 TAP을 활성화한다. MASC 계정이 `/dev/net/tun`을 읽고 쓸 수 있어야 한다.
TAP에 사용자나 그룹을 지정했다면 해당 계정이 지정한 조건을 모두 만족해야 한다.
추가 권한으로 다른 계정에 지정된 TAP을 사용하지 않는다.
MASC가 호스트의 라우팅이나 방화벽을 바꾸지 않는다.
같은 계정에서 다른 Keeper가 이미 사용하는 TAP을 지정하면 전환을 거절한다.
두 Keeper는 기존 게스트를 유지한다. TAP을 넘길 때는 먼저 기존 게스트를 중지한다.
게스트가 종료되면 커널이 잠금을 푼다. `$store/tap-locks`에 파일이 남아도
TAP을 다시 쓸 수 있다. 게스트가 실행 중일 때는 이 파일을 지우지 않는다.
다른 계정이나 MASC 밖에서 실행한 프로그램은 이 잠금을 공유하지 않는다.
이 경우 장치를 먼저 점유하면 기존 게스트를 내린 뒤 새 부팅이 실패할 수 있다.
`ip tuntap show`와 `ip link show dev fc-worker`로 권한과 상태를 확인한다.
`UP`은 관리자가 켠 상태다. 게스트가 붙기 전에는 `NO-CARRIER`도 보일 수 있다.

```bash
mkdir -p "$store/networks/$workspace"
```

`$store/networks/$workspace/linux-worker.toml`에 실제 TAP 이름과
주소를 적는다. 다음은 호스트 TAP 주소가 `172.20.10.1/30`인 예다.

```toml
tap = "fc-worker"
address = "172.20.10.2/30"
gateway = "172.20.10.1"
```

`runtime.toml`의 `[sandbox] microvm_dns`에 게스트에서 닿는 IPv4
DNS 서버를 적고 Keeper의 `network_mode`를 `"inherit"`로 바꾼다.
TAP, 게이트웨이, DNS가 잘못되면 해당 설정과 호스트 경로를 확인한다.
주소를 공유하거나 실패한 연결을 호스트에서 대신 실행하지 않는다.

## 상태 확인과 장애 진단

```bash
masc-firecracker list --workspace "$workspace" --keeper linux-worker
# 위 출력에서 해당 게스트의 id를 guest에 지정한다.
masc-firecracker inspect --workspace "$workspace" "$guest"
masc-firecracker logs --workspace "$workspace" --tail 30 "$guest"
```

- `list`는 런처가 확인한 게스트와 부팅 세대(`generation`)를 보여 준다.
  `logs`에는 호스트 수명 주기만 남긴다. 콘솔이나 명령 본문은 저장하지 않는다.
- API가 실행 중이어도 vsock 응답이 없으면 커널, `/sbin/masc-init`,
  디스크 순서와 shim 출처를 확인한다. 게스트가 응답하지 않는 동안
  같은 명령을 다른 경로로 다시 보내지 않는다.
  실행을 준비할 때 응답하지 않는 이전 게스트는 작업 디스크를 보존한 채
  교체한다. 교체 직전에 소유자와 부팅 세대를 다시 확인한다.
- API 소켓, 소유 프로세스, 볼륨 잠금이 일치하지 않으면 다른 게스트를
  종료하지 않는다. 동시에 같은 작업 디스크를 연 서버가 있는지 확인한다.
  디스크를 새로 포맷하거나 잠금 파일을 지우지 않는다.
- 서버 시작 시 이전 서버가 남긴 게스트를 확인한다. `masc-firecracker
  orphans --workspace "$workspace"`는 정리 후보를 조회한다. 읽을 수 없는
  기록은 따로 남긴다. 명령 자체는 게스트를 지우지 않는다.
- 관리 중인 Keeper는 MASC에서 중지한다. 직접 중지해야 할 때는
  작업을 먼저 멈추고 `masc-firecracker stop --workspace "$workspace" --generation "$generation" "$guest"`처럼
  관찰한 세대를 지정한다. 중지한 기록과 디스크는 남는다.

## 실제 부팅 시험

GitHub의 수동 `Test` 워크플로에서 `suite`에
`test_keeper_microvm_backend,test_keeper_sandbox_remote_agent_socket`을,
`firecracker`에 `true`를 지정한다. 일회용 Linux x86_64 러너에서
커널과 Firecracker의 SHA-256을 확인하고 새 루트 디스크로 부팅한다.
이 러너에서만 장치를 열기 직전에 접근 권한을 확인한다.
권한이 없을 때만 `sudo setfacl`로 러너 계정에 읽기·쓰기를 허용한다.
장치가 없거나 여전히 열리지 않으면 실패한다.
수동 시험은 `sudo ip`로 전용 TAP 한 개를 만들고 시험 뒤 지운다.
호스트와 게스트는 `192.0.2.0/30`에서 통신한다.
호스트 포워딩과 방화벽은 바꾸지 않는다. 일반 PR에서는 실행하지 않는다.

직접 확인할 때는 **일회용 Linux 계정**과 위에서 만든 커널·루트 디스크를 쓴다.
위 호스트 준비 절차대로 현재 소스의 `masc-firecracker`를 먼저 설치한다.
호스트에 `jq`와 `getent`, 게스트에 `curl`과 iproute2가 필요하다.
동적 링크로 만든 shim이라면 게스트에도 같은 라이브러리가 필요하다.

```bash
opam exec -- dune build bin/main_eio.exe bin/masc_exec_shim.exe test/firecracker/test_firecracker_smoke.exe
bash scripts/firecracker/smoke.sh "$kernel" "$rootfs"
```

위 예시 TOML을 일회용 작업 공간에 설치한다. 첫 프로세스가 파일을 쓰고
게스트를 남긴 채 종료한다. 호스트에서 게스트 상태와 기동 로그를 읽는다.
다음 프로세스가 이전 게스트를 정리하고 같은 작업 파일을 읽는다.
명령과 바이너리 데이터를 보내고 종료 코드를 확인한다.
두 번째 턴이 같은 게스트를 쓰는지 확인한다.
소켓이 끊긴 경우 게스트를 교체하고 작업 파일을 다시 읽는다.
마지막에는 Keeper의 `Write`로 만든 파일을 `Read`와 `Execute`로 확인한다.
대시보드가 읽는 목록에서 부팅 전후의 상태와 CPU·메모리를 확인한다.
이어서 `policy`에서 인증 누락과 허용 목록 밖 요청을 거절하는지 확인한다.
게스트 경로를 다른 Keeper의 프록시로 바꾸면 새 연결과 파일 읽기는 실패한다.
이미 연결한 게스트의 인증값도 다른 프록시에서 거절하는지 확인한다.
운영 프록시에서 사설 주소가 차단되는지 확인한다.
허용 경로의 시험에만 로컬 서버 접속을 허용한 시험용 프록시를 쓴다.
이때 게스트의 요청과 응답 바이트, 목록 갱신과 재시작을 확인한다.
게스트와 작업 디스크는 정리한다. 가져온 시험 이미지 태그는 계정에 남는다.

호스트에 전용 TAP이 이미 있다면 마지막 명령에 TAP 이름과
같은 `/30`의 호스트·게스트 IPv4 주소를 순서대로 덧붙인다.
예를 들어 `bash scripts/firecracker/smoke.sh "$kernel" "$rootfs" fc-test 192.0.2.1 192.0.2.2`다.
이 명령은 해당 TAP을 만들거나 지우지 않는다.
게스트 주소와 기본 경로, DNS 설정 파일과 재부팅 전후 통신을 확인한다.
두 번째 Keeper에 같은 TAP을 지정해서 기존 VM이 모두 유지되는지 확인한다.
첫 VM을 내린 다음 두 번째 VM에서 TAP 통신과 작업 파일을 확인한다.
외부 DNS 질의나 인터넷 연결은 시험하지 않는다.
