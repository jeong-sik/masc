---
rfc: "a-keeper-built-in-tool-reads-only-its-own-folder"
title: "Keeper 의 내장 도구는 자기 작업 폴더만 읽는다"
status: Draft
created: 2026-12-19
updated: 2026-12-19
author: claude
related: ["a-keeper-reads-the-operator-situation-from-dashboard-devices", "vibe-holds-the-native-posture-with-its-own-tool-allowlist", "a-walk-runs-on-a-runtime-that-asks-first"]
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
3. 운영자 비공개 파일은 Docker 샌드박스가 꽂지 않는 폴더에 둔다. 운영자 상황 1a(#60768)가 장소 파일을 `.masc/operator` 로 옮겼다.
4. 고침을 먼저 한다. 이 문서는 경계를 일반적으로 적는다.

## 0. 요약

- Keeper 폴더는 `Keeper_native_cwd` 가 주는 폴더다. 호스트 트리를 꽂는 Keeper 는 그 트리다. 운영자가 선언한 폴더(Vibe 의 skills 폴더)도 여기에 든다.
- 읽기(`read`) 자세에서 내장 도구는 Keeper 폴더와, 런타임이 돌기 위해 읽어야 하는 폴더만 읽는다.
- 전부(`full`) 자세에서 셸은 시스템을 읽는다. `<base-path>/.masc` 와 MASC 설정 폴더는 거절한다. Keeper 폴더가 그 아래 있으면 Keeper 폴더만 다시 연다.
- 런타임 종류마다 읽기 경계를 타입으로 선언한다. 경계가 없다고 선언한 런타임은 `read` 를 받지 못하고 `none` 으로 내려간다.
- 막는 장치는 런타임마다 다르다.
  - Claude Code: 작업 폴더와 클라이언트 권한 규칙.
  - Codex: OS 샌드박스 권한 프로필.
  - Grok·Vibe: MASC 의 권한 답.
- 훅(PreToolUse)은 쓰지 않는다. 두 회사 문서가 모두 훅을 완전한 경계로 보지 말라고 한다.

## 1. 지금 모양

측정 조건: 2026-12-19, macOS.
모델 자리에는 loopback 대역 서버를 두었다.
대역은 정해 둔 도구 호출 하나를 내고, 돌아온 결과를 적는다. 모델 회사로 나간 요청은 없다.
클라이언트 설정 폴더는 매번 빈 임시 폴더를 썼다.
측정 스크립트와 원본 결과는 층 PR 본문에 싣는다.

### 1.1 Claude Code (2.1.353)

masc 가 넘기는 인자는 이렇다.

- `read`: `--tools Read,Glob,Grep,ToolSearch` 와 `--allowedTools Read,Glob,Grep`(맨 이름), `--permission-mode dontAsk`, `--setting-sources=`(`lib/runtime/runtime_native_tools.ml`, `lib/runtime/runtime_claude_code.ml`)
- `full`: `--tools default`, 내장 도구 허용 규칙 없음, `dontAsk`
- 작업 폴더는 base path 다(`lib/keeper/keeper_claude_code_runtime.ml` 의 `cwd = base_path`). Codex 와 ACP 는 `Keeper_native_cwd` 로 자기 폴더에서 돈다(#39314, #39444). Claude Code 만 이 규칙 밖에 있다.

| | 조건 | 결과 |
|---|---|---|
| A | 지금 `read` 인자, 작업 폴더 밖 파일 `Read` | 읽힘 |
| B1 | 맨 이름 허용을 뺌, 밖 파일 `Read` | 거절(`dontAsk`) |
| B2 | 같은 조건, 안 파일 `Read` | 읽힘 |
| B3 | 같은 조건, 안에서 밖을 가리키는 심볼릭 링크 `Read` | 거절 |
| B4·B5 | 같은 조건, 밖 폴더를 `Glob`·`Grep` | 거절 |
| C1 | `--settings '{"permissions":{"blockReadsOutsideWorkingDirectories":true}}'` + 맨 이름 허용, 밖 파일 `Read` | 거절. `--setting-sources=` 가 비어도 적용된다 |
| C3 | 같은 조건, 심볼릭 링크 | 거절. 링크가 가리키는 곳을 풀어서 본다 |
| C4·C5 | 같은 조건, 밖 폴더 `Grep`·`Glob` | 거절 |
| E1 | 같은 조건, 작업 폴더 전체 `Grep`(안에 밖을 가리키는 링크) | 링크를 따라가지 않음 |
| D1 | 허용 없음 + `--add-dir <밖 폴더>`, 그 폴더 파일 `Read` | 읽힘 |
| F1 | 지금 `full` 인자, `Bash` | 거절(`dontAsk`). 셸이 돌지 않는다 |
| F2 | 지금 `full` 인자, 밖 파일 `Read` | 거절. 안은 읽힌다 |

그래서 `read` 는 디스크 전체를 읽는다. `full` 은 작업 폴더인 base path 전체를 읽는다.

### 1.2 Codex (codex-cli 0.179.0)

- `read` 는 권한 프로필 `:read-only`, `full` 은 `:workspace` 다(`lib/runtime/runtime_codex_app_server.ml`). `read` 는 셸 도구를 끈다.
- 0.179.0 에는 파일을 읽는 내장 도구가 따로 없다. 셸을 끈 `read` 에서 파일을 여는 내장 도구는 `view_image` 다.
- 작업 폴더는 이미 Keeper 폴더다.

| | 조건 | 결과 |
|---|---|---|
| X0 | `:read-only`, 밖 PNG 를 `view_image` | 읽힘. 이미지가 모델로 간다 |
| X0b | `:read-only`, 밖 텍스트 파일을 `view_image` | 「이미지가 아니다」로 끝난다 |
| X3 | 허용 목록 프로필, 실행 파일을 심볼릭 링크 경로로 띄움 | 세션이 시작되지 않는다. 샌드박스 도우미가 링크 경로를 실행하지 못한다 |
| X5 | 허용 목록 프로필을 `-c` 로만 줌, 실제 경로로 띄움, 밖 PNG | 거절(`Operation not permitted`, OS 샌드박스) |
| X5b | 같은 조건, 안 PNG | 읽힘 |
| S0 | `:workspace`, 셸로 밖 파일 `cat` | 읽힘 |
| S1 | `:workspace` 를 이어받고 밖 폴더를 `deny`, 셸 `cat` | 거절 |
| S2 | 부모 폴더 `deny` + `":workspace_roots" = "write"` | 작업 폴더는 읽고 쓴다. 부모의 다른 폴더는 거절 |

X5 의 허용 목록 프로필:

```toml
[permissions.masc-keeper-read.filesystem]
":minimal" = "read"
":workspace_roots" = "read"
"<codex 설치 폴더의 실제 경로>" = "read"
```

Linux(bubblewrap)는 재지 않았다. 문서는 같은 프로필을 bubblewrap 이 강제한다고 한다.

### 1.3 ACP 호스트

조사는 코드와 앞선 RFC 의 측정에 기댄다. 이 문서에서 새로 잰 것은 없다.

- MASC 의 권한 답은 `read` 에서 종류가 read·search·think 인 호출을 허락한다. 호출이 가리키는 경로(`locations`)는 보지 않는다(`lib/runtime/runtime_acp_client.ml`).
- Grok: 모든 호출이 MASC 에 묻는다(`permissions.ask=["*"]`). 그래서 MASC 의 답이 곧 경계다.
- Vibe: 작업 폴더와 세션 폴더 안의 읽기는 묻지 않는다. 밖의 읽기는 한 번 묻는다(Vibe RFC 측정).
- Muse: `read_file` 은 어느 모드에서도 묻지 않는다. 작업 폴더에 묶이지 않는다. 실제 세션이 `/etc/hosts` 를 읽었다.
- Antigravity, Kimi: `read` 에서 읽기가 묻는지 재지 않았다.

### 1.4 Docker 샌드박스

Execute 같은 MASC 도구는 Keeper 의 Docker 샌드박스에서 돈다.
샌드박스는 설정 폴더(`.masc/config`)를 읽기 전용으로 통째로 꽂는다.
꽂는 목록은 정해져 있다(`lib/keeper/keeper_sandbox_runtime_setup.ml`). `.masc/operator` 는 그 목록에 없다.
공식 클라이언트의 내장 도구는 이 샌드박스 밖, 호스트에서 돈다.

## 2. 규칙

### 2.1 읽기 경계는 런타임이 타입으로 선언한다

```ocaml
type read_boundary =
  | Client_rules  (* 작업 폴더 + 클라이언트 권한 규칙: Claude Code *)
  | Os_profile    (* OS 샌드박스 권한 프로필: Codex *)
  | Masc_answer   (* 밖의 읽기가 MASC 에 묻는다: Grok, Vibe *)
  | Unbounded     (* 막을 장치가 없거나 재지 않았다: Muse, Antigravity, Kimi *)
```

- 런타임 종류(`Runtime_execution.t`)와 ACP 드라이버마다 exhaustive `match` 로 값을 준다. 새 런타임은 컴파일러가 선언을 요구한다.
- `Unbounded` 런타임에 `read` 나 `full` 이 오면 `none` 으로 내린다. 지금 있는 `degrade_on_admission` 보고 경로로 알린다.
- Agent Core 는 내장 도구가 없어 이 타입 밖이다.

### 2.2 Keeper 폴더

- `Keeper_native_cwd.resolve` 가 주는 폴더 하나가 기준이다. Claude Code 도 이 함수를 쓴다.
- 운영자가 선언한 폴더만 더한다. 지금은 Vibe 의 skills 폴더다.
- 런타임이 돌기 위해 읽어야 하는 폴더는 런타임 층이 정한다. Codex 는 설치 폴더와 `:minimal` 이다.

### 2.3 자세마다

| 자세 | 내장 도구가 읽는 곳 |
|---|---|
| `none` | 없음 |
| `read` | Keeper 폴더(+ 런타임이 돌기 위한 폴더) |
| `full` | 시스템 전체. `<base-path>/.masc` 와 MASC 설정 폴더는 거절, 그 아래 Keeper 폴더와 Keeper HOME 은 다시 연다 |

`full` 의 거절 목록은 두 폴더뿐이다. 새 비밀 파일이 이 두 폴더 밖에 생기면 다시 열린다. 그래서 서버가 쓰는 비밀 파일은 이 두 폴더 안에 둔다.

## 3. 런타임별 장치

### 3.1 Claude Code (`Client_rules`)

- 작업 폴더를 `Keeper_native_cwd.resolve` 로 바꾼다. 폴더 이름은 `claude-workspaces` 다.
- `read` 에서 `--allowedTools` 의 맨 이름 `Read,Glob,Grep` 을 뺀다(B1~B5).
- 모든 자세에 `--settings '{"permissions":{"blockReadsOutsideWorkingDirectories":true}}'` 를 넘긴다(C1~C5). 허용 규칙이 다시 들어와도 이 설정이 막는다.
- 선언한 폴더는 `--add-dir` 로 연다(D1).
- `full` 의 셸은 지금 돌지 않는다(F1). 셸을 허용하는 변경은 셸 샌드박스 설정(`sandbox.filesystem`)을 같이 가져와야 한다. 이 문서는 그것을 재지 않았다.
- Claude Code 는 대화를 작업 폴더별로 저장한다. 그래서 작업 폴더가 바뀌면 옛 대화를 이어 하지 못한다.
  - 작업 폴더를 이어 하기 digest(`Keeper_official_client_session_store.tool_surface_sha256`)에 넣는다.
  - 폴더가 바뀌면 새 대화로 시작한다. 계정 홈이 바뀔 때와 같은 길이다.
  - 바꾼 뒤 첫 턴은 Claude Code Keeper 마다 새 대화다. changelog 의 Upgrade notes 에 적는다.

### 3.2 Codex (`Os_profile`)

- `read` 프로필 `masc-keeper-read` 를 실행 인자 `-c` 로 정의한다(X5). 계정 홈의 공유 `config.toml` 은 고치지 않는다.
  - `":minimal" = "read"`, `":workspace_roots" = "read"`, Codex 설치 폴더의 실제 경로 `= "read"`.
- `full` 프로필 `masc-keeper-full`:
  - `extends = ":workspace"`
  - `"<base-path>/.masc" = "deny"`, `"<MASC 설정 폴더>" = "deny"`
  - `":workspace_roots" = "write"`(S2). 더 구체적인 항목이 이긴다.
  - Keeper 의 HOME(`codex-homes` 아래, MASC 설정 폴더 안)도 `"write"` 로 다시 연다. 셸이 돌리는 도구가 HOME 에 캐시와 설정을 둔다.
- `thread/start` 의 `permissions` 로 이 이름을 고른다. 지금 `:read-only`·`:workspace` 를 넘기는 자리다.
- 실행 파일은 실제 경로로 풀어서 띄운다(X3). 풀 수 없으면 Keeper 턴을 시작하지 않고 이유를 돌려준다.
- 설치 방법마다 실행 파일과 설치 폴더 모양이 다르다. 측정은 독립 실행 파일 설치 하나다. 층 3 이 CI 의 설치 방법으로 다시 잰다.
- `none` 은 지금처럼 훅이 없으면 거절이다.

### 3.3 ACP

- Grok·Vibe(`Masc_answer`): MASC 의 권한 답이 `read` 에서 read·search 호출을 허락하는 조건을 바꾼다.
  - 호출의 `locations` 가 하나 이상 있다.
  - 모든 경로가 심볼릭 링크를 푼 뒤 Keeper 폴더 안에 있다.
  - 하나라도 아니면 거절한다. `locations` 가 비어 있으면 판단할 수 없어 거절한다.
  - `rawInput` 의 문자열은 읽지 않는다. 호스트마다 모양이 다른 문자열이다.
- Grok 의 읽기 호출이 `locations` 를 싣는지는 이 층에서 먼저 잰다. 싣지 않으면 Grok 은 `Unbounded` 다.
- Muse·Antigravity·Kimi(`Unbounded`): `read`·`full` 을 받지 못한다. Antigravity·Kimi 는 측정이 경계를 보이면 그 층에서 값을 바꾼다.

### 3.4 Docker 샌드박스

바꾸지 않는다. 운영자 비공개 파일은 `.masc/operator` 에 둔다(사용자 결정 3).

## 4. 층 (native stack)

| 층 | 바꾸는 것 | 끝났다고 보는 증거 |
|---|---|---|
| 1 | `read_boundary` 타입과 런타임별 값. `Unbounded` 는 `none` 으로 내림. Muse·Antigravity·Kimi 의 `read` 가 여기서 닫힌다 | 자세 결정 시험: `Unbounded` 런타임의 `read` 가 `none` 으로 보고된다 |
| 2 | Claude Code: 작업 폴더, 허용 목록, `--settings`, `--add-dir`, 이어 하기 digest | argv 시험. PR 본문에 1.1 측정을 이 층의 인자로 다시 잰 결과 |
| 3 | Codex: 두 프로필을 `-c` 로, 실제 경로 실행 | `test.yml` 에서 고정 버전 codex-cli 로 대역 모델 시험(`test/codex_asks_first` 의 대역 제공자를 쓴다): 밖 `view_image` 거절, 안 읽힘, `full` 셸의 `.masc` 거절. Linux bubblewrap 측정이 여기서 나온다 |
| 4 | ACP 권한 답의 `locations` 판정. Grok 측정 | 권한 답 시험: 밖·링크·빈 `locations` 거절 |
| 5 | 운영자 상황 RFC §5 의 한계 문장을 지운다 | 문서 |

## 5. 받아들인 한계

- Claude Code 문서는 `Glob`·`Grep` 에 읽기 규칙을 「최선을 다해」 적용한다고 쓴다. 측정(B4·B5, C4·C5, E1)은 거절과 링크 무시를 보였다. 버전이 바뀌면 층 2 의 시험이 다시 잰다.
- `full` 의 거절 목록은 두 폴더다. 운영자 홈의 다른 파일은 `full` 셸이 읽는다. `full` 은 Yolo 승인 모드에서만 열린다.
- Keeper 는 자기 폴더를 읽는다. 그 폴더에 남은 자기 세션 파일도 읽는다.
- MASC 가 주는 도구(Execute, 파일 읽기 도구)는 내장 도구가 아니다. 그 경계는 Docker 샌드박스가 정한다.
- Windows 는 다루지 않는다.

## 6. 대안

- 거절 목록만 둔다: 새 비밀 파일을 목록에 빠뜨리면 다시 열린다. 사용자가 고르지 않았다(결정 1).
- PreToolUse 훅으로 경로를 본다: 두 회사 문서가 훅을 완전한 경계로 보지 말라고 한다. Codex 훅은 신뢰 등록도 필요하다.
- 공식 클라이언트를 Docker 안에서 돌린다: 계정 로그인 홈을 컨테이너에 꽂아야 한다. 이 문서의 범위를 넘는다.
