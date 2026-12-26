# 0.91.0에서 0.92.0으로 올리기

괄호 안 번호는 근거가 되는 변경의 PR 번호입니다.

## 올리는 순서

**Keeper에서 Muse를 쓰면 첫 시작 전에 보관할 옛 세션을 확인합니다.** 새 Muse를 띄울 때 MASC의 연결 기록이 가리키지 않는 옛 세션을 정리합니다. 지운 세션은 복구할 수 없고, 옛 백업을 되돌려도 해당 세션이 없을 수 있습니다. 계속 보관할 Muse 세션은 올리기 전에 별도로 백업합니다. (#63091)

**이 안내는 0.91.0에서 올릴 때만 씁니다.** 0.90.0을 쓴다면
[0.90.0에서 0.91.0으로 올리기](upgrade-0.90-to-0.91.ko.md)대로 0.91.0을 먼저 설치하고, 켜지는 것을 본 뒤에 여기로
돌아옵니다. 0.89.0이나 그보다 옛 버전은 0.90.0까지 먼저 올립니다. 바로 올리면 아래의 백업 이름과 되돌릴 버전이
맞지 않고, 보관한 Add-on 증거가 지워질 수 있습니다.

백업, 검사, 설치의 명령은 [0.89.0에서 0.90.0으로 올리기](upgrade-0.89-to-0.90.ko.md)의 것을 이름만 바꿔
씁니다. 그 안내의 1단계와 3단계는 하지 않습니다.

1. **0.91.0이 도는 동안** [더 받지 않는 Keeper 이름](#더-받지-않는-keeper-이름)의 준비와 이름 검사를 실행하고,
   해당하는 1~4번을 마칩니다. 서비스 연결을 떼고 일을 옮기려면 옛 Keeper가 필요합니다.
   [masc 밖의 앱과 감시 도구](#masc-밖의-앱과-감시-도구),
   [계정으로 부르는 프로그램](#계정으로-부르는-프로그램),
   [공식 클라이언트가 시작하는 폴더](#공식-클라이언트가-시작하는-폴더),
   [Keeper 폴더에 등록한 저장소](#keeper-폴더에-등록한-저장소),
   [Docker 샌드박스의 컨테이너](#docker-샌드박스의-컨테이너)도 확인합니다.
2. **멈추고 백업합니다.** 준비를 마친 터미널에서 0.90 안내의
   [2단계](upgrade-0.89-to-0.90.ko.md#2-멈추고-백업하기)를 실행합니다.
   **[백업-1]의 `masc-0.89.0-backup.tar`를 `masc-0.91.0-backup.tar`로 바꿉니다.** 전에 만든 백업을 덮어쓰지 않게 합니다.
3. **서버를 멈춘 채로 설정을 고칩니다.** [켜기 전에 고칠 설정](#켜기-전에-고칠-설정)과
   [환경 변수로 정하던 설정 열네 개](#환경-변수로-정하던-설정-열네-개)를 봅니다. 받지 않는 이름의 Keeper가
   있었으면 그 파일을 옮기고, 없었어도 [이름 검사](#더-받지-않는-keeper-이름)를 다시 실행합니다.
   [Codex Keeper의 명령](#codex-keeper의-명령)도 봅니다.
4. **검사하고 설치합니다.** 0.90 안내의 [4단계](upgrade-0.89-to-0.90.ko.md#4-검사하고-설치하기)에서 [검사-1],
   [검사-2], [설치-1]만 차례로 실행합니다. 검사가 거절하면 고친 뒤에 설치합니다. 설치 끝에
   `a carried Add-on package` 경고가 나오면 [설치-2]도 실행합니다. 설치기는 받은 파일을 설치하는
   폴더(`--prefix`, 정하지 않으면 `~/.local/bin`)에 잠시 두니, 거기에 빈 자리가 있어야 합니다.
5. **TUI도 함께 0.92.0으로 설치합니다.** [켠 뒤](#켠-뒤)를 봅니다.
6. **라디오를 쓰면** 새로 게시하기 전에 [라디오 방송국](#라디오-방송국)을 봅니다.
7. **SSH나 microVM 샌드박스를 쓰면** 켠 뒤에 [SSH와 microVM 샌드박스](#ssh와-microvm-샌드박스)를 봅니다.

돌아가려면 [되돌아가야 한다면](#되돌아가야-한다면)을 봅니다.

## 켜기 전에 고칠 설정

[준비-1]의 `BASE`를 그대로 씁니다. 해당하는 것이 없으면 할 일이 없습니다.

**`runtime.toml`의 `[discord]`, `[telegram]`, `[imessage]`에 masc가 모르는 키가 있으면 서버가 켜지지 않습니다.**
전에는 말없이 넘어갔습니다. 배포한 파일에는 그런 키가 없으니, 직접 더한 키만 봅니다. 이름이 틀렸으면 고치고,
쓰지 않는 키면 지웁니다. 켜지지 않을 때는 로그에 키 이름이 나옵니다.

**Keeper 설정의 `tools.deny`에서 `keeper_tasks_audit`를 지웁니다.** 이 도구가 없어져서, 이름이 남아 있으면 그
Keeper의 설정을 읽지 못합니다. 아래 명령이 찾습니다.

```sh
grep -rn --include='*.toml' 'keeper_tasks_audit' "$BASE/.masc/config"
```

**깨진 패치 파일을 고치거나 패치 폴더에서 뺍니다.** 패치 폴더는 `.masc/config/patches/`입니다. 손으로 고친 파일이
있으면 봅니다. 읽지 못하는 `*.toml`이 하나라도 있으면 모든 Keeper의 호출이 사람의 승인을 기다립니다. 자세한 것은
[승인과 심판](#승인과-심판)에 있습니다.

**소스에서 `start-masc.sh`나 `quickstart.sh`로 켠다면 `--base-path`를 봅니다** (#62951). 전에는 적은 폴더가 Git 저장소
안에 있으면 그 저장소의 맨 위 폴더를 열었습니다. 이제 적은 폴더를 그대로 엽니다. 상대 경로는 명령을 실행한 폴더에서
셉니다. 전에 쓰던 데이터를 계속 쓰려면 이렇게 적습니다. 그대로 두면 빈 작업 공간이 새로 열릴 수 있습니다.

- 저장소 안의 폴더를 적었다면 저장소의 맨 위 폴더
- `git worktree`로 만든 폴더를 적었다면 원래 저장소의 폴더

**`macos_say` 음성의 `command`에 직접 만든 프로그램을 적었으면 그 프로그램을 봅니다.** 이제 말할 글 앞에 `--`가 하나
더 옵니다.

`scripts/run-local.sh`의 `--bootstrap-keepers`는 없어졌습니다. 쓰던 스크립트에서 뺍니다.

## 환경 변수로 정하던 설정 열네 개

0.91.0은 아래 설정을 `runtime.toml`과 환경 변수 두 곳에서 받았고, 환경 변수가 이겼습니다. 0.92.0은
`runtime.toml`만 읽습니다. 서버를 켜는 셸이나 서비스 파일에 이 변수를 적었다면 값을 오른쪽 키로 옮기고
변수를 지웁니다. 남아 있으면 서버가 켜질 때 로그에 그 변수를 무시했다고 적습니다.

**`MASC_TLS_CERT_FILE`과 `MASC_TLS_KEY_FILE`을 썼으면 꼭 먼저 옮깁니다.** 옮기지 않으면 HTTPS 포트가
masc가 만든 인증서로 켜져서, 접속하던 프로그램이 인증서 오류를 냅니다.

**`MASC_RATE_LIMIT`, `MASC_RATE_BURST`, `MASC_AGENT_RATE_LIMIT`, `MASC_AGENT_RATE_BURST`로 속도 제한을 낮춰 두었어도
먼저 옮깁니다.** 옮기지 않으면 배포본의 값(주소마다 1초에 100번, Agent마다 1초에 20번)이 됩니다. 접속은 그대로
되어서 느슨해진 것을 알아채기 어렵습니다.

| 환경 변수 | `runtime.toml` |
|---|---|
| `MASC_KEEPER_HEARTBEAT_INTERVAL_SEC` | `[heartbeat]` `interval_sec` |
| `MASC_KEEPER_BODY_TIMEOUT_SEC` | `[heartbeat]` `body_timeout_sec` |
| `MASC_TLS_CERT_FILE` | `[transport]` `tls_cert_file` |
| `MASC_TLS_KEY_FILE` | `[transport]` `tls_key_file` |
| `MASC_RATE_LIMIT` | `[transport]` `rate_limit_per_sec` |
| `MASC_RATE_BURST` | `[transport]` `rate_burst` |
| `MASC_AGENT_RATE_LIMIT` | `[transport]` `agent_rate_limit_per_sec` |
| `MASC_AGENT_RATE_BURST` | `[transport]` `agent_rate_burst` |
| `MASC_SSE_CONNECT_MAX_IN_WINDOW` | `[transport]` `sse_connect_max_in_window` |
| `MASC_SSE_RECONNECT_MIN_INTERVAL_S` | `[transport]` `sse_reconnect_min_interval_s` |
| `MASC_SSE_CONNECT_WINDOW_S` | `[transport]` `sse_connect_window_s` |
| `MASC_TCP_LISTEN_BACKLOG` | `[transport]` `tcp_listen_backlog` |
| `MASC_CHANNEL_GATE_MAX_CONTENT_LENGTH` | `[transport]` `channel_gate_max_content_bytes` |
| `MASC_BOARD_FLUSHER_INBOX_CAPACITY` | `[board]` `flusher_inbox_capacity` |

## 예약한 Add-on 동작과 Add-on 기록

**예약한 Add-on 동작은, 예약한 사람이 그때 할 수 있는 일만 합니다.** 모두가 쓰는 Add-on의 예약은 전처럼 돕니다.
운영자만 쓰는 Add-on이나 Keeper 하나만 쓰는 Add-on이면, 아래 예약은 `scheduler_not_allowed`로 거절됩니다. 반복
예약은 회차마다 거절됩니다.

- 예약한 사람의 계정이 꺼졌습니다.
- 운영자만 쓰는 Add-on인데, 예약한 사람이 이제 관리자가 아닙니다.
- 그 Add-on을 다른 사람의 Keeper가 씁니다.
- 계정이 없는 이름으로 예약했습니다.

올리기 전에 `masc_schedule_list`로 예약을 봅니다. `scheduled_by`가 예약한 사람입니다. 거절될 예약은 그 Add-on을 쓸 수
있는 사람이 `masc_schedule_lane_act_create`로 새로 만들고, 옛 예약은 취소합니다. 예약을 고쳐도 예약한 사람은 바뀌지
않습니다.

**공유 풀에 있는 Keeper의 Add-on은 0.91.0 때 쌓인 기록까지 워크스페이스 상태를 읽을 수 있는 회원에게 보입니다.**
**0.92.0을 처음 켜기 전에** 운영자는 이 변경을 각 소유자에게 알리고 공유 범위를 확인받습니다.
개인 Keeper의 공유는 소유자만 끝낼 수 있습니다.

- **개인 Keeper**는 소유자가 [계정 서버의 MCP](account-server-mcp.md)에서 `masc_my_keepers`를 호출합니다.
  `readers`가 `shared_pool`인 Keeper 중 공유를 끝낼 대상의 `keeper_id`를 확인합니다. 예를 들어 ID가 `editor`이면
  `masc_my_keeper_readers`에 `{"keeper_id":"editor","readers":"owner_only"}`를 보냅니다. 두 도구에
  `manage_own_keeper` 권한이 필요합니다. `masc_my_keepers`로 다시 읽어 그 ID의 `readers`가 `owner_only`인지
  확인합니다. 이 변경은 그 Keeper의 대화와 도구 결과에도 적용됩니다.
- **운영자 Keeper**는 `runtime.toml`의 `[keeper_readers]`에서 `operator_keepers = "everyone"`이면 같은 범위에
  공개됩니다. 관리자 세션만 읽게 하려면 `operator_keepers = "admins"`로 바꿉니다. 운영자 Keeper 전체에 적용됩니다.

## 더 받지 않는 Keeper 이름

0.92.0은 Keeper 이름으로 다음을 더 거절합니다. 그 이름의 폴더에 다른 Keeper의 파일도 있거나, 그 이름으로는
Task를 맡을 수 없기 때문입니다.

- `docker`, `base`, `webhook-keepers`, `lane-webhooks`, `tenants`, `corps`
- 64바이트보다 긴 이름과 `.`으로 시작하는 이름
- `foo.json`, `foo.decisions.jsonl`처럼 다른 Keeper의 파일로 읽히는 이름

이런 Keeper는 0.92.0의 목록에 나오지 않고 일하지 않습니다. 받은 일을 적어 둔 폴더가 남아 있으면 **서버도
켜지지 않습니다.** 설치 전 검사와 서버가 그 이름과 `invalid Keeper directory`를 알리고 멈춥니다.

**0.91.0이 도는 동안** [준비](upgrade-0.89-to-0.90.ko.md#준비)의 [준비-1]과 [준비-2]를 실행합니다.
`BASE`는 서버가 쓰는 작업 공간으로, `TAG`는 `v0.92.0`으로, `PLATFORM`은 쓰는 기기에 맞춥니다.
두 파일의 검증이 모두 `OK`이면 같은 터미널에서 다음을 실행합니다. 이미 준비했다면 그대로 이어 갑니다.

```sh
"${NEW:?준비-2를 먼저 실행하세요}" validate-keeper-names --base-path "${BASE:?준비-1을 먼저 실행하세요}"
```

0.92.0 검사 도구가 서버와 같은 규칙으로 설정 파일과 남은 기록의 이름을 확인합니다.
파일 내용은 읽지 않고, **패치에 적은 이름은 검사하지 않습니다.**

- `{"refused":[]}`가 나오고 종료 코드가 0이면 아래의 4와 「켠 뒤에는」을 봅니다.
- `refused`에 항목이 있으면 종료 코드는 0이 아닙니다. 각 `name`과 `reason`을 보고 아래 순서대로 처리합니다.
- 목록이 나오지 않으면 검사가 끝나지 않은 것입니다. 오류를 보고 작업 공간 경로, 읽기 권한과 폴더가 바뀌었는지 확인합니다.

1~4는 **0.91.0이 도는 동안** 합니다.

1. 다른 이름으로 Keeper를 새로 만듭니다. 대화와 기억은 따라오지 않습니다. 지시문, 모델, 비밀값, 공유 폴더
   권한, 예약, 채널 연결은 새 Keeper에 다시 정합니다.
2. 옛 Keeper에 로그인한 서비스를 떼고, 새 Keeper에서 다시 로그인합니다. 0.92.0은 그 이름을 받지 않아 뗄 수
   없습니다.
3. 옛 Keeper의 예약을 취소하고, 맡은 Task를 내려놓게 합니다. 남겨 두면 예약은 일할 Keeper가 없어 실패하고, Task는
   옛 이름이 맡은 채로 남습니다.
4. 패치의 케이블, `[[walks]]`, `[[outside_text]]`에 적힌 옛 이름을 새 이름으로 고칩니다. 남아 있으면 그 패치가
   통째로 멈춥니다. `[[outside_text]]`에 남아 있으면 고칠 때까지 **모든 Keeper**가 승인을 더 자주 묻습니다.
5. **서버를 멈추고 백업한 뒤, 0.92.0을 검사하고 설치하기 전에** 옛 Keeper의 파일을 `.masc` 밖으로 옮깁니다. 백업보다
   먼저 옮기면 옛 Keeper가 백업에 들어가지 않습니다. 백업하는 명령은
   [0.91.0으로 올리기의 2번](upgrade-0.90-to-0.91.ko.md#올리는-순서)이 알려 줍니다. `TAG`는 `v0.92.0`으로, 백업 파일은
   `masc-0.91.0-backup.tar`로 바꿉니다.
   - `.masc/config/keepers/<이름>.toml`과 `.masc/keepers/<이름>.json` 중 그 Keeper의 일반 파일만 옮깁니다.
   - `.masc/keepers/<이름>`은 그 Keeper 전용 폴더일 때만 옮깁니다. 같은 이름의 설정 파일이 있어도 여러
     Keeper가 함께 쓰는 `tool_usage` 같은 폴더는 둡니다. `foo.json`이 일반 파일이면 Keeper `foo`의 기록입니다.

**서버를 멈추고 백업과 파일 이동을 마치면 위 이름 검사를 다시 실행합니다.** 처음에 거절된 이름이 없어도
그 뒤에 Keeper가 생겼을 수 있습니다. 거절된 이름이 없고 종료 코드가 0일 때 설치 전 저장소 검사를 합니다.

**옛 Keeper를 대시보드에서 삭제하지 않습니다.** 같은 이름의 폴더에 다른 Keeper의 파일도 있을 수 있습니다. 작업
폴더는 그대로 남으니, 쓸 파일은 새 Keeper의 작업 폴더로 복사합니다.

켠 뒤에는 두 가지를 봅니다.

- 패치의 케이블, `[[walks]]`, `[[outside_text]]`에 Keeper가 가질 수 없는 이름이 있으면 그 패치는 통째로 멈춥니다.
  대문자가 든 이름도 그렇습니다. 다른 Keeper의 Slack·Discord 대화를 잇는 케이블이 그 패치에 함께 있으면 그 대화도
  멈춥니다. 패치베이의 「설정 오류」에 이유가 나오고, 이름을 고치면 다시 돕니다.
- Keeper가 아닌 에이전트의 이름에 대문자가 있으면 Task 증거로 `artifact:` 파일을 내지 못합니다. `note:`나
  `board:`로 내거나, 소문자 이름으로 냅니다.

## masc 밖의 앱과 감시 도구

**GraphQL로 Keeper 목록을 읽는 앱은 런타임이 없는 행도 표시해야 합니다** (#63063).
`KeeperRosterReady.runtimeId`와 `KeeperPathRest.runtimeId`는 `null`일 수 있습니다.
`runtimePathRest.status`가 `UNASSIGNED`이면 그 Keeper에 지정한 런타임이 없고, `NOT_LOADED`이면
서버가 모델 설정을 읽어 쓰지 못한 것입니다. 두 값 모두 처리하도록 앱을 고친 뒤 서버를 올립니다.

**플러그인 검수 팀 기능이 없어집니다** (#63096). GraphQL 요청에서 `ModelAccount.takesJobs`,
`RuntimeResolved.reviewModelCatalog`, `RuntimeResolvedRuntime.reviewModel`을 뺍니다.
플러그인의 출력 모델은 「모델」에서 정하고, 신호를 받을 Keeper나 팀은 Add-on의 「담당자 연결」에서 고릅니다.

- 플러그인이 보내는 exact 요청에서 `route_guard`를 뺍니다. 한 건에라도 남으면 그 요청 목록 전체가 거절됩니다.
- 이미 저장한 요청 때문에 `validate-stores`가 거절하면 서버를 멈춘 채로 백업부터 확인합니다.
  [저장한 exact 요청](DURABLE-STORE-HARD-CUT.md#lane-add-on-exact-requests)의 설명대로 `fresh state:`가
  가리킨 `.masc/lane-addons/` 아래의 해당 기록과 증거 파일만 작업 공간 밖에 보관하고 검사를 다시 실행합니다.

**지표 다섯 개가 없어집니다.** 이 이름으로 만든 그래프는 비고, 알림은 울리지 않습니다. 올리기 전에 지웁니다.

| 없어지는 지표 | 까닭 |
|---|---|
| `masc_active_agents` | 늘기만 해서 활동 중인 에이전트 수가 아니었습니다 (#62933) |
| `masc_keeper_stream_projection_event_cutoff_total` | 세던 일이 일어날 수 없었습니다 (#62871) |
| `masc_orphan_tasks` | masc 밖에서 맡은 Task를 문제로 잘못 셌습니다 (#63072) |
| `masc_telemetry_observe_failures_total` | masc의 화면은 읽지 않았습니다 (#62462) |
| `masc_tool_bind_required_guard_total` | masc의 화면은 읽지 않았습니다 (#62464) |

`WATCHERS`에 감시 도구의 설정과 스크립트가 있는 폴더를 적고 찾습니다. 아무것도 나오지 않으면 지표는 할 일이
없습니다.

```sh
WATCHERS=/path/to/scripts
grep -rnE \
  -e 'masc_(active_agents|orphan_tasks|keeper_stream_projection_event_cutoff_total)' \
  -e 'masc_(telemetry_observe_failures|tool_bind_required_guard)_total' \
  -e 'masc_distributed_lock_acquire_failed_total' \
  "$WATCHERS"
```

**`masc_distributed_lock_acquire_failed_total`의 라벨 `attempts`가 `refusal`로 바뀝니다.** 늘 50이던 횟수 대신
잠그지 못한 까닭이 나옵니다. 위 명령에 이 이름이 나오면 라벨을 고칩니다.

**`/.well-known/agent.json`과 `/.well-known/agent-card.json`이 없어집니다.** 버전, 빌드, MCP 주소, 세션 수는
`/health`에서 읽습니다.

**`masc_config`의 답에서 `source_detail`, `provenance`, `sensitive`가 없어지고, `source`는 `runtime` 대신 `toml`이라고
말합니다.** 이 답을 읽는 스크립트가 있으면 고칩니다.

**JSON 요청에 같은 칸을 두 번 적으면 거절하는 곳이 늘어납니다** (#62465). 전에는 첫 값을 쓰던 곳이 있었습니다.
브라우저 요청의 `lane`, `tabId`, `clientId`가 그렇습니다. 거절하는 답에 두 번 적힌 칸의 이름이 나옵니다. JSON을
손으로 이어 붙이는 스크립트가 있으면 봅니다.

**Apple container를 쓰는 microVM Keeper의 샌드박스 상태에서 `volume_filesystem`의 `volume`이 `null`일 수 있습니다**
(#62976). 전에는 늘 글자였습니다. 서버를 켠 뒤 처음 읽기 전이거나, 어느 볼륨을 쓰는지 알 수 없을 때입니다. 알 수
없으면 까닭이 `observation_failed`에 나옵니다. 이 칸을 읽는 도구가 있으면 `null`도 받게 고칩니다.

**서버 로그에서 거절된 모델 요청의 줄에 `balanced=`와 `parse_ok=`가 없어집니다** (#62911). 이 글자를 찾는
스크립트가 있으면 고칩니다.

## 계정으로 부르는 프로그램

개인 액세스 토큰으로 masc를 부르는 프로그램이 없으면 이 절은 건너뜁니다.

**`POST /api/v1/gate/message`가 없어집니다** (#63276). 이 주소로 Keeper에게 말을 보내던 프로그램은 404를 받습니다.
말하는 사람의 개인 액세스 토큰으로 MCP의 `masc_keeper_msg`나 `POST /api/v1/keepers/chat/stream`을 부르게 바꿉니다.
Slack, Discord, Telegram, iMessage 연결은 그대로 됩니다.

**관리자의 토큰으로 운영 Keeper의 파일, 예약, 대기 목록을 읽으려면 범위에 `manage_operator_keeper`가 있어야 합니다**
(#63277, #63282). 범위가 `all`인 토큰도 이 이름이 없으면 파일은 404를 받고, 예약과 대기 목록에는 그 Keeper가 나오지
않습니다. `masc mcp-config`가 만드는 토큰에는 들어 있습니다.

계정 기록에 없는 Keeper의 파일은 아무도 열지 못합니다. 서버를 멈추고
`masc auth register-operator-keepers --keeper <이름>`으로 기록에 올립니다.

## 공식 클라이언트가 시작하는 폴더

Docker 샌드박스를 쓰는 Keeper가 Claude Code나 Codex 같은 공식 클라이언트로 답할 때, 0.91.0은 그 클라이언트를
샌드박스가 쓰는 폴더에서 시작했습니다. 0.92.0은 사용자 설정 폴더 아래 `masc/official-clients/`에 있는 Keeper 자기
폴더에서 시작합니다. 다른 샌드박스를 쓰는 Keeper는 전부터 그랬습니다.

**설정 폴더가 작업 공간 안에 있으면 다음 Keeper는 더 시작하지 않습니다.** 홈 폴더를 작업 공간으로 쓸 때 그렇습니다.

- Docker 샌드박스에서 Claude Code로 답하는 Keeper
- Docker 샌드박스에서 Kimi Code, Grok Build, Mistral Vibe로 답하고 `keeper.tools.native`가 `read`나 `full`인 Keeper

0.91 안내의 [Antigravity Keeper의 폴더](upgrade-0.90-to-0.91.ko.md#antigravity-keeper의-폴더)에 있는 Python 확인을
실행합니다. 그 절의 `driver` 줄은 보지 않습니다. 「괜찮습니다」가 나오면 할 일이 없습니다. 「작업 공간 안입니다」가
나오면 그 절에 적힌 대로 설정 폴더를 작업 공간 밖으로 옮깁니다. Codex, Muse Code, Antigravity로 답하는 Keeper는
0.91.0에서도 이 폴더가 작업 공간 밖에 있어야 했습니다.

**승인을 기다리는 요청에는 올리기 전에 답합니다.** Claude Code Keeper([켠 뒤](#켠-뒤))처럼 다음 Keeper도 올린 뒤 새
대화를 한 번 열고, 그때까지 승인을 기다리던 요청은 이어지지 않습니다. 0.92.0은 어느 폴더에서 한 대화인지 적혀 있고 그
폴더가 같을 때만 이 클라이언트들의 대화를 이어 쓰기 때문입니다.

- Muse Code로 답하는 모든 Keeper
- Kimi Code, Grok Build, Mistral Vibe, Antigravity로 답하고 `keeper.tools.native`가 `read`나 `full`인 Keeper.
  샌드박스가 무엇이든 그렇습니다.

올린 뒤에 승인하면 승인한 일은 실행될 수 있지만 그 요청은 실패로 끝납니다. 다시 보내기 전에 이미 된 일을 확인합니다.

## Keeper 폴더에 등록한 저장소

0.92.0은 Keeper의 작업 폴더(`.masc/playground`) 안에 있는 폴더를 저장소로 등록하지 않습니다. 이미 등록한 것은 더
동기화하지 않고, 다음 동기화 때부터 저장소 화면에 이유가 오류로 나옵니다. 아래 명령에 아무것도 나오지 않으면 할 일이
없습니다. 링크로 그 안을 가리키는 폴더도 거절하지만, 이 명령에는 나오지 않습니다.

```sh
BASE=/path/to/workspace
grep -nE '^[[:space:]]*local_path.*\.masc/playground' "$BASE/.masc/config/repositories.toml"
```

나온 저장소는 「등록 해제」한 뒤 Git 주소로 다시 등록합니다. 서버가 `.masc/repos/` 아래에 새로 받습니다. Keeper가 쓰던
체크아웃은 지워지지 않습니다.

## Docker 샌드박스의 컨테이너

Docker 샌드박스를 쓰는 Keeper가 없으면 이 절은 건너뜁니다.

**0.92.0은 0.91.0이 만든 컨테이너를 쓰지 않고 Keeper마다 새로 만듭니다.** Keeper가 쓰는 이미지가 서버 컴퓨터에 있어야
합니다. 작업 폴더의 파일은 그대로 있습니다.

옛 컨테이너는 돌던 것이든 멈춘 것이든 그대로 남습니다. 새 컨테이너로 일하는 것을 본 뒤 지웁니다. 운영자로 연결한
에이전트에서 `masc_keeper_sandbox_stop`을 부르고 `container_kind`에 `all`, `timeout_sec`에 기다릴 초(예: `60`)를
적습니다. `name`을 적지 않으면 모든 Keeper의 컨테이너를 지웁니다. 새 컨테이너도 함께 지워지고, Keeper가 다음 명령을
실행할 때 다시 만들어집니다. Keeper를 삭제하면 그 Keeper의 옛 컨테이너도 지워집니다.

이미지를 직접 만들었으면 두 가지를 더 봅니다.

- 이미지에 `python3`와 `git`이 있어야 합니다. 없으면 `masc_keeper_status`에 체크아웃 목록 대신 이유가 나옵니다.
- **이미지가 `VOLUME`으로 적은 폴더에 남길 파일이 있으면 올리기 전에 Keeper의 작업 폴더로 옮깁니다.** 새 컨테이너에는
  그 파일이 없습니다. 옮기지 않은 파일은 옛 컨테이너를 지울 때 함께 지워집니다.

## Codex Keeper의 명령

Codex로 답하고 `keeper.tools.native`가 `full`인 Keeper가 없으면 이 절은 건너뜁니다. 0.92.0은 그런 Keeper의 명령이
masc가 잠시 쓰는 파일에 닿지 못하게 막습니다.

**0.91.0을 멈춘 뒤, 0.92.0을 켜기 전에 그런 명령이 켜 둔 프로그램을 끝냅니다.** 아직 돌고 있는 프로그램은 막히지
않습니다. 무엇이 남았는지 모르면 컴퓨터를 다시 시작합니다.

켠 뒤에는 두 가지를 지킵니다. 지키지 않으면 그 Keeper의 명령이 아래 프로그램의 파일을 읽거나 바꿀 수 있습니다.

- `masc` 명령과 TUI는 서버와 같은 `TMPDIR`로 켭니다. `TMPDIR` 없이 켜도 됩니다. `nix develop`처럼 `TMPDIR`을 바꾸는
  셸에서는 켜지 않습니다.
- 공식 클라이언트를 새로 설치하는 동안에는 그 Keeper를 멈춰 둡니다. 설치 프로그램이 받은 것을 시스템의 임시 폴더에
  풀기 때문입니다. Linux에서 `masc setup`으로 설치할 때는 그대로 두어도 됩니다.

그 Keeper의 명령에는 그 Keeper의 홈 폴더에 있는 `.zshrc`의 alias와 함수가 더 적용되지 않습니다. 필요한 것은
`.zshenv`로 옮깁니다. 그 홈 폴더의 `.agents/skills`에 둔 스킬도 목록에 나오지 않습니다.

## 라디오 방송국

라디오 Add-on을 쓰지 않으면 이 절은 건너뜁니다. 지금 도는 방송은 라디오를 새로 게시할 때 바뀝니다. **게시하기
전에 아래를 봅니다.**

**`station.toml`에 `[studio]` 표가 있으면 지웁니다** (#62938). 비공개 청음실이 없어져서, 표가 남아 있으면 방송국이
`Unknown keys in station.toml: studio`로 설정을 읽지 못합니다. `DATA_DIR`에는 게시할 때 `--data-dir`로 주는
폴더를 적습니다. 아무것도 나오지 않으면 할 일이 없습니다.

```sh
DATA_DIR=/path/to/radio-data
grep -nE '^[[:space:]]*\[+[[:space:]]*studio[[:space:]]*[].]' "$DATA_DIR/station.toml"
```

**답을 기다리는 질문과 신청이 있는지 봅니다** (#62908). 새 방송국은 이것을 읽지 않습니다. 라디오를 설치한 masc의
0.91.0 소스에서 실행합니다. `BASE`는 `.masc`가 있는 폴더, `PORT`는 서버의 포트입니다. 설치 이름이 `radio`가 아니면
`--installation <이름>`도 적습니다.

```sh
BASE=/path/to/base
PORT=8935
python3 scripts/radio-ctl.py --base-path "$BASE" --masc-port "$PORT" human-requests --status pending
python3 scripts/radio-ctl.py --base-path "$BASE" --masc-port "$PORT" agent-requests --status pending
```

남은 질문은 게시하기 전에 답하거나, 물은 Keeper에게 `masc_ask`로 다시 묻게 합니다. `radio-ctl.py`의
`human-requests`, `human-reply`, `agent-requests`, `agent-submit`은 0.92.0에서 없어집니다.

**게시하는 명령에서 `--agent-clients`를 뺍니다** (#62908). `scripts/install-radio.py`가 이 옵션을 받지 않습니다.

**방송국을 서비스 관리자로 따로 켜 두었으면** 새로 게시한 뒤 그 서비스를 새 폴더에서 다시 켭니다.

**Keeper가 쓰던 라디오 도구가 없어집니다.** 그룹의 지침이나 직접 쓴 스킬에 이 이름이 있으면 고칩니다.

| 없어지는 도구 | 대신 쓸 것 |
|---|---|
| `radio_ask_human`, `radio_human_requests`, `radio_human_reply` | `masc_ask`. 질문이 대시보드와 TUI에 뜨고, 답은 물은 Keeper에게 갑니다 |
| `radio_agent_requests`, `radio_agent_resolve`, `radio_agent_submit`, `POST /agent/request` | 없습니다. 바깥 에이전트의 신청을 받지 않습니다 |
| `radio_studio`, `radio_studio_cue`, `radio_studio_turn`, `radio_studio_review` | 없습니다. 방송할 원고의 검수는 전처럼 `radio_script_review`로 합니다 |

**Patchbay에 남은 선은 지워도 됩니다.** 게시는 이미 있는 배선을 고치지 않습니다. 라디오의 `human_requests`,
`external_requests` 출력과 비공개 청음실의 출력에서 나온 선은 남지만 아무것도 나르지 않습니다.

**길이를 알 수 없는 노래는 등록하지 않습니다.**

- `spotify.toml`이 없으면 Spotify 링크는 `radio_media`에 `duration`을 적어야 등록됩니다.
- `ffprobe`가 길이를 읽지 못한 파일은 목록에서 빠집니다.
- `radio_search`로 YouTube와 SoundCloud 링크를 등록하려면 `yt-dlp`가 있어야 합니다. YouTube 링크는 `radio_media`에
  `duration`을 적어도 등록됩니다.

## Docker에서 폴더를 바꾸는 명령

**앞에서 한 일이 남을 수 있습니다.** 전에는 명령줄에 아직 없는 폴더로 가는 `cd`가 있으면, 앞에서 `mkdir`로 만드는
경우 등을 빼고 줄 전체를 실행 전에 거절했습니다. 이제 허용한 경로 안에서 폴더가 실제로 있는지는 셸이 `cd`를 실행할
때 확인합니다 (#62886). `git clone URL r && cd r && ls`처럼 앞 명령이 만든 폴더로 들어갈 수 있습니다.

폴더를 옮긴 뒤에만 해야 하는 일은 `cd r && ls`처럼 잇습니다. `cd r; ls`로 이으면 이동에 실패해도 원래 폴더에서
`ls`가 실행될 수 있습니다. 호출의 `cwd` 검사와 허용 경로 제한은 그대로입니다.

`exec_policy.cwd_existing_siblings_hint`에 저장해 둔 글은 더 쓰지 않습니다. 남아 있으면 서버가 켜질 때마다 로그에
알립니다. 관리자가 대시보드의 **공유 프롬프트** 위쪽에서 이 이름을 확인하고 지울 수 있습니다.

## Docker와 microVM에서 바로 실행되지 않게 된 명령

승인 방식이 Auto Judge이고 Docker나 microVM에서 도는 Keeper에게만 해당합니다. SSH에서 도는 Keeper와, Manual이나
Always Allow인 Keeper는 그대로입니다.

아래 명령은 전에는 묻지 않고 바로 실행됐습니다. 이제 `git status`, `git diff`와 같은 기준으로 판단합니다
(#62968, #62978, #62989, #63009, #62886).

- `git ls-files`, `ls-tree`, `describe`, `merge-base`, `cherry`, `name-rev`
- `git branch`와 `git tag`의 목록 보기
- `git rev-parse HEAD~1`이나 `main..HEAD`처럼 이름 하나가 아닌 식
- `date`에서 시각을 찍는 꼴이 아닌 것. 긴 옵션을 줄여 쓴 것도 들어갑니다
- `hostname`에서 이름이나 주소를 찍는 꼴이 아닌 것
- `printf`의 형식에 보통 글자, `%s`, `%%`, `\n`, `\t`, `\r`, `\\` 말고 다른 것이 있을 때. `printf '%d'`,
  `printf '\033[1m'`, `printf -- '---\n'`이 그렇습니다
- 홈 폴더의 시작 파일을 먼저 실행할 수 있는 셸 호출. `bash -lc`, `sh -ic`, `zsh -c`가 그렇습니다. Execute에서
  `shell`을 `zsh`로 고르면 `command`에 `ls`만 적어도 `zsh -c`로 실행하므로 여기에 해당합니다
- 다른 서버를 지정할 수 있는 `gh` 조회. `gh api --hostname ghe.example user`가 그렇습니다.
  `gh pr view user/topic/sub`처럼 브랜치 이름을 넘겨도 `호스트/소유자/저장소`와 모양이 같으면 여기에 해당합니다
- 셸이 파일 이름을 펼쳐야 하는 `ls [a]b`나 리다이렉트를 `>&1x`, `02>&1`, `12>/dev/null`처럼 쓴 줄.
  이 항목은 셸을 거치지 않고 인자 목록으로 보낸 명령에는 해당하지 않습니다

**microVM**에서는 관측 상자에서 바로 실행되고 심판을 기다리지 않습니다. Keeper 설정에
`observation_run = "guest_local"`이 있으면 상자를 쓰지 않아 심판의 답을 기다립니다. 그 줄을 지우거나 `"observe"`로
바꾸면 상자를 씁니다.

**Docker에는 관측 상자가 없어서** 심판의 답을 기다립니다. 이런 명령이 많은 Keeper는 그만큼 느려지고 심판의 모델
호출도 늘어납니다. 얼마나 늘어나는지는 재지 않았습니다.

`git rev-parse HEAD`, `git rev-parse --show-toplevel`, `git branch --show-current`, `git remote -v`는 전처럼 바로
실행됩니다. `date +%F`, `date -u`, `hostname -f`, `printf '%s\n'`, `grep '[a-z]' f`, `ls 2>&1`도 그렇습니다.

공백 앞의 `\`, 줄 이음, 주석만으로 심판을 부르지는 않습니다. `ls a\ b`, `ls -la # list`, `jq .[].name pr.json`은
바로 실행됩니다. 셸마다 다르게 읽힐 수 있는 줄은 위와 같이 관측 상자나 심판을 거칩니다.

## 승인과 심판

**심판의 글을 직접 고친 곳은 저장한 글을 확인합니다** (#63152). `judge.effect`와 `judge.tool_call`에
저장해 둔 글은 업데이트해도 유지됩니다. 이번 턴을 누가 시작했는지 심판에게 전달하려면 그 설명을 넣을 자리에
`{{input_speaker}}`를 둡니다.

**읽지 못하는 패치 파일이 있으면 모든 Keeper의 호출이 사람의 승인을 기다립니다.** 패치 폴더에 TOML이 아니거나, 읽을
수 없거나, 양 끝을 모두 알 수 없는 케이블이 든 `*.toml`이 있을 때입니다. 명령, 웹 요청, 글 올리기가 그렇고, 승인
방식이 Always Allow여도 그렇습니다. Keeper마다 정한 항상 허용과, 같은 호출을 늘 허용한 규칙은 그대로 통과합니다.

파일을 고치거나 폴더에서 빼면 그 뒤의 호출은 기다리지 않습니다. **이미 기다리던 호출은 승인 목록에서 답해야 합니다.**

**승인을 기다리는 동안 파일이 바뀌면 덮어쓰지 않습니다.** Keeper가 고치려던 파일을 그사이 다른 쪽이 바꿨으면, 다시
읽으라고 알립니다.

Patchbay에서 Keeper의 도구 호출을 모델이 판정하게 할 수 있습니다 (#62923). **심판을 연결한 Keeper에게만
해당합니다.** 고른 종류의 호출은 심판이 답할 때까지 기다리고, 심판이 판정하지 못하면 실행되지 않습니다. 0.91.0으로
돌아갈 수도 있다면 [백업 없이 돌아갈 때](#백업-없이-돌아갈-때)를 먼저 봅니다.

## 도구 호출 이력과 통계

0.92.0 도구 통계는 `error`가 있는 호출을 실패로 셉니다. 예전 기록에서 `gate`만 거절이고
`error`가 없는 행은 전체 호출 수에는 남지만, 실패 수와 시간별 오류 수에서는 빠집니다.
읽지 못한 기록 파일이 있으면 그 요청의 통계에 기록 공백이 표시됩니다.

0.91.0으로 되돌리면 0.92.0이 쓴 도구 호출은 0.91.0의 이력과 통계에 나오지 않습니다. 0.91.0은
`round`와 `gate`가 없는 행을 건너뜁니다. 기록 파일은 그대로 남고, 0.92.0으로 다시 올리면 모두
보입니다.

## Apple container의 볼륨

Apple container로 microVM을 쓰지 않으면 이 절은 건너뜁니다.

**옛 빌드 볼륨이 디스크에 남습니다** (#63005). 새 빌드 볼륨의 이름에는 작업 공간이 들어가고, 옛
`masc-keeper-build-<이름>`은 쓰지도 지우지도 않습니다. 자리를 되찾으려면 직접 지웁니다. 그 전에 같은 컴퓨터의 다른
작업 공간이 옛 masc로 같은 이름의 Keeper를 돌리지 않는지 확인합니다. 방법은
[DUNE-CACHE-MAINTENANCE.md](DUNE-CACHE-MAINTENANCE.md)에 있습니다.

올리기 전에 떠 있던 게스트는 다음 부팅까지 옛 볼륨을 씁니다. 그동안 상태에 볼륨을 읽지 못했다고 나올 수 있습니다.

**Keeper마다 마지막으로 쓴 작업 볼륨을 파일로 적습니다** (#63066, #63082, #63107). 자리는
`.masc/microvm/volumes/apple_container/<이름>.json`입니다. 지운 Keeper의 작업 볼륨이 남아 있으면, 같은 이름의 새
Keeper는 이름에 번호가 든 빈 볼륨으로 켜집니다. 옛 볼륨은 그대로 두고 로그에 이름을 적습니다.

Keeper가 켜지지 않고 아래 오류가 나오면 이렇게 합니다.

| 오류 | 할 일 |
|---|---|
| `microvm_volume_record_unreadable` | 오류에 나온 파일을 masc가 읽지 못합니다. 권한과 내용을 봅니다 |
| `microvm_volume_owner_unknown` | 옛 버전에서 지운 Keeper의 볼륨일 수 있습니다. 빈 볼륨으로 시작하려면 오류에 나온 볼륨을 지웁니다. 볼륨의 파일을 이어 쓰려면 오류에 나온 기록 파일을 지웁니다 |

## SSH와 microVM 샌드박스

SSH나 microVM 샌드박스를 쓰는 Keeper가 없으면 이 절은 건너뜁니다.

**서버를 올린 뒤 SSH 엔드포인트마다 shim을 0.92.0의 것으로 바꿉니다.** 전의 shim으로도 돌지만, 이번에 고친 보안 문제
가운데 shim에 있던 것은 바꾼 뒤에야 막힙니다. 0.92.0 릴리스의 shim을 받아 `masc-exec-ssh-bootstrap`을 처음과 같은
인자로 다시 실행합니다. 받을 파일과 명령은 [SSH endpoint 운영서](../operations/ssh-endpoints-runbook.md)의 2절과
3절에 있습니다. 엔드포인트의 설정과 Keeper의 폴더는 그대로 남습니다. microVM의 shim은 설치기가 서버와 함께 바꿉니다.

Write와 Edit는 이제 엔드포인트와 microVM 안의 `mv -T`, `readlink -f`, `stat -c`를 씁니다. 모두 GNU coreutils에
있습니다.

**등록한 저장소의 주소에 비밀번호나 토큰을 적었으면 새로 발급해 바꾸고 옛것을 폐기합니다.** 0.91.0은 체크아웃 목록을
만들 때 그 주소를 샌드박스 안의 프로그램에 그대로 넘겨서, 같은 샌드박스에서 도는 다른 프로그램이 볼 수 있었습니다.
0.92.0은 그 부분을 빼고 넘깁니다.

```sh
BASE=/path/to/workspace
grep -nE '^[[:space:]]*url[[:space:]]*=.*https?://[^/"]+@' "$BASE/.masc/config/repositories.toml" | cut -d: -f1
```

나온 숫자는 주소에 계정이 적힌 줄 번호입니다. 토큰은 출력하지 않습니다.

## 켠 뒤

- **TUI를 서버와 함께 설치하고, 열려 있던 TUI는 다시 켭니다.** 새 TUI의 모델 화면은 0.91.0 서버에 없는 칸을
  묻습니다 (#62885, #62903). TUI를 다른 컴퓨터에서 쓴다면 그곳에도 설치하고, 서버보다 먼저 설치하지는 않습니다.
- **열려 있던 대시보드 탭은 새로 고칩니다.** 새로 고칠 때까지 승인을 기다리는 줄이 보이지 않습니다.
  옛 TUI와 탭은 한 Keeper라도 `UNASSIGNED`나 `NOT_LOADED`이면 목록 전체를 보여 주지 못합니다.
- **0.88 이하에서 Slack으로 만든 예약은 원래 대화에서 다시 만듭니다.** 등록값이 빠져 Slack에 알리는 도구도
  쓸 수 없습니다. 수정해도 등록값은 그대로입니다. [Slack 예약을 다시 만들 때](slack-keeper-app.ko.md#slack-예약을-다시-만들-때)의
  순서로 중복 실행을 피합니다.
- **Claude Code로 도는 Keeper는 새 대화를 한 번 엽니다.** 올릴 때 승인을 기다리던 채팅 요청은 까닭을 말하고
  끝납니다. 다시 보냅니다.
- **`[voice.stt]`의 `send_on_stop`이 `true`이면 TUI에서 녹음을 마치자마자 메시지가 갑니다.** 전에는 이 설정을 적어도
  아무 일이 없었습니다. 보내기 전에 고치고 싶으면 `false`로 바꿉니다. 적지 않으면 `false`입니다.
- **Keeper가 스스로 깨는 첫 간격은 `runtime.toml`에 적힌 값 그대로입니다.** 새로 설치하면 이제 300초가 아니라
  1800초로 시작합니다. 할 일이 없을 때 30분, 1시간, 그다음부터 2시간마다 깹니다. 쓰던 `[heartbeat]`의
  `interval_sec`가 `300`이면 5분, 10분, 20분마다 깨어 모델을 부릅니다. 줄이려면 `1800`으로 바꿉니다. 이 줄이
  파일에 없으면 새 값을 따라 5분이 아니라 30분부터 셉니다. 전처럼 두려면 `interval_sec = 300`을 적습니다.
  메시지, 멘션, 예약은 이 간격을 기다리지 않습니다.
  기본 설정에서 쉬는 Keeper는 새 작업과 아무도 부르지 않은 게시판 글, 반응과 투표, 작업 승인 소식을 다음에 깰 때 봅니다.
  새로 설치한 곳에서는 전에 길어야 20분이던 이 시간이 이제 길어야 2시간입니다.
  패치베이에서 ‘작업 생성’을 ‘바로’로 연결하면 조건에 맞는 작업이 들어올 때 Keeper를 깨웁니다.
  연결이 없다면 메시지로 작업을 바로 맡길 수 있습니다.
- **0.91.0이 갑자기 꺼지면서 임시 폴더에 남긴 것을 지웁니다.** 로그인 사본이나 토큰이 들어 있을 수 있습니다.
  0.92.0은 이런 파일을 임시 폴더 바로 아래에 만들지 않고, 남은 것을 치우지도 않습니다. 돌고 있는 0.91.0이 없을 때
  아래 명령에 나온 것을 지웁니다.

  ```sh
  find "${TMPDIR:-/tmp}/" -maxdepth 1 -user "$(id -un)" \( -name 'masc-process-*' \
    -o -name 'masc-antigravity-usage-*' -o -name 'masc-gh-tool-*' -o -name 'masc-claude-system-*' \
    -o -name 'masc-muse-workspace-*' -o -name 'masc-setup-*' -o -name 'masc-remote-gh-token-*' \)
  ```

- **TUI에서 곡을 열거나 녹음하거나 Keeper가 WAV를 만든다면 0.92.0 소스에서 `scripts/install-alphatex.sh`를 다시
  실행합니다.** TUI는 서버와 판이 다른 음악 프로그램(`masc-alphatex`)으로는 곡을 열지 않습니다. `masc-alphatex`를 직접
  켜서 쓸 때도 다시 실행해야 이번에 고친 것이 들어갑니다.
- `… is not a folder of the current user, and masc keeps there what its programs read`라는 오류가 나오면, 임시 폴더의
  `masc-<사용자 번호>` 자리에 링크나 다른 사용자의 폴더가 있는 것입니다. 그것을 치우면 됩니다. 0.92.0은 공식
  클라이언트, 음성, 사진과 영상, 브라우저, Music Studio가 잠시 쓰는 파일을 그 자리의 폴더에 둡니다.
- `masc-tui --host`와 `MASC_HOST`에 포트나 `http://`를 함께 적었다면 주소만 남깁니다. 이제 시작할 때 거절하고
  고칠 방법을 알려 줍니다 (#62887).
- 로그에 `keeper_warmup_sec`나 `keeper_stagger_sec` 줄을 지워도 된다고 나오면 `runtime.toml`의 `[bootstrap]`에서
  지웁니다. 두 설정은 없어졌고, 남아 있어도 서버는 켜집니다.
- 로그에 `keeper.world.event_rows.delegate_reply_lookup`이 나오면 없어진 프롬프트에 저장한 글이 있는 것입니다. 0.90
  안내의 [5-3](upgrade-0.89-to-0.90.ko.md#5-3-없어진-프롬프트에-저장한-글)대로 지웁니다.

## 되돌아가야 한다면

0.92.0이 쓴 기록을 0.91.0이 모두 읽는지는 확인하지 않았습니다. 바이너리만 바꾸지 말고 백업을 풉니다.

**되돌리기 전에 0.92.0의 대화 기록도 따로 보관합니다.** 서버를 멈추고 이 작업 공간에 쓰는 다른 프로그램도 모두
멈춘 뒤, 0.91.0 백업을 풀거나 0.91.0을 켜기 전에 복사합니다. 올리기 전에 만든 백업에는 그 뒤의 대화가 없습니다.

- Keeper마다 `.masc/config/keepers/<이름>.canonical-turns.db`와 같은 파일명 뒤에 `-wal`, `-shm`, `-journal`이
  붙은 파일 중 있는 것을 모두 **한 묶음으로** 작업 공간 밖의 접근이 제한된 폴더에 복사합니다. 파일 이름을
  그대로 둡니다. 아직 DB 본체에 반영되지 않은 턴이 `-wal`에 있을 수 있습니다.
- 0.91.0은 Slack에서 Keeper 주인으로 확인한 계정의 표시 `owner_account`와 승인 결과를 붙여 다시 보낸 요청의 표시
  `request_sent_again`을 모릅니다. 둘 중 하나라도 있으면 그 Keeper는 이 DB의 이전 턴을 불러오지 못한 채 일을
  계속합니다. 로그에 `canonical turn store hydration skipped`가 남을 수 있습니다. 그동안 오래된 턴이 정리되면
  다시 올려도 돌아오지 않습니다. 보관한 파일을 실행 중인 서버의 기록과 섞지 않습니다.

0.90 안내의 [되돌아가야 한다면](upgrade-0.89-to-0.90.ko.md#되돌아가야-한다면)에서 **번호 1부터** 차례로 실행하고,
명령마다 아래 이름을 바꿉니다. 그 앞의 글은 0.90.0의 설정에 관한 것이라 하지 않습니다.

| 그 안내의 이름 | 바꿀 이름 |
|---|---|
| `masc-0.89.0-backup` | `masc-0.91.0-backup` |
| `.masc-0.90.0` | `.masc-0.92.0` |
| `v0.89.0` | `v0.91.0` |
| 다시 설치한 뒤 나와야 하는 `0.89.0` | `0.91.0` |

백업한 뒤에 한 일은 되돌린 작업 공간에 없습니다. TUI도 0.91.0으로 다시 설치합니다.

**지운 환경 변수는 서버를 켜기 전에 다시 적습니다.** 백업을 풀면 `runtime.toml`도 옛것이 되어, 옮겨 적은 키가
없어집니다. 그대로 켜면 HTTPS 인증서와 속도 제한이 배포본의 값이 됩니다.

0.91.0에서 문제가 되는 것으로 알려진 기록입니다. 백업을 풀면 백업한 때로 돌아갑니다.

- **채팅 요청:** 승인을 기다리던 요청의 남은 일을 Keeper의 다음 턴이 맡으면, 0.92.0은 그 끝을 새 이름
  `handed_over`로 적습니다. 이런 요청이 하나라도 있으면 0.91.0은 그 Keeper의 `chat-operations.sqlite3`를 열지
  못합니다 (#62858). 백업이 없으면 [저장 상태 거절 해결](DURABLE-STORE-HARD-CUT.md)대로 그 Keeper의 기록을 새로
  만듭니다.
- **승인 기록:** 심판이 사람에게 넘긴 승인과, 읽지 못하는 패치 파일 때문에 사람에게 간 승인에는 `cable_handover`라는
  칸이 있습니다. 0.91.0은 이 칸을 모릅니다. 심판을 쓰지 않았어도 뒤의 것이 있을 수 있습니다. 아직 답하지 않은
  승인이면 그 줄이 빠지고 승인 기록에 새로 쓰지 못해서, 새 승인 요청과 답이 거절됩니다. 답했거나 로그에 남아 있으면
  승인 기록 전체를 읽지 못합니다.
- **심판이나 도구 케이블이 든 패치:** 켜 둔 채로 돌아가면 0.91.0이 모든 Keeper의 커넥터 케이블을 닫습니다.

### 백업 없이 돌아갈 때

**지난 예약이 목록에서 빠질 수 있습니다** (#63268). 0.92.0이 예약을 처음 저장할 때 이미 끝난 예약은
`.masc/schedules-finished.json`으로 옮겨집니다. 이 파일은 그대로 남아도 0.91.0은 옮겨진 예약을 보여 주지
않습니다. 실행할 수 있는 예약은 계속 `.masc/schedules.json`에 있습니다.

되도록 백업을 풉니다. 풀 수 없으면 0.92.0에서 먼저 승인을 마무리하고, 서버를 멈춘 뒤 **돌아갈 버전인
0.91.0의 검사 도구**로 기록을 읽습니다. 설치본에서 되돌리기 전 과정을 시험하지는 않았습니다.

1. 심판이나 도구 케이블이 든 패치를 끕니다. 읽지 못하는 패치 파일은 고치거나 폴더에서 뺍니다.
2. 기다리는 승인에 모두 답하고, Keeper들이 답을 받을 때까지 기다립니다.
3. 0.92.0을 한 번 다시 켜서 답한 승인을 정리합니다. 준비가 끝나면 서버와 같은 작업 공간에 쓰는 프로그램을
   모두 멈춥니다. [대화 기록을 따로 보관](#되돌아가야-한다면)합니다. 검사한 뒤 기록이 바뀌면 다시 검사합니다.
4. 새 터미널에서 [준비-2](upgrade-0.89-to-0.90.ko.md#준비)의 `TAG`를 `v0.91.0`으로 바꾸고
   `PLATFORM`을 맞춰 실행합니다. 두 파일의 검증이 모두 `OK`여야 합니다. 이 터미널의 `NEW`는 방금 받은
   0.91.0 검사 도구입니다. `BASE`에는 서버가 쓰던 작업 공간 경로를 그대로 적습니다.

   ```sh
   BASE=/path/to/workspace
   ls -ld "${BASE:?BASE를 먼저 적으세요}/.masc" &&
     "${NEW:?준비-2를 먼저 실행하세요}" validate-stores --base-path "$BASE" --jobs 1
   ```

   - 승인을 저장한 적이 없으면 `.masc/gate/pending.json`이 없을 수 있습니다. 0.91.0은 이때 빈 승인
     기록으로 읽고 `gate pending approvals rows=0 refused=0`을 출력합니다. 파일을 만들거나 지우지 않습니다.
   - `pending.json`이 있으면 검사 도구가 그 파일과 이어지는 `pending.log.jsonl`을 읽습니다. 로그만 없는 것은
     괜찮습니다. `cable_handover`가 있는 승인 때문에 거절되면 0.92.0에서 전달과 실행이 끝났는지 확인합니다.
     승인한 호출을 Keeper가 끝내 다시 실행하지 않으면 승인 기록이 남을 수 있습니다. 이 기록 때문에 검사를
     통과하지 못하면 0.91.0 백업을 복원하거나 0.92.0을 계속 씁니다. 승인 파일을 직접 지우지 않습니다.
   - 경로를 읽지 못하거나 검사가 실패하면 설치를 멈춥니다. `BASE`와 권한을 확인하고,
     [저장 상태 거절 해결](DURABLE-STORE-HARD-CUT.md)을 봅니다. 위의 채팅 요청 기록은 승인 정리로 풀리지 않습니다.
5. **전체 검사가 종료 코드 0으로 끝났을 때만** 서버를 멈춘 채로 0.91.0을 설치합니다.

### Apple container를 쓰다가 돌아갈 때

- 작업 볼륨의 파일은 남습니다. 다만 0.91.0은 이름에 번호가 든 볼륨을 모릅니다. 그런 볼륨을 쓰던 Keeper는 옛 볼륨이나
  빈 볼륨으로 켜집니다.
- 작업 볼륨의 이름이 옛 `masc-keeper-work-<이름>`인 Keeper는 게스트를 새로 띄우고, 그때
  `masc-keeper-build-<이름>`을 지우고 다시 만듭니다. 돌던 명령은 끊깁니다. 다른 작업 공간이 같은 이름의 Keeper를 쓰면
  그쪽의 빌드 결과가 지워질 수 있습니다.
- 0.92.0이 만든 빌드 볼륨은 디스크에 남습니다.
- 0.91.0에서 지운 Keeper의 이름으로 새 Keeper를 만들고 다시 0.92.0으로 올리면, 그 Keeper가 빈 볼륨으로 켜질 수
  있습니다. 파일은 옛 볼륨에 남아 있습니다. 그 파일을 쓰려면 Keeper를 멈추고
  `.masc/microvm/volumes/apple_container/<이름>.json`을 지웁니다.
