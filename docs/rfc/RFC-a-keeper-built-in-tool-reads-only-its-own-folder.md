---
rfc: "a-keeper-built-in-tool-reads-only-its-own-folder"
title: "Keeper 의 내장 도구는 자기 작업 폴더만 읽는다"
status: Draft
created: 2026-12-19
updated: 2026-12-25
author: claude
related: ["a-keeper-reads-the-operator-situation-from-dashboard-devices", "a-walk-runs-on-a-runtime-that-asks-first"]
---

# RFC: Keeper 의 내장 도구는 자기 작업 폴더만 읽는다

공식 클라이언트(Claude Code, Codex, ACP 호스트)에는 파일을 직접 읽는 내장 도구가 있다.
지금 그 도구는 Keeper 의 작업 폴더 밖도 읽는다.
서버와 같은 OS 사용자로 돌기 때문에, 서버가 `.masc` 아래 두는 파일도 읽힌다.
읽힌 내용은 그 Keeper 의 모델 회사로 간다.

운영자 상황 RFC(#60746) §5 가 이 한계를 적었다. 장소 좌표가 든 파일도 같은 처지였다.
사용자 결정(2026-12-19)은 넷이다.

1. 내장 도구는 Keeper 자기 작업 폴더만 읽는다. 런타임마다 제 장치로 막는다. 막을 수 없는 런타임은 내장 읽기를 받지 못한다.
2. Yolo 승인 모드의 셸(`native = "full"`)도 `.masc` 비공개 경로는 읽지 못한다. 셸은 시스템 파일을 읽어야 해서 작업 폴더만으로 좁히지는 않는다.
3. 운영자 비공개 파일은 Docker 샌드박스가 꽂지 않는 폴더에 둔다. 운영자 상황 1a(#60768, 병합 전)가 장소 파일을 `.masc/operator` 로 옮긴다.
4. 고침을 먼저 한다. 이 문서에는 위험한 파일 이름을 적지 않는다.

이 문서에서 두 폴더를 이렇게 부른다.

- **설정 파일 폴더**: `<base-path>/.masc/config`. Keeper TOML 과 `runtime.toml` 이 있다.
- **MASC 사용자 폴더**: `Env_config_core.masc_config_dir_opt` 가 주는 폴더(보통 `~/.config/masc`). Keeper 작업 폴더와 Codex Keeper 의 두 HOME 이 그 아래 있다. 하나는 Codex 자신의 것이고, 하나는 Codex 가 돌리는 명령의 것이다. 이 문서에서 Keeper HOME 은 명령의 것이다.
- **MASC 임시 폴더**: 서버의 임시 폴더와 `/tmp` 에 있는 `masc-<사용자 id>`(`Runtime_process_folder.private_dirs`). MASC 가 띄우는 프로그램에게 만들어 주는 작업 폴더와 HOME 이 그 아래 있다. `/tmp` 의 것은 `TMPDIR` 없이 시작한 MASC 프로그램이 쓴다.

## 0. 요약

- **Keeper 폴더**는 `Keeper_native_cwd.resolve` 가 주는 폴더다. 샌드박스가 무엇이든 base path 밖에 있는 Keeper 자기 폴더다. 샌드박스가 쓰는 작업 트리는 Keeper 폴더가 아니다(§2.2). 운영자가 선언한 폴더(Vibe 의 skills 폴더)도 여기에 든다.
- `read` 자세에서 내장 도구는 Keeper 폴더와, 런타임이 돌기 위해 읽어야 하는 폴더만 읽는다.
- `full` 자세에서 셸은 시스템을 읽는다. `<base-path>/.masc`, MASC 사용자 폴더, MASC 임시 폴더는 거절한다. 사용자 폴더 아래 있는 Keeper 폴더와 Keeper HOME 만 다시 연다.
- 런타임마다 내장 도구 경계를 타입으로 선언한다. 경계가 정하는 자세보다 높은 자세는 그 경계의 자세로 내린다.
- 막는 장치는 런타임마다 다르다.
  - Claude Code: Keeper 폴더를 작업 폴더로 두고, 클라이언트 권한 설정으로 막는다.
  - Codex: OS 샌드박스 권한 프로필로 막는다.
  - Grok·Vibe: MASC 의 권한 답으로 막는다. 셸 명령이 무엇을 읽는지는 MASC 가 알 수 없어 `full` 은 받지 못한다.
- 훅(PreToolUse)은 쓰지 않는다. 두 회사 문서가 모두 훅을 완전한 경계로 보지 말라고 한다([Claude Code permissions](https://code.claude.com/docs/en/permissions), [Codex hooks](https://learn.chatgpt.com/docs/hooks), 2026-12-19 확인).
- 이 경계는 안전 경계다. 행동을 유도하는 Gate 가 아니다. 없으면 서버 파일이 Keeper 의 모델 회사로 간다.

## 1. 지금 모양

측정 조건: 2026-12-19, macOS.
모델 자리에는 loopback 대역 서버를 두었다.
대역은 정해 둔 도구 호출 하나를 내고, 돌아온 결과를 적는다. 모델 회사로 나간 요청은 없다.
클라이언트 설정 폴더는 매번 빈 임시 폴더를 썼다.
측정 스크립트와 원본 결과는 층 PR 본문에 싣는다.

### 1.1 Claude Code (2.1.353)

masc 가 넘기는 인자는 이렇다.

- `read`: `--tools Read,Glob,Grep,ToolSearch`, `--allowedTools Read,Glob,Grep`(맨 이름), `--permission-mode dontAsk`, `--setting-sources=`(`lib/runtime/runtime_native_tools.ml`, `lib/runtime/runtime_claude_code.ml`)
- `full`: `--tools default`, 내장 도구 허용 규칙 없음, `dontAsk`
- 작업 폴더는 base path 다(`lib/keeper/keeper_claude_code_runtime.ml` 의 `cwd = base_path`). Codex 와 ACP 는 `Keeper_native_cwd` 로 자기 폴더에서 돈다(#39314, #39444). Claude Code 만 이 규칙 밖에 있다.

아래 「설정」은 `--settings '{"permissions":{"blockReadsOutsideWorkingDirectories":true}}'` 다.

| | 조건 | 결과 |
|---|---|---|
| A | 지금 `read` 인자, 작업 폴더 밖 파일 `Read` | 읽힘 |
| B1 | 맨 이름 허용을 뺌, 밖 파일 `Read` | 거절(`dontAsk`) |
| B2 | 같은 조건, 안 파일 `Read` | 읽힘 |
| B3 | 같은 조건, 안에서 밖을 가리키는 파일 링크 `Read` | 거절 |
| B4·B5 | 같은 조건, 밖 폴더를 `Glob`·`Grep` | 거절 |
| C1 | 설정 + 맨 이름 허용, 밖 파일 `Read` | 거절. `--setting-sources=` 가 비어도 설정이 적용된다 |
| C3 | 설정, 파일 링크 | 거절. 링크가 가리키는 곳을 풀어서 본다 |
| C4·C5 | 설정, 밖 폴더 `Grep`·`Glob` | 거절 |
| G2·G3 | 설정, 안에서 밖 폴더를 가리키는 폴더 링크를 `Grep`·`Glob` | 거절 |
| G4 | 설정, `<작업 폴더>/../밖/파일` | 거절 |
| G6·G7 | 설정, 작업 폴더 전체 `Grep`·`Glob`(안에 밖을 가리키는 링크 둘) | 링크를 따라가지 않음 |
| H1 | 설정, MCP 도구가 크기 한도를 넘는 결과를 냄. 클라이언트가 그 결과를 자기 설정 폴더(작업 폴더 밖)에 저장하고, 모델이 그 파일을 `Read`(offset·limit) | 읽힘. 이 대화의 저장 결과는 예외다 |
| H2 | 설정, 같은 설정 폴더의 다른 파일 `Read` | 거절 |
| D1 | 허용 없음 + `--add-dir <밖 폴더>`, 그 폴더 파일 | 읽힘 |
| G1 | 설정 + `--add-dir <밖 폴더>`, 그 폴더 파일 | 읽힘 |
| F1 | 지금 `full` 인자, `Bash` | 거절(`dontAsk`). 셸이 돌지 않는다 |
| F2 | 지금 `full` 인자, 밖 파일 `Read` | 거절 |
| G5 | `full` 인자 + 설정, 안 파일 `Read` | 읽힘 |

그래서 지금 `read` 는 디스크 전체를 읽는다. `full` 은 작업 폴더인 base path 전체를 읽는다.

### 1.2 Codex (codex-cli 0.179.0, 독립 실행 파일 설치)

- `read` 는 권한 프로필 `:read-only`, `full` 은 `:workspace` 다(`lib/runtime/runtime_codex_app_server.ml`). `read` 는 셸 도구를 끈다.
- Keeper TOML 의 `none` 은 Codex 에서 `read` 로 돈다(`lib/keeper/keeper_codex_runtime.ml`).
- 작업 폴더는 이미 Keeper 폴더다.
- 0.179.0 소스의 도구 목록에는 파일만 읽는 내장 도구가 없다(rust-v0.179.0 `core/src/tools/handlers`, 2026-12-19 확인). 셸을 끈 `read` 에서 파일을 여는 도구로 잰 것은 `view_image` 다. code mode 의 `exec` 가 파일을 여는지는 재지 않았다.

| | 조건 | 결과 |
|---|---|---|
| X0 | `:read-only`, 밖 PNG 를 `view_image` | 읽힘. 이미지가 모델로 간다 |
| X0b | `:read-only`, 밖 텍스트 파일을 `view_image` | 「이미지가 아니다」로 끝난다 |
| X3 | 허용 목록 프로필, Codex 를 링크 경로(`~/.local/bin/codex`)로 띄움 | 세션이 시작되지 않는다. 샌드박스 도우미가 그 경로를 다시 실행하지 못한다. 링크가 있는 폴더를 허용해도 같았다 |
| X5 | 허용 목록 프로필을 `-c` 로만 줌, 실제 경로로 띄움, 밖 PNG | 거절(`Operation not permitted`, OS 샌드박스) |
| X5b | 같은 조건, 안 PNG | 읽힘 |
| S0 | `:workspace`, 셸로 밖 파일 `cat` | 읽힘 |
| S1 | `:workspace` 를 이어받고 밖 폴더를 `deny`, 셸 `cat` | 거절 |
| S2 | 부모 폴더 `deny` + `":workspace_roots" = "write"` | 작업 폴더는 읽고 쓴다. 부모의 다른 폴더는 거절 |

위 표는 `codex exec` 로 쟀다. masc 가 쓰는 길(`codex app-server --stdio`)로 다시 쟀다. 프로필은 `-c` 로 정의하고 `thread/start` 의 `permissions` 로 골랐다.

| | 조건 | 결과 |
|---|---|---|
| A1 | `:read-only`, 밖 PNG 를 `view_image` | 읽힘 |
| A2 | `masc-keeper-read`(`:minimal`·`:workspace_roots` 읽기), 밖 PNG | 거절(`Operation not permitted`) |
| A3 | 같은 조건, 안 PNG | 읽힘 |
| A4 | `masc-keeper-full`(`:workspace` 를 이어받고 밖 폴더 `deny`), 셸 `cat` | 거절 |
| A5 | 부모 폴더 `deny` + `:workspace_roots`·CODEX_HOME `write` | 밖 거절, 안 읽힘, 턴이 끝난다 |
| A6 | A5 에서 CODEX_HOME 을 다시 열지 않음 | 턴이 끝난다. 클라이언트는 샌드박스 밖에서 돈다 |
| A6b | A6, 셸로 CODEX_HOME 의 `config.toml` 읽기 | 거절 |
| A7 | 실행 파일 폴더 항목 없이 실제 경로로 띄움, 안 PNG | 읽힘 |
| A8 | 링크 경로(`~/.local/bin/codex`)로 띄움 | 세션이 시작되지 않는다(`fs sandbox helper failed with status 71`) |
| A9 | 실제 경로를 `exec` 하는 `#!/bin/sh` 스크립트로 띄움 | 돈다 |
| B1 | full, Codex 실행 파일이 든 폴더(`~/.codex/packages`)를 `deny`, 셸로 안 파일 읽기 | 돈다 |
| B2 | 같은 조건, 안 PNG 를 `view_image` | 읽힘 |
| B3 | read 프로필에 같은 `deny`, 안 PNG 를 `view_image` | 읽힘 |
| M1 | 계정 `config.toml` 에 MCP 서버, top-level 모델(`gpt-5.5`)과 code mode 모델(`gpt-6.2-sol`) | 둘 다 첫 요청에 그 서버가 실린다 |
| M2 | M1 + `-c mcp_servers={"<이름>"={enabled=false}}` | 실리지 않는다 |
| M3 | M1 + `-c mcp_servers={}` | 실린다. `-c` 의 표는 홈의 표에 합쳐진다 |

- 프로필을 정의한 설정은 `default_permissions` 가 없으면 app-server 가 끝난다.
- 실행 파일 폴더 항목은 필요 없다(A7). 링크로 띄울 때만 깨진다(A8).
- Linux(ubuntu-24.04 러너, 같은 0.179.0): 이 프로필에서는 `thread/start` 가 AGENTS.md 를 bubblewrap 샌드박스로 읽는다. `:read-only` 에서는 같은 러너에서 세션이 시작됐다.
  - Codex 에 딸린 bwrap(run 50500897508)도, OS 패키지 bubblewrap 0.9.0(run 50502913361)도 `bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted` 로 세션을 열지 못했다. Codex 는 이 오류를 사용자 이름공간 실패로 분류한다.
  - Codex 문서의 Ubuntu 24.04 전제: OS 패키지 bubblewrap 을 깔고, `apparmor-profiles` 의 `bwrap-userns-restrict` 프로필을 `/etc/apparmor.d` 에 두고 `apparmor_parser -r` 로 불러온다. 그래도 안 되면 `kernel.apparmor_restrict_unprivileged_userns=0` 이다.
- macOS 에서는 실행 파일이 거절한 폴더 안에 있어도 돈다(B1~B3). 독립 실행 파일 설치는 실행 파일을 `~/.codex` 아래 둔다. 그 계정 홈을 거절해도 Keeper 는 돈다.
- Linux 는 층 2 의 CI 측정(`test/codex_read_boundary`)이 잰다. 아래는 AppArmor 프로필을 불러온 run 50506412842 의 결과다.
  - `read` 프로필 시험은 통과했다.
  - `full` 에서 Codex 실행 파일이 든 폴더를 `deny` 하면 `thread/start` 가 끝난다(`bwrap: execvp <실행 파일>: Permission denied`). Codex 는 AGENTS.md 를 읽으려고 자기 실행 파일을 bubblewrap 안에서 다시 실행한다. 거절한 폴더는 그 안에서 보이지 않는다.
  - `extends = ":workspace"` 아래에서 `codex-cli 0.179.0` 의 `bwrap.rs` 는 `"deny"` 부모 아래 `"read"` 항목을 무시하고, `"write"` 자손이 없는 `"deny"` 폴더 전체에 `--perms 000 --tmpfs` 를 덮는다(run 50627606397). 따라서 부모를 `"deny"` 로 두고 설치 폴더에 `"read"` 만 덧붙이는 방식도 `execvp ...: Permission denied` 로 실패했다.
  - 또한 `codex-cli 0.179.0` 의 `bwrap` 는 쓰기 가능한 `:tmpdir`(`/tmp`) 아래 빈 `/tmp/.git` 자리 표시자를 만든다. `find_git_root` 가 `.git` 폴더의 존재만 보면 `/tmp/build_*` 가 `/tmp` git root 로 잡힌다(run 50627606397).
  - 그래서 `full` 프로필은 거절 폴더가 설치 폴더를 엄밀히 품을 때 경로 척추의 형제 항목을 개별 `"deny"` 로 바꾸어 설치 폴더를 비워 두고(Linux·macOS 동일 적용), 실행 파일이 거절 폴더에 바로 들어 있으면 띄우기 전에 `Invalid_config` 로 거절한다(§3.2). `find_git_root` 는 `.git` 폴더 안에 `HEAD` 가 있을 때만 git root 로 인정한다. 새 head 의 real-Codex CI 측정(`test/codex_read_boundary`, 형제 canary 거절 포함)은 아직 대기 중이다.

### 1.3 ACP 호스트

조사는 코드와 앞선 RFC 의 측정에 기댄다. 이 문서에서 새로 잰 것은 없다.

- MASC 의 권한 답은 `read` 에서 종류가 read·search·think 인 호출을 허락한다. 호출이 가리키는 경로는 보지 않는다(`lib/runtime/runtime_acp_permission.ml`). `full` 은 모두 허락한다.
- Grok: 모든 호출이 MASC 에 묻는다(`permissions.ask=["*"]`). 그래서 MASC 의 답이 곧 경계다.
  - grok 1.0.92 의 로컬 세션 기록(2026-11-30, 세션 3개)에서 `read_file` 은 kind `read` 로 `rawInput.target_file` 과 `locations` 에 같은 절대 경로를 실었다.
  - `list_dir` 은 kind `other` 였다. `read` 는 이미 이 호출을 거절한다.
  - 이름 없는 kind `search` 호출 하나는 경로 키 없이 `variant`·`backend` 만 실었다.
- Vibe: 작업 폴더와 skills 폴더 안의 읽기는 묻지 않는다. 밖의 읽기는 한 번 묻는다(Vibe RFC 측정).
- Muse: `read_file` 은 어느 모드에서도 묻지 않는다. 작업 폴더에 묶이지 않는다. 실제 세션이 `/etc/hosts` 를 읽었다.
- Antigravity, Kimi: `read` 에서 읽기가 묻는지 재지 않았다.

### 1.4 Docker 샌드박스

Execute 같은 MASC 도구는 Keeper 의 Docker 샌드박스에서 돈다.
샌드박스는 설정 파일 폴더를 읽기 전용으로 통째로 꽂는다.
꽂는 목록은 정해져 있다(`lib/keeper/keeper_sandbox_runtime_setup.ml`). `.masc/operator` 는 그 목록에 없다.
공식 클라이언트의 내장 도구는 이 샌드박스 밖, 호스트에서 돈다.

## 2. 규칙

### 2.1 내장 도구 경계는 런타임이 타입으로 선언한다

```ocaml
type built_in_boundary =
  | No_built_ins  (* Agent Core *)
  | Client_rules  (* Claude Code *)
  | Os_profile    (* Codex *)
  | Masc_answer   (* Grok, Vibe *)
  | Unbounded     (* Muse, Antigravity, Kimi *)

val highest_posture : built_in_boundary -> posture option
(* No_built_ins -> None (자세가 없다)
   Client_rules -> Some Native_full (full 의 셸은 돌지 않는다, F1)
   Os_profile   -> Some Native_full
   Masc_answer  -> Some Native_read (셸 명령이 무엇을 읽는지 MASC 는 모른다)
   Unbounded    -> Some Native_none *)
```

- `Runtime_execution.t` 와 ACP 드라이버마다 exhaustive `match` 로 값을 준다. 새 런타임은 컴파일러가 선언을 요구한다.
- 선언된 자세가 `highest_posture` 보다 높으면 그 자세로 내린다.
  - 이 내림은 설정과 런타임 배정이 정하는 정적 사실이다. 프로세스마다 한 번 알린다. 지금 「`none` 을 끌 수 없는 클라이언트」 알림과 같은 길이다.
  - `degrade_on_admission` 은 지금 `none` 을 돌려주지 않는다. 경계를 입력으로 더 받는다.
- 프로그램이 정한 자세(`Program_defined`)가 경계보다 높으면 지금처럼 설정 오류다.

### 2.2 Keeper 폴더

- `Keeper_native_cwd.resolve` 가 주는 폴더 하나가 기준이다. Claude Code 도 이 함수를 쓴다.
- 샌드박스가 쓰는 작업 트리는 이 폴더가 되지 않는다. 공식 클라이언트는 작업 폴더에서 git 을 스스로 부르고, 그 git 은 샌드박스 밖 호스트에서 돈다. MASC 는 그 명령의 옵션을 정하지 못한다. 작업 트리는 MASC 도구로 읽고 고친다.
- 운영자가 선언한 폴더만 더한다. 지금은 Vibe 의 skills 폴더다.
  - 선언한 폴더가 `<base-path>/.masc` 나 MASC 사용자 폴더 아래 있거나 그 폴더를 품으면, 호스트를 띄우기 전에 설정 오류로 거절한다. 품는 폴더도 그 아래를 묻지 않고 읽게 하기 때문이다.
- 런타임이 돌기 위해 읽어야 하는 폴더는 런타임 층이 정한다. Codex 는 `:minimal` 이다.

### 2.3 런타임과 자세마다 읽는 곳

| 런타임 | `read` | `full` |
|---|---|---|
| Claude Code | Keeper 폴더 | Keeper 폴더. 셸은 돌지 않는다 |
| Codex | Keeper 폴더 + `:minimal` | 시스템 전체. `<base-path>/.masc`, MASC 사용자 폴더, MASC 임시 폴더, 계정 홈(CODEX_HOME)은 거절. 그 아래 Keeper 폴더와 Keeper HOME 은 다시 연다 |
| Grok·Vibe | Keeper 폴더 | 받지 못한다(`read` 로 내린다) |
| Muse·Antigravity·Kimi | 받지 못한다(`none`) | 받지 못한다(`none`) |

Codex `full` 의 거절 목록은 이 네 가지뿐이다. 서버가 쓰는 비밀 파일은 앞의 세 가지 안에 둔다. 그 밖에 생긴 파일은 `full` 셸이 읽는다. 시스템 임시 폴더에 생긴 파일은 고치기도 한다. 서버와 다른 `TMPDIR` 로 시작한 MASC 프로그램의 임시 폴더도 거절 목록 밖이다. 그런 프로그램은 서버와 같은 `TMPDIR` 로 시작하거나 `TMPDIR` 없이 시작한다.

## 3. 런타임별 장치

### 3.1 Claude Code (`Client_rules`)

- 작업 폴더를 `Keeper_native_cwd.resolve` 로 바꾼다. 폴더 이름은 `claude-workspaces` 다.
- `read` 에서 `--allowedTools` 의 맨 이름 `Read,Glob,Grep` 을 뺀다(B1~B5).
- 모든 자세에 설정을 넘긴다(C1~C5, G2~G7). 허용 규칙이 다시 들어와도 이 설정이 막는다.
- 선언한 폴더는 `--add-dir` 로 연다(G1). 지금 Claude Code 에는 선언 폴더가 없다.
- `full` 의 셸은 지금 돌지 않는다(F1). 셸을 허용하는 변경은 셸 샌드박스 설정(`sandbox.filesystem`)과 그 측정을 같이 가져와야 한다.
- Claude Code 는 대화를 작업 폴더별로 저장한다. 작업 폴더가 바뀌면 옛 대화를 이어 하지 못한다.
  - 작업 폴더를 이어 하기 digest(`Keeper_official_client_session_store.tool_surface_sha256`)에 넣는다. 폴더가 바뀌면 새 대화로 시작한다. 계정 홈이 바뀔 때와 같은 길이다.
  - 옛 대화를 옮기는 코드는 만들지 않는다(hard cut). Keeper 기록은 MASC 쪽에 남는다.
- Upgrade notes 에 적는 것:
  - 바꾼 뒤 첫 턴은 Claude Code Keeper 마다 새 클라이언트 대화다.
  - 바꿀 때 승인 Gate 에서 기다리던 Claude Code 턴은 이어 하지 못하고 끝난다(`Gate_continuation_unresumable`).
  - Claude Code Keeper 의 내장 도구는 base path 의 파일을 더 이상 읽지 못한다. base path 와 샌드박스의 작업 트리는 MASC 도구(Docker 샌드박스의 Execute)로 읽는다.
  - MASC 사용자 폴더가 base path 안에 있으면 Claude Code Keeper 턴이 시작되지 않는다. Codex 와 ACP 는 지금도 그렇다.

### 3.2 Codex (`Os_profile`)

- `read` 프로필 `masc-keeper-read` 를 실행 인자 `-c` 로 정의한다(A2). 계정 홈의 공유 `config.toml` 은 고치지 않는다.
  - `":minimal" = "read"`, `":workspace_roots" = "read"`. 실행 파일 폴더 항목은 넣지 않는다(A7).
  - `default_permissions = "masc-keeper-read"` 도 준다.
- `full` 프로필 `masc-keeper-full`:
  - `extends = ":workspace"`
  - `<base-path>/.masc`, MASC 사용자 폴더, MASC 임시 폴더, 계정 홈(CODEX_HOME)을 `"deny"` 로 둔다. 계정 홈을 막아도 클라이언트는 돈다(A6). 셸은 로그인 파일을 읽지 못한다(A6b).
  - `:workspace` 는 시스템 임시 폴더를 쓰기로 연다. 다른 클라이언트는 작업 폴더의 지시와 설정을 읽고, 거기 적힌 프로그램을 띄우기도 한다. 그래서 MASC 가 만든 폴더는 그 안에서 따로 막는다. 막으면 셸은 그 폴더를 읽거나 쓰거나 이름을 바꾸지 못하고, 없을 때 만들지도 못한다(codex-cli 0.180.0, macOS, 2026-12-26). 폴더는 Codex 를 띄우기 전에 만든다. 없는 폴더를 Linux 의 `bwrap` 가 어떻게 가리는지는 재지 않았다.
  - `":workspace_roots" = "write"`(S2). 더 구체적인 항목이 이긴다.
  - Keeper HOME(MASC 사용자 폴더 안)도 `"write"` 로 다시 연다. 셸이 돌리는 도구가 HOME 에 캐시와 설정을 둔다. 명령에는 `shell_environment_policy.set.HOME` 으로 이 폴더를 준다.
  - 명령은 이름에 `KEY`·`SECRET`·`TOKEN` 이 든 환경 변수를 물려받지 않는다. `shell_environment_policy.ignore_default_excludes=false` 를 준다. Codex 는 계정의 키를 환경 변수로 받는다. 이 값이 없으면 명령이 그 키를 그대로 물려받아, 막아 둔 로그인 파일 대신 `env` 로 읽는다(codex-cli 0.180.0, macOS, 2026-12-30). 계정 `config.toml` 이 `shell_environment_policy.set` 으로 명령에 준 값은 남는다. 이름에 세 낱말이 없는 키(예: `env_key = "MYCORP_PAT"`)는 걸러지지 않아 명령이 물려받는다.
  - Codex 자신의 HOME 은 다른 폴더이고 거절된 채로 둔다. Codex 는 세션을 열 때 사용자의 셸을, 저장소 안에서는 git 을 샌드박스 밖에서 스스로 돌린다. 둘은 HOME 의 파일이 가리키는 프로그램을 띄운다(codex-cli 0.180.0, macOS, 2026-12-26). 그래서 명령이 쓰는 폴더를 Codex 의 HOME 으로 주지 않는다.
  - Codex 설치 폴더를 감싸는 가장 가까운 항목이 거절 폴더 `R` 이면(Linux·macOS 동일 적용):
    - 설치 폴더가 `R` 과 같으면(실행 파일이 `R` 바로 안에 있으면) `R` 을 다시 열지 않고 클라이언트를 띄우기 전에 `Invalid_config` 로 거절한다. `R` 을 열면 `auth.json`·`config.toml` 같은 형제 파일이 드러난다.
    - 설치 폴더가 `R` 안에 엄밀히 들어 있으면 `R` 에서 설치 폴더로 내려가는 디렉터리 척추를 따라 `R` 을 형제 `"deny"` 항목들로 바꾼다(§1.2). `extends = ":workspace"` 아래에서 `bwrap.rs` 는 `"deny"` 부모 안 `"read"` 를 무시하므로, 설치 폴더는 별도 `"read"` 나 `"write"` 항목 없이 `:workspace` 의 기본 읽기 전용 상태로 남긴다.
    - 척추의 각 디렉터리 `D` 에서 `Sys.readdir D` 로 형제를 읽고, 설치 폴더로 이어지는 자식과 Keeper HOME 과 정확히 같은 항목만 건너뛴다. Keeper HOME 을 엄밀히 품는 형제는 `bwrap.rs` 가 `"deny"` 아래 `"write"` 자손을 여므로 `"deny"` 로 둔다.
    - `Unix.S_LNK` 항목은 `Unix.lstat` 뒤 `Unix.realpath` 가 `R` 안이고 설치 폴더 밖이며 설치 폴더를 품지 않을 때만 푼 경로로 넣는다(`ENOENT`/`ENOTDIR` 끊긴 링크는 무시해 `bwrap` 실패나 `R` 밖 가림을 피한다). 척추 디렉터리나 항목을 읽지 못하면 `Invalid_config` 로 실패한다.
    - `R` 이 Codex 홈(`account.home`, `isolated_home`)이면 시작 뒤 생기는 상태 파일·폴더도 막도록 `auth.json`, `config.toml`, `sessions`, `archived_sessions`, `history.jsonl`, `log`, `memories`, `sqlite`, `shell_snapshots` 도 `"deny"` 목록에 함께 넣는다.
    - 설치 폴더는 실제 경로로 정한다. 독립 설치(`releases/<버전>/bin/codex`)는 `codex-package.json` 이 있는 버전 폴더다. 그 폴더에 셸 도구(`codex-path/rg`)도 있다.
    - npm 설치(`node_modules/@openai/codex/bin/codex.js`)는 `@openai` 폴더다. 네이티브 실행 파일이 든 플랫폼 패키지(`@openai/codex-<플랫폼>`)가 그 안에 있다.
    - 그 밖의 실행 파일은 자기 폴더다.
    - 가장 가까운 항목이 다시 연 폴더(`"write"`)면 그대로 둔다.
    - 이 규칙의 real-Codex CI 측정(형제 canary 파일 거절 포함)은 새 head 에서 다시 확인해야 한다.
  - 거절 목록이 없는 `full` 은 설정 오류로 시작하지 않는다.
- `thread/start` 의 `permissions` 로 이 이름을 고른다.
- 프로그램이 정한 `none`(먼저 묻는 훅이 있는 턴)도 `masc-keeper-read` 를 쓴다.
- MASC 는 `cli_path` 를 실제 경로로 풀어 띄운다(A8, A9). 맨 이름은 `PATH` 에서 찾는다. npm 설치의 Node 래퍼는 네이티브 실행 파일을 자기 경로로 띄운다. CI 측정이 이 길로 돈다.
- 계정 홈에서 도는 Codex 클라이언트는 계정 `config.toml` 의 MCP 서버를 모두 끈다(M1, M2). 그 서버는 OS 샌드박스 밖에서 돈다. 이름마다 `enabled=false` 를 준다. 빈 표는 아무것도 끄지 못한다(M3). Claude Code 가 `--strict-mcp-config` 로 계정의 MCP 서버를 끄는 것과 같다.
- Upgrade notes 에 적는 것:
  - Codex Keeper 는 계정 `config.toml` 의 MCP 서버를 더 이상 받지 못한다. MASC 도구는 그대로다.
  - `read` 자세의 `view_image` 는 Keeper 폴더 밖 이미지를 열지 못한다.
  - Yolo Codex Keeper 의 셸은 `<base-path>/.masc`, MASC 사용자 폴더, 계정 홈을 읽지 못한다.
  - Linux 호스트는 Codex 의 샌드박스 전제가 있어야 한다. OS 패키지 bubblewrap 이고, Ubuntu 24.04 에서는 `bwrap-userns-restrict` AppArmor 프로필도 불러와야 한다(§1.2). 없으면 Codex Keeper 턴이 `thread/start` 에서 bubblewrap 오류로 끝난다. 전에는 `read` 자세가 샌드박스 없이 시작했다.

### 3.3 ACP

- Grok·Vibe(`Masc_answer`): `read` 에서 read·search 호출을 허락하는 조건을 바꾼다.
  - 호출이 읽는 경로를 `locations` 와 MASC 가 이미 읽는 스키마 경로 키(`extract_schema_read_paths`)에서 모은다. 하나 이상 있어야 한다.
  - 모든 경로가 절대 경로이고, 실제 경로로 풀리고, 푼 경로가 Keeper 폴더 안에 있어야 한다.
  - 하나라도 아니면 거절한다. 경로가 없거나, 상대 경로거나, 풀리지 않거나, 모르는 모양이면 판단할 수 없어 거절한다.
  - 안에 있는지는 푼 경로로 본다. 글자만 보는 `Filename.dirname` 으로 보지 않는다.
  - think 호출은 경로 없이 지금처럼 허락한다.
- Grok 의 `read_file` 은 절대 경로를 싣는다(§1.3). 그래서 Grok 은 `Masc_answer` 다. 경로 키 없는 Grok 검색은 판단할 수 없어 거절된다.
- `full` 은 받지 못한다. MASC 의 답은 셸 명령이 무엇을 읽는지 모른다. 명령 문자열을 훑는 것은 문자열 분류기다.
- Muse·Antigravity·Kimi(`Unbounded`): `read`·`full` 을 받지 못한다. Antigravity·Kimi 는 측정이 경계를 보이면 그 층에서 값을 바꾼다.

### 3.4 Docker 샌드박스

바꾸지 않는다. 운영자 비공개 파일은 `.masc/operator` 에 둔다(사용자 결정 3).

## 4. 층 (native stack)

장치가 먼저 들어가고, 타입 선언이 마지막에 들어간다. 그래야 병합된 층마다 선언이 사실과 맞다.

| 층 | 바꾸는 것 | 끝났다고 보는 증거 |
|---|---|---|
| 1 | Claude Code: 작업 폴더, 맨 이름 허용 제거, 설정, 이어 하기 digest | argv 시험, 작업 폴더가 base path 밖인 시험. PR 본문에 그 층의 인자로 다시 잰 1.1 |
| 2 | Codex: 두 프로필을 `-c` 로, 실제 경로로 띄움, 계정 MCP 서버 끔 | argv 시험. `test.yml` 에서 고정 버전 codex-cli 로 대역 모델 시험(`test/codex_read_boundary`): `read` 의 밖 `view_image` 거절과 안 읽기, `full` 셸이 거절 폴더 아래 작업 폴더에 쓰고 읽기, 거절 폴더·계정 홈·실행 파일 폴더 거절, 다시 연 HOME 읽기. ubuntu 러너(Linux 샌드박스)에서 잰다 |
| 3 | ACP 권한 답의 경로 판정, 선언 폴더 거절, Grok 측정 | 권한 답 시험: 밖·링크·`..`·상대·빈 경로 거절, `locations` 와 스키마 키 중 하나라도 밖이면 거절 |
| 4 | `built_in_boundary` 타입, `highest_posture` 로 내림 | 자세 결정 시험: Muse 의 `read` 는 `none`, Vibe 의 `full` 은 `read` 로 한 번 알린다 |
| 5 | 운영자 상황 RFC §5 의 한계 문장을 지운다 | 문서 |

## 5. 받아들인 한계

- Claude Code 문서는 `Glob`·`Grep` 에 읽기 규칙을 「최선을 다해」 적용한다고 쓴다. 측정(B4·B5, C4·C5, G2·G3, G6·G7)은 거절과 링크 무시를 보였다. 버전이 바뀌면 층 1 의 측정을 다시 한다.
- Codex `full` 셸은 네 폴더 밖의 운영자 홈 파일을 읽는다. `full` 은 Yolo 승인 모드에서만 열린다.
- Codex code mode 의 `exec` 가 파일을 여는지는 재지 않았다. `full` 셸은 거절 폴더 안 파일에도, 읽기만 되는 파일에도 하드 링크를 만들지 못한다(codex-cli 0.180.0, macOS, 2026-12-26). Linux 에서는 재지 않았다.
- 계정 홈 밖 설정 층(시스템 `config.toml`)의 MCP 서버는 끄지 않는다.
- Keeper 는 자기 폴더를 읽는다. 클라이언트가 그 폴더에 남긴 자기 파일도 읽는다. Claude Code 는 그 대화에서 저장한 큰 도구 결과도 읽는다(H1).
- MASC 가 주는 도구(Execute, 파일 읽기 도구)는 내장 도구가 아니다. 그 경계는 Docker 샌드박스가 정한다.
- Windows 는 다루지 않는다.

## 6. 대안

- 거절 목록만 둔다: 새 비밀 파일을 목록에 빠뜨리면 다시 열린다. 사용자가 고르지 않았다(결정 1).
- PreToolUse 훅으로 경로를 본다: 두 회사 문서가 훅을 완전한 경계로 보지 말라고 한다. Codex 훅은 신뢰 등록도 필요하다.
- ACP `full` 셸 명령에서 경로를 찾아 막는다: 명령 문자열 분류다. 우회가 쉽다.
- 공식 클라이언트를 Docker 안에서 돌린다: 계정 로그인 홈을 컨테이너에 꽂아야 한다. 이 문서의 범위를 넘는다.
