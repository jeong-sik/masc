---
rfc: "a-keeper-keeps-its-sandbox-and-names-another-endpoint-per-call"
title: "Keeper 는 자기 sandbox 를 그대로 두고, 호출마다 다른 기기를 골라 쓴다"
status: Draft
created: 2026-12-03
updated: 2026-12-03
author: claude
related: ["remote-ssh-readiness-is-checked-by-the-request-not-by-a-clock", "effect-mode-stays-inside-the-keeper-root", "host-and-shim-share-one-build-identity"]
---

# Keeper 는 자기 sandbox 를 그대로 두고, 호출마다 다른 기기를 골라 쓴다

## 0. 요약

- 지금 Keeper 하나는 sandbox 하나에 묶인다. 다른 기기를 쓰려면 운영자가 `masc_keeper_up` 으로 Keeper 를 옮겨야 하고, 파일은 따라가지 않는다.
- 기기 등록부는 이미 있다. `runtime.toml` 의 `[exec.ssh.endpoints.<name>]` 이다. 다만 Keeper 는 이 목록을 못 보고, 도구 호출에서 기기를 부를 수 없다. 등록할 수 있는 기기는 Linux 뿐이다.
- 이 RFC 는 넷을 더한다.
  - 기기 선언에 OS, CPU 구조, 격리 수준을 적는다(§3.1).
  - Keeper TOML 에 그 Keeper 가 더 쓸 수 있는 기기 이름을 적는다(§3.2).
  - `Execute`·`Read`·`Write`·`Edit` 가 `endpoint` 인자를 받는다. 없으면 자기 sandbox 에서 돈다(§3.3).
  - Keeper 가 자기 기기 목록을 읽는다(§3.4).
- 격리 수준에 `whole_machine` 을 둔다. 상자 없이 그 기기의 계정으로 명령을 돌린다. macOS 기기는 이 값으로 붙인다(§3.5).
- 서버는 기기를 골라 주지 않는다. 목록을 보여 주고 Keeper 가 이름으로 고른다. 라벨을 맞춰 보는 코드, 실패했을 때 다른 기기로 넘기는 코드, 기기 사이에 파일을 맞추는 코드는 만들지 않는다(§3.6).
- 층은 넷이고, 둘째 층까지 병합하면 Linux 기기 사이에서 골라 쓸 수 있다(§4).

운영자가 정할 것은 §6 의 D1~D5 다.

## 1. 지금

| 사실 | 근거 |
|---|---|
| 기기는 `[exec.ssh.endpoints.<name>]` 표 하나로 선언한다. 모르는 키와 모르는 이름은 로드 에러다 | `docs/operations/ssh-endpoints-runbook.md` §1, `lib/runtime/exec_ssh_endpoint.mli` |
| 선언에 OS 나 CPU 구조를 적는 칸이 없다. `capabilities` 는 `kvm`·`firecracker` 만 알고 나머지는 경고하고 버린다 | `lib/runtime/exec_ssh_endpoint.ml:13` |
| Keeper 의 기기는 Keeper TOML 의 `remote_endpoint` 하나다. 도구는 이 값을 읽어 대상을 정한다 | `lib/keeper/keeper_sandbox_ssh.ml` 의 `resolve_endpoint`, `lib/keeper/keeper_tool_execute_runtime.ml` 의 `Remote_ssh` 갈래 |
| 대상을 만드는 함수는 endpoint 값을 인자로 받는다. Keeper 를 한 기기에 묶는 곳은 그 앞의 이름 해소 한 단계다 | `Keeper_sandbox_shell_ir_target.ssh_target ~endpoint` |
| Keeper 의 작업 폴더는 기기마다 따로 있다. `remote_root/<keeper>` 이고 bootstrap 이 Keeper 이름마다 0700 으로 만든다. root 나 `sudo -n` 이 필요하다 | runbook §3 의 6단계, `bin/masc_exec_ssh_bootstrap.ml` |
| 여러 Keeper 가 한 기기를 같이 쓴다. 동시 요청 수는 `max_concurrent_sessions`(기본 8)를 나눠 쓴다 | runbook §4 |
| 기기는 Linux 여야 한다. Effect 상자는 Landlock ABI 3 이상에서만 만든다. 상자를 못 만드는 기기의 요청은 `No_box` 가 되어 judge 로 간다 | runbook Prerequisites, `lib/exec_shim/exec_shim.mli`, `lib/keeper/keeper_sandbox_shell_ir_target.ml` 의 `observe_route_for_endpoint` 주석 |
| Keeper 는 `keeper_lane_status` 로 자기 기기 하나의 마지막 probe 와 dispatch 를 읽는다. 읽는다고 probe 가 돌지는 않는다 | `lib/keeper/keeper_tool_lane_status.mli` |
| Keeper 가 보는 도구에 기기를 부르는 인자가 없다 | `lib/keeper_tooling`, `lib/tool_projection`, `config/prompts` 에서 `remote_endpoint` 0건. 이 세 폴더만 찾았다 |

## 2. 고칠 것

Keeper 가 자기 sandbox 에 없는 것(다른 OS, 다른 도구, 남는 CPU)이 필요할 때, 운영자가 Keeper 를 옮기지 않아도 그 호출만 다른 기기에서 돌게 한다.

쓰임 예는 이렇다. Linux 컨테이너가 집인 Keeper 가 iOS 앱을 빌드해야 한다. 목록에서 macOS 기기를 보고 `Execute` 에 그 이름을 적는다. 빌드는 그 기기에서 돌고, 다음 호출은 다시 집에서 돈다.

## 3. 설계

### 3.1 기기 선언에 더하는 값

```toml
[exec.ssh.endpoints.mac-builder]
host = "mac-builder.example.net"
user = "masc-exec"
remote_root = "/Users/masc-exec/masc"
os = "macos"                 # linux | macos | windows
arch = "arm64"               # arm64 | x86_64
isolation = "whole_machine"  # effect_box | whole_machine
note = "Xcode, iOS 시뮬레이터"
```

- `os`, `arch`, `isolation` 은 닫힌 합타입이다. 모르는 값은 로드 에러다.
- 셋 다 필수 키로 둔다. 코드에 기본값을 두지 않는다. 기존 선언에는 운영자가 세 줄을 더한다(D1).
- `note` 는 Keeper 에게 그대로 보여 주는 글이다. 코드는 이 글을 읽어 갈래를 타지 않는다. 기기에 깔린 도구처럼 타입으로 다 적을 수 없는 것을 여기에 쓴다.

### 3.2 Keeper 가 더 쓸 수 있는 기기

```toml
# <base>/.masc/config/keepers/ios-dev.toml
[keeper]
sandbox_profile = "docker"
extra_endpoints = ["mac-builder", "linux-builder"]
```

- 집은 지금처럼 `sandbox_profile` 과 `remote_endpoint` 가 정한다. `extra_endpoints` 는 집 말고 더 쓸 수 있는 기기 이름이다.
- 등록부에 없는 이름은 로드 에러다. `remote_endpoint` 와 같은 규칙이다.
- 운영자는 그 기기마다 `masc-exec-ssh-bootstrap --endpoint <name> --keeper <keeper>` 를 돌려 작업 폴더를 만든다. 지금 있는 절차 그대로다.
- 이 목록은 행동을 유도하는 장치가 아니라 권한 경계다. 기기의 Unix 계정으로 명령을 돌릴 수 있는 Keeper 를 운영자가 정한다. `whole_machine` 기기는 계정이 닿는 것을 모두 내주므로 이 선언이 있어야 한다(D2).

### 3.3 호출에서 기기를 부른다

- `Execute`·`Read`·`Write`·`Edit` 가 선택 인자 `endpoint` 를 받는다. 없으면 집에서 돈다.
- 이름이 그 Keeper 의 `extra_endpoints` 나 집과 같으면 그 기기로 간다. 아니면 SSH 연결을 열지 않고 거절한다. 거절은 닫힌 합타입으로 둔다(허락되지 않은 기기, 등록부에 없는 기기).
- 호출의 경로는 그 기기의 `remote_root/<keeper>` 를 기준으로 읽는다. 집의 경로와 다른 기기의 경로는 서로 다른 파일이다.
- 결과와 도구 장부에는 실제로 돈 기기 이름이 남는다. `Execute` 는 SSH 대상의 `remote_endpoint`, `remote_host` 를 이미 기록에 싣는다(`lib/keeper/keeper_tool_execute_runtime.ml`).
- 고치는 곳은 대상을 정하는 단계다. 도구 모듈은 sandbox 종류로 갈래를 타지 않고 `Keeper_sandbox_runner`, `Keeper_sandbox_shell_ir_target`, `Keeper_sandbox_read_runner` 에서 대상을 받는다(`docs/KEEPER-SANDBOX-BOUNDARY-POLICY.md`). 이름을 endpoint 로 바꾸는 함수를 하나로 두고 이 셋이 그것을 부르게 한다. 도구마다 따로 고치지 않는다. 지금 이 단계를 부르는 곳이 몇인지는 세지 않았다(§7).

### 3.4 Keeper 가 목록을 읽는다

- `keeper_lane_status` 가 집과 `extra_endpoints` 를 모두 보여 준다. 기기마다 선언값(`os`, `arch`, `isolation`, `note`)과 마지막 probe·dispatch 를 싣는다.
- 읽을 때 probe 를 돌리지 않는 것은 지금과 같다. 한 번도 묻지 않은 기기는 `not_asked` 로 보인다.
- Dashboard 의 Keeper sandbox 설정도 같은 값을 보여 준다.

### 3.5 `whole_machine`

- 운영자가 "이 기기의 이 계정은 통째로 한 단위다"라고 선언하는 값이다. shim 은 상자를 만들지 않고 계정 그대로 명령을 돌린다.
- 그 계정이 읽고 쓸 수 있는 것은 Keeper 도 읽고 쓴다. 같은 기기를 쓰는 다른 Keeper 의 폴더와 토큰도 그렇다. 그래서 관리자 계정이 아니라 전용 계정을 쓰고, 서로 막아야 하는 Keeper 는 계정과 endpoint 를 따로 둔다. 이 규칙은 runbook §4 에 이미 있다.
- macOS 와 Windows 에는 Landlock 이 없다. 이 두 OS 의 기기는 `whole_machine` 으로만 선언할 수 있다. `os` 와 `isolation` 이 맞지 않는 선언(`os = "macos"`, `isolation = "effect_box"`)은 로드 에러다.
- shim 은 그 기기에서 요청을 받아 명령을 돌리는 프로그램으로 남는다. macOS 용 빌드가 필요하다(§7).
- 이 값에서 요청이 judge 를 거칠지는 정하지 않았다(D3).

### 3.6 하지 않는 것

| 하지 않는 것 | 이유 |
|---|---|
| 서버가 라벨을 맞춰 기기를 골라 준다 | 다음 행동은 Keeper 가 고른다. `note` 를 코드가 맞춰 보면 문자열 비교로 흐름을 정하게 된다 |
| 부른 기기가 실패하면 다른 기기로 넘긴다 | SSH lane 은 실패하면 멈춘다(runbook 첫 문단). 조용히 다른 곳에서 돌면 결과가 어디 있는지 알 수 없다 |
| 집과 기기 사이에 파일을 맞춘다 | Keeper 가 git 이나 artifact 참조로 옮긴다. 기기 사이 저장소는 따로 RFC 로 다룬다(§9) |
| 기기마다 대기열을 새로 둔다 | `max_concurrent_sessions` 가 이미 동시 요청 수를 막는다 |
| Keeper 수나 호출 수로 기기 사용을 제한한다 | 누적 숫자로 행동을 막는 장치는 헌법이 금지한다 |

## 4. 층

| 층 | 바뀌는 것 | 병합 뒤 되는 것 |
|---|---|---|
| L1 | `Exec_ssh_endpoint.t` 와 TOML 읽기·쓰기에 `os`·`arch`·`isolation`·`note`. Keeper TOML 에 `extra_endpoints`. Dashboard 표시 | 동작은 그대로다. 선언과 화면만 바뀐다 |
| L2 | 대상을 정하는 단계가 호출의 `endpoint` 를 받는다. 거절 타입. 장부에 기기 이름 | Keeper 가 Linux 기기(`effect_box`) 사이에서 골라 쓴다 |
| L3 | `keeper_lane_status` 가 목록을 보여 준다 | Keeper 가 자기 기기와 마지막 상태를 읽는다 |
| L4 | `whole_machine`: shim 의 macOS 빌드, 상자 없는 실행, macOS bootstrap | macOS 기기를 붙인다 |

L2 는 L1 위에, L3 은 L2 위에 쌓는다. L4 는 §7 의 확인이 끝난 뒤 시작한다.

## 5. 확인 방법

- L2: `scripts/keeper-first-turn-smoke.py --backend remote_ssh` 에 둘째 endpoint 를 더한다. 첫 턴이 집에 파일 하나, 다른 기기에 파일 하나를 쓴다. 영수증의 `remote_endpoint` 가 서로 다르고, 집에 쓴 파일이 다른 기기에 없으면 통과다.
- L2 거절: `extra_endpoints` 에 없는 이름을 부른다. 거절이 닫힌 타입으로 오고 SSH 연결이 하나도 열리지 않으면 통과다.
- L4: 같은 두 턴 시험을 macOS 기기에서 돌린다. 쓰기·읽기·고치기·실행이 끝나고 영수증에 `isolation = whole_machine` 이 남으면 통과다.
- Keeper 가 스스로 고르는지는 도구 장부에서 본다. Keeper 별로 `endpoint` 를 적은 호출 수와 거절 수를 센다. 이 수는 관측이고 행동을 막는 데 쓰지 않는다.

## 6. 운영자가 정할 것

| | 정할 것 | 권장 |
|---|---|---|
| D1 | `os`·`arch`·`isolation` 을 필수 키로 둘지. 필수면 기존 선언에 세 줄을 더해야 서버가 뜬다 | 필수. 운영 값에 코드 기본값을 두지 않는다 |
| D2 | Keeper 마다 `extra_endpoints` 를 적을지, 모든 Keeper 가 모든 기기를 쓸지 | 적는다. `whole_machine` 기기는 계정 전체를 내준다 |
| D3 | `whole_machine` 기기의 요청이 judge 를 거칠지 | 정하지 않았다. §7 의 둘째 항목을 읽은 뒤 정한다 |
| D4 | 인자 이름. 등록부의 말을 따라 `endpoint` 로 적었다 | `endpoint` |
| D5 | L2 에서 인자를 받는 도구. 넷 다 받을지 `Execute` 부터 받을지 | 넷 다. 다른 기기에서 일하려면 읽고 쓰는 도구도 그 기기로 가야 한다 |

## 7. 확인하지 못한 것

- shim 이 macOS 에서 빌드되고 도는지 모른다. C stub 은 `#ifdef __linux__` 로 갈려 있고(`lib/exec_shim/*.c`), 릴리스 자산은 `masc-exec-shim-linux-arm64` 다. 빌드해 보지 않았다.
- 상자를 못 만드는 기기에서 judge 가 허락한 쓰기 요청이 그대로 도는지, 거절되는지 읽지 않았다. `lib/keeper/keeper_sandbox_remote.ml` 과 RFC `effect-mode-stays-inside-the-keeper-root` 를 읽어야 한다. D3 이 여기에 달려 있다.
- 대상을 정하는 함수를 부르는 곳을 세지 않았다. L2 를 시작할 때 `rg -w` 로 센다.
- SSH 세션에서 Xcode 빌드, iOS 시뮬레이터, Safari 조작이 되는지 재지 않았다. 화면에 로그인한 세션이 필요할 수 있다. L4 전에 그 기기에서 직접 잰다.
- bootstrap 이 macOS 에서 도는지 모른다. `/etc/masc-exec-shim.conf` 와 `/usr/local/share/masc/` 를 쓰고 `sudo -n` 을 요구한다.

## 8. 비슷한 것

GitHub Actions 의 self-hosted runner 와 모양이 닮았다. 기기를 이름으로 등록해 두고 일이 기기를 고른다. 그대로 가져오지는 않는다.

| | Actions runner | 이 RFC |
|---|---|---|
| 연결 방향 | runner 가 GitHub 로 먼저 접속한다("Self-hosted runners connect to GitHub to receive job assignments") | 서버가 SSH 로 기기에 들어간다. 지금 있는 길을 쓴다 |
| 고르는 쪽 | GitHub 이 `runs-on` 라벨과 그룹이 맞는 runner 를 찾는다 | Keeper 가 목록을 보고 이름을 적는다 |
| 일 사이 상태 | 일마다 깨끗한 기기가 아니어도 된다("Don't need to have a clean instance for every job execution") | `whole_machine` 이 같은 뜻이다. Keeper 폴더는 호출 사이에 남는다 |
| OS | Linux, Windows, macOS | Linux(지금), macOS(L4), Windows(뒤) |

출처: <https://docs.github.com/en/actions/reference/runners/self-hosted-runners>, <https://docs.github.com/en/actions/concepts/runners/self-hosted-runners>. 2026-12-03 확인. 하위 에이전트가 두 쪽을 읽고 문장을 옮겼고, 원문을 직접 대조하지는 않았다. 신뢰도 Medium.

## 9. 뒤따르는 RFC

- Windows 기기.
- 명령을 돌리지 않고 보고 누르는 기기(Android 폰, iOS 시뮬레이터). Lane Add-on 으로 붙이는 길을 본다.
- Candle 로 기기와 저장 공간을 더 배정해 보는 실험.
- 서버의 blob 저장소를 바깥 저장소에 사본으로 두는 길.
