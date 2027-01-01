# v0.97.0에서 v0.98.0으로 업그레이드

위에서부터 차례로, 해당하는 항목만 합니다. v0.96.0이나 그 전 버전에서 바로 올린다면 [v0.97.0 안내서](upgrade-0.96-to-0.97.ko.md)의 준비도 먼저 합니다.

변경 기록과 코드를 보고 정리했습니다. 전체 업그레이드와 되돌리기는 실제로 실행해 보지 않았습니다. v0.97.0 배포본이나 소스 코드를 직접 돌려 확인한 항목에는 **(시험함)** 이라고 적었습니다. 시험에는 실제 작업 공간이 아니라 만들어 낸 기록을 썼습니다.

## 먼저 볼 것

- **올리기 전에 상태 폴더를 통째로 백업합니다.** v0.98.0은 평소처럼 쓰기만 해도 v0.97.0이 읽지 못하는 기록을 남깁니다. 그 가운데 하나는 v0.97.0 서버가 아예 켜지지 않게 합니다. 백업이 가장 안전하게 되돌아갈 길입니다.
- **Codex와 ACP의 승인은 미리 처리합니다.** 도구 정의가 바뀌어, 올린 뒤에는 기다리던 승인을 원래 대화에서 이어 갈 수 없습니다.
- **Firecracker 워커 설정을 직접 관리하면 한 줄을 더해야 합니다.** `compute.toml`에 `answer_timeout_sec`이 없으면 새 워커가 시작하지 않습니다.

## 1. 지금 서버가 켜져 있을 때

- **기다리는 승인을 모두 처리합니다.** Codex나 ACP를 쓰는 Keeper가 해당합니다. `Execute`, 산출물 게시와 공유 초안, 기억 검색, 공유 기억 읽기, Goal, Keeper 위임, MSX·DOS 도구의 정의가 바뀌었습니다. 공유 기억 질문을 꺼 두었어도 마찬가지입니다.
- **산출물 도구를 부르는 프로그램을 확인합니다.** 선택 필드를 자동으로 채우는 클라이언트는 `task_id`와 `goal_id`를 아예 빼야 연결이 유지됩니다. 새 버전에서는 `null`을 보내면 연결이 지워집니다.
- **설치에 필요한 것을 준비합니다.**
  - 소스에서 `scripts/install-local-build.sh`로 설치하면 `jq`가 필요합니다. 게스트 프로그램을 다시 만들 때 Mac은 Apple Container가, Linux는 Docker가 켜져 있어야 합니다.
  - Mac용 라디오 묶음은 `/opt/homebrew`에 Homebrew의 `zstd`, `gmp`, `openssl@3`이 있어야 합니다.
- **MSX 기계를 이어서 쓸 거라면 체크포인트를 저장합니다.** 작업자를 바꾸면 켜져 있던 상태는 남지 않습니다.

### API를 직접 부르는 앱이 있으면

GraphQL은 늘어난 필드만 있고 없어진 필드는 없습니다. HTTP와 MCP는 아래를 서버와 함께 바꿉니다.

| 대상 | 바뀌는 것 |
| --- | --- |
| `GET /api/v1/git/blame` | `keeper_id`가 없어집니다. 커밋된 줄은 `kind: "commit"`과 `hash`, `author`, `timestamp_ms`로, 작업 중인 줄은 `kind: "uncommitted"`로 옵니다. |
| 질문의 남은 수 `open_remaining`, `open_count` | 다시 읽지 못하면 `null`입니다. 0건과 다릅니다. |
| 직접 만든 게임 패드 | 조회에서 받은 `revision`을 `expected_revision`으로 보냅니다. |
| 도구 승인과 질문 답변 | 같은 필드를 두 번 보내거나 다른 작업 공간을 적으면 거절됩니다. |
| 대기열의 `after_sequence` | 서버가 보낸 10진 순번을 그대로 돌려보냅니다. |
| OCaml 호출자 | `Masc_domain.claim_next_result`의 `Claim_next_error`는 `masc_error`를 받습니다. `message_rows`는 `Some (Grouped rows)`, `Some (Chat rows)`, `None`으로 나눠 읽습니다. |

## 2. 서버를 멈춘 뒤, 설치하기 전

자동 재시작을 끄고 서버를 멈춥니다. [작업 공간이 비었는지 확인](server-startup-ownership.md#stopping-the-running-server)한 뒤 백업합니다. 서버가 켜진 채로 복사하면 데이터베이스가 어긋날 수 있습니다.

1. **상태 폴더 `<작업 공간>/.masc`를 통째로 복사합니다.** 설정, Keeper 기록, 기억, 라디오 기록이 모두 들어 있습니다. 용량이 크니 빈자리를 먼저 확인합니다.

   ```sh
   masc stop --base-path <작업 공간>
   cp -a <작업 공간>/.masc <백업할 곳>/masc-state-v0.97.0
   ```

2. **Claude Code·Codex·ACP를 쓰면 `official-clients` 폴더도 복사합니다.** 이 클라이언트들의 대화 파일은 `.masc` 밖의 `~/.config/masc/official-clients`에 있습니다. `XDG_CONFIG_HOME`을 쓰면 그 아래 `masc/official-clients`입니다.
3. **MSX·DOS를 컨테이너로 돌리면 Docker 볼륨도 복사합니다.** 볼륨은 `.masc`에 들어 있지 않습니다. 찾는 방법은 [MSX·DOS 상태 안내서](machine-addon-state.md#provision-or-transfer-state)에 있습니다. 호스트에서 돌리면 1번에 들어 있습니다.
4. **라디오를 `--config-dir`로 따로 게시했다면 그 폴더도 복사합니다.**
5. **Firecracker 워커를 직접 관리하면 그 `compute.toml`도 복사합니다.** MASC가 관리하는 워커의 설정은 Linux 워커 안에 있어 `.masc` 백업에 들어 있지 않습니다. 되돌릴 때는 [따로 정한 순서](#firecracker-워커-되돌리기)를 따릅니다.
6. **지금 상태의 검사 결과를 남깁니다.** v0.97.0의 도구로 합니다. 되돌린 뒤 이 결과와 견줍니다.

   ```sh
   masc-deployment-preflight-helper validate-stores --base-path <작업 공간> > <백업할 곳>/validate-v0.97.0.txt 2>&1
   ```

백업에는 비밀 정보와 대화가 들어 있습니다. 본인만 읽을 수 있는 곳에 둡니다.

## 3. 설치하고 켠 뒤

1. **서버를 먼저 올리고, 바로 터미널(TUI)도 같은 버전으로 바꿉니다.** 새 화면은 승인·질문·검증·삭제의 결과를 서버가 돌려준 대상과 대조합니다. 새 화면을 옛 서버에 연결하면 처리됐는데도 결과를 확인하지 못합니다. 작업 삭제는 확인 없이 진행될 수 있습니다.
2. **열어 둔 대시보드와 게임 초대 페이지를 새로고침합니다.**
3. **문서 변환 이미지를 새로 만듭니다.** 배포판으로 올렸을 때만 합니다. `scripts/install-local-build.sh`는 이미지까지 만듭니다.

   ```sh
   masc document-renderer-setup
   ```

4. **Firecracker 워커를 쓰면** Sandboxes 화면에서 **워커 서비스와 게스트 업데이트**를 한 번 누릅니다. `compute.toml`을 직접 관리하면 그 전에 첫 `[표]`보다 앞에 `answer_timeout_sec = 120`처럼 정수 초로 적습니다. 파일 끝에 적으면 마지막 표의 값이 되어 워커가 찾지 못합니다. 보통 `runtime.toml`의 `[sandbox] answer_timeout_sec`과 같은 시간이면 됩니다. `120.0`처럼 소수점이 있으면 워커가 거절하니 정수로 바꿉니다.
5. **MSX·DOS를 쓰면 작업자도 바꿉니다.** 컨테이너는 `masc-lane-msx-machine:0.2.21`과 `masc-lane-dos-machine:0.2.9` 이미지가 필요합니다. 호스트에서 돌리면 서버와 같은 커밋에서 `scripts/install-local-build.sh --machine-workers`를 실행합니다. `scripts/install.sh`만으로는 바뀌지 않습니다.
6. **라디오를 쓰면 한 번 다시 게시합니다.**
   - 패널 웹훅이 있는 방송국은 자동 업그레이드가 멈춥니다. 쓰던 옵션으로 `scripts/install-radio`의 미리 보기를 확인하고 게시합니다. 그때까지 손님 초대는 일반 대기열로 갑니다.
   - 따로 `--config-dir`를 쓰면 영수증의 `receiver_packages`를 공개 수신기의 `--packages`에 적고 수신기를 다시 켭니다.
7. **고쳐 둔 프롬프트를 확인합니다.**
   - `keeper.world.own_recent_actions.*`나 `keeper.observation.rejected_digest_*`에 `{{provenance}}`가 있으면 그 수정은 적용되지 않고 기본 문구가 나갑니다. 빼고 다시 저장합니다.
   - `workspace_memory_search`를 고쳐 두었다면 `alternative_lines`를 한 문자열로 요청하게 합니다. 찾을 말을 줄바꿈으로 나누고, 없으면 빈 문자열을 씁니다.
8. **직접 만든 기억 시험을 고칩니다.** 질문에 JSON 응답 형식을 적고 정답을 `expected_fields`로 옮깁니다. 새 점수는 이전 점수와 견주지 않습니다.
9. **alphaTex 네이티브 프로그램을 쓰면** 실행 파일과 JS를 함께 바꿉니다.

`heartbeat.resting_usage_read_interval_sec`, `dashboard.office_editor_socket_folder`, `google_tts` 음성처럼 새로 생긴 설정은 새 버전이 잘 도는 것을 본 뒤에 적습니다. v0.97.0은 앞의 두 키가 있는 `runtime.toml`을 거절합니다 **(시험함)**.

## v0.97.0으로 되돌릴 때

### 기본: 올리기 전 백업으로 돌아갑니다

**올린 뒤에 쌓인 대화, 기억, Task, 설정 변경은 모두 잃습니다.** 이미 밖으로 나간 메시지나 푸시는 되돌아오지 않습니다. 옛 상태의 Keeper는 그 일을 한 줄 모르니, 켠 뒤 같은 일을 다시 하지 않는지 봅니다.

1. 자동 재시작을 끄고 서버를 멈춥니다. 작업 공간이 비었는지 확인합니다.
2. 지금 상태 폴더를 지우지 말고 이름을 바꿔 둡니다. 나중에 대조할 때 씁니다.
3. v0.97.0을 설치하고, 복사해 둔 것을 모두 제자리에 놓습니다. `.masc`만 돌려놓고 Docker 볼륨이나 `official-clients`를 빠뜨리면 서로 어긋납니다.
4. 켜기 전에 검사합니다.

   ```sh
   masc-deployment-preflight-helper validate-stores --base-path <작업 공간>
   ```

   부팅을 막는 `keeper meta`, `official-client session state`, `keeper event queue`, `memory OS current snapshot`은 `refused`가 0이어야 합니다. 나머지는 올리기 전에 남긴 결과와 같으면 됩니다. 전부터 읽지 못하던 기록이 있으면 0이 아닐 수 있습니다.

5. 서버와 TUI를 v0.97.0으로 켭니다. MSX·DOS 이미지는 `0.2.14`와 `0.2.8`로 돌아갑니다. 호스트 작업자는 v0.97.0 커밋에서 다시 설치합니다.
6. Firecracker 워커를 쓰면 [워커도 되돌립니다](#firecracker-워커-되돌리기).

### 백업이 없거나 새 기록을 지켜야 할 때

아래는 v0.98.0의 기록을 v0.97.0이 읽을 때 생기는 일입니다. **새 버전이 켜져 있을 때** 할 일을 먼저 하고, 서버를 멈춘 뒤 지금 상태를 통째로 복사해 둡니다. 이 방법으로는 모두 되살릴 수 없습니다.

**서버가 켜지지 않거나 설정을 읽지 못합니다**

| 무엇 | 할 일 |
| --- | --- |
| Keeper 메타의 `usage_cursor`에 남은 `committed_rows` **(시험함)** | 서버를 멈춘 뒤 [아래 방법](#keeper-메타-고치기)으로 고칩니다. 쉬고 있는 Keeper에도 남아 있을 수 있습니다. |
| `runtime.toml`의 `heartbeat.resting_usage_read_interval_sec` **(시험함)** | 지웁니다. v0.98.0에서 새로 만든 작업 공간에는 처음부터 들어 있습니다. |
| `runtime.toml`의 `dashboard.office_editor_socket_folder` **(시험함)** | 지웁니다. |

**기능이나 Keeper 하나가 멈춥니다**

| 무엇 | v0.97.0에서 생기는 일 | 할 일 |
| --- | --- | --- |
| 공유 기억으로 올린 기억의 `board_threads` | Keeper 기억 기록의 마지막 줄에 있으면 그 Keeper의 기억 저장이 멈춥니다. 공유 기억 데이터베이스에 있으면 그 기록을 만나는 공유 기억 읽기와 올리기가 실패합니다. | 미리 없애는 방법은 없습니다. 기억 저장은 [기억 복구 안내서](KEEPER-MEMORY-RECOVERY.md)의 `adopt`로 이어 갑니다. 공유 기억까지 지키려면 백업이 필요합니다. |
| `/btw`로 보낸 질문 | 아직 처리하지 않은 질문을 읽지 못합니다. | 답을 모두 받거나 취소합니다. |
| Keeper 사이의 위임 | 기다리는 위임을 읽지 못합니다. | 새 위임을 멈추고, 기다리는 위임이 0건인지 본 뒤 바로 서버를 멈춥니다. |
| Patchbay의 `group_goals:` 조건 | 그 패치 전체를 읽지 못합니다. 패치를 꺼도 마찬가지입니다. | 케이블과 Switch 분기를 고정 연결로 바꿉니다. |
| 라디오 | 초대 웹훅의 `fork`와 원고 심사의 `route = "patch"`를 몰라 설치를 거절합니다. | 기다리는 초대와 심사를 끝내거나 취소하고, 승인된 대본의 녹음을 마칩니다. 새 서버가 켜져 있을 때 [이전 묶음을 다시 게시](../../addons/radio/README.md)합니다. 설명은 "Before rolling the server back"에 있습니다. |
| `[[voice.tts.endpoints]]`의 `google_tts` | 음성 설정 전체를 읽지 못합니다. 설정 미리 보기는 통과하니 주의합니다. | 항목을 지웁니다. |
| 퀴즈의 `repository_file_versions = "last_read"` | 이 설정으로 낸 회차가 있으면 퀴즈 기록을 읽지 못합니다. | 설치의 `[binding]`에서 지웁니다. 이미 낸 회차는 고칠 수 없습니다. |
| Firecracker 워커의 `compute.toml`에 있는 `answer_timeout_sec` **(시험함)** | v0.97.0 워커가 `invalid or unknown request fields`로 끝나 시작하지 않습니다. 그 워커를 쓰는 Keeper는 작업 공간을 켜지 못합니다. | [Firecracker 워커 되돌리기](#firecracker-워커-되돌리기)를 따릅니다. |
| `madeof` Add-on | v0.97.0에는 이 Add-on이 없어 그 설치만 오류가 납니다. 다른 Add-on은 그대로 돕니다. | 설치를 끄고 선언을 치웁니다. |

**일부 기록만 보이지 않습니다**

| 무엇 | v0.97.0에서 생기는 일 |
| --- | --- |
| 턴 기록 **(시험함)** | 새 턴은 모두 읽지 못합니다. 최근 200건에 하나라도 있으면 그 Keeper의 대화 기록이 대시보드에서 열리지 않습니다. 추적 파일 정리도 멈춰 디스크 사용량이 늘어납니다. |
| 모델에 보낸 내용의 기록 | 새 턴의 내용을 열지 못합니다. |
| 끝난 위임 | 상태와 직접 요청 이력을 읽지 못할 수 있습니다. |
| Patchbay 통과 기록 | `origin_turn_ref`나 `patch_revision`이 있는 줄은 읽지 못한 줄로 셉니다. 통과 이력과 마지막 신호에 나오지 않습니다. |
| MSX 체크포인트 | 새 버전에서 저장한 것은 열리지 않습니다. 올리기 전에 복사한 것을 씁니다. |
| Linux에서 한 음악 녹음 **(시험함)** | 새 버전으로 녹음한 것은 `Unsupported capture clock` 오류로 열리지 않습니다. 파일은 남아 있어 새 버전에서 다시 열 수 있습니다. Mac 녹음은 시계 형식이 그대로라 이 오류가 나지 않습니다. |

검증 요청은 v0.97.0에서도 읽힙니다. 라디오 데이터베이스에는 표와 보기가 하나씩 늘었지만 v0.97.0의 검사는 모르는 표를 거절하지 않습니다. 둘 다 코드로만 확인했습니다.

alphaTex 네이티브 프로그램을 쓰면 되돌릴 때도 실행 파일과 JS를 함께 v0.97.0으로 바꿉니다. 음악 편집기가 저장하는 악보 파일을 v0.97.0에서 열 수 있는지는 확인하지 않았습니다.

서버를 멈추고 v0.97.0을 설치한 뒤, 켜기 전에 위의 `validate-stores`를 돌립니다. 위에 적은 네 저장소는 읽지 못한 항목이 있으면 부팅을 막습니다. `keeper turn records`처럼 나머지는 부팅을 막지 않습니다.

`masc restart --accept-store-quarantine`은 **Keeper 메타를 고치는 데 쓰지 않습니다.** 읽지 못한 메타 파일을 옆으로 옮기므로 그 Keeper의 누적 기록과 맡은 Task 연결을 잃습니다.

### Firecracker 워커 되돌리기

백업으로 돌아가도 따로 해야 합니다. v0.97.0 워커는 `compute.toml`에 `answer_timeout_sec`이 있으면 시작하지 않고, v0.98.0 워커는 없으면 시작하지 않습니다. 그래서 이 줄은 워커를 바꾸기 바로 전에 지웁니다.

**직접 관리하는 워커**

1. 작업이 모두 끝난 뒤 워커 서비스를 멈춥니다.
2. 복사해 둔 `compute.toml`을 되돌리거나 `answer_timeout_sec` 줄을 지웁니다.
3. 워커 패키지를 v0.97.0으로 바꾸고 서비스를 켭니다.

**MASC가 관리하는 워커**

설정은 Linux 워커의 `/opt/masc-pool/compute.toml`에 있습니다. v0.97.0의 업데이트는 이 줄을 지워 주지 않습니다.

1. v0.97.0 서버를 켜고 Keeper에게 새 일을 주지 않습니다. 실행 중인 VM이 모두 꺼질 때까지 기다립니다. 워커는 아직 v0.98.0으로 돌고 있습니다.
2. 작업 공간 폴더에서 v0.98.0 워커 패키지의 SHA-256을 확인해 적어 둡니다. 해시를 확인한 뒤에만 다음 명령으로 설정의 줄을 지웁니다. 원본은 `compute.toml.v0.98.0`으로 남습니다. 켜져 있는 워커는 설정을 다시 읽지 않으니 그대로 돕니다.

   ```sh
   worker=$(python3 -c 'import json; print(json.load(open(".masc/ssh/firecracker/worker.json"))["name"])')
   limactl shell "$worker" -- sudo -n sha256sum /opt/masc-pool/worker.pyz
   ```

   ```sh
   limactl shell "$worker" -- sudo -n test ! -e /opt/masc-pool/compute.toml.v0.98.0 &&
     limactl shell "$worker" -- sudo -n sed -i.v0.98.0 '/^answer_timeout_sec = /d' /opt/masc-pool/compute.toml
   ```

   백업 파일이 이미 있으면 이전 시도에서 남은 것인지 아래 실패 확인 절차로 먼저 확인합니다.

3. 바로 이어서 v0.97.0의 Sandboxes 화면에서 **워커 서비스와 게스트 업데이트**를 누릅니다. 그사이에 워커나 컴퓨터를 다시 켜지 않습니다.

#### 업데이트가 실패로 표시되거나 접속이 끊겼을 때

화면에 실패가 떠도 Linux에서는 교체 작업이 계속되거나, 교체가 끝난 뒤 마지막 게스트 점검만 실패했을 수 있습니다. 작업 공간 폴더에서 워커 이름을 다시 읽어 교체 작업 상태와 [로그](FIRECRACKER.md#워커-서비스-점검과-복구)를 확인합니다.

```sh
worker=$(python3 -c 'import json; print(json.load(open(".masc/ssh/firecracker/worker.json"))["name"])')
limactl shell "$worker" -- systemctl show -p LoadState -p ActiveState -p SubState masc-pool-shim-update.service
limactl shell "$worker" -- sudo -n journalctl -n 80 --no-pager -u masc-pool-shim-update.service -u masc-pool.service
```

`systemctl show`는 이렇게 읽습니다.

- `ActiveState`가 `active`, `activating`, `deactivating` 가운데 하나면 아직 교체 중입니다. 실패한 뒤 이전 워커로 복구하는 일도 이 작업 안에서 합니다.
- `LoadState=not-found`면 지금 도는 교체 작업이 없습니다. 이 작업은 끝나면 성공과 실패에 상관없이 목록에서 사라지므로, 끝났거나 아직 시작하지 않은 것입니다. 로그에서 `masc-pool-shim-update.service`가 시작하고 끝난 기록을 찾아 구분합니다. 지난 시도의 기록도 남아 있으니 이번에 업데이트를 누른 시각 뒤의 기록인지 봅니다. 시작한 기록이 보이지 않으면 `-n 80`의 숫자를 늘려 다시 읽습니다.

교체 작업이 끝난 것을 확인한 뒤 현재 패키지와 설정을 읽습니다. 교체 중이거나 접속이 되지 않아 결과를 확인할 수 없으면, 확인이 될 때까지 설정을 복원하거나 업데이트를 다시 누르지 않습니다.

```sh
limactl shell "$worker" -- sudo -n sha256sum /opt/masc-pool/worker.pyz
limactl shell "$worker" -- sudo -n grep -n '^[[:space:]]*answer_timeout_sec[[:space:]]*=' /opt/masc-pool/compute.toml
```

- **v0.98.0 패키지가 확인되면** 2번에 적어 둔 해시와 일치합니다. 설정에 키가 빠져 있을 때만 2번의 설정 백업을 복사합니다. 그 뒤 서비스가 멈춰 있으면 다시 켜고 상태를 확인합니다.
- **v0.97.0 패키지와 키가 없는 설정이 확인되면** 그 상태를 유지하고, 로그에서 마지막 게스트 점검이 실패한 원인을 확인합니다. v0.97.0 서버에 연결한 Sandboxes 화면을 새로고침해 **워커 서비스 패키지**가 **서버 제공본과 일치**하는지 확인합니다.
- **그 밖의 경우**에는 패키지와 설정을 그대로 두고 로그로 교체 결과를 더 확인합니다. 해시가 달라졌다는 사실만으로 v0.97.0이라고 판단할 수 없습니다.

v0.98.0 패키지로 돌아왔고 키가 없는 경우에만 아래 복원 명령을 실행합니다. 복사가 성공한 뒤에만 기동을 시도합니다.

```sh
limactl shell "$worker" -- sudo -n cp -p /opt/masc-pool/compute.toml.v0.98.0 /opt/masc-pool/compute.toml &&
  limactl shell "$worker" -- sudo -n systemctl reset-failed masc-pool.service &&
  limactl shell "$worker" -- sudo -n systemctl start masc-pool.service
```

원인을 고치고 다시 시도할 때는 남아 있는 백업을 먼저 치웁니다. 백업이 있으면 2번의 명령이 줄을 지우지 않습니다. 아래 명령은 지금 설정이 백업과 똑같을 때만 백업을 지웁니다. 다르다고 나오면 백업을 그대로 두고 두 파일을 비교합니다. v0.98.0 패키지인데 지금 설정에 키만 빠져 있으면 위의 복원부터 합니다. 원인을 고치느라 설정을 일부러 바꿨다면 먼저 `answer_timeout_sec`이 있는지 봅니다. 없으면 백업에 있던 줄을 첫 `[표]`보다 앞에 다시 적습니다. 그런 다음 백업을 다른 이름으로 옮기고 1번부터 다시 합니다. 키가 없는 채로 다시 하면 새 백업에도 키가 없어, 그 백업으로는 v0.98.0 워커가 켜지지 않습니다.

```sh
limactl shell "$worker" -- sudo -n cmp /opt/masc-pool/compute.toml /opt/masc-pool/compute.toml.v0.98.0 &&
  limactl shell "$worker" -- sudo -n rm /opt/masc-pool/compute.toml.v0.98.0
```

백업이 지워졌으면 1번부터 다시 합니다.

두 버전의 워커 코드에 설정을 넣어 거절하는 것과, v0.97.0의 업데이트가 줄을 남기는 것까지 시험했습니다. 교체 작업의 상태를 읽는 법은 코드로만 확인했습니다. 실제 Linux 워커를 되돌려 보지는 않았습니다. v0.97.0 서버가 v0.98.0 워커와 잘 도는지도 확인하지 않았으니 이 상태로 오래 두지 않습니다.

### Keeper 메타 고치기

`jq`가 필요합니다. 서버가 멈춘 상태에서 합니다. `committed_rows`가 있는 파일만 골라 원본을 복사해 두고, `usage_cursor`를 그 안의 `positions` 값으로 바꿉니다. 고친 파일 이름이 나옵니다. 그 밖의 파일은 건드리지 않습니다.

```sh
backup=<백업할 곳>/keeper-meta
mkdir -p "$backup"
cd <작업 공간>/.masc/keepers
for f in ./*.json; do
  jq -e '(.usage_cursor | type) == "object" and (.usage_cursor | has("committed_rows"))' "$f" >/dev/null || continue
  cp -p "$f" "$backup/" &&
    jq '.usage_cursor |= .positions' "$f" > "$f.new" &&
    cat "$f.new" > "$f" && rm "$f.new" && echo "$f"
done
```

`<백업할 곳>`은 전체 경로로 적습니다. `validate-stores`에서 `keeper meta`의 `refused`가 0이 되는지 확인합니다. 만들어 낸 메타로 시험했을 때 v0.97.0이 고친 파일을 읽었습니다. 지운 행이 비용 기록에 아직 들어가지 않았다면 마지막 실행의 사용량이 비용 합계에서 빠집니다.
