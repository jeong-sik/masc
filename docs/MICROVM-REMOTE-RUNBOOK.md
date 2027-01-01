# MicroVM Remote Lane Runbook

MASC가 직접 띄우는 microVM의 운영 절차다. Docker와 SSH까지 비교하려면
[샌드박스 프로필 선택](KEEPER-USER-MANUAL.md#choose-a-keeper-sandbox)을 본다.
운영자가 띄운 Linux VM은 SSH 엔드포인트로 연결할 수 있다.
설정 절차는 [SSH 엔드포인트 런북](operations/ssh-endpoints-runbook.md)을 본다.

## 어느 런타임이 게스트를 주는가

`sandbox_profile = "microvm"` 은 트리가 하이퍼바이저 뒤 게스트에 있다는 뜻이고,
그 게스트를 **누가 주는지는 keeper TOML 이 정한다.**

```toml
sandbox_profile = "microvm"
microvm_backend = "apple_container"   # | "microsandbox" | "nerdctl_kata" | "firecracker"
```

| 값 | CLI | 어디서 |
|---|---|---|
| `apple_container` | `container` | Apple Silicon, macOS 26 이상 (macOS 기본값) |
| `firecracker` | `masc-firecracker` + `firecracker` | Linux/KVM, [이미지와 호스트 준비](guides/FIRECRACKER.md) |
| `microsandbox` | `msb` | macOS · Linux(KVM) · Windows(WHP) |
| `nerdctl_kata` | `nerdctl` + `--runtime io.containerd.kata.v2` | Linux (containerd, Kata가 요구하는 가상화 지원) |

생략하면 macOS 는 `apple_container` 를 쓰고, **그 밖의 호스트는 부팅을 거절한다**
(`microvm_backend_unresolved`). 선언한 것과 다른 격리를 조용히 주지 않는다.

Linux에서 Keeper를 만드는 방법은
[설치 가이드](INSTALL.md#images-and-the-linuxmicrovm-boundary)와
[Kata용 Keeper TOML 예시](KEEPER-USER-MANUAL.md#one-linux-kata-microvm-keeper)에 있다.

### 백엔드별 부팅과 작업 볼륨 계약

백엔드마다 작업 볼륨과 네트워크 지원 범위가 다르다. Firecracker의 디스크 준비와 부팅은 [전용 가이드](guides/FIRECRACKER.md)를 따른다.

| 값 | 부팅 결과 | 작업 볼륨·격리 동작 |
|---|---|---|
| `apple_container` | 뜬다 | sparse ext4 작업 볼륨(`masc-keeper-ws-<작업 공간 해시>-work-<keeper>`)과 부팅마다 새로 만드는 빌드 볼륨(`masc-keeper-ws-<작업 공간 해시>-build-<keeper>`)을 붙인다. 그 작업 볼륨이 없고 옛 이름(`masc-keeper-work-<keeper>`)의 볼륨이 있으면 그 작업 볼륨을 붙이되, 표식에 다른 작업 공간이 적혀 있으면 켜지 않고 운영자에게 묻는다(아래 「볼륨을 묻는 때」). 빌드 볼륨은 이때도 작업 공간 이름이 든 것을 쓴다. Keeper 해산 시 소유권을 확인할 수 없으면 볼륨 자동 삭제를 건너뛴다 |
| `nerdctl_kata` | 뜬다 (`network_mode = "none"` 또는 `"inherit"`) | `nerdctl volume create` + `inspect` 로 호스트 관리형 디렉터리 볼륨을 확인해 붙인다 (`capacity_enforced=false; host filesystem capacity applies`). `network_mode = "policy"` 는 지원하지 않는다 |
| `microsandbox` | `microvm_constraint_unexpressible` | 작업 볼륨(`msb volume create --kind dir`)은 준비되지만, `msb 0.6.16` 에 `--cap-drop` 과 `--read-only` 가 없어 프로필이 요구하는 격리 플래그를 줄 수 없으므로 부팅을 거절한다 |
| `firecracker` | Linux/KVM에서 커널과 ext4 이미지로 부팅 | 작업 공간과 Keeper별로 ext4 작업 디스크를 보존한다. 명령과 파일은 vsock으로 주고받는다. 기본값 `none`은 외부 연결을 차단한다. [`policy`](operations/egress-policy-runbook.md)는 vsock으로 Keeper 전용 프록시에 연결한다. `inherit`에만 전용 TAP이 필요하다 |

#### Apple·Kata·microsandbox의 볼륨 이름과 정리

Firecracker는 [작업 공간과 Keeper별 작업 디스크](guides/FIRECRACKER.md)를 사용한다. 아래 주의 사항은 컨테이너 볼륨을 쓰는 세 백엔드에 적용된다.

옛 이름의 Apple 볼륨과 다른 백엔드의 볼륨 이름에는 작업 공간이 포함되지 않는다. 같은 런타임 저장소에서 서로
다른 작업 공간의 Keeper가 같은 이름을 쓰면 같은 작업 볼륨을 재사용할 수 있다. Apple에서는 표식에 다른 작업
공간이 적혀 있을 때 묻고, 다른 백엔드는 묻지 않는다.
옛 이름의 Apple 빌드 볼륨(`masc-keeper-build-<keeper>`)은 붙이지도 지우지도 않으므로 디스크에
남는다. 실행 중인 게스트 목록이 비어 있어도 중지된 Keeper의 소유권을 알 수
없다. Apple 볼륨 자동 정리는 소유권 확인 기능이 생길 때까지 건너뛰며, 남은 볼륨은
디스크를 차지할 수 있다.

옛 이름의 볼륨(`masc-keeper-work-<keeper>`, `masc-keeper-build-<keeper>`)을 손으로 지우기 전에는
같은 런타임을 쓰는 **모든 작업 공간**에서 누가 쓰는지 확인한다. 멈춘 Keeper도 포함한다.
실행 중인 게스트나 등록된 Keeper의 목록만으로는 알 수 없다. 누구의 것인지 분명하지 않으면
지우지 않는다. 지운 볼륨은 되돌릴 수 없다.

이 표는 **이미지가 그 런타임 저장소에 있을 때** 나오는 답이다. 부팅은
이미지 확인 → 작업 볼륨 → 부팅 argv 순서로 가기 때문에, 이미지가 없으면 위
문구 대신 `microvm_image_missing` 이 먼저 나온다. `msb` 는 `msb image list
--format json`, `nerdctl` 은 `nerdctl images` 로 각자 저장소를 확인한다.
런타임마다 이미지 저장소가 따로라서, Docker 로 빌드해 둔 이미지는 셋 중
어디에도 보이지 않는다.

`network_mode = "inherit"` 인 게스트에서 호스트 `/etc/resolv.conf` 가 루프백(`127.0.0.1`, `::1`), 링크 로컬, 미지정 주소만 담고 있으면 게스트 안에서 DNS 해석이 실패하므로 부팅을 거절한다. 이 경우 `runtime.toml` 의 `[sandbox] microvm_dns` 에 게스트에서 도달 가능한 업스트림 DNS 서버 하나를 지정한다 (#43254).

전에는 셋 다 Apple `container` 로 떴기 때문에 `microsandbox` 라고 적은 keeper 의
게스트를 `msb stop` 으로 내리려 하면 `sandbox not found` 가 났고, 실제로 떠 있는
게스트는 아무도 못 치웠다. 지금은 부팅이 선언된 런타임을 그대로 따라가고, 조건을
만족하지 못하면 부팅을 거절한다.

이 문서의 나머지 명령과 볼륨 절차는 `apple_container` 기준이다. 다른 백엔드는
CLI 문법과 볼륨 동작이 다르므로 `container` 만 다른 이름으로 바꿔 실행하지 않는다.

---

아래는 Apple `container` 게스트 기준의 운영
절차. 게스트는 호스트 playground 를 마운트하지 않는다. 트리는 게스트가
마운트한 ext4 볼륨(`/masc-work`)에 있고, 명령은 호스트가 게스트의 첫 프로세스로
떠 있는 `masc-exec-shim --serve` agent 소켓(`<base>/.masc/microvm/agent/`)으로
넣어 준다. OpenSSH 엔드포인트와 같은 프로토콜, 다른 전송이다.

#### 볼륨을 묻는 때 (`apple_container`)

이 절과 아래의 복사·선택·개별 삭제 절차는 `masc_sandbox_volume_choose_again`과
`masc_sandbox_old_volumes`를 갖춘 서버에 적용한다. 0.92.0과 0.93.0에는 두 도구가 없다.
그 두 버전에서 부팅이 멈추면 [업그레이드 안내의 볼륨 확인 절차](guides/upgrade-0.91-to-0.92.ko.md#apple-container의-볼륨)를 따른다.

어느 볼륨으로 켜야 하는지 masc가 정할 수 없으면 게스트를 켜지 않고, 그 Keeper의 질문이 보이는 곳에
질문을 하나 올린다. 답할 때까지 샌드박스 명령은 `microvm_volume_choice_waiting`으로 끝난다.
Keeper의 턴과 대화는 이어진다.

| 언제 | 고를 답 |
|---|---|
| 옛 이름의 볼륨에 다른 작업 공간이 적혀 있다 | 복사, 새로 시작, 그대로 쓰기 |
| 작업 공간 폴더를 옮겼다 | 복사, 새로 시작 |
| 같은 이름의 지운 Keeper가 쓰던 볼륨이 남아 있다 | 이어 쓰기(폴더도 옮겼으면 복사), 새로 시작 |
| 복사가 끝나지 않았다 | 다시 복사, 새로 시작, 그대로 쓰기(폴더를 옮겼으면 뺀다). 원본이 없으면 새로 시작만 |
| 쓰던 볼륨이 없다 | 새로 시작. 볼륨을 되살리면 답하지 않아도 켜진다 |

옛 이름의 작업 볼륨(`masc-keeper-work-<keeper>`)을 그대로 함께 쓰면 서로의 파일을 바꾸거나 지울 수 있다.
새로 시작하면 작업 폴더가 빈 볼륨을 쓴다. 복사를 고르면 같은 볼륨을 쓰는 다른 게스트를 먼저 끄고
복사본을 보관할 디스크 공간을 확보한다. 복사는 답한 뒤 그 Keeper의 첫 샌드박스 명령에서 시작한다. 복사하는 동안 명령은
`microvm_volume_copying`으로 끝난다. 복사가 끝나도 Keeper를 따로 깨우지 않으며, 다음 샌드박스 명령에서 복사본으로 켜진다. 복사가 실패하면 까닭을 적은 새 질문이 올라온다. 어느 답이든
원본 볼륨은 지우지 않는다.

답은 나중에 바꿀 수 있다. 운영자 도구 `masc_sandbox_volume_choose_again`에 Keeper 이름을 주면 지금 볼륨을
계속 쓸지, 복사할지(옛 이름의 볼륨일 때), 남아 있는 다른 볼륨으로 바꿀지, 새로 시작할지 묻는다. Keeper는
답을 기다리지 않고 지금 볼륨으로 일하며, 답은 샌드박스가 다음에 켜질 때 적용된다. 바로 적용하려면
`masc_keeper_sandbox_stop`으로 끈다. 두 볼륨의 파일을 합치지는 않는다.

여기서 복사를 고르면 복사가 끝날 때까지 샌드박스 명령은 `microvm_volume_copying`으로 끝난다. 복사가
실패하거나 도중에 서버가 꺼지면 까닭을 적은 질문이 올라온다. 작업 볼륨 목록을 읽지 못하면 질문과 복사 기록을
함께 남긴다. 다음 부팅에서 복사 도우미를 멈춘 뒤에도 원본이 보이면 덜 된 복사본을 정리하고 원본으로 계속
일한다. 원본이 사라졌다면 새로 시작할지, 덜 된 복사본을 남길지 묻는다. 먼저 파일을 복구해야 한다면
답하기 전에 원본부터 찾는다.

#### 선택한 볼륨과 되돌리기

같은 이름의 Keeper가 볼륨을 함께 썼다면 다른 작업 공간의 Keeper도 먼저 멈춘다.
0.91.0은 `-copy-`와 `-new-`가 든 이름을 찾지 못한다. 0.92.0과 0.93.0은 번호가 붙은 `-new-` 볼륨을 알지만
복사본을 고르는 기능은 없다. 되돌린 동안 한 일과 복사본에서 한 일은 합쳐지지 않는다.
되돌릴 계획이 남아 있으면 원본을 보존한다.

아래 표는 같은 Keeper와 작업 공간을 유지한 채 버전을 바꾼 경우다.

| 선택한 작업 볼륨 | 0.91.0으로 되돌리면 | 선택 기능이 있는 버전으로 다시 올리면 |
|---|---|---|
| 옛 이름의 볼륨을 복사했다 | 기본 작업 볼륨이 없으면 원본으로 켜진다 | 복사본으로 켜진다. 되돌린 동안 원본에 쓴 파일은 거기에 남는다 |
| 폴더를 옮겨 복사했다 | 옛 이름의 볼륨이나 빈 볼륨으로 켜질 수 있다 | 복사본으로 켜진다 |
| 함께 쓰던 볼륨에서 한쪽만 복사해 나갔다 | 원본을 다시 함께 쓸 수 있다 | 나간 쪽은 복사본으로 켜진다 |
| 복사 중에 멈췄다 | 남은 원본을 쓸 수 있다 | 복사를 다시 할지 묻는다. 나중에 고른 복사였다면 원본을 확인한 뒤 그 볼륨으로 계속 일한다 |
| 빈 볼륨으로 시작했다 | 기본 이름이면 이어 쓴다. 번호가 붙었으면 기존 기본 볼륨이나 옛 이름의 볼륨을 쓸 수 있다 | 새로 시작한 볼륨으로 켜진다 |
| 함께 쓰기로 했다 | 함께 쓴다 | 다른 작업 공간이 추가되면 다시 묻는다 |
| 나중에 다른 볼륨을 골랐다 | 기본 작업 볼륨이 있으면 그것으로, 없으면 옛 이름의 볼륨으로 켜질 수 있다 | 마지막으로 고른 볼륨으로 켜진다 |
| 복사한 뒤 원본을 지웠다 | 찾을 수 있는 볼륨이 없으면 빈 볼륨으로 켜진다 | 복사본에 남은 파일을 이어 쓴다 |

같은 이름으로 다시 만든 Keeper라면 질문에 옛 볼륨을 이어 쓰는 보기가 있는지 확인한다.
이미 빈 볼륨으로 켜졌다면 `masc_sandbox_volume_choose_again`의 `keeper`에 이름을 넣는다.
**볼륨 …로 바꾼다**에서 옛 볼륨의 이름을 확인해 고른다.
선택지에 없다면 원본과 기록을 보존하고 아래 절차로 확인한다.

#### 작업 볼륨 기록이 맞지 않을 때 (`apple_container`)

주 기록과 보존 파일을 모두 잃어도 오류가 나지 않을 수 있다. 이 작업 공간에 그 Keeper의 번호 볼륨
(`-new-`, `-copy-`)도 없으면 처음 켜는 경우와 구별할 수 없다. 옛 이름의 볼륨으로 바꿔 썼더라도
기본 작업 볼륨이 남아 있으면 그 볼륨으로 켜진다. 따로 보관한 원본이 이 기본 볼륨이라면
Keeper를 제거할 때 원본도 지울 수 있다.

기록을 잃었거나 `microvm_volume_record_unreadable`이 나오거나 기록에 없는 번호 볼륨이 보이면
부팅과 제거 전에 다음 순서로 확인한다.

1. 해당 Keeper의 부팅·제거·복사를 멈추고 같은 저장소를 쓰는 다른 서버에서도 변경이 없는지 확인한다.
   `container list --all --format json`과 `container volume list --format json`으로 멈춘 게스트까지 확인한다.
   남아 있는 기록과 보존 파일을 원본 그대로 별도 위치에 백업한다. 기본 위치는
   `<base>/.masc/microvm/volumes/apple_container/<keeper>.json`과 `<keeper>.json.kept`다.
2. 백업의 `workspace`와 `earlier_paths`, `used.keeper_created_at`을 실제 작업 공간과 Keeper 생성 시각에
   맞춰 본다. `used.volume`, `copying_to`, `leftovers[].volume`을 목록의 전체 이름과 대조한다.
   `-new-<번호>-`는 새 작업 볼륨이고 `-copy-<번호>-`는 복사 대상이다. 번호나 파일 시각으로 완료 여부를
   정할 수 없다. `container volume inspect <이름>`으로 각 볼륨을 확인한다.
3. 주 기록이 사라지거나 손상됐으면 마지막으로 쓰기를 마친 **같은 Keeper의 주 기록**을 백업에서
   `<keeper>.json`으로 복원한다. 같은 시점의 보존 파일도 함께 복원한다. `.kept`는 주 기록보다 먼저
   쓰이므로 첫 쓰기가 중단됐을 수도 있고, 이전 버전에서 Keeper를 지운 뒤 남았을 수도 있다.
   보존 파일만 남았다면 마지막으로 적용된 기록과 일치한다고 별도 백업 등으로 확인한 경우에만
   `<keeper>.json.kept`를 같은 폴더의 `<keeper>.json`으로 복사하고 보존 파일은 남긴다.
4. 이전 Keeper가 지워졌거나 첫 기록이 저장되기 전에 중단됐고, 이 Keeper의 작업 볼륨·복사본·이전 경로의
   파일이 남지 않았다고 확인한 경우에만 홀로 남은 `<keeper>.json.kept`를 기록 폴더 밖의 백업으로 옮긴다.
   소유나 기록을 확인할 수 없으면 두 파일과 볼륨을 모두 보존한 채 복구를 진행한다. 부팅을 통과하려고
   번호 볼륨을 지우거나 빈 기록을 만들지 않는다.
5. 복원 후 한 번 부팅해 고른 볼륨과 필요한 파일을 확인한다. 옛 작업 볼륨의 정리는 아래의 개별 삭제
   절차를 따른다. 일반 정리 도구 `masc_sandbox_volume_gc`는 빌드 볼륨만 지운다.

#### 옛 볼륨 지우기 (`apple_container`)

masc는 더 쓰지 않는 작업 볼륨을 스스로 지우지 않는다. 운영자 도구 `masc_sandbox_old_volumes`가 목록을 보여
주고, 운영자가 고른 것만 지운다. 대시보드의 디스크 탭(「MicroVM 볼륨」 줄)과 TUI의 샌드박스 요약에는
이 작업 공간의 Keeper가 떠난 볼륨의 수와 크기가 보인다. 서버가 켜지고 조금 뒤에, 그다음부터 여섯 시간마다 읽은 값이라서,
지운 직후에는 줄어들지 않는다. 볼륨 기록만 보고 센 수라서 다른 작업 공간이 아직 쓰는 옛 볼륨도 들어가고, 기록이 생기기 전에
지운 Keeper의 볼륨은 빠진다. 지울 수 있는지는 도구로 확인한다.

1. 인자 없이 부르면 옛 볼륨마다 크기, 적힌 작업 공간, 지울 수 있는지(`can_delete`), 못 지우면 까닭
   (`obstacles`)이 나온다.
2. `delete`에 볼륨 이름을 주면 그것만 지운다. 지우기 직전에 다시 확인해서, 그사이 쓰는 곳이 생겼으면
   지우지 않고 `held`라고 답한다.
   옛 이름의 빌드 볼륨은 작업 볼륨과 함께 적는다. 작업 볼륨만 적으면 지우지 않는다.
3. 적힌 작업 공간의 폴더가 없으면(`folder_missing`) 볼륨을 지울 수 없다. 외장 디스크가 빠져 있어도 그렇게
   보이기 때문이다. 폴더를 옮기기 전에 쓰던 볼륨에는 옛 경로가 나온다. 다시 오지 않을 작업 공간이면
   `volume`과 `gone_workspace`에 볼륨 이름과 그 경로를 준다. 이후 목록을 읽거나 삭제할 때 폴더가 돌아왔으면
   그 표시를 거둔다. 부팅 중 옛 공유 볼륨을 쓸지 판단할 때도 마찬가지다. 표시를 거두지 못하면
   새 질문을 내거나 부팅하지 않는다. 0.92.0이나 0.93.0이 점유만 해제했다면 폴더가 없어도 그 표시를 거둔다.
   복사나 Keeper 제거로 떠난 기록은 그대로 둔다.
   옛 공유 볼륨에 적힌 경로가 지금 작업 폴더를 가리키는 링크라면 지금 폴더의 기록으로 판단한다.
   이때는 `gone_workspace`로 확인할 수 없다. 없다고 확인한 점유 경로를 읽을 수 없다면
   옛 공유 볼륨을 확인하는 부팅도 `microvm_volume_unknown`으로 멈춘다. 경로의 권한이나
   순환 링크를 바로잡은 뒤 목록을 다시 읽고 부팅한다.
   표시를 거둔 뒤 디스크를 다시 분리해도 새로 확인하기 전까지 삭제를 보류한다.
   디스크를 다시 꽂았다면 연결한 채로 목록을 부른다. 표시를 거두지 못하면 그 Keeper와 까닭이
   `still_marked_gone`에 나온다. 다른 게스트가 사용 중이어서 표식을 읽지 못했거나 철회가 실패했다면
   원인을 해소한 뒤 폴더가 보이는 동안 목록을 다시 부른다.
   0.92.0이나 0.93.0으로 돌아가 같은 경로를 다시 쓸 때는 **점유를 놓은 뒤 다시 쓰기 전에** 새 버전으로
   목록을 읽어 철회가 끝났는지 확인한다. 그 사이에 한 번도 읽지 못하면 예전 점유와 새 점유를 구별할 수 없다.
4. 같은 이름의 Keeper가 이 작업 공간에 있고 업그레이드 뒤 샌드박스를 켠 적이 없으면
   (`keeper_may_start_on_it`) 지울 수 없다. 그 Keeper가 이 볼륨으로 켜질 수 있다. 비우려면 그 샌드박스를 켠
   뒤 `masc_sandbox_volume_choose_again`에서 「새로 시작한다」를 고르고, 새 볼륨으로 켜진 뒤에 지운다. Docker나
   SSH를 쓰는 Keeper는 켜도 볼륨 기록이 생기지 않는다. 다른 작업 공간이 쓰지 않는 것을 확인하고 `container volume delete`로
   직접 지운다.

작업 공간이 하나도 적혀 있지 않은 볼륨은 누가 쓰는지 알 수 없어 지우지 않는다. 적힌 작업 공간이 모두
떠났더라도, 적히지 않은 작업 공간이 쓰고 있을 수 있다. 지운 볼륨의 파일은 옛 버전으로 되돌려도 돌아오지
않는다. 볼륨마다 지웠는지가 서버 로그에 남는다. 목록을 읽거나 지우는 동안에는 이 서버의 Keeper가 켜지지
않고 기다린다.

### Apple에서 임시 작업 공간 두 곳으로 복사와 복귀 확인하기

일반 CI는 기존 볼륨 인수와 허용 범위 밖의 삭제를 막고, 시험과 정리가 함께 실패할 때 두 오류가
모두 남는지 확인한다. GNU 도구가 있는 환경에서는 권한만 바뀐 복사본도 거부하는지 검사한다.
실기 시험은 Keeper 서버를 실행하는 일반 사용자로 실행한다. `image`에 Apple에 이미 설치한
샌드박스 이미지 태그를 지정한다.
공유 Mac에서는 다른 검증이 없고 호스트 CPU 유휴율이 80% 이상일 때 한 번만 실행한다.

```sh
agent-check -- dune exec -j 1 test/keeper_microvm_volume_guest/test_keeper_microvm_volume_guest.exe -- --apple-image "${image:?설치된 샌드박스 이미지 태그를 지정하세요}"
```

시험은 같은 Keeper 이름으로 임시 작업 공간 둘을 만든다. 첫 공간에서 옛 볼륨을 쓰는 동안에는
삭제가 막혀야 한다. 복사 대상에 일부 파일만 남았을 때 복사를 끊고 부팅 절차를 다시 호출한다.
미완성 복사본을 지우기 전에 복구 질문이 저장됐는지, 한 번 더 부팅해도 같은 질문 하나만
남고 원본에서 계속 일하는지 확인한다. 임시 작업 공간의 질문 저장소에 복사하겠다는 시험용
답을 기록한다. 부팅 절차가 예약한 복사 작업을 한 번 실행한 뒤 새 게스트를 띄워 두 공간의
파일이 섞이지 않았는지 검사한다. 시험용 작업 폴더를 준비할 때만 소유자를 바꾸는 권한을 준다. Keeper 파일은
서버를 실행하는 사용자의 UID와 GID로 읽고 쓴다. 원본과 복사본에서 폴더(0700)와 파일(0640)의
소유자와 권한을 확인한다. 옛 볼륨만 지정해 지운 뒤에도 복사본과 다른 공간의 파일을 다시 읽는다.

부팅 때 고를 볼륨은 `for_boot`으로 확인한다. 중단은 대상 생성 직후에 시험 코드가 일으킨다.
실행 중인 도우미 강제 종료, 서버 프로세스 재시작, 운영자 화면을 통한 답변 전달과 옛 버전 재설치는 별도로 확인해야 한다.
시험은 시작할 때 출력한 세 이름 중 이번에 생성이 확인된 것만 정리한다. 생성 결과가 불분명하거나
정리에 실패하면 출력한 이름과 Apple 목록을 대조한다. 이름이 같다는 이유로 직접 지우지 않는다.

## 계약: 호스트에 필요한 것

| # | 항목 | 없으면 |
|---|------|--------|
| 1 | Apple은 `container` CLI 1.3+와 실행 중인 container system. Linux는 `nerdctl`, 실행 중인 containerd, `io.containerd.kata.v2`를 제공하는 Kata shim | `microvm_cli_unavailable` / `microvm_image_probe_failed` |
| 2 | Keeper의 `sandbox_image` 이름으로 선택한 런타임의 빌드가 이미지 목록(`<base-path>/.masc/config/sandbox-image-builds.toml`)에 등록되어 있고, 태그가 그 런타임의 이미지 저장소에 있음 | 목록에 없으면 `sandbox_image_unresolved`, 저장소에 없으면 `microvm_image_missing` |
| 3 | 게스트 CPU에 맞는 정적 shim이 `<base>/.masc/microvm/shim/masc-exec-shim`에 있고 실행 가능. `masc-exec-shim.sha256`이 있으면 부팅 전에 해시를 대조함 | shim이 없으면 `microvm_shim_missing`, 해시가 다르면 `microvm_shim_hash_mismatch`, 서버와 소스 신원이 다르거나 없으면 `microvm_shim_other_source`. 마지막 경우 기존 게스트의 상태도 건드리지 않음 |
| 4 | 디스크 여유. Apple 작업 볼륨은 runtime.toml의 `[sandbox] microvm_work_volume_size` (기본 256g, sparse)를 상한으로 쓰고, Kata 작업 볼륨은 호스트 파일시스템의 용량을 씀 | `microvm_work_volume_create_failed` |

shim 설정(`masc-exec-shim.conf`)은 서버가 시작할 때 이미지마다 하나씩
`<base>/.masc/microvm/shim-config/<이미지>/`에 쓴다. 게스트는 자기 이미지의
디렉터리만 `/opt/masc-exec-shim-config`에 읽기 전용으로 붙인다. 그래서
`MASC_EXEC_SHIM_CONFIG`는 어느 게스트에서나
`/opt/masc-exec-shim-config/masc-exec-shim.conf`다. 설정을 shim 디렉터리 밖에 두는
이유는 shim 디렉터리를 모든 게스트가 통째로 붙이기 때문이다.
시작 실패 뒤 shim을 설치하면 다음 endpoint 접속에서 다시 준비한다. 실행 중
호스트 설정 파일이 사라지면 다음 endpoint 접속이나 캡처한 Read 전에 기존 파일을
덮어쓰지 않는 방식으로 다시 만든다. 예상과 다르거나 읽을 수 없는 파일은 보존하고
그 이미지 이름과 함께 오류를 낸다. 이미지 하나의 파일만 틀려도 모든 게스트가 거절된다.
호스트의 복구는 guest 마운트나 guest UID의 읽기 성공을 보증하지 않는다.
미확정 게시를 정리하는 중 `microvm_shim_config_sync_failed`와 `owner_mismatch`가
나면 그 이미지의 설정 디렉터리와 정본 설정의 소유자·권한을 확인한다. 이 동기화는 서버의 유효 UID가
소유한, 다른 사용자에게 쓰기 권한이 없는 디렉터리와 단일 링크 설정 파일을 요구한다.
내용은 `remote_root=/masc-work`, `path=<이미지의 PATH>`,
`env_allowlist=GIT_CONFIG_GLOBAL`,
`read_roots=<이미지의 toolchain root>`, `write_roots=/masc-build` 다. `path=` 와
`read_roots=` 는 `config/sandbox-images.toml` 의 이미지 항목(`path`, `read_roots`)에서
온다. 이미지에 읽기 root 가 없으면(`read_roots = []`) `read_roots=` 줄을 쓰지 않는다.
두 root 는 guest 의 Effect 상자가 work root 밖에 여는 것이다. `path=` 의 항목이 시스템
읽기 root 나 `read_roots=` 아래에 없으면 shim 이 설정을 거절한다. `write_roots=` 는
build volume 이 없는 backend 에서는 열 것이 없어 요청을 막지 않는다. `scratch_root=` 는
쓰지 않는다. shim 은 그 줄이 없으면 `/tmp` 를 쓰고, 부팅은 거기에 tmpfs 를 올린다.
한 상수를 양쪽이 같이 읽는다.
서버와 shim 은 따로 배포되므로 한 버전 차이는 서로 참는다. 단, 이 줄 다섯을
읽는 shim(`read_roots`·`write_roots` 를 아는 것)과 그 줄을 쓰는 서버는 같은 창에
교체한다. 새 서버와 옛 shim 이면 shim 이 모르는 키 때문에, 옛 서버와 새 shim 이면
`read_roots` 없는 `path=` 때문에 guest 요청이 전부 거절된다. 이미 떠 있는 guest 도
같은 설정 파일을 읽으므로 서버를 멈춘 뒤 둘을 바꾸고 시작한다. 서버는 첫 실행 전에
shim 을 `--probe` 해서 그 shim 이 말하는 프로토콜 major(v2 또는 v3)로 프레임을
보내고, shim 은 받은 major 로 답한다. 다만 probe 에 `effect_box` 가 없는
shim(v2 shim 과 v0.83.17 이하의 shim)에는 Effect 명령을 보내지 않고
`microvm_remote_effect_box_missing` 으로 거절한다. shim 은 모르는 설정 키를
거부하므로, 서버가 설정에 쓰는 키를 늘리는 릴리즈는 이 줄 다섯처럼 같은 창에
교체한다. 두 major 밖의 shim 만 `remote_shim_version_skew` 로 거부된다.
microVM 게스트 agent 인 shim 에는 이 참음이 없다. shim 이 서버와 같은 소스에서
빌드되지 않았으면 한 commit 차이여도 `microvm_shim_other_source` 로 거절된다(아래
shim 설치 절).

shim 이 서버와 다른 소스에서 나온 것이면 서버는 `remote_shim_outdated` WARN 을
남기고 계속 돈다. 그 줄에는 이 호스트에서 바꿀 파일 경로가 적혀 있다
(`<base>/.masc/microvm/shim/masc-exec-shim` 과 옆의 `.sha256`). 바꾸는 방법은 아래
"shim 받기"다. SSH 엔드포인트용 `masc-exec-ssh-bootstrap` 은 게스트에 쓰지 않는다.
Firecracker는 부팅할 때 이 디렉터리에서 shim을 읽어 세대별 읽기 전용 디스크에
넣는다. 새 버전 적용에는 게스트 재기동이 필요하다.
컨테이너 기반 게스트는 디렉터리를 마운트하고 요청마다 그 shim을 실행한다.
Apple 게스트에서는 게스트 agent 가 요청마다 그 경로의 shim 을 띄우고
(`Keeper_sandbox_remote.Agent_socket`, `Keeper_sandbox_remote.carrier` 의 `Guest_agent`),
`nerdctl_kata`·`microsandbox` 게스트에서는 서버가 요청마다 exec 로 띄운다
(`Keeper_sandbox_remote.Exec_per_request`, `Local_process`). 그래서 켜져 있는 게스트도
다음 요청부터 새 shim 을 쓴다. Apple 게스트의 agent 자신은 부팅 때의 바이너리로 남는다.
다만 서버는 probe 답을 프로세스가 사는 동안 들고 있고
게스트는 다시 probe 하지 않는다. 그래서 `keeper_lane_status` 의 `shim_source` 와 이
WARN 은 서버를 다시 띄운 뒤에야 새 shim 을 반영한다. 답에 `effect_box` 가 없던
shim 만 Effect 명령마다 다시 probe 하므로, 바꾸면 재시작 없이 풀린다.

바이너리와 `.sha256` 은 파일 두 개라, 하나만 바뀐 순간에 부팅하는 게스트는
`microvm_shim_hash_mismatch` 로 한 번 거절된다. 둘 다 같은 디렉터리의 임시 이름으로
받아 놓고 `mv` 두 번으로 바꾸면 그 순간이 가장 짧다.

게스트가 마운트하는 것: GitHub identity 스냅샷, 작업 볼륨(위 표의 이름 →
`/masc-work`), shim 디렉터리(읽기 전용, `/opt/masc-exec-shim`), 자기 이미지의
shim 설정 디렉터리(읽기 전용, `/opt/masc-exec-shim-config`), 그리고
메모리 파일시스템 `/tmp`(`--tmpfs /tmp`). 마지막 것은 관측 상자가
쓰는 스크래치 자리다. 루트는 읽기 전용이라 이게 없으면 상자 안의 명령은 아무
데도 쓸 수 없다. 크기는 커널 기본값(게스트 메모리의 절반, 기본 게스트에서
551M 실측)이고 게스트가 내려가면 사라진다. 그게 전부다.

## shim 받기

shim 은 서버 릴리즈의 자산이고, 설치기가 놓는다. 릴리즈마다
`masc-exec-shim-linux-arm64` 와 `masc-exec-shim-linux-amd64` 가 서버 바이너리
옆에 올라오고, 릴리즈 워크플로가 같은 아키텍처의 러너에서 정적으로 빌드해
`--probe` 까지 확인한 것이다. Apple Silicon과 Linux ARM64 게스트는 `arm64`,
x86-64 Kata 게스트는 `amd64`를 쓴다. shim 이 정적으로 링크한
OCaml 패키지와 musl 의 라이선스 고지는 같은 릴리즈의
`masc-exec-shim-licenses-linux-<arch>.tar.gz` 에 들어 있다.

`scripts/install.sh` 가 서버 바이너리와 같은 태그의 shim 을
`<base>/.masc/microvm/shim/masc-exec-shim` 에 놓고, 옆에 릴리즈 `SHA256SUMS` 의
해시를 `masc-exec-shim.sha256` 으로 남긴다. 부팅은 그 두 파일을 맞춰 보고,
다르면 `microvm_shim_hash_mismatch` 로 거절한다. 따로 할 일은 없다. microvm
keeper 를 돌리지 않는 호스트는 `--no-guest-shim` 으로 건너뛴다.
같은 버전이 이미 깔려 있으면 설치기는 shim 도 그대로 둔다. shim 만 다시 받으려면
`scripts/install.sh --version vX.Y.Z --force --base-path <workspace>` 로 돌린다.

로컬 빌드 설치는 작업 공간 shim 의 소스 신원이 새
서버와 다르고 CI 산출물을 지정하지 않았으면 설치가 서버를 바꾸기 전에 같은 checkout 에서
shim 을 다시 빌드한다(아래 「직접 빌드」). 릴리즈 shim(sidecar 가 있는 shim)도 같다.
이때 옛 sidecar 는 지운다. 옛 바이트의 sha256 이라서, 남기면 서버가 새 shim 을
`microvm_shim_hash_mismatch` 로 거절한다. 신원이 이미 같은 shim 은 sidecar 와 함께 그대로 둔다.
단 그 sidecar 가 shim 의 sha256 을 적고 있지 않으면 sidecar 를 지운다(손으로 shim 만 바꿔 넣은 경우).
microVM Keeper 를 돌리지 않는 workspace 는 shim 이 필요 없다. 다시 빌드할 수 없으면
(Mac 에 Apple Container, Linux 에 Docker 가 없음)
`masc-exec-shim` 을 지우고 설치한다.
checkout 에서 고친 서버·shim 을 microVM 에 배포할 때는
`scripts/install-local-build.sh` 를 돌린다. 위에 적은 대로 신원이 다른 shim 을 다시 빌드한다.
빌드가 끝났으면 `--skip-build` 를 붙인다. shim 이 없는 workspace 에 새로 놓지는 않는다.
workspace 에 shim 이 있는데 빌드한 서버(`main_eio.exe`)에서 소스 신원을 하나로 읽지 못하면
아무것도 설치하지 않고 멈춘다.

### CI에서 만든 shim으로 소스 설치

GitHub Actions의 **Manual probe artifacts**에서 `exec-shim-linux-arm64` 또는
`exec-shim-linux-amd64`를 고르고 서버를 빌드할 커밋 전체를 `candidate_sha`로
지정한다. 성공한 실행의 산출물을 받는다. Mac에서 Docker를 시작할 필요가 없다.

```bash
# run_id는 위에서 확인한 Actions 실행 번호다.
attempt=$(gh run view "$run_id" -R jeong-sik/masc --json attempt --jq .attempt)
gh run download "$run_id" -R jeong-sik/masc -n "exec-shim-linux-arm64-$commit-attempt-$attempt" -D "$bundle"
scripts/install-local-build.sh --from "$commit" --base-path "$base_path" --guest-shim-artifact "$bundle"
```

`bundle`에는 `SHA256SUMS`와 바이너리가 들어 있는 디렉터리를 전달한다.
`--from`에 지정한 커밋에 이 옵션을 지원하는 설치기가 포함되어 있어야 한다.
설치기는 기존 shim의 게스트 아키텍처를 쓰고, 첫 설치에는 호스트 아키텍처를 쓴다.
복사한 shim의 SHA-256, ELF 아키텍처와 서버 소스 신원이 일치하면 바이너리와 체크섬을
설치한다. 파일이나 체크섬이 없거나 검증이 실패하면 서버를 교체하지 않는다.

### 수동 설치와 롤백

릴리즈 shim 을 그 릴리즈의 자산으로 되돌리는 일은 릴리즈 설치기가 한다
(`scripts/install.sh --version vX.Y.Z --force --base-path <workspace>`).
릴리즈 설치기는 shim 만 바꾸지 않는다. prefix 에 깔린 서버도 그 릴리즈로 바꾼다.

켜져 있는 게스트는 다음 요청부터 새 shim 을 쓴다. 서버는 옛 shim 이 probe 에 답한
릴리즈와 기능 목록을 다시 띄울 때까지 들고 있다.

설치기 없이 자산만 바꿔 넣을 때는 sidecar 도 같이 바꾼다. 안 바꾸면 다음 부팅이
옛 해시와 새 바이너리를 보고 거절한다.

서버가 shim 을 찾는 자리는 `<base path>/.masc/microvm/shim` 이다
(`Config_dir_resolver.microvm_shim_dir`). 아래 명령은 그 경로를 셸 변수 `base_path`
에서 만든다 — 서버를 띄울 때 준 `--base-path` 와 같아야 하고, 다르면 shim 을 깔아도
서버가 못 찾는다. 수동 설치와 빌드 예시는 arm64 기준이다. x86-64 Kata 게스트에는 아래
자산 이름과 빌드할 때의 `--arch`를 모두 `amd64`로 바꾼다.

```bash
shim_dir="${base_path:?set it to the --base-path the server runs with}/.masc/microvm/shim"

# 서버와 같은 태그의 자산을 홈 폴더에 받는다. 임시 폴더(/tmp)에는 Keeper 의 명령도 쓸 수 있다.
# --clobber 는 지난번에 받은 파일을 덮어쓴다. 없으면 받지 않고, 아래 줄이 옛 shim 을 깐다
gh release download vX.Y.Z -R jeong-sik/masc -p masc-exec-shim-linux-arm64 -p SHA256SUMS -D ~/masc-shim --clobber
mkdir -p "$shim_dir"
install -m 755 ~/masc-shim/masc-exec-shim-linux-arm64 "$shim_dir/masc-exec-shim"
grep ' masc-exec-shim-linux-arm64$' ~/masc-shim/SHA256SUMS > "$shim_dir/masc-exec-shim.sha256"
```

Apple Container와 Firecracker의 게스트 agent는 이 디렉터리에서 가져온 shim이다. Kata에서는 서버가
요청마다 게스트 안에서 shim을 실행한다. 세 백엔드 모두 서버와 같은 소스에서
빌드한 shim이 필요하다. 서버와 shim 은 `lib/build_commit/probe-commit.sh` 가 만든 같은 모듈
(`Source_identity`)을 링크하고, 두 바이너리에는
`MASC_SOURCE_IDENTITY=<commit>/clean;` 또는
`MASC_SOURCE_IDENTITY=<commit>/modified:<digest>;` 가 글자 그대로 들어 있다.
`modified` 는 commit 뒤에 고친 내용(추적 파일 diff, 추적하지 않는 파일)의 해시다.
서버는 게스트를 띄우거나 붙기 전에 shim 의 값을 읽고, 자기 값과 정확히 같지 않거나
값이 없으면 `microvm_shim_other_source` 로 거절한다. 게스트 agent 의 hello 도 같은
값을 싣고, 서버는 다르면 그 agent 를 쓰지 않는다. 서버를 올린 뒤 쉬고 있던 Keeper 의
Apple 게스트가 이 경우다. 그 Keeper 의 다음 명령이 게스트를 바꾸고, 사람이 대시보드에서
그 Keeper 의 파일을 열 때도 먼저 바꾼다. 한 시간마다 도는 빌드 정리는 바꾸지 않고
`microvm_shim_other_source` 경고를 남긴다. 이 값이 생기기 전에 빌드한
shim(0.73.1 이하 릴리즈, 이 변경 전 checkout 빌드)은 값이 없다.
거절은 멈추거나 지울 게스트가 있는 백엔드(Apple `container`, Firecracker, nerdctl·Kata,
microsandbox) 모두에서 그 게스트를 건드리기 전에 난다.
릴리즈 서버는 같은 태그의 자산이 맞는다(`scripts/install.sh --version vX.Y.Z
--force --base-path <workspace>`). checkout 으로 빌드한 서버는 어떤 릴리즈 자산과도 맞지 않으니, 같은
checkout 에서 shim 을 빌드한다. `install-local-build.sh` 는
작업 공간 shim 의 신원이 다르면 sidecar 가 있든 없든 아래 빌드를 대신 한다. 아키텍처는 옛 shim 의
ELF 헤더에서 읽는다. 옛 shim 은 옆에 `masc-exec-shim.previous` 로 남는다. 이 파일은
마지막으로 바꾼 shim 하나만 담고, 다음 빌드가 덮어쓴다.
Mac 의 Apple Container 나 Linux 의 Docker 가 꺼져 있으면 서버를 빌드하기 전에 멈추고, 무엇을
켜야 하는지 알려 준다. shim 빌드가 실패하면 아무것도 설치하지 않고 아래 명령을 알려 준다.
설치한 뒤 `masc restart` 전까지는 아직 도는 옛 서버가 새 shim 을 거절한다. 그래서
설치하고 바로 재시작한다. 재시작 전에 되돌리려면 `masc-exec-shim.previous` 를
`masc-exec-shim` 으로 옮긴다. 옛 shim 이 릴리즈 shim 이었다면 sidecar 는 이미 지워져서
되돌린 shim 은 sha256 대조 없이 돈다. sidecar 까지 되돌리려면
`scripts/install.sh --version vX.Y.Z --force --base-path <workspace>` 로 같은 작업 공간에 그 릴리즈를 다시 깐다.
이때 prefix 의 서버도 그 릴리즈로 바뀐다.
릴리즈 없이 지금 트리로 만들어야 할 때는 아래처럼 직접 빌드한다. 손으로 빌드한
shim 에는 sidecar 가 없어야 한다. 없으면 부팅이 검증 없이 돌리고 로그에 그렇게
적는다.

```bash
# Mac 은 Apple Container, Linux 는 Docker 로 빌드한다
scripts/remote-ssh/build-shim.sh --arch arm64
# 결과 dist/remote-ssh/masc-exec-shim-linux-arm64 를 설치
shim_dir="${base_path:?set it to the --base-path the server runs with}/.masc/microvm/shim"
mkdir -p "$shim_dir"
cp dist/remote-ssh/masc-exec-shim-linux-arm64 "$shim_dir/masc-exec-shim"
chmod +x "$shim_dir/masc-exec-shim"
rm -f "$shim_dir/masc-exec-shim.sha256"
```

Mac 에서 빌드용 이미지를 처음 만들 때는 빌드용 VM 이 인터넷에서 패키지를 받는다.
이 VM 이 이름을 찾지 못하면 `--dns <IP>` 를 붙인다. `install-local-build.sh` 는
`[sandbox] microvm_dns` 의 주소를 넘긴다.

## 전환 절차 (공유 마운트 → 볼륨)

공유 마운트로 돌던 게스트에서 커밋 안 된 작업이 있는 keeper 는, 새 서버로
재시작하기 전에 트리를 볼륨으로 복사한다. 옛 게스트는 둘 다
마운트하고 있으므로 게스트 안에서 `cp` 하면 된다.

복사나 소유권 변경 전에 대상 볼륨을 쓰는 모든 작업 공간의 소유자를 확인한다.
옛 이름의 볼륨에는 작업 공간이 없으므로 다른 작업 공간의 중지된 Keeper가 같은 경로를
쓸 수도 있다. 소유권이나 대상의 기존 내용이 불명확하면 아래 복사를 진행하지 않는다.

```bash
# 1. 옛 게스트 이름 확인
container list --format json | jq -r '.[].configuration.id' | grep masc-keeper-vm

# 2. keeper 마다 트리 복사 (게스트 안). uid 는 서버 프로세스의 것 — 서버는
#    Unix.getuid 로 게스트에 들어가므로 `id -u` 값(이 맥에서는 502)을 쓴다.
#    다른 uid 로 복사하면 그 디렉터리에 서버가 못 쓴다(mktemp: Permission denied).
#    옛 게스트에는 keeper root 가 없을 수 있어 root 로 먼저 만든다.
U=$(id -u)
container exec --user 0:0 masc-keeper-vm-<keeper>-<hash> \
  sh -c 'mkdir -p -m 0777 /masc-work/<keeper>'
container exec --user $U:20 masc-keeper-vm-<keeper>-<hash> \
  sh -c 'cp -a /home/keeper/playground/<keeper>/. /masc-work/<keeper>/'

# 3. _build 링크는 일괄 삭제하지 않는다. 관리 대상과 다른 링크를 구별해 확인한다.

# 3b. 게스트가 이미 없으면 호스트 디렉터리와 볼륨을 같이 붙인 일회용 컨테이너로.
#     <작업 볼륨>은 그 Keeper가 쓰는 볼륨의 이름이다. 새 이름의 볼륨이 있으면 그것을,
#     없으면 옛 이름의 볼륨을 쓴다.
container volume list --format json | jq -r '.[].id' | grep -E -- '-work-<keeper>$'
container run --rm --user 0:0 \
  -v "<base-path>/.masc/playground/microvm/<keeper>":/src:ro -v <작업 볼륨>:/masc-work \
  <Keeper 이미지의 reference> sh -c "mkdir -p -m 0777 /masc-work/<keeper> \
    && cp -a /src/. /masc-work/<keeper>/ && chown -R $U:20 /masc-work/<keeper>"

# 3c. 옛 게스트가 아직 있을 때 서버와 같은 uid 로 쓰기 가능 여부를 확인한다.
#     게스트가 없으면 볼륨을 붙인 별도 검증 환경에서 확인한다.
container exec --user $U:20 masc-keeper-vm-<keeper>-<hash> \
  sh -c 't=$(mktemp /masc-work/<keeper>/.probe.XXXXXX) && unlink "$t" && echo ok'

# 4. 서버 재시작. 게스트는 공유 마운트 없이 다시 뜬다.

# 5. 기존 빌드 볼륨은 자동으로 일괄 삭제하지 않는다.
#    같은 이름의 Keeper가 다른 작업 공간에서 쓰고 있을 수 있다.
```

쓰기 검사는 내용이 모두 복사됐다는 증거가 아니다. 호스트 원본을 보존하고 숨김
파일·심볼릭 링크와 필요한 메타데이터까지 실제 대상과 비교한다. 서버는 이후
`.masc/playground/<keeper>/` 를 장부(telemetry, workspace view)로만 쓴다.

## 확인

```bash
# 게스트가 공유 마운트 없이 떴는지
container exec masc-keeper-vm-<keeper>-<hash> sh -c 'mount | grep -E "masc-work|playground"'
#  → /masc-work 만 보이고 playground 는 없어야 한다

# shim 이 답하는지
container exec --env MASC_EXEC_SHIM_CONFIG=/opt/masc-exec-shim-config/masc-exec-shim.conf \
  masc-keeper-vm-<keeper>-<hash> /opt/masc-exec-shim/masc-exec-shim --probe

# 호스트 fd 가 파일 수를 따라가지 않는지 (게스트 VM 프로세스)
lsof -p <vm pid> | wc -l     # 활동 중에도 100 안쪽

# 모든 Apple Keeper 게스트가 agent plan(--serve 소켓 publish)으로 떠 있는지 확인
container list --format json | jq -r '.[] | select(.configuration.id | startswith("masc-keeper-vm-")) | [.configuration.id, (.configuration.initProcess.arguments | join(" "))] | @tsv'
#  → 모두 --serve <게스트 소켓 경로> 로 떠 있어야 한다.
#    전환 전 옛 게스트가 남아 있으면 그 Keeper 의 다음 턴이 새 게스트로 바꾸며,
#    바뀌기 전까지 턴 없이 읽는 경로(lane 상태·운영자 화면·Diagnostic_read)는
#    microvm_agent_not_published 로 거절된다.
```

## 못 하는 것

- 게스트 안에서 파일로 리다이렉트(`cmd > file`)는 거절된다. OpenSSH
  엔드포인트와 같다. Write 도구로 쓴다.
- `spawn` 은 게스트를 넘지 않는다. Execute 로 실행한다.
- 파이프라인은 stage 마다 한 연결로 돈다. 호스트 쪽 파이프로 잇지 않는다.
