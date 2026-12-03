---
rfc: "guest-shim-config-follows-its-image"
title: "microVM guest 의 shim 설정은 그 guest 의 이미지가 정한다"
status: Draft
created: 2026-12-03
updated: 2026-12-03
author: claude
supersedes: []
superseded_by: null
related: ["keeper-lsp-runs-inside-the-sandbox", "effect-mode-stays-inside-the-keeper-root"]
implementation_prs: [56706]
---

# RFC guest-shim-config-follows-its-image: microVM guest 의 shim 설정은 그 guest 의 이미지가 정한다

- 상태: **Draft**. 운영자가 2026-12-03 에 keeper-lsp-runs-inside-the-sandbox RFC 의 질문(지금 그 RFC §9 의 10)에 (c) 「이미지별 shim 설정」으로 답했다. 이 RFC 가 그 (c) 의 설계다.
- 코드 좌표는 `origin/main` `623a13634e3b0` 에서 읽었다.
- 운영 숫자는 2026-12-03 에 읽어 셌다. 읽은 것은 운영 workspace 의 tool call 장부(`.masc/tool_calls/2026-11`, `2026-12`), Keeper 설정 31개, 운영 서버 프로세스의 환경 변수 이름이다. Keeper 이름은 가린다.
- 이 RFC 는 코드를 바꾸지 않는다. 구현은 승인 뒤 §6 의 PR 하나로 올린다.

## 0. 요약

- `base` 이미지를 쓰는 microVM Keeper 의 Execute 가 12-01 부터 모두 거절된다. 답은 `effect_box_error: read_roots entry 1 cannot be granted: No such file or directory(open)` 다.
- 원인은 guest shim 설정이 호스트에 하나뿐이라는 데 있다. 그 설정의 `read_roots=/home/opam/.opam` 은 `ocaml` 이미지에만 있다.
- 이 RFC 는 다섯 가지를 정한다.
  1. 이미지의 `path` 와 `read_roots` 는 shipped 카탈로그 `config/sandbox-images.toml` 의 그 이미지 항목에 적는다. 둘 다 필수다. shipped 파일과 호스트 파일의 문법을 나눈다(D1).
  2. 카탈로그 값이 shim 에 통하는지는 시험이 shim 의 parser 로 가린다(D2).
  3. 호스트는 서버가 시작할 때 이미지마다 설정 디렉터리를 하나씩 쓴다(D3).
  4. guest 는 부팅 때 자기 이미지의 설정 디렉터리를 붙인다. guest 안의 설정 경로는 모두 같다(D4).
  5. 코드 기본값과 환경 변수 `MASC_KEEPER_MICROVM_PAYLOAD_PATH`·`MASC_KEEPER_MICROVM_SHIM_READ_ROOTS` 를 지운다(D5).
- 끝 조건은 §2 에 있다. `base` guest 에서 Execute `true` 가 exit 0 으로 끝나면 끝이다.
- keeper-lsp-runs-inside-the-sandbox RFC 의 A3 은 이 RFC 의 구현이 들어간 뒤에 시작한다.

## 1. 지금

### 1.1 관측

- 운영 Keeper 설정 31개 가운데 microVM Keeper 는 14명이다. `base` 가 6명, `ocaml` 이 8명이다. 14명 모두 backend 가 `apple_container` 다. remote_ssh 17명은 이 RFC 와 상관없다.
- 장부에서 11-30 부터 12-02 까지(UTC) `base` microVM Keeper 의 Execute 를 셌다. 장부 파일 26개다.
  - 11-30 03:47~03:49 UTC 에 3건이 exit 0 으로 끝났다. 그 뒤로 exit 0 은 없다.
  - 12-01·12-02 에 Keeper 2명이 부른 4건이 모두 위 문구로 끝났다.
  - 세는 방법: 도구 출력에서 `read_roots entry 1 cannot be granted` 를 찾았다.
- 같은 이틀 `ocaml` Keeper 의 Execute 는 3,800건이 exit 0 으로 끝났다(12-01 1,864건, 12-02 1,936건).
- `read_roots=` 는 #55599(Effect 상자의 Landlock 허용 목록, 11-30 병합)에서 생겼다(`CHANGELOG.md:827`). 위 실패는 그 배포 뒤에 시작됐다.
- 운영 서버 프로세스(`masc start --base-path ~/me`)의 환경에는 `MASC_KEEPER_MICROVM_` 로 시작하는 변수가 없다. 두 변수는 런타임 설정 등록부에도 없어서 프로세스 환경이 유일한 출처다. 그래서 지금 쓰이는 값은 코드 기본값이다.

### 1.2 읽은 코드

- 호스트는 guest shim 설정 파일을 하나만 쓴다.
  - 서버가 시작할 때 `Keeper_microvm_shim_readiness.initialize` 가 payload path 하나로 그 파일을 쓴다(`lib/mcp_server.ml:1249-1254`, `lib/keeper/keeper_microvm_shim_readiness.ml:319-324`, `:364-376`).
  - 파일은 shim 바이너리 옆에 있다. 호스트 디렉터리 하나가 모든 guest 의 `/opt/masc-exec-shim` 에 읽기 전용으로 붙는다(`lib/keeper/keeper_sandbox_microvm_shim.ml:14-16`, `:88-93`).
- guest 는 `MASC_EXEC_SHIM_CONFIG` 로 그 파일을 가리킨다.
  - Apple(guest agent)은 부팅 plan 의 환경 변수에 넣는다(`lib/keeper/keeper_microvm_agent_socket.ml:53-56`).
  - 요청마다 exec 하는 런타임은 exec prefix 에 넣는다(`lib/keeper/keeper_turn_sandbox_runtime_remote_endpoint.ml:63`, `:89`).
  - 요청마다 exec 하는 런타임의 attached endpoint 는 boot record 를 보지 않고 만들어진다(`lib/keeper/keeper_turn_sandbox_runtime_endpoint.ml:97-122`, `:189-207`). boot record 는 프로세스 메모리에만 있어서 서버가 다시 뜨면 없다(`lib/keeper/keeper_turn_sandbox_runtime_boot.ml:13`).
- 설정의 `path=` 와 `read_roots=` 는 이미지를 보지 않는다. 환경 변수 둘과 코드 기본값에서 나온다(`lib/config/env_config_sandbox.ml:323-364`, `lib/keeper/keeper_sandbox_microvm_shim.ml:109-119`, `:154-163`).
  - 기본 `path=` 는 `/home/opam/.opam/5.5/bin:/usr/local/bin:/usr/bin:/bin` 이다.
  - `path=` 가 기본값이고 `MASC_KEEPER_MICROVM_SHIM_READ_ROOTS` 가 비면 `read_roots=` 는 `/home/opam/.opam` 이다.
- 이 값은 `ocaml` 이미지의 배치다(`sandbox-images/ocaml/Dockerfile:127-132`). `base` 이미지는 `debian:bookworm-slim` 에서 시작하고 `/home/opam` 이 없다(`sandbox-images/base/Dockerfile:12`).
- shim 은 Effect 상자를 만들 때 없는 시스템 읽기 root 는 넘긴다. `read_roots=` 의 디렉터리가 없으면 요청을 거절한다(`lib/exec_shim/exec_shim.ml:1151-1153`, `:1165-1175`).
- 카탈로그는 이름만 갖는다. `[images.base]` 와 `[images.ocaml]` 이 비어 있다(`config/sandbox-images.toml`).
  - 이름은 소문자·숫자·`-` 다(`lib/keeper/keeper_sandbox_image_catalog.ml:82-90`).
  - shipped 파일은 빌드 때 `config/` 에서 바이너리로 들어간다(`lib/embedded_config/dune:14-37`, `lib/keeper/keeper_sandbox_image_resolver.ml:74`). 호스트 파일 `sandbox-image-builds.toml` 은 승격한 build 만 갖는다(`lib/keeper/keeper_sandbox_image_catalog.mli:1-22`, `:93-101`).
  - 두 파일을 같은 `entry` parser 가 읽는다. `[images.<name>]` 아래 키는 모두 store 이름으로 읽힌다(`keeper_sandbox_image_catalog.ml:160-177`).

## 2. 목표와 끝 조건

- 목표: guest 의 Effect 상자가 그 guest 이미지의 toolchain 을 읽는다. 이미지가 늘어도 다른 이미지의 설정은 바뀌지 않는다.
- 끝 조건:
  1. `base` guest 에서 Execute `true` 가 exit 0 으로 끝난다.
  2. `ocaml` guest 에서 `command -v dune` 이 `/home/opam/.opam/5.5/bin/dune` 을 낸다.
  3. 배포 뒤 1주 동안 장부에서 `base` Keeper 의 `read_roots entry 1 cannot be granted` 가 0건이다.
- 하지 않는 것: remote_ssh endpoint 의 shim 설정. 그 설정은 운영자가 그 호스트에 직접 둔다(keeper-lsp-runs-inside-the-sandbox RFC D8).

## 3. 결정

### D1. 이미지의 `path` 와 `read_roots` 는 shipped 카탈로그에 적는다

```toml
[images.base]
path = ["/usr/local/bin", "/usr/bin", "/bin"]
read_roots = []

[images.ocaml]
path = ["/home/opam/.opam/5.5/bin", "/usr/local/bin", "/usr/bin", "/bin"]
read_roots = ["/home/opam/.opam"]
```

- 두 키는 필수다. 빠지면 카탈로그 parse 가 `Missing_field` 로 끝난다. 코드 기본값은 없다.
  - 운영자 원칙(2026-12-02): 운영 값은 TOML 에 둔다. 값이 없으면 기본값 대신 에러다.
- 값은 TOML 배열이다. 환경 변수처럼 `:` 로 이은 문자열을 쓰지 않는다.
- parse 는 넷을 거절한다. 절대 경로가 아닌 항목, `:` 가 든 항목, 제어 문자(줄바꿈과 NUL 포함)가 든 항목, 빈 `path` 다.
  - writer 는 항목을 `:` 로 이어 설정 줄 하나를 만든다(`keeper_sandbox_microvm_shim.ml:154-163`). 항목 안의 `:` 는 항목을 둘로 쪼갠다. 항목 안의 줄바꿈은 `env_file=` 같은 다른 설정 줄을 끼워 넣는다.
- `read_roots = []` 이면 설정에 `read_roots=` 줄을 쓰지 않는다. 지금 writer 와 같다(`keeper_sandbox_microvm_shim.ml:146-152`). shim 은 빈 값을 거절하고 줄이 없으면 `[]` 로 읽는다.
- 두 파일의 문법을 나눈다.
  - shipped `[images.<name>]` 은 `path` 와 `read_roots` 두 키만 갖는다. store 표가 있으면 지금처럼 `Shipped_build` 다.
  - 호스트 `[images.<name>.<store>]` 는 store 만 갖는다. 호스트 파일에 `path` 나 `read_roots` 가 있으면 `Unknown_key` 로 거절한다. 그래야 §4 (iii) 의 덮어쓰기가 호스트 파일로 들어오지 않는다.
  - shipped 항목은 `{ name; layout }`, 호스트 build 는 `{ name; promoted }` 다. `entry` 는 둘을 이름으로 합친 `{ name; layout; promoted }` 다.
  - `orphaned_builds` 는 shipped 이름이 없는 호스트 build 목록이라 layout 이 없다. 호스트 파일을 쓰는 쪽도 layout 을 쓰지 않는다.
- 값은 Dockerfile 이 만드는 배치다. Dockerfile 에서 toolchain 자리를 바꾸는 PR 은 이 항목도 같이 바꾼다.
- 남는 위험: 새 서버가 옛 build 를 돌리면 카탈로그의 자리와 build 의 자리가 어긋난다.
  - `read_roots` 가 build 에 없는 디렉터리면 그 이미지의 Effect 요청이 지금처럼 거절된다. 조용히 넘어가지 않는다.
  - `path` 만 어긋나면 그 자리의 프로그램을 찾지 못한다.
  - 그런 PR 의 changelog 에는 다시 빌드하고 승격하라는 줄을 적는다.

### D2. 카탈로그 값이 shim 에 통하는지는 시험이 가린다

- 시험은 shipped 카탈로그를 읽어 이미지마다 호스트가 쓸 설정을 만든다. 그 설정을 `Exec_shim.parse_config` 에 넣고, 거절되면 실패한다.
  - 지금 `test/test_exec_shim.ml:295-327` 이 기본값 하나로 하는 일을 이미지마다 한다. `base` 모양(`/usr/local/bin:/usr/bin:/bin`, `read_roots=` 줄 없음)은 지금도 `:354-406` 에서 통과한다.
- 서버는 실행 중에 같은 검사를 하지 않는다.
  - shipped 카탈로그는 빌드 때 바이너리에 들어간다. 시험이 읽는 바이트가 서버가 읽는 바이트다. 실행 중 검사는 시험이 본 것과 다른 입력을 만날 수 없다.
  - 규칙을 베낄 일은 없다. 서버 실행 파일은 이미 shim 의 parser 를 링크한다(`bin/dune:203`, `bin/masc_exec_ssh_bootstrap.ml:481`).

### D3. 호스트는 이미지마다 설정 디렉터리를 하나씩 쓴다

- 서버가 시작할 때 카탈로그의 이름마다 `<base>/.masc/microvm/shim-config/<name>/masc-exec-shim.conf` 를 쓴다. 카탈로그 이름은 소문자·숫자·`-` 라 그대로 디렉터리 이름이 된다.
  - shim 디렉터리(`<base>/.masc/microvm/shim`) 안에 두지 않는다. 그 디렉터리는 통째로 모든 guest 의 `/opt/masc-exec-shim` 에 붙는다(`keeper_sandbox_microvm_shim.ml:88-93`). 안에 두면 guest 가 `/opt/masc-exec-shim/images/` 에서 다른 이미지의 설정을 본다.
- 지금 파일 하나에 하는 일을 파일마다 한다. 복구 lane, 소유자·권한 검사, sync 다(`keeper_microvm_shim_readiness.ml:203-324`).
  - lane owner 와 대상 leaf, `initialization` 기록, `recovery_required` 도 파일마다 둔다(`:179-185`, `:212`, `:217`).
  - `initialize` 의 충돌 검사(`Initialization_conflict`, `:371`)는 payload path 하나 대신 이미지별 설정 전체를 비교한다.
- `verify` 와 `ensure_config` 는 모든 이미지의 파일을 본다(`:451-483`). 하나라도 정본이 아니면 모든 guest 가 거절된다. 거절 문구에는 그 이미지 이름이 든다.
  - 이유: 파일들은 한 카탈로그에서 같이 쓰인다. 정본이 아닌 파일은 서버 밖에서 누가 디렉터리를 바꿨다는 뜻이고, 운영자가 봐야 한다.
  - 이미지별로 보려면 호출자가 guest 의 이미지를 알아야 한다. `ensure_config` 는 지금 base path 만 받는다(`lib/keeper/keeper_sandbox_remote_lane.ml:244`). D4 는 그 정보를 요구하지 않으려고 고른 길이다.
  - 단점: 한 이미지의 파일 문제로 다른 이미지의 guest 도 멈춘다.
- `shim_config_content` 는 `~payload_path` 대신 이미지의 `path` 와 `read_roots` 를 받는다. facade 의 서명과 설명도 같이 바뀐다(`lib/keeper/keeper_sandbox_microvm.mli:545-556`).

### D4. guest 는 부팅 때 자기 이미지의 설정 디렉터리를 붙인다

- 부팅 plan 이 `shim-config/<name>` 을 guest 의 `/opt/masc-exec-shim-config` 에 읽기 전용으로 붙인다. 이름은 그 부팅이 푼 `sandbox_image` 다(`lib/keeper/keeper_sandbox_factory.ml:54-60`).
- `MASC_EXEC_SHIM_CONFIG` 는 모든 guest 에서 `/opt/masc-exec-shim-config/masc-exec-shim.conf` 하나다.
  - endpoint 는 guest 의 이미지를 몰라도 된다. boot record 가 없는 attached endpoint 도, 나중에 다시 쓰는 exec prefix 도 그 guest 가 붙인 설정을 읽는다.
  - 요청마다 meta 를 다시 읽지 않는다. meta 로 이미지를 짐작하면 `ocaml` guest 가 `base` 설정을 읽을 수 있다(§4 (v)).
  - guest 는 다른 이미지의 설정을 보지 못한다.
- shim 바이너리 마운트(`/opt/masc-exec-shim`)는 그대로다.
- Apple: plan 의 digest 에 마운트와 환경 변수가 든다(`lib/keeper/keeper_microvm_boot_plan.ml:66-101`). 떠 있는 guest 의 digest label 이 plan 과 다르면 guest 를 교체한다(`:373`, `lib/keeper/keeper_turn_sandbox_runtime_apple.ml:336`).
  - 그래서 배포 전에 뜬 guest 는 다음 turn 에서 교체된다. 운영자가 따로 할 일은 없다.
- 요청마다 exec 하는 런타임(`Microsandbox`, `Nerdctl_kata`): 배포 전에 뜬 guest 에는 새 마운트가 없다.
  - 그 guest 의 shim 은 설정을 읽지 못하고 요청은 shim 설정 오류로 끝난다. 다른 이미지의 설정을 읽는 일은 없다.
  - 새 서버는 그 guest 를 띄운 기록이 없으므로 다음 turn 에서 `Boot_not_recorded` 로 교체한다(`keeper_turn_sandbox_runtime_boot.ml:93`).
  - 운영 microVM Keeper 는 지금 모두 `apple_container` 다(§1.1).

### D5. 코드 기본값과 환경 변수 둘을 지운다

- 지우는 것:
  - `Env_config_sandbox.Runtime` 의 `keeper_image_opam_root`, `default_microvm_payload_path`, `microvm_payload_path`, `guest_read_roots`, `stated_shim_read_roots`(`lib/config/env_config_sandbox.ml:323-364`, `.mli:176-200`).
  - `Keeper_sandbox_microvm_shim.shim_read_roots` 와 그 설명(`lib/keeper/keeper_sandbox_microvm_shim.ml:109-119`, `.mli:48-55`).
- 환경 변수 `MASC_KEEPER_MICROVM_PAYLOAD_PATH` 와 `MASC_KEEPER_MICROVM_SHIM_READ_ROOTS` 를 더는 읽지 않는다. hard cut 이다. 옛 값을 옮기는 reader 는 만들지 않는다.
  - 운영 서버에는 두 변수가 없다(§1.1). 배포해도 바뀌는 설정값은 없다.
- 두 변수를 읽는 시험을 카탈로그 기준으로 바꾼다. `test/test_exec_shim.ml:295-421`, `:1877`, `test/test_keeper_sandbox_microvm.ml:1021`, `:4838-4857`, `:5318`, `test/test_keeper_sandbox_read_backend.ml:687`, `test/keeper_microvm_shim_readiness/` 다.
- 옛 공유 파일 `masc-exec-shim.conf` 는 서버가 쓰지도 읽지도 않는다. guest 가 교체된 뒤 운영자가 지운다. changelog 의 `Fresh state required` 에 적는다.
- `docs/MICROVM-REMOTE-RUNBOOK.md` 의 설정 설명(`:81`, `:89-95`)과 exec 예시(`:298`)를 새 경로와 카탈로그 기준으로 고친다.

## 4. 고르지 않은 길

keeper-lsp-runs-inside-the-sandbox RFC 가 같은 질문에서 견준 넷과, 이 RFC 를 쓰며 따진 다섯이다.

- (a) `base` 이미지에 빈 `/home/opam/.opam` 을 만든다.
  - 장점: 이미지 한 줄이다. 코드와 설정은 그대로다.
  - 단점: `base` 에 `ocaml` 의 배치가 들어간다. 언어 이미지가 늘면 모든 이미지가 그 이미지들의 읽기 root 를 가져야 한다.
- (b) `ocaml` 의 opam root 를 시스템 읽기 root(`/opt`) 아래로 옮긴다.
  - 장점: 공유 설정 하나로 두 이미지가 맞는다.
  - 단점: opam switch 를 다시 깔아야 한다. `ocaml` Keeper 의 Execute 환경과 이미지 README 가 바뀐다. 다음 언어 이미지도 같은 자리를 지켜야 한다.
- (d) shim 이 없는 `read_roots=` 를 시스템 읽기 root 처럼 넘긴다.
  - 장점: 코드 몇 줄이다.
  - 단점: effect-mode RFC 가 일부러 정한 거절을 되돌린다. toolchain 이 빠진 이미지가 「그 root 가 없다」가 아니라 「프로그램을 못 찾았다」로 보인다.
- (e) 운영자가 `MASC_KEEPER_MICROVM_SHIM_READ_ROOTS=/home` 을 둔다.
  - 장점: 코드도 이미지도 바꾸지 않는다.
  - 단점: 모든 guest 의 Effect 상자가 `/home` 전체를 읽고 실행한다. 운영 값이 TOML 밖 환경 변수에 남는다.
- (i) build 마다 배치를 기록한다. 이미지 label 에 `path` 와 `read_roots` 를 적고, 승격할 때 읽어 `sandbox-image-builds.toml` 에 둔다.
  - 장점: 옛 build 와 새 카탈로그가 어긋나는 일(D1 의 남는 위험)이 없다.
  - 단점: 런타임 넷(docker, apple, msb, nerdctl)의 inspect 출력을 모두 읽어야 한다. label 이 없는 옛 build 를 어떻게 승격할지도 따로 정해야 한다. 어긋남은 D1 에서도 보이게 실패하므로 이 비용을 낼 이유가 약하다.
- (ii) guest 마다 설정 디렉터리를 부팅 때 만든다.
  - 장점: guest 하나의 설정을 따로 바꿀 수 있다.
  - 단점: 부팅마다 파일을 쓰고 지워야 한다. 같은 이미지의 guest 는 같은 설정을 쓰므로 이미지별 디렉터리(D3)로 충분하다.
- (iii) 호스트 파일에서 카탈로그의 `path` 와 `read_roots` 를 덮어쓴다.
  - 장점: 운영자가 다시 빌드하지 않고 경로를 고친다.
  - 단점: shipped Dockerfile 이 만들지 않는 배치를 호스트가 말하게 된다.
- (iv) 두 환경 변수를 덮어쓰기용으로 남긴다. (iii) 과 같은 이유로 고르지 않는다. 운영자 원칙(운영 값은 TOML)과도 어긋난다.
- (v) 모든 이미지의 설정을 한 디렉터리에 두고, guest 가 `MASC_EXEC_SHIM_CONFIG` 로 자기 이미지의 파일 이름을 가리킨다. 이 RFC 의 첫 판이었다.
  - 장점: 마운트가 늘지 않는다.
  - 단점: 요청마다 exec 하는 런타임의 endpoint 가 guest 의 이미지를 알아야 한다. 그런데 attached endpoint 는 boot record 없이 만들어지고, 기록은 재시작 뒤 없다(§1.2). meta 로 대신하면 이미지를 바꾼 Keeper 의 `ocaml` guest 가 `base` 설정을 읽는다. 그러면 opam 이 `path` 에 없어 `dune` 을 못 찾는다. 반대 방향에서는 모든 요청이 거절된다.

## 5. 바뀌는 것과 그대로인 것

| 바뀐다 | 그대로다 |
|---|---|
| `config/sandbox-images.toml` 의 두 항목 | shim 바이너리와 설정 키(`path=`, `read_roots=`) |
| 카탈로그 parse: shipped 와 호스트 문법이 나뉨 | shim 바이너리 마운트 `/opt/masc-exec-shim` |
| 호스트가 쓰는 설정(이미지마다 디렉터리 하나) | `remote_root=`, `env_allowlist=`, `write_roots=` |
| guest 마다 마운트 하나(`/opt/masc-exec-shim-config`)와 `MASC_EXEC_SHIM_CONFIG` 값 | remote_ssh endpoint 의 shim 설정 |
| 환경 변수 둘과 코드 기본값(지움) | 이미지 승격(`sandbox-image-builds.toml` 의 store 표) |

## 6. 구현

- PR 하나로 올린다. 반만 바꾸면 guest 가 붙인 설정과 호스트가 쓰는 설정이 어긋난다.
- 시험은 요청, 저장된 상태, 결정만 본다.
  1. 카탈로그 parse
     - 두 이미지의 값을 읽는다.
     - shipped 항목에 `path` 나 `read_roots` 가 빠지면 `Missing_field` 다.
     - 상대 경로, `:` 가 든 항목, 줄바꿈이 든 항목, 빈 `path` 는 거절된다.
     - 호스트 파일의 `path` 는 `Unknown_key` 다. 승격된 build 와 orphan build 가 있는 호스트 파일은 지금처럼 읽힌다.
  2. shim parser: shipped 카탈로그의 이미지마다 호스트가 쓸 설정을 `Exec_shim.parse_config` 가 받는다. 읽힌 `read_roots` 는 `base` 가 `[]`, `ocaml` 이 `["/home/opam/.opam"]` 이다.
  3. 부팅 plan
     - `base` Keeper 의 plan 은 `shim-config/base` 를 `/opt/masc-exec-shim-config` 에 붙인다.
     - `ocaml` Keeper 는 `shim-config/ocaml` 을 붙인다.
     - 두 plan 의 `MASC_EXEC_SHIM_CONFIG` 는 같은 값이다.
  4. readiness
     - 시작하면 이미지마다 파일이 하나씩 생긴다.
     - 한 이미지의 파일이 정본이 아니면 `verify` 가 거절한다.
- 변이 확인: plan 이 이미지와 상관없이 `shim-config/ocaml` 을 붙이게 바꾸면 3 이 실패해야 한다. writer 가 이미지와 상관없이 `ocaml` 의 값을 쓰게 바꾸면 2 가 실패해야 한다.
- 운영 확인은 배포 뒤 사용자가 한다. §2 의 끝 조건 셋이다.

## 7. 남은 질문

없다.

## 출처

- 운영자 결정(2026-12-03): 공개 링크가 없는 대화에서 받았다. 이 RFC 의 PR 본문에 한 줄로 적는다.
- 운영 장부와 설정: 운영 workspace 의 `.masc/tool_calls/2026-11/30*.jsonl` ~ `2026-12/02*.jsonl`, `.masc/config/keepers/*.toml`(2026-12-03 읽음).
