---
rfc: "a-walk-runs-on-a-runtime-that-asks-first"
title: "Codex, Kimi, Vibe 도 walk 와 답장 검토를 맡는다"
status: Draft
created: 2026-12-18
updated: 2026-12-23
author: claude
related: ["a-patch-cable-runs-a-named-keeper-walk", "connector-requests-and-human-approval", "vibe-holds-the-native-posture-with-its-own-tool-allowlist"]
---

# RFC: Codex, Kimi, Vibe 도 walk 와 답장 검토를 맡는다

walk 는 MASC 가 준 도구만 쓰는 실행이다. 패치의 조회와 답장 검토, 갈라진 대화(fork)가 여기 든다.
Codex 후보는 이 실행을 모두 거절했다. 코드가 「Codex 는 내장 도구를 끌 수 없다」고 적어 두었기 때문이다.
그래서 lane 에 Codex 만 있는 Keeper 는 답장 검토를 한 번도 못 돌았다. Codex 가 쓴 손님 답을 Codex 가 검토하지 못해 답이 멈췄다.

Codex 는 스레드를 열 때 「부른 쪽이 준 도구만 준다」고 약속하는 값을 받는다. `isolatedDynamicTools` 다. codex-cli 0.179.0 에 처음 들어왔다.
이 RFC 는 walk 를 그 스레드에서 돌린다.

Kimi Code 와 Mistral Vibe 도 walk 를 거절했다. 까닭은 도구가 아니라 세션이다. 둘은 세션을 운영자의 폴더에 저장해서 walk 입력이 거기 남았다. 이제 그 실행만의 폴더를 준다.

- 사용자 결정
  - 12-18: 「근본적으로 보면 개선하고 정석으로 walk 가능할 것 같다.」
  - 12-23: 「안 되는 CLI 나 API 가 있다는 게 이해가 안 된다. 근본 개선을 부탁한다.」 「하드코딩, 휴리스틱, SSOT 위반이 없는지 적대적으로 본다.」
- 근거 기준: 2026-12-23 에 codex-cli 0.180.0 으로 쟀다. 다른 버전으로 잰 것은 그 자리에 적는다.

## 0. 요약

- 프로그램이 내장 도구 없는 실행(`Native_none`)을 요구하면 Codex 는 격리 스레드로 연다. 모델에게 보이는 도구는 MASC 가 준 것뿐이다.
- 끌 도구의 목록을 MASC 가 갖지 않는다. 새 Codex 가 도구를 더해도 고칠 목록이 없다.
- 격리했는지는 Codex 의 답으로 안다. 답에 그 값이 없으면 턴을 보내지 않고 다음 후보로 넘어간다. 버전 번호는 견주지 않는다.
- 스레드는 일회용이다. walk 입력이 디스크에 남지 않는다.
- 계정 홈에서 그대로 돈다. 로그인을 옮기지 않는다. 계정 홈의 지시문·MCP 서버·훅은 이 스레드에 오지 않는다.
- 모델을 가리지 않는다. `gpt-6.2-sol` 과 `gpt-5.5` 로 쟀다.

## 1. 용어

- 내장 도구: 런타임 클라이언트가 스스로 가진 도구. MASC 가 넘긴 도구가 아니다.
- 격리 스레드: `thread/start` 에 `isolatedDynamicTools: true` 를 실어 연 Codex 스레드.
- 계정 홈: 서버가 Codex 로그인에 쓰는 `CODEX_HOME`. 운영자가 직접 쓰는 홈일 수 있다.

## 2. 바꾸기 전 모양

- `Runtime_execution.supports_native_none` 은 실행 주체 종류로만 답했다. Codex app-server 만 `false` 였다.
- `Keeper_turn_driver` 는 walk 가 `Native_none` 을 요구하면 후보마다 이 값을 봤다. `false` 면 그 후보는 `Native_tools_cannot_be_disabled` 로 넘어갔다.
- walk 를 맡으려면 조건이 하나 더 있다. 클라이언트가 walk 입력을 서버의 홈에 남기지 않아야 한다. Kimi Code 와 Mistral Vibe 는 세션을 서버 홈에 저장해서 `Guest_sessions_in_server_home` 으로 거절됐다.
- lane 의 모든 후보가 거절로 넘어가면 walk 는 `Failed Runtime_refused` 로 끝난다(`Keeper_patch_walk_ending.lane_end`).

다른 실행 주체가 `Native_none` 을 지키는 방법은 셋이다.

| 실행 주체 | 방법 |
|---|---|
| Agent Core | 내장 도구가 없다 |
| Claude Code | `--tools` 인자로 내장 도구를 뺀다 |
| ACP | 클라이언트가 권한을 물으면 MASC 가 답한다 |

## 3. 실측

모델을 부르지 않았다. 로컬 HTTP 서버가 모델 자리에 서서 요청 본문을 적고, 각본대로 도구 호출을 돌려줬다. 로그인은 지어낸 것이다. `codex app-server --stdio` 를 MASC 와 같은 순서와 같은 옵션으로 몰았다.

### 3.1 모델에게 보이는 도구

ChatGPT 로그인에서 쟀다.

| 스레드 | `gpt-5.5` | `gpt-6.2-sol` |
|---|---|---|
| 보통 스레드, 끌 수 있는 기능을 이름으로 모두 끔 | MASC 도구, `apply_patch`, `tool_search`, `image_gen::imagegen` | `exec` 안에 MASC 도구와 `image_gen__imagegen` 등 |
| 격리 스레드 | MASC 도구 하나 | MASC 도구 하나 |

- 목록 대신 기능 스위치를 전부 끄는 것은 답이 아니다. `gpt-6.2-sol` 이 MASC 도구도 부를 수 없게 된다.
- 그림 도구는 ChatGPT 로그인에서만 온다. API 키 로그인에는 없다. 이름으로 끄는 목록은 로그인 종류만 바뀌어도 구멍이 난다.
- 격리 스레드에서 다른 이름을 부르면 「unsupported call」이 돌아온다. `apply_patch`, `view_image`, `exec_command`, `list_mcp_resources`, `read_mcp_resource`, 그림 도구를 불러 봤다.

### 3.2 계정 홈에서 따라오는 것

계정 홈에 `AGENTS.md`, MCP 서버 하나, 운영자가 신뢰한 훅을 뒀다.

| | 보통 스레드 | 격리 스레드 |
|---|---|---|
| `AGENTS.md` 의 글 | 첫 요청에 실린다 | 없다 |
| MCP 서버 | 뜬다 | 뜨지 않는다 |
| 훅 | 돈다(세션 시작, 입력, 도구 호출, 끝) | 돌지 않는다 |
| 턴 입력이 남은 파일 | 셋(남는 스레드) | 없다 |

- 입력은 글자 그대로 찾았다. Codex 가 바꿔 적은 사본이 있으면 이 방법으로는 못 찾는다(신뢰도 Medium).
- Codex 가 스스로 로그인 서비스에 묻는 요청(플러그인 목록, 계정 확인, 사용 통계)은 격리 스레드에서도 간다. 보통 턴과 같다. 모델이 부른 것이 아니다.

### 3.3 격리 스레드가 되는 조건

- 새로 여는 일회용 스레드(`ephemeral: true`)여야 한다. 이어 가는 스레드(`thread/resume`)에는 없다.
- `environments` 가 빈 목록이어야 한다.
- `baseInstructions` 와 `developerInstructions` 가 둘 다 있어야 한다. 빈 글도 받는다.
- 도구에 이름 공간(`namespace`)이 없어야 한다. 그래서 도구 설명을 나중에 싣는 방법(`deferLoading`)을 쓸 수 없다. 모든 도구가 첫 요청에 실린다.
- 대화 이력 넣기(`thread/inject_items`)와 그림 입력은 된다.
- 답에 같은 이름의 값이 `true` 로 온다. 이 값을 모르는 Codex 는 요청의 값을 조용히 무시하고 보통 스레드를 연다.

### 3.4 로그인 파일

런타임 검증은 계정 홈에서 연결 설정만 옮긴 전용 홈에서 돈다(`Runtime_verification_codex_home.prepare`). 그 홈은 로그인 파일을 복사하지 않고 링크로 같이 쓴다. 까닭은 아래와 같다. codex-cli 0.179.0 의 소스(`openai/codex` 태그 `rust-v0.179.0`)를 읽고 지어낸 로그인으로 쟀다(2026-12-19).

- Codex 는 ChatGPT 토큰을 스스로 갱신하고 그 홈의 `auth.json` 에 적는다. 복사본에서 갱신하면 새 토큰은 복사본에만 남고, 계정 홈에는 이미 쓴 refresh token 이 남는다.
- 쓸 때 Codex 는 링크를 따라가 대상 파일을 바꾼다. 링크는 그대로 남는다. 새 토큰은 계정 홈에 적혔다.
- 쓰기 전에 그 홈의 `auth.lock` 을 잡는다. 이 파일도 링크로 두면 한 로그인을 쓰는 홈이 모두 같은 잠금을 쓴다.
- 갱신 요청 자체는 잠금 밖이다. 같은 로그인의 Codex 둘이 같은 때에 갱신하면 한쪽은 「이미 쓴 토큰」 답을 받을 수 있다. 한 홈에서 둘을 띄워도 같다.

### 3.5 Kimi Code 와 Mistral Vibe 의 세션은 홈을 따라간다

kimi 2.10.1 과 vibe-acp 3.1.0 을 ACP 로 띄워 쟀다. 질문과 답에 표식을 넣고, 끝난 뒤 홈, 작업 폴더, 임시 폴더의 파일에서 그 표식을 찾았다.

| 조건 | 표식이 남은 곳 |
|---|---|
| Kimi, `KIMI_CODE_HOME` 을 새 폴더로 | 그 폴더의 `sessions` 뿐 |
| Vibe, `VIBE_HOME` 을 새 폴더로 | 그 폴더의 `logs/session` 뿐 |
| 위 둘을 끝에 SIGKILL 로 | 그 폴더 안에만 |
| Vibe, 세션 저장을 끄는 설정(`VIBE_SESSION_LOGGING__ENABLED=false`) | 보통 종료와 SIGTERM 뒤에는 없다. SIGKILL 뒤에는 임시 폴더에 남는다 |
| Vibe, 새 `VIBE_HOME` 에 운영자 설정이 `save_dir` 로 다른 폴더를 적음 | 운영자가 적은 폴더 |
| 바로 위에 `VIBE_SESSION_LOGGING__SAVE_DIR` 로 새 폴더를 줌 | 새 폴더 안에만 |
| Vibe, 운영자 설정이 `enabled = false`, 환경 변수로 `true` 와 새 폴더를 줌, SIGKILL | 새 폴더 안에만 |

- Vibe 설정이 `system_prompt_id` 로 운영자가 만든 프롬프트를 가리키면 `prompts` 폴더가 없는 홈에서는 세션이 열리지 않는다. 그 폴더를 링크하면 열린다.
- 띄운 프로세스를 SIGKILL 로 죽이면 다섯 클라이언트(agy, grok, kimi, muse, vibe-acp) 모두 1.2초 안에 스스로 끝났다. 쉬고 있을 때 쟀다. 그래서 다음 서버의 청소가 산 클라이언트의 홈을 지우지 않는다.
- 둘 다 설정 파일을 링크로 둬도 읽는다. Vibe 는 링크로 둔 `.env` 의 키로 모델을 불렀다.
- 운영자의 `AGENTS.md` 는 링크하지 않았고, Vibe 가 모델에 보낸 요청에도 없었다.
- Vibe 의 브라우저 로그인은 OS 키링에 있고 홈 경로를 쓰지 않는다. Kimi 의 로그인은 `credentials` 와 `oauth` 폴더에 있다. 폴더째 링크로 두므로 갱신한 토큰도 운영자의 폴더에 적힌다. 둘 다 코드로 확인했고 진짜 로그인으로는 재지 않았다.
- Kimi 는 훅을 `config.toml` 에서 읽는다. 그래서 운영자가 적은 훅은 이 홈에서도 보통 턴처럼 돈다.

### 3.6 못 잰 것

- 실제 로그인으로 가는 요청. 운영 로그인은 쓰지 않았다.
- 회사가 내려보내는 관리 설정의 훅.
- 카탈로그의 다른 모델. 도구 모양이 다른 둘만 쟀다.

## 4. 설계

프로그램이 `Native_none` 을 요구한 Codex 실행은 이렇게 돈다.

1. 스레드는 일회용(`Runtime_codex_app_server.Ephemeral`)이고 `thread/start` 에 `isolatedDynamicTools: true`, `environments: []` 를 싣는다.
2. 실행의 지시문은 `baseInstructions` 로 보낸다. Codex 기본 지시문 대신 들어간다. `developerInstructions` 는 빈 글이다.
3. 도구는 이름, 설명, 스키마만 싣는다.
4. 답에 `isolatedDynamicTools: true` 가 없으면 `Thread_not_isolated` 로 끝낸다. 턴은 보내지 않는다. Keeper 쪽에서는 `Installed_client_keeps_native_tools` 가 되어 lane 의 다음 후보가 돈다. 오류 글은 Codex 를 올리라고 적는다.
5. 세션 기록에는 「저장 안 함」(`Claim.Unsaved`)으로 적는다. 지울 스레드도 없다.

- 스레드 종류와 기록 방식은 요구한 자세 하나에서 나온다(`Keeper_codex_runtime`).
- 남는 스레드에서 `Native_none` 을 요구하면 클라이언트를 띄우기 전에 설정 오류로 끝난다.
- fork 와 패치 walk 가 늘 `Native_none` 을 요구하는 것은 드라이버가 강제한다. 그래서 walk 입력이 계정 홈에 남지 않는다.
- 과제 완료 리뷰어도 같은 자세를 요구한다. `Runtime_step_fitness.cannot_judge` 는 Codex 를 거르지 않고, MASC 의 도구를 못 받는 모델만 거른다. 처음 설치에서 Codex 를 고르면 `verifier_exact` 에도 Codex 가 적힌다.
- Keeper TOML 에 적은 `none` 은 다르다. 보통 턴은 저장된 대화를 이어 가야 하는데 격리 스레드는 이어 갈 수 없다. 그 턴은 지금처럼 `read` 로 돈다.
- 런타임 검증은 격리 스레드를 요구하지 않는다. 0.179.0 보다 오래된 Codex 도 보통 턴은 돌린다. 검증은 보통 턴을 대신해 묻는다.

Kimi Code 와 Mistral Vibe 는 띄울 때마다 그 호스트만의 홈을 받는다(`Runtime_acp_home`). 대화를 이어 갈 Keeper 턴만 `keeps_session` 으로 운영자의 홈을 달라고 한다. 말하지 않은 호출자는 아무것도 남기지 않는다. fork, 패치 walk, 과제 완료 검토, Fusion, 계정 점검이 그렇다.

- 홈에는 운영자의 설정과 로그인으로 가는 링크만 둔다. Kimi 는 `config.toml`, `credentials`, `oauth`, `device_id` 이고 Vibe 는 `config.toml`, `.env`, `prompts` 다.
- Vibe 에는 세션을 저장할 폴더도 환경 변수로 준다. 운영자 설정이 다른 폴더를 적어도 새 홈에 저장한다(§3.5).
- 호스트 프로세스가 끝나면 홈을 지운다. 서버가 강제로 죽어 남은 홈은 다음 서버가 시작할 때 지운다. 폴더 이름에 서버의 프로세스 번호가 있다(`Runtime_process_folder`).
- 보통 턴은 지금처럼 운영자의 홈을 쓴다. 저장된 대화를 이어 가야 한다.
- 이어 갈 대화가 없는 실행은 저장된 세션이 있어도 새로 시작하고, 끝나도 세션을 적지 않는다. Claude Code 와 Codex 도 같다.
- Muse Code 도 같다. Keeper 턴만 그 Keeper 의 고정 홈(`Keeper_native_cwd.muse_home`)을 쓰고, 나머지는 호스트와 함께 사라지는 홈을 받는다.
- Claude Code 는 `--no-session-persistence` 가 기본이다. 이어 갈 대화가 있는 호출자(Keeper 턴, 사람의 미리보기 대화)만 저장한다고 적는다.
- 재시작 뒤 이어 가려고 자기 폴더(`verifier-executions/<digest>`)를 남기는 과제 완료 검토도, 실행이 끝나면 호스트를 닫고 클라이언트의 폴더를 지운다. 이어 갈 세션이 없다.
- 사용량 화면이 계정을 가르는 값도 같은 모듈에서 폴더를 읽는다(`Runtime_quota_window`).

## 5. 다른 방법

| 방법 | 좋은 점 | 나쁜 점 |
|---|---|---|
| 계속 거절 | 일이 없다 | Codex 후보만 있는 Keeper 는 walk 가 영영 없다 |
| 끌 기능을 이름으로 적은 전용 홈 | 오래된 Codex 에서도 돈다 | 목록이 낡는다. ChatGPT 로그인에서 그림 도구가 남았다(§3.1) |
| 도구 호출마다 훅에게 묻기 | 새 도구도 훅이 거절한다 | 훅 명령, 신뢰 기록, 도는 실행 파일을 재는 하네스가 필요하다. `exec` 같은 도구는 묻지 않고 돈다 |
| OpenAI API 를 쓰는 Agent Core 후보 추가 | 내장 도구가 없다 | 구독이 아니라 API 크레딧을 쓴다 |
| 격리 스레드(이 RFC) | Codex 가 스스로 지키고 답으로 확인해 준다. 목록이 없다 | 0.179.0 보다 오래된 Codex 는 walk 를 못 맡는다. 도구 설명이 모두 첫 요청에 실린다 |

남는 위험:

- 격리는 Codex 가 한다. 답이 `true` 인데 도구를 주는 버전이 나오면 MASC 는 실행 중에 알지 못한다. CI 가 고정한 버전으로 첫 요청의 도구를 센다(`test/codex_read_boundary`).

## 6. 하지 않는 것

- walk 에 Codex 내장 도구를 허락하는 선언을 만들지 않는다.
- 보통 턴의 도구 자세, 홈, 스레드 종류를 바꾸지 않는다.
- Codex 버전 번호로 가르지 않는다.
- 운영에서 가짜 요청을 돌려 재지 않는다.

## 7. 순서

| 변경 | 내용 | 확인 |
|---|---|---|
| 1 | Codex 가 패치 walk, 답장 검토, fork 를 맡는다(§4) | 고정한 진짜 codex-cli 가 MASC 도구만 내놓는다(`test_codex_read_boundary`). Codex 가 답을 통과시키고, 격리하지 않는 Codex 는 턴 없이 넘어간다(`test_keeper_patch_walk_lane`) |
| 2 | 과제 완료 리뷰어도 Codex 에 맡긴다 | 완료 검토 lane 의 Codex 칸이 버려지지 않는다 |
| 3 | Kimi Code 와 Mistral Vibe 가 패치 walk, 답장 검토, fork 를 맡는다(§3.5) | 홈에 로그인 링크만 있고 호스트와 함께 사라진다(`test_runtime_acp_client`) |

## 8. 열린 질문

- Keeper TOML 에 `none` 을 적은 Keeper 의 보통 Codex 턴. 지금은 `read` 로 돈다. 지키려면 턴마다 대화 전체를 새 스레드에 넣어야 한다.
