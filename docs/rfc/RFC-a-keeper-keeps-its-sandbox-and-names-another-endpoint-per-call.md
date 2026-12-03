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
- 기기 등록부는 이미 있다. `runtime.toml` 의 `[exec.ssh.endpoints.<name>]` 이다. 다만 Keeper 는 이 목록을 못 보고, 도구 호출에서 기기를 부를 수 없다. 쓸 수 있는 기기는 Linux 뿐이다.
- 이 RFC 는 셋을 더한다.
  - 도구 호출이 `endpoint` 인자를 받는다. 없으면 자기 sandbox 에서 돈다(§3.1).
  - Keeper 가 등록된 기기 목록을 읽는다. 기기마다 운영자가 적은 설명 `note` 가 같이 보인다(§3.2).
  - shim 이 한 Keeper 전용으로 등록한 계정에서 명령을 돌릴 수 있다. 운영자가 그 계정을 `whole_machine` 으로 설치했을 때만이다. macOS 기기는 이렇게 붙인다(§3.3).
- 상자로 격리하는 공유 계정은 모든 대상 Keeper 가 쓴다. `private_home` 과 `whole_machine` 계정은 소유권을 확인한 Keeper 만 쓴다.
- 첫 층은 집이 `remote_ssh` 인 Keeper 만 다룬다. 집이 Docker 나 microVM 인 Keeper 는 턴 하나가 sandbox 종류 하나에 묶여 있어 고칠 곳이 더 많다. 따로 다룬다(§3.4).
- 서버는 기기를 골라 주지 않는다. 목록을 보여 주고 Keeper 가 이름으로 고른다.

운영자가 정할 것은 §6 의 D1~D3 이다.

## 1. 지금

| 사실 | 근거 |
|---|---|
| 기기는 `[exec.ssh.endpoints.<name>]` 표 하나로 선언한다. 모르는 키는 로드 에러다. 등록부에 없는 이름은 쓸 때 `remote_ssh_endpoint_unknown` 으로 거절한다 | `lib/runtime/runtime_toml_registries.ml`, `lib/keeper/keeper_sandbox_ssh.ml` 의 `resolve_endpoint_name` |
| Keeper 의 기기는 Keeper TOML 의 `remote_endpoint` 하나다. Keeper 이름을 endpoint 로 바꾸는 `resolve_endpoint` 를 6파일 9곳에서 부른다. 도구 호출마다 도는 것은 5곳이다 | `lib/keeper/keeper_tool_execute_runtime.ml:385`, `lib/keeper/keeper_sandbox_remote_lane.ml:33,102,148,219`. 나머지 4곳은 lane 상태, 폴더 청소, GitHub 로그인, 검증 도구다 |
| 턴 하나는 sandbox 종류 하나로 돈다. 경로 해석과 dispatch 가 턴을 시작할 때의 종류를 쓴다. 종류가 다르면 거절한다 | `lib/keeper/keeper_sandbox_factory.mli`, `keeper_tool_execute_runtime.ml` 의 `profile_contract_mismatch` |
| 도구 인자는 닫힌 스키마다. 모르는 인자는 거절한다. `Execute` 는 인자를 읽기 전에 endpoint 와 cwd 를 먼저 정한다 | `config/tools/Execute.toml`·`Read.toml`·`Edit.toml` 의 `additional_properties = false`, `keeper_tool_execute_runtime.ml:384-426` |
| Keeper 의 작업 폴더는 기기마다 따로 있다. `remote_root/<keeper>` 이고 bootstrap 이 Keeper 이름마다 0700 으로 만든다 | runbook(`docs/operations/ssh-endpoints-runbook.md`) §3 의 6단계 |
| bootstrap 은 endpoint 계정이 root 이거나 `sudo -n` 을 쓸 수 있어야 돈다 | `bin/masc_exec_ssh_bootstrap.ml` 의 `observe_remote_privilege` |
| 여러 Keeper 가 한 기기를 같이 쓴다. 동시 요청 수는 `max_concurrent_sessions`(기본 8)를 나눠 쓴다 | runbook §4 |
| shim 의 실행 계획은 상자 안에서 돌리기와 거절뿐이다(`Run_boxed`, `Refuse_observe_unsupported`, `Refuse_effect_unsupported`). Linux 가 아니면 상자를 못 만들어 요청을 모두 거절한다 | `lib/exec_shim/exec_shim.mli` 의 `execution_plan`, `observe_supported`, `effect_box_supported` |
| `private_home = true` 는 계정 격리에 대한 운영자 선언이다. 유일한 Keeper 소유자 필드는 없다. 이 기기에서는 Observe 상자가 계정 전체를 읽고 judge 없이 결과를 돌려줄 수 있다 | `lib/runtime/exec_ssh_endpoint.mli`, `lib/keeper/keeper_sandbox_ssh.ml` 의 `resolve_endpoint`, `lib/keeper/keeper_sandbox_shell_ir_target.ml` 의 `observe_route_for_endpoint` |
| endpoint 의 probe 기록과 동시 요청 세마포어는 선언 전체를 키로 묶인다. 선언의 값 하나가 바뀌면 새로 시작한다 | `lib/keeper/keeper_sandbox_remote.ml` 의 `openssh_identity` |
| Keeper 는 `keeper_lane_status` 로 집 기기 하나의 마지막 probe 와 dispatch 를 읽는다. 읽는다고 probe 가 돌지는 않는다 | `lib/keeper/keeper_tool_lane_status.mli` |
| `Execute` 는 돈 기기 이름을 실행 증거에 남긴다. `Read`·`Write`·`Edit` 는 남기지 않는다 | `keeper_tool_execute_runtime.ml` 의 `route_labels` |
| `Execute` 의 승인 식별자는 SSH 호스트를 포함한다. 원격 `Read` 는 Keeper, 프로필, endpoint 선언과 실제 경로를 함께 보관하는 타입이 있다 | `keeper_tool_execute_runtime.ml` 의 `execute_gate_input` 과 `sandbox_target_label`, `lib/keeper/keeper_sandbox_remote_lane.ml` 의 `read_authority` |

## 2. 고칠 것

Keeper 가 자기 sandbox 에 없는 것(다른 OS, 다른 도구, 남는 CPU)이 필요할 때, 운영자가 Keeper 를 옮기지 않아도 그 호출만 다른 기기에서 돌게 한다.

쓰임 예는 이렇다. Linux 기기가 집인 Keeper 가 iOS 앱을 빌드해야 한다. 목록에서 macOS 기기를 보고 `Execute` 에 그 이름을 적는다. 빌드는 그 기기에서 돌고, 다음 호출은 다시 집에서 돈다.

## 3. 설계

### 3.1 호출에서 기기를 부른다

- `Execute`·`Read`·`Write`·`Edit`·`Grep` 이 선택 인자 `endpoint` 를 받는다. 없으면 집에서 돈다.
- 등록부에 있는 이름이면 그 기기로 간다. 등록부에 없는 이름은 SSH 연결을 열지 않고 거절한다.
- `private_home = true` 인 계정은 운영자가 지정한 단일 Keeper 만 부른다. 서버는 실제 기기의 계정에 운영자가 부여한 식별자와 소유권을 함께 확인한다. 같은 계정을 가리키는 등록 이름과 Keeper 의 홈 선언 전체에 이 소유권을 적용한다. `private_home` 값이나 일치하는 등록 이름만으로는 소유권을 확인할 수 없다. 소유자가 없거나 선언이 충돌하면 SSH 연결 전에 거절한다.
- 주인이 있는 기기를 다른 Keeper 도 쓰게 하려면 같은 기기에 계정을 하나 더 두고 endpoint 를 하나 더 선언한다. endpoint 는 기기가 아니라 기기의 계정 하나다. runbook §4 에 이미 있는 방법이다.
- 호출의 경로는 그 기기의 `remote_root/<keeper>` 를 기준으로 읽는다. 집의 경로와 다른 기기의 경로는 서로 다른 파일이다.
- 상자로 격리하는 기기에 Keeper 의 작업 폴더가 없으면 호출은 지금 있는 `remote_ssh_keeper_root_missing` 으로 끝난다. 운영자가 그 기기에 bootstrap 을 돌려 폴더를 만든다. `whole_machine` 계정의 폴더는 §3.3 에서 다룬다.
- 다섯 도구가 돈 기기 이름을 실행 증거에 남긴다.
- 호출 하나는 그 기기에서 시작해 끝난다. 기기에 붙어 있는 세션은 없다. 호출이 끝나면 shim 이 그 호출이 띄운 프로세스 무리를 끝낸다(`kill_policy` 의 `On_child_exit`). 호출 사이에 남는 것은 Keeper 폴더의 파일이다.
- 오래 도는 명령은 지금 있는 `timeout_sec` 와 `run_in_background` 로 돌린다. 새 인자는 없다.
- 경로와 Gate 를 판단하기 전에 호출의 원격 실행 범위를 한 번 확정한다. 범위에는 workspace, Keeper, 프로필, SSH 경로 선언과 계정, 작업 폴더, 소유권과 격리 방식이 들어간다. 같은 범위를 승인 식별자와 지연 실행 기록에 담고 dispatch 까지 전달한다. 기존 원격 `Read` 의 경로 보관 방식이 출발점이다.
- 승인 뒤나 지연 실행을 재개할 때 저장한 범위와 현재 등록을 비교한다. 계정, 경로, 소유권이 바뀌거나 범위를 복원할 수 없으면 연결 전에 거절한다. shim 의 격리 능력이 달라졌으면 도구 요청을 보내기 전에 거절한다. 바뀐 범위에서 실행하려면 새 요청을 내야 한다. 증거에는 기기 이름과 격리 방식을 남긴다.

고칠 곳은 이렇다.

| 곳 | 바꾸는 것 |
|---|---|
| `config/tools/` 의 다섯 도구 스키마, `Execute` 의 인자 허용 목록(`keeper_tool_execute_typed_input.ml`) | `endpoint` 인자 |
| 호출마다 도는 `resolve_endpoint` 5곳 | 호출의 원격 실행 범위를 돌려주는 함수 하나로 바꾼다. 인자가 있으면 그 이름을, 없으면 집을 쓴다 |
| `Execute` 의 순서 | 인자를 먼저 읽고 기기와 cwd 를 정한다 |
| `Execute` 승인·재개 | 최초 호출에서 확정한 범위를 승인 식별자와 지연 실행 기록에 넣고 재개할 때 확인한다 |
| `Read`·`Write`·`Edit`·`Grep` 의 증거 | 기기 이름을 싣는다 |

lane 상태, 폴더 청소, GitHub 로그인, 검증 도구의 4곳은 집을 그대로 읽는다.

### 3.2 Keeper 가 목록을 읽는다

```toml
[exec.ssh.endpoints.mac-builder]
host = "mac-builder.example.net"
user = "masc-exec"
remote_root = "/Users/masc-exec/masc"
note = "macOS, arm64. Xcode 와 iOS 시뮬레이터가 있다"
```

- `note` 는 Keeper 에게 그대로 보여 주는 글이다. 없어도 된다. OS, CPU 구조, 깔린 도구처럼 Keeper 가 고를 때 볼 것을 운영자가 적는다.
- 코드는 `note` 를 읽어 갈래를 타지 않는다. OS 나 CPU 구조를 따로 타입으로 받지 않는 것도 같은 이유다. 지금 코드에는 endpoint 의 그 값을 쓰는 곳이 없다.
- `note` 는 endpoint 를 구별하는 키에 넣지 않는다. 넣으면 글을 고칠 때마다 그 기기의 probe 기록과 세마포어가 새로 시작한다.
- `keeper_lane_status` 가 집과 부를 수 있는 기기를 보여 준다. 권한 판단에는 호출과 같은 계정 소유권을 쓴다. 기기마다 `note`, 마지막 probe·dispatch, shim 이 알린 능력을 싣는다.
- 읽을 때 probe 를 돌리지 않는 것은 지금과 같다. 한 번도 묻지 않은 기기는 `not_asked` 로 보인다.

### 3.3 `whole_machine`

- 운영자가 bootstrap 에서 계정을 `whole_machine` 으로 설치하고 shim 설정에 남긴다. 서버는 shim 의 능력과 §3.1 의 단일 Keeper 소유권을 모두 확인한 뒤 사용한다. 이 계정은 `private_home = true` 여야 한다. 공유 등록과 다른 Keeper 의 등록과도 계정이 겹치면 거절한다.
- shim 에 실행 계획을 하나 더한다. 전용 계정에서 상자 없이 돌리는 계획이다. 서버와 Keeper 는 shim 이 probe 에서 알린 능력을 쓴다. 실행 능력은 shim 설정이 정한다.
- 그렇게 설치하지 않은 기기는 지금과 같다. 상자를 못 만들면 shim 이 요청을 거절한다. 서버 쪽 설정 한 줄로 Linux 기기의 상자가 꺼지는 일은 없다.
- Gate 는 건드리지 않는다. 요청을 judge 가 볼지는 지금처럼 Gate 가 정한다. 이 기기에는 Observe 상자가 없으니 Auto Judge 에서는 앞선 규칙이 허락하지 않은 요청이 judge 로 간다. judge 없이 돌리려면 지금 있는 Always Allow 를 쓴다.
- 운영자가 계정에 준 실제 권한 범위에는 다른 Keeper 의 작업 폴더와 자격 증명이 없어야 한다. 여러 Keeper 가 기기를 공유하면 OS 계정과 권한으로 각 범위를 나눈다. 계정에 제한 없는 `sudo` 를 주려면 기기 전체를 한 Keeper 에 전용으로 둔다.
- Keeper 가 그 기기에서 `sudo` 를 쓸지는 운영자가 고른다(운영자 결정, 2026-12-03). 고르는 곳은 그 기기의 sudoers 하나다. 계정에 비밀번호 없는 `sudo` 를 주면 Keeper 도 쓰고, 안 주면 못 쓴다. 상자가 걸던 권한 상승 금지(`no_new_privs`)가 없으니 masc 가 따로 막지 않는다.
- masc 는 어느 쪽도 요구하지 않는다. 지금 bootstrap 은 계정에 `sudo -n` 이 있어야 돈다. `whole_machine` 의 bootstrap 은 `sudo` 가 없어도 돌게 한다. 그때는 shim 과 설정을 계정의 홈에 두고, Keeper 폴더는 첫 호출 때 계정이 직접 0700 으로 만든다.
- shim 은 그 계정이 `sudo -n` 을 쓸 수 있는지를 probe 로 알린다. Keeper 는 목록에서 그 기기에서 `sudo` 가 되는지 본다.
- macOS 용 shim 빌드가 필요하다(§7).

### 3.4 하지 않는 것

| 하지 않는 것 | 이유 |
|---|---|
| Keeper 별 허용 목록 | 격리된 공유 계정은 등록을 따르고 전용 계정은 확인된 단일 소유권을 따른다 |
| OS·CPU 구조를 타입으로 선언하고 필수로 받는다 | 코드가 그 값을 쓰지 않는다. 필수 키는 기존 선언을 고치기 전까지 서버를 못 뜨게 한다 |
| 집이 Docker·microVM 인 Keeper 가 SSH 기기를 부른다(이번 층에서) | 턴 하나가 sandbox 종류 하나에 묶여 있다. 경로 해석(`tree_location_of_profile`, 15파일 25곳), cwd 검사, 종류 불일치 거절을 호출 단위로 바꿔야 한다. §9 로 넘긴다 |
| 서버가 라벨을 맞춰 기기를 골라 준다 | 다음 행동은 Keeper 가 고른다. `note` 를 코드가 맞춰 보면 문자열 비교로 흐름을 정하게 된다 |
| 부른 기기가 실패하면 다른 기기로 넘긴다 | SSH lane 은 실패하면 멈춘다(runbook 첫 문단). 조용히 다른 곳에서 돌면 결과가 어디 있는지 알 수 없다 |
| 집과 기기 사이에 파일을 맞춘다 | Keeper 가 git 이나 artifact 참조로 옮긴다. 기기 사이 저장소는 따로 RFC 로 다룬다(§9) |
| 기기에 붙어 있는 세션(붙기·떼기) | 호출마다 이름을 적는 것으로 기능이 돈다. 호출이 끝난 뒤에도 살아 있어야 하는 프로세스(개발 서버 등)가 실제로 필요해지면 그때 더한다 |
| SSH 기기를 한 Keeper 가 잡아 두고 넘겨준다 | 명령 실행은 Keeper 마다 폴더가 따로라 같이 돌 수 있다. 동시에 받는 요청 수는 `max_concurrent_sessions` 가 이미 줄을 세운다. 한 번에 한 Keeper 만 다룰 수 있는 것(화면, 시뮬레이터, 폰)은 §9 의 기기 lane 에서 다룬다 |
| 집이 아닌 기기의 폴더 청소와 GitHub 로그인 | 둘 다 지금은 집 기기에서만 돈다. 다른 기기의 GitHub 로그인은 운영자가 bootstrap 으로 넣는다. 폴더는 쌓인다. 쌓이는 양을 재고 나서 정한다 |

## 4. 층

| 층 | 바뀌는 것 | 병합 뒤 되는 것 |
|---|---|---|
| L1 | §3.1 의 표. 집이 `remote_ssh` 인 Keeper 만 | Keeper 가 Linux 기기 사이에서 이름을 적어 골라 쓴다 |
| L2 | 선언에 `note`. `keeper_lane_status` 와 Dashboard 가 목록을 보여 준다 | Keeper 가 기기 목록과 마지막 상태를 읽는다 |
| L3 | 전용 계정의 소유권 확인과 shim 의 상자 없는 계획, 능력 알림, root 없는 bootstrap, shim 의 macOS 빌드 | macOS 기기를 붙인다 |

L1 만으로는 Keeper 가 기기 이름을 알 길이 없다. L2 까지 병합해야 스스로 고른다. L3 은 §7 의 확인이 끝난 뒤 시작한다.

## 5. 확인 방법

- L1: `scripts/keeper-first-turn-smoke.py --backend remote_ssh` 에 둘째 endpoint 를 더한다. 첫 턴이 집에 파일 하나, 다른 기기에 파일 하나를 쓴다. 증거의 기기 이름이 서로 다르고, 집에 쓴 파일이 다른 기기에 없으면 통과다.
- L1 에서는 미등록 이름, 남의 전용 계정, 같은 계정을 가리키는 선언의 소유권 충돌이 SSH 연결 전에 거절되는지 확인한다.
- L1 에서 승인 뒤에 endpoint 이름의 계정이나 작업 폴더를 바꾸면 재개가 거절되고 SSH 연결이 열리지 않아야 한다. 지연 실행 복구에도 같은 판정을 적용한다. 실행 범위가 같으면 기존 승인대로 재개한다.
- L3 에서는 공유 계정이나 소유권을 확인할 수 없는 계정을 통해 상자 없는 도구 요청이 나가지 않아야 한다. 전용 macOS 기기에서는 `sudo` 가 있는 경우와 없는 경우의 bootstrap, 쓰기·읽기·고치기·실행, probe 결과를 각각 확인한다.
- Keeper 가 스스로 고르는지는 도구 장부에서 본다. Keeper 별로 `endpoint` 를 적은 호출 수를 센다. 이 수는 관측이고 행동을 막는 데 쓰지 않는다.

## 6. 운영자가 정할 것

| | 정할 것 | 권장 |
|---|---|---|
| D1 | 인자 이름. 등록부의 말을 따라 `endpoint` 로 적었다 | `endpoint` |
| D2 | L1 에서 인자를 받는 도구 | 다섯 다. 다른 기기에서 일하려면 읽고 쓰는 도구도 그 기기로 가야 한다 |
| D3 | 전용 계정의 소유권을 운영자가 어디에 등록할지 | 실제 기기의 계정 식별자와 단일 Keeper 를 운영 등록부에서 연결한다. 잠깐 잡았다가 넘겨주는 방식은 §9 의 기기 lane 에서 다룬다 |

## 7. 확인하지 못한 것

- shim 이 macOS 에서 도는지 모른다. `bin/dune` 은 `masc-exec-shim` 을 OS 조건 없이 빌드하고 C stub 에 Linux 가 아닌 갈래가 있어 빌드는 될 것으로 보인다. 빌드해 보지 않았다. 릴리스 자산은 Linux amd64 와 arm64 뿐이다.
- shim 과 그 설정을 `/etc` 와 `/usr/local` 밖에 둘 수 있는지 읽지 않았다. `sudo` 없는 계정에 설치하는 길이 여기에 달려 있다.
- SSH 세션에서 Xcode 빌드, iOS 시뮬레이터, Safari 조작이 되는지 재지 않았다. 화면에 로그인한 세션이 필요할 수 있다. L3 전에 그 기기에서 직접 잰다.
- 호출이 끝난 뒤 macOS 에서 무엇이 남는지 재지 않았다. shim 은 자기가 띄운 프로세스 무리만 끝낸다. 시스템 서비스가 대신 띄운 것(시뮬레이터, `open` 으로 연 앱)은 그 무리 밖일 수 있다.
- `run_in_background` 가 다른 기기를 부른 호출에서 도는지 돌려 보지 않았다. 인자 정의는 "모든 dispatch 길이 적용한다"고 적고(`keeper_tool_execute_typed_input.mli`), sandbox 종류로 가르는 코드는 찾지 못했다.
- 집이 아닌 기기에 Keeper 폴더가 얼마나 쌓이는지 모른다. 청소 스크립트가 macOS 에서 도는지도 읽지 않았다.
- Dashboard 쪽 코드는 읽지 않았다.

## 8. 비슷한 것

GitHub Actions 의 self-hosted runner 와 모양이 닮았다. 기기를 이름으로 등록해 두고 일이 기기를 고른다. 그대로 가져오지는 않는다.

| | Actions runner | 이 RFC |
|---|---|---|
| 연결 방향 | runner 가 GitHub 로 먼저 접속한다("Self-hosted runners connect to GitHub to receive job assignments") | 서버가 SSH 로 기기에 들어간다. 지금 있는 길을 쓴다 |
| 고르는 쪽 | GitHub 이 `runs-on` 라벨과 그룹이 맞는 runner 를 찾는다 | Keeper 가 목록을 보고 이름을 적는다 |
| 일 사이 상태 | 일마다 깨끗한 기기가 아니어도 된다("Don't need to have a clean instance for every job execution") | `whole_machine` 이 같은 뜻이다. Keeper 폴더는 호출 사이에 남는다 |
| OS | Linux, Windows, macOS | Linux(지금), macOS(L3), Windows(뒤) |

출처: <https://docs.github.com/en/actions/reference/runners/self-hosted-runners>, <https://docs.github.com/en/actions/concepts/runners/self-hosted-runners>. 2026-12-03 확인. 하위 에이전트가 두 쪽을 읽고 문장을 옮겼고, 원문을 직접 대조하지는 않았다. 신뢰도 Medium.

## 9. 뒤따르는 것

- 집이 Docker·microVM 인 Keeper 가 SSH 기기를 부르는 길. 턴의 sandbox 종류 고정을 호출 단위로 바꾼다.
- bootstrap 이 기기에 계정을 만들어 주는 길. 계정을 Keeper 마다 따로 두면 Landlock 이 없는 OS 에서도 OS 권한으로 Keeper 를 가른다. 계정을 만들려면 그 기기의 관리자 권한이 필요하다.
- Windows 기기.
- 명령을 돌리지 않고 보고 누르는 기기(Android 폰, iOS 시뮬레이터). Lane Add-on 으로 붙인다. 한 번에 한 Keeper 만 다루는 것은 DOS 기계(Lane Add-on)의 controller 를 쓴다.
  - 잡은 Keeper 만 조작하고 읽기는 누구나 한다. `pass` 로 다음 Keeper 에게 넘기거나 내려놓는다(`lib/dos_lane/dos_lane.mli`).
  - 잡은 쪽이 떠나면 host 가 푼다. 떠난 이유는 닫힌 타입 넷이다(Keeper 가 멈춤, 자격 만료, 자격 없음, 참가자가 떠남). 시간이 지났다는 것은 이유가 아니다.
  - 이 타입과 host 의 허가는 기계 종류와 무관하다(`lib/machine_controller_contract`, `lib/machine_addon_host.mli`). 도구 이름은 지금 DOS 것만 있다. 기기를 붙일 때 그 기기의 조작 도구를 더한다.
  - 기다리는 줄은 지금 없다. 잡힌 기기를 부른 Keeper 는 누가 잡고 있는지를 받는다.
- Candle 로 기기와 저장 공간을 더 배정해 보는 실험.
- 서버의 blob 저장소를 바깥 저장소에 사본으로 두는 길.
