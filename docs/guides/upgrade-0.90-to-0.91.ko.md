# 0.90.0에서 0.91.0으로 올리기

괄호 안 번호는 근거가 되는 변경의 PR 번호입니다.

## 올리는 순서

이 안내에는 0.90.0 뒤에 바뀐 것만 있습니다. 백업, 검사, 설치, 되돌리기의 명령은
[0.89.0에서 0.90.0으로 올리기](upgrade-0.89-to-0.90.ko.md)의 것을 이름만 바꿔 씁니다. 그 안내의
1단계와 3단계는 하지 않습니다.

**macOS는 26 이상이어야 합니다** (#62705). 그보다 낮은 macOS에서는 0.91.0의 설치기가 아무것도 내려받지 않고
멈춥니다. 서버를 멈추기 전에 Mac에서 `sw_vers -productVersion`으로 봅니다. TUI만 쓰는 Mac도 같습니다. 26보다
낮으면 macOS를 먼저 올리거나 0.90.0에 머뭅니다. 0.90.0이 macOS 15에서 쓸 수 있는 마지막 버전입니다.

1. **0.90.0이 도는 동안** [SSH 기기의 shim](#ssh-기기의-shim), [masc 밖의 앱과 감시 도구](#masc-밖의-앱과-감시-도구),
   [메모리와 주소 공간](#메모리와-주소-공간), [Antigravity Keeper의 폴더](#antigravity-keeper의-폴더)를
   봅니다.
2. **멈추고 백업합니다.** [0.90 안내의 준비](upgrade-0.89-to-0.90.ko.md#준비)에서 [준비-1]과
   [준비-2]를, [2단계](upgrade-0.89-to-0.90.ko.md#2-멈추고-백업하기)를 모두 실행합니다. 두 곳을 바꿉니다.
   - [준비-2]의 `TAG=v0.90.0`은 `TAG=v0.91.0`으로.
   - **[백업-1]의 `masc-0.89.0-backup.tar`는 `masc-0.90.0-backup.tar`로.** 그대로 두면 0.90.0으로 올릴 때
     만든 백업을 덮어씁니다.
3. **설정을 고칩니다.** 이 안내의 나머지 절에서 `runtime.toml`과 `.masc`의 파일을 고치라는 것을 합니다.
   **보관한 Add-on 증거가 있으면 [그 절](#보관한-add-on-증거)의 명령도 이때 실행합니다.** 건너뛰고 0.91.0을
   켜면 보관한 파일이 지워집니다.
4. **검사하고 설치합니다.** 0.90 안내의 [4단계](upgrade-0.89-to-0.90.ko.md#4-검사하고-설치하기)에서
   [검사-1], [검사-2], [설치-1]만 차례로 실행합니다. 거기 있는 [고치기-task]는 0.90.0으로 올릴 때의
   일입니다. 검사가 거절하면 고친 뒤에 설치합니다. 설치 끝에 `a carried Add-on package` 경고가 나오면
   [설치-2]도 실행합니다.
   검사가 `lane-addon tool request owners`를 거절하거나 `unclassified:` 줄에
   `lane-addons/tool-request-owners-settled`를 적으면
   [없앤 Add-on의 요청 기록](#없앤-add-on의-요청-기록)을 봅니다. **검사의 `fresh state:` 줄대로 지우지
   않습니다.**
5. **켠 뒤** [화면을 새로 엽니다](#켠-뒤).

돌아가려면 [되돌아가야 한다면](#되돌아가야-한다면)을 봅니다.

## SSH 기기의 shim

SSH 기기(`runtime.toml`의 `[exec.ssh.endpoints.…]`)가 없으면 이 절은 건너뜁니다. microVM의 shim은 설치기가
서버와 함께 바꿉니다.

**서버를 올리기 전에 기기의 shim을 먼저 봅니다** (#62864). 0.91.0은 shim이 `effect_box`를 할 수 있다고 답한
기기에만 명령을 보냅니다. 0.83.17까지의 shim은 이 답을 하지 않습니다. 그런 기기에서는 파일을 바꿀 수 있는
명령이 모두 `remote_ssh_effect_box_missing`으로 거절됩니다.

기기마다 서버와 같은 계정과 키로 묻습니다. `BASE`는 `.masc`가 있는 폴더, `NAME`은
`[exec.ssh.endpoints.…]`의 이름입니다. 포트, 계정, 주소는 `runtime.toml`의 `port`, `user`, `host`입니다.
`identity_file`이나 `known_hosts_file`을 적어 두었으면 그 경로를 씁니다.

```sh
BASE=/path/to/base
NAME=builder
ssh -F none -o BatchMode=yes -o IdentitiesOnly=yes \
  -i "$BASE/.masc/ssh/$NAME.key" \
  -o UserKnownHostsFile="$BASE/.masc/ssh/known_hosts.d/$NAME" \
  -p <포트> <계정>@<주소> masc-exec-shim --probe
```

`tenant_id`가 있는 기기에서는 `masc-exec-shim` 대신
`<tenant_remote_home>/.local/bin/masc-exec-shim-<tenant_id>`를 적습니다.

접속이 안 되거나 `command not found`가 나오면 shim의 답이 아닙니다. 계정과 경로를 먼저 고칩니다.
JSON 답의 `capabilities`에 `effect_box`가 있으면 할 일이 없습니다. 없으면 답의 `release`를 봅니다.

- **0.83.17 이하이거나 `release`가 없으면** shim을 0.90.0 릴리스의 것으로 바꿉니다. 0.83.17까지와는 설정
  파일도 다르므로 [SSH endpoint 운영서](../operations/ssh-endpoints-runbook.md)의 "The build that adds the
  Effect box" 대목에서 `read_roots=`를 먼저 읽습니다. 그 대목은 서버를 멈추라고 하지만, 0.90.0 서버는 이미
  Effect 상자를 알아 멈추지 않아도 됩니다. 바꾸는 동안 그 기기로 가는 명령은 실패할 수 있습니다.
- **그보다 새것이면** 기기의 커널이 Landlock ABI 3을 갖추지 못한 것입니다. Linux 6.2 이상이 필요합니다. 이런
  기기에서는 0.90.0에서도 shim이 같은 명령을 거절했습니다.

서버를 올린 뒤에 바꿔도 됩니다. 다음 명령부터 풀리고, 서버를 다시 켜지 않습니다.

## masc 밖의 앱과 감시 도구

아래 이름을 읽는 앱이나 스크립트가 있으면 고친 판을 준비한 뒤에 올립니다. `WATCHERS`에는 그 파일이 있는
폴더를 적습니다. 아무것도 나오지 않으면 이 절은 끝입니다.

```sh
WATCHERS=/path/to/scripts
grep -rnE \
  -e '(runtimeResolved|defaultRoute|defaultRuntime|spareLane|maxContextSource|assignmentSource)' \
  -e 'Runtime(MediaOverrides|Transport|AssignmentSource)([^a-zA-Z]|$)' \
  -e 'masc_keeper_telemetry_events_consumed_total' \
  -e '(keepers/oauth/disconnect|scheduledAutomation|ScheduleHold)' \
  -e '(runtimeParams|RuntimeParam([^a-zA-Z]|Meta|Value|(Bool|Float|Int|Structured|Text)Value)|runtime/params([^a-zA-Z]|$))' \
  -e '(providerUsageHistory|ProviderUsageHistoryPoint|ModelUsageWindow|usedFraction)' \
  "$WATCHERS"
```

**GraphQL `runtimeResolved`에서 다음 칸이 없어집니다** (#62670). 하나라도 물으면 쿼리 전체가 거절됩니다.
대신 `modelSettings`로 읽습니다.

| 없어지는 것 | `modelSettings`에서 읽을 것 |
|---|---|
| `defaultRuntime`, `defaultRoute` | `defaultOrder`. 런타임이 아니라 **순서의 이름**입니다. 부르는 모델은 `orders`에서 그 이름의 단계로 봅니다 |
| `spareLane` | `spareOrder` |
| `media` | `media` |
| Keeper의 `assignmentSource` | Keeper의 `followsDefault` |
| 런타임의 `transport`와 `maxContextSource`, 레인의 `declared` | 없습니다 |
| 타입 `RuntimeMediaOverrides`, `RuntimeTransport`, `RuntimeAssignmentSource` | 없습니다. 위 칸만 쓰던 타입입니다 |

**`modelSettings`는 관리자만 읽습니다.** 관리자가 아닌 토큰으로 `runtimeResolved`를 읽던 앱은 이 값을 더
읽지 못합니다.

**지표 `masc_keeper_telemetry_events_consumed_total`이 없어집니다** (#62689). 이 지표로 만든 그래프와 알림을
지웁니다. 세던 이벤트는 전처럼 `.masc/agent-core-events/`에 남습니다.

**Keeper에서 서비스를 떼어도 로그인은 서비스 쪽에 살아 있습니다** (#62623).
`POST /api/v1/keepers/oauth/disconnect`는 `"revoke": true`를 보낼 때만 서비스에 로그인을 끝내 달라고 합니다.
전처럼 끝내야 하는 스크립트는 이 값을 더합니다. Google은 로그인 하나를 끝내면 같은 앱으로 한 로그인을 모두
끝내므로, 다른 Keeper의 연결도 끊길 수 있습니다. 대시보드에서는 떼는 창의 체크 상자로 고릅니다.

**예약한 Lane 동작은 작업자가 실제로 시작했을 때 성공이 됩니다** (#62671). 전에는 요청을 줄에 넣으면
성공이었습니다. 시작할 때까지는 예정 상태로 남고, GraphQL에는 까닭이 새 타입
`ScheduleHoldTargetNotStarted`로 나옵니다. 까닭의 종류를 모두 나열한 앱은 이것을 더합니다. 한 일정에서는 한
번에 하나만 기다리고, 스케줄 실행기가 두 번 도는 시간보다 짧은 간격은 새로 만들거나 고칠 때 거절됩니다.

**GraphQL `runtimeParams`와 `POST /api/v1/runtime/params/set`, `/clear`가 없어집니다** (#62732). 이것을 묻는
쿼리는 거절됩니다. 값은 `masc config set`으로 바꾸고, 새 키는 [「다시 시작하지 않고 바꾸는 값」에 저장한
설정](#다시-시작하지-않고-바꾸는-값에-저장한-설정)의 표에서 찾습니다. `slack.trigger_policy`와
`discord.trigger_policy`는 `masc config set`이 받지 않습니다. 커넥터 설정 화면이나 `runtime.toml`에서 바꿉니다.

**GraphQL `providerUsageHistory`의 `points`에서 `kind`는 이제 글자가 아닙니다** (#62803). 계정의 한도와 같은 타입
`UsageWindowKind`입니다. 전처럼 하위 칸 없이 `kind`만 물으면 쿼리 전체가 거절됩니다. 이렇게 묻습니다.

```graphql
kind {
  __typename
  ... on UsageWindowKindNamed { name }
  ... on UsageWindowKindMinutes { minutes }
  ... on UsageWindowKindLabel { label limit }
}
```

| 전의 글자 | 이제 읽을 것 |
|---|---|
| `five_hour`, `seven_day` | `name`의 `FIVE_HOUR`, `SEVEN_DAY` |
| `duration_240m` | `minutes`의 `240` |
| `provider:` 뒤의 이름 | `label`의 그 이름. masc가 아는 한도이면 `limit`에 종류도 나옵니다 |

**Kimi 요금제의 한도는 이름도 바뀝니다** (#62812). `usage (provider resetTime)`이 `usage (provider reset time)`이 됩니다.
전에 저장한 기록과 계정의 한도에도 새 이름으로 나옵니다. 이 이름을 글자로 비교하는 앱은 새 이름으로 고치거나,
`limit`이 `WHOLE_PLAN`인지 봅니다.

**모델 화면의 한도 종류 `ModelUsageWindow`에 값 14개가 더해집니다** (#62711, #62785). 전에는 `OTHER`로 나오던 한도가
`MONTH`, `BALANCE`, `KEY_SPEND` 같은 이름으로 나옵니다. `OTHER`는 masc가 모르는 한도에만 남습니다. `OTHER`를 찾거나
값을 모두 나열한 앱은 고칩니다.

## 메모리와 주소 공간

서버가 도메인마다 쓰는 minor heap이 32 MiB에서 128 MiB로 커집니다 (#62699). 바쁜 도메인마다 메모리를
최대 96 MiB 더 씁니다. 서버를 켤 때 예약하는 주소 공간은 4 GiB에서 16 GiB가 됩니다. 예약한 만큼 메모리를
쓰는 것은 아니지만, **주소 공간을 16 GiB 가까이나 그 아래로 제한했다면 서버가 켜지지 않습니다.** 그때는
`Not enough heap memory to reserve minor heaps`가 나옵니다.

서버를 켜는 사용자와 셸에서 봅니다. systemd로 켠다면 서비스 파일의 `LimitAS=`도 봅니다.

```sh
ulimit -v
```

`unlimited`이면 할 일이 없습니다. 숫자(KiB)가 나오면 제한을 없애거나 넉넉히 올립니다. 제한을 바꿀 수 없거나
컴퓨터의 메모리가 적으면 예전 크기로 켭니다. 두 값을 **함께** 적습니다. 이 변수가 있으면 서버는 둘 다
스스로 정하지 않습니다.

```sh
export OCAMLRUNPARAM='s=4M,o=100'
```

전부터 `OCAMLRUNPARAM`을 적어 두었다면 그 값이 그대로 쓰이고, 달라지는 것은 없습니다.

## Antigravity Keeper의 폴더

모델 계정에 Antigravity(`driver = "antigravity"`)가 있을 때만 봅니다. 0.91.0은 그 Keeper의 대화를 사용자
설정 폴더 아래 `masc/official-clients/`에 둡니다. **그 폴더가 작업 공간 안에 있으면 Antigravity로 답하는
Keeper가 시작하지 않습니다** (#62657). 홈 폴더를 작업 공간으로 쓸 때 그렇습니다. Codex와 Muse Code는
0.90.0에서도 같았습니다.

서버를 켜는 사용자와 환경 변수로 실행합니다.

```sh
BASE=/path/to/workspace
grep -nE "^[[:space:]]*driver[[:space:]]*=[[:space:]]*[\"']antigravity[\"']" "$BASE/.masc/config/runtime.toml"
python3 - "$BASE" <<'PY'
import os, sys

base = os.path.realpath(sys.argv[1])
home = os.environ.get("XDG_CONFIG_HOME", "")
home = home if os.path.isabs(home) else os.path.expanduser("~/.config")
folder = os.path.realpath(os.path.join(home, "masc"))
print(folder, "→ 작업 공간 안입니다" if os.path.commonpath([base, folder]) == base else "→ 괜찮습니다")
PY
```

`driver` 줄이 나오지 않거나 「괜찮습니다」가 나오면 이 절은 끝입니다. 둘 다 아니면 **서버를 멈추고 백업한
뒤에** 설정 폴더를 작업 공간 밖으로 옮깁니다. `NEWCONF`에는 서버를 켜는 사용자가 가진, 작업 공간 밖의
폴더를 적습니다. 그 경로에 링크가 있어도 되지만, `masc/official-clients`부터 Keeper마다 있는 폴더까지는
링크를 두지 않습니다. 있으면 Keeper가 시작하지 않습니다. Keeper의 폴더 안에 서버가 만든 링크는 그대로 둡니다.

```sh
NEWCONF=/path/outside/workspace/config
OLDCONF="${XDG_CONFIG_HOME:-$HOME/.config}"
mkdir -p "$NEWCONF" && test ! -e "$NEWCONF/masc" && cp -Rp "$OLDCONF/masc/." "$NEWCONF/masc" && echo '복사했습니다'
```

그다음 서버와 `masc` 명령을 켜는 곳마다 `XDG_CONFIG_HOME`을 `NEWCONF`의 경로로 정합니다. 그 값으로 위의
Python 확인을 한 번 더 실행해 「괜찮습니다」가 나오는지 봅니다.

- **`masc` 폴더를 복사하지 않고 변수만 바꾸면 서버가 켜지지 않습니다.** 그 폴더에 이 작업 공간의 계정
  기록이 어디 있는지가 적혀 있습니다. `the external store does not confirm it`이 나오면 이 경우입니다.
- 옛 `masc` 폴더는 지우지 않습니다. 계정 저장소가 아직 그 안에 있을 수 있고, 되돌아갈 때도 씁니다.
- `XDG_CONFIG_HOME`은 서버가 켜는 다른 프로그램도 봅니다. 서버와 Keeper가 옛 폴더에 있던 설정을 쓴다면(예:
  `gh`, `git`, `muse`) 그 폴더도 복사합니다.

## 없앤 Add-on의 요청 기록

[검사-1]이나 [검사-2]가 `lane-addon tool request owners`를 거절하거나, `unclassified:` 줄에
`lane-addons/tool-request-owners-settled`를 적을 때만 봅니다. 서버는 멈춘 채로 둡니다.

**거절됐다고 모두 지우지 않습니다.** 지금 쓰는 Task 검증, Goal 검증, Candle 감정, 이미지 읽기의 요청도 같은 곳에
있고, 본문이 없거나 내용이 틀려도 같은 이름으로 거절합니다. 검사의 `fresh state:` 줄은 거절한 요청 하나가
아니라 같은 종류의 요청이 모두 든 폴더 둘을 말합니다.

이 변경으로 지울 것은 11월에 없앤 Add-on 둘(Curator와 Librarian)이 남긴 것뿐입니다. 0.91.0에는 그 요청을 읽는
곳이 없습니다 (#62674, #62722). 아래 명령이 그 요청의 파일과 종류를 보여 줍니다. 아무것도 지우지 않습니다.

```sh
BASE=/path/to/workspace
OWNERS="$BASE/.masc/lane-addons/tool-request-owners"
if [ -d "$OWNERS" ]; then
  find -H "$OWNERS" -type f -name '*.json' -exec jq -r '
    select(.scope == "workspace-curator" or (.scope | startswith("keeper-librarian-")))
    | "\(input_filename)\t\(.scope)"' {} \;
else
  echo "폴더가 없습니다: $OWNERS"
fi
```

「폴더가 없습니다」가 나오면 `BASE`를 고쳐 다시 실행합니다. `jq`의 오류가 나온 파일은 종류를 모르는 것이므로
지우지 않습니다.

- **지웁니다:** 명령에 나온 파일이 든 폴더. 한 폴더에는 한 종류의 요청만 있습니다. `tool-request-bodies/`에 이름이
  같은 폴더가 있으면 그 요청의 본문이니 함께 지웁니다.
- **지웁니다:** `lane-addons/tool-request-owners-settled` 폴더. 끝난 요청을 옮겨 두던 곳이고 이제 쓰지 않습니다.
  검사가 거절하지는 않지만, 남아 있으면 `tool-blob-maintenance`가 아무것도 지우지 않습니다.
- **지우지 않습니다:** 나머지 모두. 이 변경 때문에 거절된 것이 아닙니다. `refusal:` 줄의 까닭을 읽고
  [저장 상태 거절 해결](DURABLE-STORE-HARD-CUT.md#lane-add-on-tool-request-owners)에서 그 까닭만 찾습니다.
  그 문서의 지우는 순서는 폴더를 통째로 지우므로 따르지 않습니다. 까닭을 모르면 설치하지 않고 0.90.0에
  머뭅니다. 아직 설치 전이므로, 3번에서 고친 설정을 되돌리고 서버를 다시 켜면 됩니다.

지운 뒤 [검사-1]과 [검사-2]를 다시 실행하고, 통과하면 「올리는 순서」 4번의 [설치-1]로 돌아갑니다.

## 켠 뒤

- **TUI를 서버와 함께 0.91.0으로 설치하고, 열려 있던 TUI는 다시 켭니다.** 옛 TUI는 새 한도의 종류를 읽지
  못해 모델 화면이 열리지 않습니다 (#62711, #62785). 질문이 거절되어 실패로 끝난 정산이 장부에 있으면 Candle
  화면도 보이지 않습니다 (#62672). TUI를 다른 컴퓨터에서 쓴다면 그곳에도 설치합니다. 서버보다 먼저
  설치하지는 않습니다. 새 TUI는 0.90.0 서버에 없는 칸을 물어 계정의 사용량을 읽지 못합니다 (#62774).
- **열려 있던 대시보드 탭은 모두 새로 고칩니다.** 옛 탭은 결제가 막힌 계정의 알림이 있으면 알림 목록을
  읽지 못합니다 (#62720).
- Keeper를 Google Drive, Dropbox, Box에 로그인시키는 일은 **공유 폴더** 화면이 아니라 그 Keeper의 설정에서
  합니다 (#62536).
- **열려 있던 Candle 정산은 첫 질문부터 다시 묻습니다.** 할 일은 없습니다. 모델 호출이 그만큼 한 번 더 들고,
  두 번 지급하지는 않습니다 (#62820).

## 되돌아가야 한다면

0.91.0이 쓴 기록을 0.90.0이 모두 읽는지는 확인하지 않았습니다. 바이너리만 바꾸지 말고 백업을 풉니다.
0.90 안내의 [되돌아가야 한다면](upgrade-0.89-to-0.90.ko.md#되돌아가야-한다면)에서 **번호 1부터** 차례로
실행하고, 명령마다 아래 이름을 바꿉니다. 그 앞의 글은 0.90.0의 설정에 관한 것이라 하지 않습니다.

| 그 안내의 이름 | 바꿀 이름 |
|---|---|
| `masc-0.89.0-backup` | `masc-0.90.0-backup` |
| `.masc-0.90.0` | `.masc-0.91.0` |
| `v0.89.0` | `v0.90.0` |
| 다시 설치한 뒤 나와야 하는 `0.89.0` | `0.90.0` |

백업한 뒤에 한 일은 되돌린 작업 공간에 없습니다. `XDG_CONFIG_HOME`을 바꿨다면 서버를 켜기 전에 옛 값으로
되돌립니다. 백업에 든 로그인은 백업한 때의 것입니다. 그 뒤에 갱신되거나 끝난 로그인은 다시 합니다.

**Add-on 패키지의 `lane.toml`에 `read_tools`를 적었다면 번호 5에서 서버를 켜기 전에 지웁니다.** 0.90.0은
`[world.tools]`에 `read_tools`가 있는 패키지를 거절합니다 (#62822). 백업 밖에 둔 패키지는 백업을 풀어도
그대로 남으니, 설치 선언의 `manifest_path`가 `.masc` 밖을 가리키는 패키지는 따로 봅니다.

0.90.0에서 문제가 되는 것으로 알려진 기록입니다. 백업을 풀면 모두 백업한 때로 돌아갑니다.

- **Candle 장부:** 모델들이 질문을 거절해서 실패로 끝난 정산이 한 번이라도 있으면, 0.90.0은 장부 전체를
  읽지 못합니다 (#62672). 정산과 구매가 멈춥니다. 검사 도구는 이 장부를 보지 않습니다. 아래 명령이 그런
  정산의 목표를 보여 줍니다.

  ```sh
  LEDGER="$BASE/.masc/candle-ledger.jsonl"
  test ! -e "$LEDGER" ||
    jq -r 'select(.kind == "payout_failed" and .reason == "judgment_refused") | .goal_id' "$LEDGER"
  ```

- **채팅 요청:** 승인을 기다리며 멈추는 중에 취소되거나 실패한 요청이 있으면, 0.90.0은 그 Keeper의 채팅
  기록을 열지 못합니다 (#62682). 이 기록은 요청이 끝난 뒤에도 남습니다. 서버를 멈추고 0.90.0의 도구로
  `masc-deployment-preflight-helper validate-stores --base-path "$BASE"`를 실행하면
  `keeper chat operations`에서 거절합니다. 백업이 없으면
  [저장 상태 거절 해결](DURABLE-STORE-HARD-CUT.md)대로 그 Keeper의 기록을 새로 만듭니다.
- **여러 Keeper가 함께 쓰는 로그인:** 0.90.0에는 없는 기능입니다 (#62642, #62652). 함께 쓰게 한 Keeper는
  자기 로그인이 지워지고 함께 쓰는 로그인만 남으므로, 백업 없이 돌아가면 그 서비스에 다시 로그인해야
  합니다.

## 보관한 Add-on 증거

**`masc_lane_evidence`로 보관한 묶음이나, Operator Quiz와 TRPG 테이블에서 `export`로 내보낸 기록이
있으면 0.91.0을 처음 켜기 전에 아래 명령을 실행합니다.** 그냥 켜면 처음이나 그다음 시작에서 그 파일이
지워지고, 백업이 없으면 되찾을 수 없습니다 (#62722).

0.91.0은 서버를 시작할 때마다 `.masc/lane-addons`에서 어느 기록도 가리키지 않는 증거 파일(그림, 소리,
JSON)을 지웁니다. 밖에서 찾을 수 있는 증거에는 지우지 말라는 기록을 따로 남깁니다. 위의 묶음과 내보낸
기록, 그리고 Add-on이 읽은 글입니다. **0.90.0까지의 버전은 이 기록을 남기지 않습니다.** 아래 명령이 묶음,
내보낸 기록, 퀴즈가 읽은 글의 기록을 대신 만듭니다.

서버를 멈추고 실행합니다. `BASE`에는 작업 공간의 경로를 적습니다. 지킬 것이 없으면 아무것도 바꾸지
않으니, 있는지 모르면 실행합니다. 증거가 많으면 1분쯤 걸립니다.

```sh
BASE=/path/to/workspace
python3 - "$BASE/.masc/lane-addons" <<'PY'
import json, os, re, sys

os.umask(0o077)
root = sys.argv[1]
if not os.path.isdir(root):
    sys.exit("폴더가 없습니다: %s\nBASE가 맞으면 Add-on을 쓴 적이 없는 작업 공간입니다. 할 일이 없습니다." % root)
evidence, preserved = (os.path.join(root, name) for name in ("evidence", "preserved"))
digest = re.compile(rb"(?<![0-9a-f])[0-9a-f]{64}(?![0-9a-f])")

def files(folder):
    for entry in sorted(os.scandir(folder), key=lambda e: e.name) if os.path.isdir(folder) else []:
        if entry.is_dir(follow_symlinks=False):
            yield from files(entry.path)
        elif entry.is_file(follow_symlinks=False):
            yield entry.path

def read(path):
    with open(path, "rb") as f:
        return f.read()

def objects(lines):
    try:
        return all(isinstance(json.loads(line), dict) for line in lines)
    except ValueError:
        return False

def kind(data):
    if data.startswith(b'{"instance_id":'):
        fields = {"instance_id", "binding", "row_ids", "observations"}
        return "보관한 묶음" if objects([data]) and set(json.loads(data)) == fields else None
    lines = [line for line in data.split(b"\n") if line.strip()]
    return "내보낸 기록" if b"\n" in data and lines and objects(lines) else None

stored, keep = {}, {}
for path in files(evidence):
    name, extension = os.path.splitext(os.path.basename(path))
    if extension == ".json":
        stored[name] = path
        found = kind(read(path))
        if found:
            keep[name] = found

native = os.path.join(root, "native-state")
for owner in sorted(os.listdir(native)) if os.path.isdir(native) else []:
    quiz = os.path.join(native, owner, "state", "operator-quiz")
    for path in files(quiz):
        for name in digest.findall(read(path)):
            if name.decode() in stored:
                keep.setdefault(name.decode(), "퀴즈가 읽은 글")

for name, found in sorted(keep.items(), key=lambda item: (item[1], item[0])):
    folder = os.path.join(preserved, name[:2])
    os.makedirs(folder, exist_ok=True)
    path = os.path.join(folder, name + ".json")
    with open(path + ".masc-new", "w", encoding="utf-8") as f:
        f.write('{"uri":"lane-evidence:%s","sha256":"%s"}' % (name, name))
        f.flush()
        os.fsync(f.fileno())
    os.replace(path + ".masc-new", path)
    print("남깁니다:", found, stored[name])
print("== 끝: %d개" % len(keep))
PY
```

- 나온 줄은 지우지 않도록 해 둔 파일입니다. 줄마다 JSON이 하나씩 든 파일은 내보낸 기록으로 봅니다.
- 필요 없는 것은 `.masc/lane-addons/preserved/`에서 이름이 같은 기록을 지웁니다. 다음에 서버를 켤 때 그
  파일도 지워집니다. 증거 파일을 직접 지우지 않습니다.
- 서버가 시작할 때 몇 개를 지웠는지는 서버 로그에 남습니다. 설정이나 저장된 기록 때문에 서버가 켜지기를
  거절했다면 그 시작은 아무것도 지우지 않은 것입니다. 고쳐서 다시 켜기 전에 이 명령을 실행하면 됩니다.
- 직접 만든 Add-on이 `read_records`나 `read_file`로 읽은 글은 찾지 않습니다. 그 글도 지키려면 명령의
  `operator-quiz`를 그 Add-on이 상태 폴더에 만드는 폴더의 이름으로 바꿔 한 번 더 실행합니다.
- **0.90.0으로 되돌아갈 때:** 0.91.0을 켜기 전의 백업을 풀면 `.masc/lane-addons/preserved` 폴더도 함께
  없어지니 할 일이 없습니다. 백업을 풀 수 없으면 서버를 멈춘 채로 그 폴더를 `.masc` 밖으로 옮겨 둡니다.
  **지우지 않습니다.** 다시 올릴 때 씁니다. 0.90.0이 모르는 폴더라, 제자리에 남아 있으면
  `tool-blob-maintenance`가 아무것도 지우지 않습니다.
- **되돌아갔다가 0.91.0으로 다시 올릴 때:** 처음 올릴 때처럼 0.91.0을 켜기 전에 합니다. 옮겨 둔 폴더가
  있으면 제자리에 놓고, 위의 명령을 한 번 더 실행합니다. 0.90.0에서 새로 보관한 것은 그때 기록이
  생깁니다. 명령은 이미 있는 기록을 지우지 않습니다.

## 웹 검색 순서

**`runtime.toml`의 `[web_search]`에 `provider`나 `fallbacks`가 있으면 0.91.0을 켜기 전에 고칩니다.**
남아 있으면 서버가 설정 모드로도 켜지지 않아, 화면에서 고칠 수 없습니다 (#62604). 로그에는 키 이름과
`unknown Keeper runtime setting`이 남습니다. 기본 파일에는 이 키들이 없으니, 직접 적은 적이 없으면
할 일이 없습니다.

아래 명령이 고칠 줄을 찾습니다. `BASE`에는 작업 공간의 경로를 적습니다. 아무것도 나오지 않으면
이 절은 끝입니다.

```sh
BASE=/path/to/workspace
awk '/^[[:space:]]*\[/ { search = /^[[:space:]]*\[web_search\]/ }
  search && /^[[:space:]]*(provider|fallbacks|provider_order)[[:space:]]*=/ { print FNR ": " $0 }' \
  "$BASE/.masc/config/runtime.toml"
```

쓸 검색 서비스는 `provider_order` 하나에 차례대로 적습니다.

- `provider_order`가 이미 있으면 `provider`와 `fallbacks` 줄만 지웁니다. 0.90.0도 `provider_order`만
  썼습니다.
- 없으면 `provider`, `fallbacks`에 적은 순서대로 `provider_order = "tavily,exa"`처럼 적고 두 줄을
  지웁니다. 0.90.0은 적은 서비스가 모두 실패하면 키가 있는 다른 서비스도 썼습니다. 0.91.0은 적은
  서비스만 쓰므로, 계속 쓸 서비스는 뒤에 이어 적습니다.
- `auto`는 서비스 이름이 아니므로 옮겨 적지 않습니다. `provider = "auto"`만 있었으면 그 줄만 지웁니다.
- `provider_order`에 모르는 이름이 있어도 서버가 켜지지 않습니다. 0.90.0은 그 이름을 건너뛰었습니다.
  쓸 수 있는 이름은 `searxng`, `brave`, `brave_llm_context`, `tavily`, `exa`, `ollama`, `zai`입니다.

`masc web-search-setup`의 `--provider`와 `--fallbacks`도 없어졌습니다. `--provider-order`를 씁니다.

서버를 켜는 셸이나 서비스 파일에 환경 변수 `MASC_WEB_SEARCH_PROVIDER`나 `MASC_WEB_SEARCH_FALLBACKS`를
적었다면 그것도 `provider_order`로 옮기고 지웁니다. 0.91.0은 두 변수를 읽지 않고, 알리지도 않습니다.

## 「다시 시작하지 않고 바꾸는 값」에 저장한 설정

0.90.0은 몇몇 설정을 `.masc/runtime_params.json`에 따로 저장하고 `runtime.toml`보다 앞세웠습니다.
0.91.0은 그 파일을 읽지 않고, 모든 설정을 `runtime.toml`에서 읽습니다 (#62713, #62724, #62732).
**`runtime_params.json`에 저장한 값이 있으면 옮겨 적고 그 파일을 치워야 0.91.0이 켜집니다.** 값이 남아
있으면 설치 전 검사와 서버가 남은 이름을 알리고 멈춥니다.

```sh
BASE=/path/to/workspace
cp "$BASE/.masc/runtime_params.json" ~/runtime_params-0.90.0.json
jq . "$BASE/.masc/runtime_params.json"
```

파일이 없거나 비어 있으면 이 절은 끝입니다.

**0.90.0 서버를 끈 뒤에 `runtime.toml`에 적습니다.** 0.90.0은 아래 표의 새 키를 몰라서, 키가 들어 있으면
켜지지 않습니다. 다 적었으면 `runtime_params.json`을 지웁니다. `param_audit.jsonl`도 지워도 됩니다.
0.90.0으로 돌아갈 때는 새로 적은 키를 `runtime.toml`에서 빼고 복사본을 제자리에 둡니다.

서버는 값을 옮겼는지까지는 확인하지 않습니다. 옮기지 않고 파일만 지우면 이렇게 됩니다.

- **`slack.trigger_policy`나 `discord.trigger_policy`가 있으면 꼭 먼저 옮깁니다.** 답할 글을 좁혀 두고
  옮기지 않으면 `runtime.toml`의 조건이 쓰여, 더 많은 사람의 글이 턴이 됩니다.
- **`keeper.chat_redact_identity_scalars`를 `true`로 저장했으면 꼭 먼저 옮깁니다.** 옮기지 않으면 채팅과
  도구 결과에 나온 계정 이름이 그대로 보입니다. 토큰과 비밀번호는 옮기지 않아도 늘 가립니다.
- **`schedule.terminal_retention_days`를 7보다 길게 저장했으면 꼭 먼저 옮깁니다.** 옮기지 않고 켜면
  7일이 지난 끝난 스케줄과 깨움 기록이 바로 지워지고, 되돌릴 수 없습니다.
- **정리를 끄거나 늦춰 두었으면 꼭 먼저 옮깁니다.** `keeper_remote_workspace_cleanup_enabled`나
  `keeper_build_cleanup_enabled`를 `false`로 저장한 곳은 옮기지 않고 켜면 정리가 다시 돌아, 오래
  손대지 않은 원격 작업 폴더와 빌드 폴더를 지웁니다. 원격 작업 폴더는 커밋하지 않은 파일까지 지워지고,
  되돌릴 수 없습니다. 두 정리의 `_retention_sec`를 늘려 둔 곳도 같습니다.
- `keeper.checkpoint_history_retained`를 3보다 크게 저장했으면 먼저 옮깁니다. 옮기지 않으면 다음
  저장에서 3개만 남습니다.
- `keeper.keepalive_interval_sec`를 옮기지 않으면 Keeper가 스스로 깨는 간격이 `runtime.toml`의
  값으로 돌아갑니다. 배포본의 값은 300초입니다.
- 환경 변수 `MASC_KEEPER_HEARTBEAT_INTERVAL_SEC`가 있으면 이제 환경 변수가 이깁니다. 0.90.0에서는
  저장한 값이 이겼습니다.

왼쪽 이름의 값을 오른쪽 표와 키에 적습니다. `[turn]`처럼 그 표가 `runtime.toml`에 이미 있으면 새로 만들지
말고 그 안에 키를 적습니다. 같은 표나 키가 두 번 있으면 파일 전체를 읽지 못합니다.

| `runtime_params.json` | `runtime.toml` |
|---|---|
| `keeper.keepalive_interval_sec` | `[heartbeat]` `interval_sec` |
| `keeper.turn_tick_sec` | `[heartbeat]` `turn_tick_sec`, 따옴표로 묶습니다 |
| `keeper.snapshot_sec` | `[heartbeat]` `snapshot_sec` |
| `keeper.work_as_hb_enabled` | `[heartbeat]` `work_as_heartbeat` |
| `keeper.stage_timing_ring_size` | `[heartbeat]` `stage_timing_ring_size` |
| `keeper.supervisor_sweep_sec` | `[supervisor]` `sweep_sec` |
| `schedule.terminal_retention_days` | `[maintenance]` `terminal_schedule_retention_days` |
| `keeper.turn.temperature` | `[turn]` `temperature` |
| `keeper.turn.enable_thinking` | `[turn]` `enable_thinking` |
| `keeper.turn.batch_limit` | `[turn]` `batch_limit` |
| `dashboard.agent_stuck_threshold_sec` | `[dashboard]` `agent_stuck_threshold_sec` |
| `keeper.board.own_recent.max` | `[turn]` `own_board_posts_max` |
| `keeper.fleet.messages.max` | `[turn]` `fleet_messages_max` |
| `keeper.own_actions.turns.max` | `[turn]` `own_turns_max` |
| `keeper.checkpoint_save_min_interval_sec` | `[turn]` `checkpoint_save_min_interval_sec` |
| `keeper.chat_redact_identity_scalars` | `[turn]` `redact_account_names` |
| `keeper.hitl.tool_approval_timeout_sec` | `[approval]` `wait_sec` |
| `keeper.hitl.max_concurrent_per_keeper` | `[approval]` `judge_max_concurrent` |
| `keeper.hitl.thinking_blocks` | `[approval]` `judge_thinking_blocks` |
| `keeper.hitl.observation_stderr_bytes` | `[approval]` `judge_stderr_bytes` |
| `keeper.proactive.warmup_sec` | `[bootstrap]` `keeper_warmup_sec` |
| `keeper.proactive.stagger_step_sec` | `[bootstrap]` `keeper_stagger_sec` |
| `keeper.bootstrap.retry_interval_sec` | `[bootstrap]` `keeper_retry_sec` |
| `task.archive_retention_days` | `[maintenance]` `task_archive_retention_days` |
| `keeper.checkpoint_history_retained` | `[maintenance]` `checkpoint_history_retained` |
| `keeper_build_cleanup_interval_sec` | `[workspace_cleanup]` `interval_sec` |
| `keeper_build_cleanup_enabled` | `[workspace_cleanup]` `builds` |
| `keeper_build_cleanup_retention_sec` | `[workspace_cleanup]` `builds_retention_sec` |
| `keeper_remote_workspace_cleanup_enabled` | `[workspace_cleanup]` `remote` |
| `keeper_remote_workspace_cleanup_retention_sec` | `[workspace_cleanup]` `remote_retention_sec` |
| `keeper_remote_workspace_cleanup_timeout_sec` | `[workspace_cleanup]` `remote_timeout_sec` |
| `slack.trigger_policy` | `[slack]` `trigger_policy` |
| `discord.trigger_policy` | `[discord]` `trigger_policy` |

`dashboard.max_path_length`, `dashboard.max_message_length`, `dashboard.max_pending_tasks`,
`dashboard.max_recent_messages`, `dashboard.min_border_length`는 없어졌습니다. 옮기지 않습니다.

0.90.0에서 설정을 내보낼 때는 「실시간 파라미터」를 빼고 내보냅니다. 들어 있으면 0.91.0이 그 파일을
들여오지 않습니다. 이미 내보낸 파일은 `items`에서 `"item": "live_parameters"`인 항목을 지우고 들여옵니다.

이 값을 바꾸던 `POST /api/v1/runtime/params/set`과 `/clear`, GraphQL의 `runtimeParams`, TUI의
`/prompt param-set`과 `/prompt param-clear`는 없어졌습니다. 설정 화면이나 `masc config set`으로 바꿉니다.
`slack.trigger_policy`와 `discord.trigger_policy`는 커넥터 설정 화면이나 `runtime.toml`에서만 바꿉니다.
