# 0.91.0에서 0.92.0으로 올리기

## 도구 호출 이력과 통계

0.92.0 도구 통계는 `error`가 있는 호출을 실패로 셉니다. 예전 기록에서 `gate`만 거절이고
`error`가 없는 행은 전체 호출 수에는 남지만, 실패 수와 시간별 오류 수에서는 빠집니다.
읽지 못한 기록 파일이 있으면 그 요청의 통계에 기록 공백이 표시됩니다.

0.91.0으로 되돌리면 0.92.0이 쓴 도구 호출은 0.91.0의 이력과 통계에 나오지 않습니다. 0.91.0은
`round`와 `gate`가 없는 행을 건너뜁니다. 기록 파일은 그대로 남고, 0.92.0으로 다시 올리면 모두
보입니다.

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

## 더 받지 않는 Keeper 이름

0.92.0은 Keeper 이름으로 다음을 더 거절합니다. 그 이름의 폴더에 다른 Keeper의 파일도 있거나, 그 이름으로는
Task를 맡을 수 없기 때문입니다.

- `docker`, `base`, `webhook-keepers`, `lane-webhooks`, `tenants`, `corps`
- 64바이트보다 긴 이름과 `.`으로 시작하는 이름
- `foo.json`, `foo.decisions.jsonl`처럼 다른 Keeper의 파일로 읽히는 이름

이런 Keeper는 0.92.0의 목록에 나오지 않고 일하지 않습니다. 받은 일을 적어 둔 폴더가 남아 있으면 **서버도
켜지지 않습니다.** 설치 전 검사와 서버가 그 이름과 `invalid Keeper directory`를 알리고 멈춥니다.

아래 명령이 그런 이름의 Keeper를 보여 줍니다. **패치에 적은 이름은 보지 않습니다.** 「바꿀 이름이
없습니다」가 나오면 아래의 4와 「켠 뒤에는」만 봅니다.

```sh
BASE=/path/to/workspace
python3 - "$BASE/.masc" <<'PY'
import os, re, sys

root = sys.argv[1]
keepers = os.path.join(root, "keepers")
taken = {"docker", "base", "webhook-keepers", "lane-webhooks", "tenants", "corps"}
stores = {"tool_usage", ".shutdown-operations", ".configuration-removals"}

def stems(folder, ending):
    return {name[: -len(ending)] for name in os.listdir(folder) if name.endswith(ending)}

names = stems(os.path.join(root, "config", "keepers"), ".toml") | stems(keepers, ".json")
names |= {name for name in os.listdir(keepers) if os.path.isdir(os.path.join(keepers, name))}
refused = [name for name in sorted(names - stores)
           if name in taken or name.startswith(".") or len(name) > 64
           or re.search(r"\.(json|decisions\.jsonl)(\.|$)", name)]
print("\n".join(refused) if refused else "바꿀 이름이 없습니다")
PY
```

나온 이름마다 차례로 합니다. 1~4는 **0.91.0이 도는 동안** 합니다.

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
   `masc-0.91.0-backup.tar`로 바꿉니다. 옮길 때 없는 파일은 없다고 나오고 나머지는 옮겨집니다.
   `keepers/$NAME`이 폴더가 아니라 파일이면 옮기지 않습니다. `foo.json`은 Keeper `foo`의 기록입니다.

   ```sh
   NAME=docker
   KEEP="$HOME/masc-keeper-$NAME"
   mkdir "$KEEP" && {
     mv "$BASE/.masc/config/keepers/$NAME.toml" "$BASE/.masc/keepers/$NAME.json" "$KEEP/"
     if [ -d "$BASE/.masc/keepers/$NAME" ]; then mv "$BASE/.masc/keepers/$NAME" "$KEEP/"; fi
   }
   ```

**옛 Keeper를 대시보드에서 삭제하지 않습니다.** 같은 이름의 폴더에 다른 Keeper의 파일도 있을 수 있습니다. 작업
폴더는 그대로 남으니, 쓸 파일은 새 Keeper의 작업 폴더로 복사합니다.

켠 뒤에는 두 가지를 봅니다.

- 패치의 케이블, `[[walks]]`, `[[outside_text]]`에 Keeper가 가질 수 없는 이름이 있으면 그 패치는 통째로 멈춥니다.
  대문자가 든 이름도 그렇습니다. 다른 Keeper의 Slack·Discord 대화를 잇는 케이블이 그 패치에 함께 있으면 그 대화도
  멈춥니다. 패치베이의 「설정 오류」에 이유가 나오고, 이름을 고치면 다시 돕니다.
- Keeper가 아닌 에이전트의 이름에 대문자가 있으면 Task 증거로 `artifact:` 파일을 내지 못합니다. `note:`나
  `board:`로 내거나, 소문자 이름으로 냅니다.
