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
- 이 RFC 는 셋을 더한다.
  - `Execute`·`Read`·`Write`·`Edit` 가 `endpoint` 인자를 받는다. 없으면 자기 sandbox 에서 돈다(§3.1).
  - Keeper 가 등록된 기기 목록을 읽는다. 기기마다 운영자가 적은 설명 `note` 가 같이 보인다(§3.2).
  - 기기 선언에 `isolation = "whole_machine"` 을 적을 수 있다. 상자 없이 그 기기의 계정으로 명령을 돌린다. macOS 기기는 이 값으로 붙인다(§3.3).
- 등록한 기기는 모든 Keeper 가 쓴다. Keeper 별 허용 목록은 두지 않는다.
- 새 키는 둘(`note`, `isolation`)이고 둘 다 없어도 된다. 기존 선언은 고치지 않아도 그대로 읽힌다.
- 서버는 기기를 골라 주지 않는다. 목록을 보여 주고 Keeper 가 이름으로 고른다(§3.4).
- 층은 셋이고, 첫 층을 병합하면 Linux 기기 사이에서 골라 쓸 수 있다(§4).

운영자가 정할 것은 §6 의 D1~D3 이다.

## 1. 지금

| 사실 | 근거 |
|---|---|
| 기기는 `[exec.ssh.endpoints.<name>]` 표 하나로 선언한다. 모르는 키와 모르는 이름은 로드 에러다 | `docs/operations/ssh-endpoints-runbook.md` §1, `lib/runtime/exec_ssh_endpoint.mli` |
| Keeper 의 기기는 Keeper TOML 의 `remote_endpoint` 하나다. 도구는 이 값을 읽어 대상을 정한다 | `lib/keeper/keeper_sandbox_ssh.ml` 의 `resolve_endpoint`, `lib/keeper/keeper_tool_execute_runtime.ml` 의 `Remote_ssh` 갈래 |
| 대상을 만드는 함수는 endpoint 값을 인자로 받는다. Keeper 를 한 기기에 묶는 곳은 그 앞의 이름 해소 한 단계다 | `Keeper_sandbox_shell_ir_target.ssh_target ~endpoint` |
| Keeper 의 작업 폴더는 기기마다 따로 있다. `remote_root/<keeper>` 이고 bootstrap 이 Keeper 이름마다 0700 으로 만든다. root 나 `sudo -n` 이 필요하다 | runbook §3 의 6단계, `bin/masc_exec_ssh_bootstrap.ml` |
| 여러 Keeper 가 한 기기를 같이 쓴다. 동시 요청 수는 `max_concurrent_sessions`(기본 8)를 나눠 쓴다 | runbook §4 |
| 기기는 Linux 여야 한다. shim 의 실행 계획은 상자 안에서 돌리기와 거절뿐이다(`Run_boxed`, `Refuse_observe_unsupported`, `Refuse_effect_unsupported`). Linux 가 아니면 Observe 상자와 Effect 상자를 둘 다 못 만들어 요청을 모두 거절한다 | runbook Prerequisites, `lib/exec_shim/exec_shim.mli` 의 `execution_plan`, `observe_supported`, `effect_box_supported` |
| 요청을 judge 가 볼지는 Gate 의 모드(Manual, Auto Judge, Always Allow)가 정한다. Auto Judge 에서 Observe 상자가 없으면 Gate 는 judge 로 넘긴다 | `lib/keeper/keeper_gate.mli` 의 `decide`, `lib/keeper/keeper_tool_execute_observe.ml` |
| Keeper 는 `keeper_lane_status` 로 자기 기기 하나의 마지막 probe 와 dispatch 를 읽는다. 읽는다고 probe 가 돌지는 않는다 | `lib/keeper/keeper_tool_lane_status.mli` |
| Keeper 가 보는 도구에 기기를 부르는 인자가 없다 | `lib/keeper_tooling`, `lib/tool_projection`, `config/prompts` 에서 `remote_endpoint` 0건. 이 세 폴더만 찾았다 |

## 2. 고칠 것

Keeper 가 자기 sandbox 에 없는 것(다른 OS, 다른 도구, 남는 CPU)이 필요할 때, 운영자가 Keeper 를 옮기지 않아도 그 호출만 다른 기기에서 돌게 한다.

쓰임 예는 이렇다. Linux 컨테이너가 집인 Keeper 가 iOS 앱을 빌드해야 한다. 목록에서 macOS 기기를 보고 `Execute` 에 그 이름을 적는다. 빌드는 그 기기에서 돌고, 다음 호출은 다시 집에서 돈다.

## 3. 설계

### 3.1 호출에서 기기를 부른다

- `Execute`·`Read`·`Write`·`Edit` 가 선택 인자 `endpoint` 를 받는다. 없으면 집에서 돈다.
- 등록부에 있는 이름이면 그 기기로 간다. 어느 Keeper 든 같다. 등록부에 없는 이름은 SSH 연결을 열지 않고 거절한다.
- 호출의 경로는 그 기기의 `remote_root/<keeper>` 를 기준으로 읽는다. 집의 경로와 다른 기기의 경로는 서로 다른 파일이다.
- 그 기기에 Keeper 의 작업 폴더가 없으면 호출은 "작업 폴더 없음"으로 끝나고, 운영자가 돌릴 bootstrap 명령을 알려 준다. `whole_machine` 기기는 첫 호출 때 계정이 직접 폴더를 만든다(§3.3).
- 결과와 도구 장부에는 실제로 돈 기기 이름이 남는다. `Execute` 는 SSH 대상의 `remote_endpoint`, `remote_host` 를 이미 기록에 싣는다(`lib/keeper/keeper_tool_execute_runtime.ml`).
- 고치는 곳은 대상을 정하는 단계다. 도구 모듈은 sandbox 종류로 갈래를 타지 않고 `Keeper_sandbox_runner`, `Keeper_sandbox_shell_ir_target`, `Keeper_sandbox_read_runner` 에서 대상을 받는다(`docs/KEEPER-SANDBOX-BOUNDARY-POLICY.md`). 이름을 endpoint 로 바꾸는 함수를 하나로 두고 이 셋이 그것을 부르게 한다. 도구마다 따로 고치지 않는다. 지금 이 단계를 부르는 곳이 몇인지는 세지 않았다(§7).

### 3.2 Keeper 가 목록을 읽는다

```toml
[exec.ssh.endpoints.mac-builder]
host = "mac-builder.example.net"
user = "masc-exec"
remote_root = "/Users/masc-exec/masc"
note = "macOS, arm64. Xcode 와 iOS 시뮬레이터가 있다"
```

- `note` 는 Keeper 에게 그대로 보여 주는 글이다. 없어도 된다. OS, CPU 구조, 깔린 도구처럼 Keeper 가 고를 때 볼 것을 운영자가 적는다.
- 코드는 `note` 를 읽어 갈래를 타지 않는다. OS 나 CPU 구조를 따로 타입으로 받지 않는 것도 같은 이유다. 지금 코드에는 그 값을 쓰는 곳이 없다. 상자를 만들 수 있는지는 shim 의 probe 가 알린다.
- `keeper_lane_status` 가 집과 등록된 기기를 모두 보여 준다. 기기마다 `note`, `isolation`, 마지막 probe·dispatch 를 싣는다.
- 읽을 때 probe 를 돌리지 않는 것은 지금과 같다. 한 번도 묻지 않은 기기는 `not_asked` 로 보인다.
- Dashboard 의 Keeper sandbox 설정도 같은 값을 보여 준다.

### 3.3 `whole_machine`

```toml
[exec.ssh.endpoints.mac-builder]
# ...
isolation = "whole_machine"
```

- 운영자가 "이 기기의 이 계정은 통째로 한 단위다"라고 적는 값이다.
- shim 에 실행 계획을 하나 더한다. 상자 없이 계정 그대로 돌리는 계획이고, 이 값을 적은 기기에서만 고른다.
- 키가 없으면 지금과 같다. 상자를 못 만드는 기기에서는 shim 이 요청을 거절한다. 상자가 있어야 하는 Linux 기기가 조용히 상자 없이 도는 일을 막으려고 이 값은 적어야만 켜진다.
- Gate 는 건드리지 않는다. 요청을 judge 가 볼지는 지금처럼 Gate 의 모드가 정한다. 이 기기에는 Observe 상자가 없으니 Auto Judge 에서는 앞선 규칙이 허락하지 않은 요청이 judge 로 간다. judge 없이 돌리려면 지금 있는 Always Allow 를 쓴다.
- 그 계정이 읽고 쓸 수 있는 것은 그 기기를 부르는 Keeper 모두가 읽고 쓴다. 다른 Keeper 의 폴더와 토큰도 그렇다. 그래서 관리자 계정이 아니라 전용 계정을 쓴다. runbook §4 에 이미 있는 규칙이다.
- Keeper 의 작업 폴더는 첫 호출 때 그 계정이 직접 만든다. Keeper 마다 bootstrap 을 돌리지 않는다. 기기를 등록하고 shim 을 한 번 깔면 모든 Keeper 가 쓴다.
- shim 은 그 기기에서 요청을 받아 명령을 돌리는 프로그램으로 남는다. macOS 용 빌드가 필요하다(§7).

### 3.4 하지 않는 것

| 하지 않는 것 | 이유 |
|---|---|
| Keeper 별 허용 목록 | 이것 없이도 기능이 돈다. 운영자가 기기를 등록한 것이 곧 쓰라는 뜻이다. 서로 막아야 하는 Keeper 무리가 생기면 그때 더한다 |
| OS·CPU 구조를 타입으로 선언하고 필수로 받는다 | 코드가 그 값을 쓰지 않는다. 필수 키는 기존 선언을 고치기 전까지 서버를 못 뜨게 한다 |
| 서버가 라벨을 맞춰 기기를 골라 준다 | 다음 행동은 Keeper 가 고른다. `note` 를 코드가 맞춰 보면 문자열 비교로 흐름을 정하게 된다 |
| 부른 기기가 실패하면 다른 기기로 넘긴다 | SSH lane 은 실패하면 멈춘다(runbook 첫 문단). 조용히 다른 곳에서 돌면 결과가 어디 있는지 알 수 없다 |
| 집과 기기 사이에 파일을 맞춘다 | Keeper 가 git 이나 artifact 참조로 옮긴다. 기기 사이 저장소는 따로 RFC 로 다룬다(§9) |
| 기기마다 대기열을 새로 둔다 | `max_concurrent_sessions` 가 이미 동시 요청 수를 막는다 |

## 4. 층

| 층 | 바뀌는 것 | 병합 뒤 되는 것 |
|---|---|---|
| L1 | 대상을 정하는 단계가 호출의 `endpoint` 를 받는다. 등록부에 없는 이름의 거절. 장부에 기기 이름 | Keeper 가 Linux 기기 사이에서 골라 쓴다 |
| L2 | 선언에 `note`. `keeper_lane_status` 와 Dashboard 가 목록을 보여 준다 | Keeper 가 기기 목록과 마지막 상태를 읽는다 |
| L3 | 선언에 `isolation`. shim 의 macOS 빌드, 상자 없는 실행, 첫 호출 때 작업 폴더 | macOS 기기를 붙인다 |

L2 는 L1 위에 쌓는다. L3 은 §7 의 확인이 끝난 뒤 시작한다.

## 5. 확인 방법

- L1: `scripts/keeper-first-turn-smoke.py --backend remote_ssh` 에 둘째 endpoint 를 더한다. 첫 턴이 집에 파일 하나, 다른 기기에 파일 하나를 쓴다. 영수증의 `remote_endpoint` 가 서로 다르고, 집에 쓴 파일이 다른 기기에 없으면 통과다.
- L1 거절: 등록부에 없는 이름을 부른다. 거절이 오고 SSH 연결이 하나도 열리지 않으면 통과다.
- L3: 같은 두 턴 시험을 macOS 기기에서 돌린다. bootstrap 에 Keeper 이름을 주지 않고 시작한다. 쓰기·읽기·고치기·실행이 끝나면 통과다.
- Keeper 가 스스로 고르는지는 도구 장부에서 본다. Keeper 별로 `endpoint` 를 적은 호출 수를 센다. 이 수는 관측이고 행동을 막는 데 쓰지 않는다.

## 6. 운영자가 정할 것

| | 정할 것 | 권장 |
|---|---|---|
| D1 | 인자 이름. 등록부의 말을 따라 `endpoint` 로 적었다 | `endpoint` |
| D2 | L1 에서 인자를 받는 도구. 넷 다 받을지 `Execute` 부터 받을지 | 넷 다. 다른 기기에서 일하려면 읽고 쓰는 도구도 그 기기로 가야 한다 |
| D3 | shim 이 `whole_machine` 을 어디서 읽을지. 서버가 요청마다 실어 보내거나, bootstrap 이 기기의 shim 설정에 적는다 | 기기의 shim 설정. 요청의 wire 형식을 바꾸지 않는다 |

## 7. 확인하지 못한 것

- shim 이 macOS 에서 빌드되고 도는지 모른다. C stub 은 `#ifdef __linux__` 로 갈려 있고(`lib/exec_shim/*.c`), 릴리스 자산은 `masc-exec-shim-linux-arm64` 다. 빌드해 보지 않았다.
- 대상을 정하는 함수를 부르는 곳을 세지 않았다. L1 을 시작할 때 `rg -w` 로 센다.
- SSH 세션에서 Xcode 빌드, iOS 시뮬레이터, Safari 조작이 되는지 재지 않았다. 화면에 로그인한 세션이 필요할 수 있다. L3 전에 그 기기에서 직접 잰다.
- bootstrap 이 macOS 에서 도는지 모른다. `/etc/masc-exec-shim.conf` 와 `/usr/local/share/masc/` 를 쓰고 `sudo -n` 을 요구한다.

## 8. 비슷한 것

GitHub Actions 의 self-hosted runner 와 모양이 닮았다. 기기를 이름으로 등록해 두고 일이 기기를 고른다. 그대로 가져오지는 않는다.

| | Actions runner | 이 RFC |
|---|---|---|
| 연결 방향 | runner 가 GitHub 로 먼저 접속한다("Self-hosted runners connect to GitHub to receive job assignments") | 서버가 SSH 로 기기에 들어간다. 지금 있는 길을 쓴다 |
| 고르는 쪽 | GitHub 이 `runs-on` 라벨과 그룹이 맞는 runner 를 찾는다 | Keeper 가 목록을 보고 이름을 적는다 |
| 일 사이 상태 | 일마다 깨끗한 기기가 아니어도 된다("Don't need to have a clean instance for every job execution") | `whole_machine` 이 같은 뜻이다. Keeper 폴더는 호출 사이에 남는다 |
| OS | Linux, Windows, macOS | Linux(지금), macOS(L3), Windows(뒤) |

출처: <https://docs.github.com/en/actions/reference/runners/self-hosted-runners>, <https://docs.github.com/en/actions/concepts/runners/self-hosted-runners>. 2026-12-03 확인. 하위 에이전트가 두 쪽을 읽고 문장을 옮겼고, 원문을 직접 대조하지는 않았다. 신뢰도 Medium.

## 9. 뒤따르는 RFC

- Windows 기기.
- 명령을 돌리지 않고 보고 누르는 기기(Android 폰, iOS 시뮬레이터). Lane Add-on 으로 붙이는 길을 본다.
- Candle 로 기기와 저장 공간을 더 배정해 보는 실험.
- 서버의 blob 저장소를 바깥 저장소에 사본으로 두는 길.
