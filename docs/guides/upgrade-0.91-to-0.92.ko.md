# 0.91.0에서 0.92.0으로 올리기

괄호 안 번호는 근거가 되는 변경의 PR 번호입니다.

## 올리는 순서

이 안내에는 0.91.0 뒤에 바뀐 것만 있습니다. 백업, 검사, 설치, 되돌리기의 명령은
[0.89.0에서 0.90.0으로 올리기](upgrade-0.89-to-0.90.ko.md)의 것을 이름만 바꿔 씁니다. 그 안내의
1단계와 3단계는 하지 않습니다.

1. **0.91.0이 도는 동안** [masc 밖의 앱과 감시 도구](#masc-밖의-앱과-감시-도구)와
   [모델 계정의 `healthcheck`](#모델-계정의-healthcheck)를 봅니다.
2. **멈추고 백업합니다.** [0.90 안내의 준비](upgrade-0.89-to-0.90.ko.md#준비)에서 [준비-1]과
   [준비-2]를, [2단계](upgrade-0.89-to-0.90.ko.md#2-멈추고-백업하기)를 모두 실행합니다. 두 곳을 바꿉니다.
   - [준비-2]의 `TAG=v0.90.0`은 `TAG=v0.92.0`으로.
   - **[백업-1]의 `masc-0.89.0-backup.tar`는 `masc-0.91.0-backup.tar`로.** 그대로 두면 전에 올릴 때 만든
     백업을 덮어씁니다.
3. **검사하고 설치합니다.** 0.90 안내의 [4단계](upgrade-0.89-to-0.90.ko.md#4-검사하고-설치하기)에서
   [검사-1], [검사-2], [설치-1]만 차례로 실행합니다. 검사가 거절하면 고친 뒤에 설치합니다.

## masc 밖의 앱과 감시 도구

아래 이름을 읽는 앱이나 스크립트가 있으면 고친 판을 준비한 뒤에 올립니다. `WATCHERS`에는 그 파일이 있는
폴더를 적습니다. 아무것도 나오지 않으면 이 절은 끝입니다.

```sh
WATCHERS=/path/to/scripts
grep -rnE \
  -e '(runtimeProbe|RuntimeProbe|runtime_probe)' \
  -e '/graphql([^a-zA-Z]|$)' \
  "$WATCHERS"
```

**GraphQL `runtimeProbe`와 타입 `RuntimeProbe…`, 바뀐 것을 알리는 이름 `runtime_probe`가 없어집니다** (#PROBE_PR).
이것을 묻는 쿼리는 거절됩니다. 대신할 값은 없습니다. 서버가 30초마다 모든 모델 서비스에 요청을 보내 만들던
값인데, 0.90.0부터는 화면에도 보이지 않았습니다. 계정마다 지금 부를 수 있는지는 관리자가 `runtimeAccounts`의
`standing`으로 봅니다.

**GraphQL에서 대시보드와 TUI가 읽지 않던 칸 334개와 타입 65개가 없어집니다** (#UNREAD_PR). 화면에서 달라지는
것은 없습니다. 직접 만든 쿼리가 없어진 것을 하나라도 물으면 쿼리 전체가 거절됩니다. 위 명령에 `/graphql`이
나온 앱은 두 버전의 스키마를 비교해 그 앱이 묻는 칸이 남는지 봅니다.

```sh
for v in v0.91.0 v0.92.0; do
  curl -fsSL -o "schema-$v.graphql" "https://raw.githubusercontent.com/jeong-sik/masc/$v/schema.graphql"
done
diff -U0 -F '^[a-z]' schema-v0.91.0.graphql schema-v0.92.0.graphql | grep -E '^(@@|-)'
```

`@@` 줄의 끝에 타입이 나오고, 그 아래 `-` 줄이 그 타입에서 없어지는 것입니다. 위에서 말한 다른 변경도 함께
나옵니다. 감시 도구가 읽을 만한 것은 이렇게 바꿉니다.

| 없어지는 것 | 대신 읽을 것 |
|---|---|
| `goalVerificationRuns` | Goal의 `verificationRuns` |
| Goal과 `tasks`의 `tasksConnection` | Goal의 `tasks`, `tasks`의 `currentTasks` |
| `runsConnection`, `recentVerdictsConnection` | `runs`, `recentVerdicts` |
| `dashboardTools`의 `usageByTool`, `neverCalled` | `tools`마다 있는 `usage` |
| `gateConnectors`의 `connected` | `connection` |
| `hostDisk`의 바이트 수 | `GET /health?full=1`의 `disk_observation` |
| `dashboardShell`의 `paths`에 있던 진단 | `GET /health`의 `paths` |
| `scheduledAutomation`의 `runnerStatus` | `GET /health`의 `schedule_runner` |
| `runtimeObservables`에서 `stores`가 아닌 것 | OpenTelemetry로 내보내는 지표 |
| `dashboardLogs`의 개수와 순서 번호 | `GET /api/v1/dashboard/logs` |
| `Keeper`의 `keeperId` | `name` |
| `KeeperGroup`의 `groupId` | `patchbay`의 `groups`에 있는 `id` |

## 모델 계정의 `healthcheck`

**`runtime.toml`에 `healthcheck`가 있으면 0.92.0을 켜기 전에 지웁니다** (#PROBE_PR). 남아 있으면 서버가 파일
전체를 거절하고 설정 모드로 켜져, Keeper가 턴을 시작하지 못합니다. [검사-1]은 이것을
`unknown [providers.<계정>] key "healthcheck"`로 거절하지만, `masc restart`는 보지 않고 서버를 바꿉니다.
직접 적은 적이 없어도 봅니다. GLM Coding Plan, Ollama, Ollama Cloud, OpenCode Go, OpenRouter, DeepSeek API,
Tinker 계정은 연결할 때 0.91.0까지의 서버가 스스로 적었습니다.

아래 명령이 고칠 줄을 찾습니다. `BASE`에는 작업 공간의 경로를 적습니다. 아무것도 나오지 않으면 이 절은
끝입니다.

```sh
BASE=/path/to/workspace
grep -n healthcheck "$BASE/.masc/config/runtime.toml"
```

`[providers.<계정>.healthcheck]` 줄과 그 아래의 `path`나 `url` 줄을 지웁니다. `healthcheck = { … }`처럼 한 줄로
적었으면 그 줄을 지웁니다. 0.91.0에도 없어도 되는 값이라, 서버를 끄기 전에 지워도 됩니다. 이 주소는 서비스가
답하는지 볼 때만 쓰였고, 0.92.0은 그 요청을 보내지 않습니다.
