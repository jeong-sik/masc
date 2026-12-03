---
rfc: "keeper-lsp-runs-inside-the-sandbox"
title: "Keeper 의 언어 서버는 그 Keeper 의 sandbox 안에서 돈다"
status: Draft
created: 2026-11-30
updated: 2026-12-01
author: claude
related: ["effect-mode-stays-inside-the-keeper-root"]
---

# RFC keeper-lsp-runs-inside-the-sandbox: Keeper 의 언어 서버는 그 Keeper 의 sandbox 안에서 돈다

- 상태: **Draft**. 운영자가 2026-11-30 에 「LSP 를 추가할 계획」이라고 했다. IDE 언어 서버 proxy(`/api/v1/ide/lsp`)는 남기기로 정했다.
- 운영자는 같은 날 §9 의 질문 여섯 가운데 다섯에 답했다. 2026-12-01 에는 그 뒤 남은 질문 셋에 답했고, 같은 날 두 번째 답으로 리뷰가 찾은 다섯 언어의 root 를 정했다. 답은 모두 §9 「정한 것」에 있고, 본문의 결정(D6·D7·D8)과 층(§8)에도 넣었다.
- 리뷰가 새로 찾은 질문 하나(`base` guest 의 Effect 상자)가 §9 「남은 질문」에 있다.
- 계기: #49219. `keeper_code_query` 가 microVM·remote_ssh Keeper 의 트리 대신 호스트 트리를 읽는다.
- 코드 좌표는 `origin/main` `6b1b5006832cb` 에서 읽었다.
- 운영 숫자는 운영 workspace 의 tool call 장부와 서버 로그를 2026-11-30 에 읽어 셌다. 건수만 쓴다. Keeper·endpoint 이름은 가린다.
- 이 RFC 는 코드를 바꾸지 않는다. 구현은 승인 뒤 §8 의 층으로 올린다.

## 0. 요약

- 지금 쓰이는 LSP 경로는 없다. 보관된 서버 로그에 언어 서버를 띄운 줄이 0건이다.
  - pool 의 「LSP pool started」(`lib/lsp_client/lsp_workspace_pool.ml:262`)가 0건이다.
  - proxy 의 「LSP server ready」·「LSP WebSocket connected」(`lib/server/server_ide_lsp_proxy.ml:862,1242`)도 0건이다.
- Keeper 도구 `keeper_code_query` 는 호스트 폴더에서 파일을 찾는다. 지금 Keeper 의 트리는 모두 microVM guest 나 SSH endpoint 에 있다.
  - 그래서 11월 호출 8건은 언어 서버에 닿지 못했다. 7건은 호스트 경계에서 거절됐고, 1건은 `line` 인자가 빠졌다.
- 이 RFC 는 여덟 가지를 정한다.
  1. 언어 서버는 그 Keeper 의 sandbox 안에서 돈다. 길은 media reader 가 이미 쓰는 interactive stdio 세션이다(D1).
  2. 질문 하나에 세션 하나다. 세션 budget 이 질문의 기한이고, 기한이 지나면 typed 실패로 끝난다(D2).
  3. 경로·파일·프로젝트 root 는 Read 와 같은 길로 sandbox 쪽에서 푼다. 읽기는 세션을 열기 전에 끝낸다(D3).
  4. Keeper 도구, `lsp/question`, IDE proxy 가 같은 규칙을 쓴다. 기다림은 endpoint 의 semaphore 다(D4).
  5. proxy 와 `lsp/question` 은 운영자 권한(`CanAdmin`)으로만 연다. 쿼리 문자열의 토큰은 받지 않는다(D5).
  6. 호스트에서 언어 서버를 띄우는 길을 없앤다(D6). 운영자가 정했다.
  7. Keeper 의 질문은 media reader 처럼 질문마다 Gate 를 거친다(D7). 운영자가 정했다.
  8. 설계는 언어를 가리지 않는다. 언어를 더할 때 운영자가 손대는 것은 `[lsp.servers]` 설정과 이미지에 깔 바이너리 둘이다. Keeper 가 실제로 다루는 언어의 서버 여덟을 언어 이미지(`ocaml`)에 넣고, remote_ssh endpoint 에는 운영자가 직접 깐다. 서버가 없으면 질문은 이유가 보이는 `Server_unavailable` 로 끝난다(D8). 운영자가 정했다. `base` 이미지에서 그 답이 나오려면 §9 「남은 질문」 1 의 답이 먼저다.
- 끝 조건은 §2 에 있다. microVM Keeper 와 remote_ssh Keeper 가 각각 자기 트리 안의 정의 위치를 `keeper_code_query` 로 받으면 끝이다.

## 1. 지금

### 1.0 열린 이슈 #49219

이 RFC 가 고치려는 문제는 #49219(2026-11-06 열림)와 같다. 이슈가 적은 것은 이렇다.

- 증상: 10-07~11-06 의 tool call 809,325건 가운데 `keeper_code_query` 는 0건이었다. `keeper_tool_search` 로 이름을 불러온 것은 4번이고, 그 뒤 실제 호출은 없었다.
- 원인: `keeper_tool_code_query.ml:118` 이 호스트 트리를 경계로 잡는다. microVM·remote_ssh 는 작업 트리가 그 Keeper 의 장비에 있다(`Endpoint_owned`).
- 규모: 11-06 에 살아 있던 Keeper 36명 가운데 35명이 이 두 프로필이었다. 그 호스트에는 `ocamllsp` 도 없었다.
- 정할 것: 질의를 그 Keeper 의 endpoint 에서 돌릴지, 기능을 접을지. 그래서 #48724 숙청에서 지우지 않았다.
- 11-30 재검토 댓글: 원인은 그대로다. 117~118행이 호스트 경계를 잡고, `resolve_keeper_read_path` 와 `Lsp_questions.ask` 도 같은 경계를 쓴다. RFC 가 길을 고르지 않아 열린 문제로 남겼다.

이 RFC 는 「endpoint 에서 돌린다」를 고른다(D1). 기능을 접는 길은 §4 (c4) 에 적었다. 이슈는 이 RFC 로 닫지 않는다. §2 의 끝 조건이 보일 때 닫는다.

이슈 뒤의 호출 8건(11-07·09·11)은 아래 1.1 에 있다.

### 1.1 쓰이는 길이 없다

| 길 | 클라이언트 | 운영 기록 | 근거 |
|---|---|---|---|
| Keeper 도구 `keeper_code_query` | Keeper. `defer_loading = true` 라 이름을 불러야 보인다 | 11월 8건(11-07·09·11). 7건은 `path_outside_sandbox`, 1건은 `line` 인자 누락. 11-16~11-30 은 0건 | `config/tools/keeper_code_query.toml:12` |
| `GET /api/v1/lsp/question` | 없다. 옛 TUI 가 썼고 #54402(11-22 병합)가 그 TUI 를 지웠다 | 요청별 접근 로그가 없어 호출 수는 세지 못했다. 인증 거절은 0건 | `lib/server/server_routes_http_routes_workspace.ml:2226` |
| `/api/v1/ide/lsp` WebSocket proxy | 없다. 웹 IDE 를 #54560(11-24 병합)이 지웠다. `dashboard/src`·`lib/masc_tui` 에 이 경로를 부르는 곳이 없다 | 「LSP WebSocket connected」 0건 | `lib/server/server_ide_lsp_proxy.ml:1170` |
| 언어 서버 시작 | — | 「LSP pool started」·「LSP server ready」 0건 | `lsp_workspace_pool.ml:262`, `server_ide_lsp_proxy.ml:862` |

- 세 로그 줄은 모두 info 단계다(`Log.Server.info`). 보관된 로그에는 `INFO` 줄이 3,012,088줄 있다. info 줄이 빠져서 0건인 것은 아니다.
  - 로그는 서버 시작 로그(11-04~), system log(11-23~), TUI 로그(10-25~)다.
- proxy 의 0건은 클라이언트가 지워졌기 때문이다. 수요가 없다는 근거로 쓰지 않는다. 운영자는 proxy 를 남기기로 했다.
- 그래도 매 Keeper 턴은 빈 pool 을 묶는다(`lib/keeper/keeper_agent_run.ml:755` `Lsp_turn_pool.with_turn_pool`).
- 서버 요청을 읽는 router 는 오늘 고쳤다(#55817, 11-30 병합). 언어 서버가 보낸 JSON-RPC 를 `Response | Server_request | Notification` 닫힌 합타입으로 읽고, 서버 요청에는 LSP 3.17 대로 답한다(`lib/lsp_client/lsp_jsonrpc.mli:49-71`). 이것을 §8 의 0층(끝남)으로 둔다.

### 1.2 Keeper 도구는 호스트를 읽는다

- 경계는 호스트의 playground 다(`lib/keeper/keeper_tool_code_query.ml:118` `Keeper_sandbox.host_root_abs_of_meta`).
- 경로는 호스트 경로로 옮긴 뒤 푼다(`:133` `resolve_keeper_read_path` → `lib/keeper/keeper_tool_shared_runtime.ml:78-92` `host_path_of_container_path`).
  - microVM 은 guest 의 절대 경로를 호스트 playground 아래 경로로 바꾼다. 그 폴더는 비어 있다.
  - remote_ssh 는 받은 글자를 그대로 호스트 경로로 쓴다(`:84`).
  - Read 는 다르다. endpoint 쪽 이름을 Keeper 트리 이름으로 옮긴 뒤 endpoint 에서 읽는다(`lib/keeper/keeper_tool_filesystem_runtime_read.ml:165` `Keeper_workspace_namespace.project_input`).
  - 거절 7건 가운데 하나는 endpoint 쪽 절대 경로였다.
- 파일 내용, 열 위치, 프로젝트 root, 참조 색인도 모두 호스트 파일 시스템에서 읽는다.

  | 읽는 것 | 근거 |
  |---|---|
  | `didOpen` 에 실을 파일 내용 | `lib/lsp_client/lsp_questions.ml:190` |
  | 이름이 있는 줄 | `lib/lsp_client/lsp_position.ml:7` |
  | 프로젝트 root 의 마커 파일 | `lib/lsp_client/lsp_project_root.ml:42` |
  | OCaml 참조 색인(`.ocaml-index`) | `lib/lsp_client/lsp_reference_index.ml:20` |
  | 답의 경로가 workspace 안인지 | `keeper_tool_code_query.ml:78-84` (양쪽을 `Fs_compat.realpath_lenient` 로 푼다. `/var` 와 `/private/var` 때문이다) |

- 언어 서버는 호스트 프로세스다. pool 은 `Posix_spawn_process_mgr.mgr` 로 띄운다(`lib/lsp_client/lsp_turn_pool.ml:14`).
- microVM 과 remote_ssh 의 트리는 endpoint 에 있다(`Endpoint_owned`, `lib/keeper_types_profile_sandbox/keeper_types_profile_sandbox.ml:200-206`). microVM guest 에는 호스트 playground 를 붙이지 않는다(`lib/keeper/keeper_sandbox_microvm_guest_argv.ml:7-10`).
- 11-23~11-30 의 Keeper tool 행은 모두 microvm(58,335건) 또는 remote_ssh(99,093건)다. Docker 행은 0건이다. 호스트 playground 폴더는 비어 있다.
- 도구 설명은 이 도구의 도달 범위를 `Sandbox` 로 적는다(`lib/keeper/keeper_tool_descriptor.ml:384-385`, 「A language server bounded to the sandbox root」). 실제 언어 서버는 sandbox 밖에서 돈다.
- 그래서 지금 구조에서 microVM·remote_ssh Keeper 의 LSP 는 실패한다. 언어 서버가 떠도 Keeper 가 고친 파일이 아니라 비어 있는 호스트 폴더를 본다.

### 1.3 호스트의 언어 서버가 받는 것

- 명령: `[lsp.servers]` 에 운영자가 적은 명령, 없으면 기본 표다(`lib/lsp_client/lsp_process_manager.ml:115-139`, 언어 24가지). 기본 명령은 stdio 로 말한다. 예: `ocamllsp`, `pyright-langserver --stdio`, `typescript-language-server --stdio`.
- 환경: 서버 프로세스의 환경을 통째로 물려받는다. OCaml 만 `DUNE_BUILD_DIR`·`DUNE_WORKSPACE` 를 뺀다(`lsp_process_manager.ml:617-632`). sandbox 로 가는 carrier 프로세스는 정해진 이름만 물려받는다(`Env_keeper_scrub.filter_environment`, `lib/keeper/keeper_sandbox_remote.ml:1263`).
- 언어 서버는 프로젝트 안의 코드를 돌릴 수 있다. rust-analyzer 는 기본값으로 build script(`build.rs`)와 procedural macro 를 돌린다(설정 문서의 `cargo.buildScripts.enable`·`procMacro.enable` 기본값 `true`, 2026-11-30 확인). 다른 서버가 무엇을 돌리는지는 재지 않았다.

### 1.4 IDE proxy

| 무엇 | 지금 | 근거 |
|---|---|---|
| 권한 | `CanBroadcast`. Worker 역할이 이 권한을 가진다 | `server_ide_lsp_proxy.ml:1186-1187`, `lib/types/types_auth.ml:532-533` |
| 토큰 | 브라우저 WebSocket 이 헤더를 못 붙여서 `?token=` 을 받는다. 그 브라우저 클라이언트는 #54560 이 지웠다 | `lib/server/server_auth.ml:139-170` |
| 프로세스 | 서버 호스트에서 띄운다 | `server_ide_lsp_proxy.ml:1205-1214`, `:792-797` |
| 트리 | `repo_id`(호스트 checkout), `keeper`(호스트 playground), project 중 하나 | `server_ide_lsp_proxy.ml:222-254` |
| 서버 수 | 연결마다 언어 하나에 서버 하나다. 연결 수는 HTTP 서버 전체 상한(기본 512)밖에 없다 | `server_ide_lsp_proxy.ml:197`, `lib/config/masc_network_defaults.ml:73` |
| 요청 기한 | `initialize` 만 10초다. 나머지는 「language server/client contract」에 맡긴다 | `server_ide_lsp_proxy.ml:38-40` |
| 중계 일꾼 | 연결마다 4개다. 중계한 요청의 답을 기다리는 동안 일꾼 하나가 묶인다 | `server_ide_lsp_proxy.ml:36`, `:879` (`Eio.Promise.await`) |
| 취소 | 클라이언트의 `$/cancelRequest` 는 id 없는 알림이라 버린다. 언어 서버로 가는 id 는 router 가 새로 붙인다 | `server_ide_lsp_proxy.ml:1105-1107`, `lib/lsp_client/lsp_message_router.ml:73` |
| 쓰기 | 쓰기 쪽 method 는 중계하지 않는다. 「관측 면은 언어 서버로 workspace 를 바꾸지 않는다」 | `server_ide_lsp_proxy.ml:1074-1077` |

- 답하지 않는 서버에 요청 4개를 보내면 그 연결의 일꾼이 모두 묶인다. 상태 메시지도 멈춘다. 클라이언트는 취소로 풀 수 없다.

### 1.5 sandbox 안의 stdio 세션은 이미 있다

- `Keeper_sandbox_remote.Stdio_request` 와 `Keeper_sandbox_remote_stdio.with_stdio` 가 sandbox 안 프로세스 하나와 양방향 stdio 를 잇는다(`lib/keeper/keeper_sandbox_remote_stdio.mli:1-56`).
  - OpenSSH 와 microVM carrier 를 받는다. Docker 는 거절한다(`keeper_sandbox_remote.ml:1258` `Docker_unavailable`).
  - shim 규약은 V3 `Interactive` stdin 이다(`lib/exec_ssh_protocol/exec_ssh_protocol.mli:138-145`, 능력 `interactive_stdin` `:442-447`). Apple microVM 은 guest relay 의 `Interactive_run` 을 쓴다(`:474`).
  - 상자: microVM 은 `Guest_local` 을 거절한다. OpenSSH 는 `Effect`·`Observe`·`Guest_local` 셋 다 받는다. `private_home` 은 보지 않는다(`keeper_sandbox_remote.ml:1272-1280`).
- 이미 쓰는 곳이 있다. media reader 가 운영자가 선언한 reader 를 Keeper sandbox 안에서 Effect 상자로 돌린다(`lib/keeper/keeper_media_reading_producer.ml:218`, `:296`).
  - media reader 는 세션을 열기 전에 Gate 를 거친다(`:320-366` `admit`, `Keeper_gate.decide ~intent:Request_effect`). 판정을 미루면 approval id 를 남기고, 승인 뒤 그 id 로 다시 부르면 one-shot 승인을 쓴다.
- 기다림: `with_lease` 는 endpoint 의 공유 semaphore 를 기다린다(`keeper_sandbox_remote.ml:1342-1346`). Execute·Read 의 요청도 같은 semaphore 를 쓴다(`:1566`). 크기는 endpoint 의 `max_concurrent_sessions` 이고 기본 8이다(`lib/runtime/exec_ssh_endpoint.ml:32`, microVM `lib/keeper/keeper_sandbox_microvm_shim.ml:172`).
- 기한: 세션에는 끝이 있는 budget 이 필요하다. `prepare` 는 무한이거나 0 이하인 budget 을 거절한다(`keeper_sandbox_remote.ml:1253-1255`, carrier budget 은 `:1285-1292`). shim 이 그 시간에 payload 를 멈추고 trailer 에 `timed_out = true` 를 적는다(`exec_ssh_protocol.mli:270`).
- microVM guest 를 잡는 길은 둘이다(`lib/keeper/keeper_sandbox_remote_lane.ml:61-73`, `.mli:76-92`).
  - `guest_endpoint` 는 턴의 `turn_sandbox_factory` 가 필요하다. guest 가 꺼져 있으면 턴이 켠다.
  - `attached_guest_endpoint` 는 턴 없이 이미 도는 guest 만 잡는다. 꺼져 있으면 거절한다.
  - `keeper_code_query` dispatch 는 지금 factory 를 받지 않는다.

### 1.6 잰 비용 (호스트, ocamllsp 1.27.0, 이 저장소, 2026-08-25)

- `initialize` 11~60 ms. 쉬는 서버 12~17 MB, 질문에 답한 서버 155 MB(`lsp_turn_pool.mli:6-12`).
- `definition` 99 ms, `hover` 65 ms. 출처는 #53438 이 지운 RFC 다(`git show 3027df8afc334^:docs/rfc/RFC-a-language-server-the-keeper-can-ask.md` §3.1·§6). 새 프로세스의 첫 질문이었는지는 기록에 없다.
- 색인 없는 `references` 는 2,200 ms 에 열린 파일 안의 참조만 답했다. 지금 코드는 색인이 없으면 `references` 를 묻지 않고 거절한다(`lib/lsp_client/lsp_questions.ml:30-45` `reference_index_ready`). `dune build @ocaml-index` 는 48.7 초였다.
- 그래서 새 프로세스에서 `initialize` 부터 첫 `definition`·`hover` 답까지의 시간은 재지 않았다. sandbox 안에서도 재지 않았다.

## 2. 목표와 끝 조건

**목표.** microVM·remote_ssh Keeper 가 `keeper_code_query` 로 자기 checkout 의 정의·hover·참조를 얻는다.

**끝 조건.** 구현·이미지 재빌드·배포 뒤에 잰다.

1. 운영자가 microVM Keeper 하나와 remote_ssh Keeper 하나에게 같은 질문을 시킨다. 예: masc 저장소의 한 함수 `definition`.
   - 두 호출 모두 tool call 장부에 `ok` 로 남는다.
   - 답의 `locations` 에 `in_workspace = true` 인 항목이 있다(`keeper_tool_code_query.ml:92-97`).
   - 그 항목의 `path`·`line` 이 운영자가 `rg` 로 찾은 정의 줄과 같다.
   - 빈 `locations` 나 workspace 밖 위치는 통과가 아니다. 지금 코드는 빈 답도 `ok` 로 돌려준다(`:173`).
   - 같은 질문을 `base` 이미지의 microVM Keeper 하나에게도 시킨다. 답은 `Server_unavailable` 이고, 언어·찾지 못한 실행 파일이나 interpreter·`sandbox_image` 이름이 실린다. sandbox 실패(`read_roots entry … cannot be granted` 등)로 끝나면 통과가 아니다(D8).
2. 같은 때 서버 로그에 세션 시작 로그가 생긴다(지금의 「LSP pool started」 자리).
3. 배포 뒤 7일 동안 `keeper_code_query` 결과를 프로필과 거절 이유별로 센다. 같은 Keeper 의 Read 가 읽은 경로를 `path_outside_sandbox` 로 거절한 건은 0이어야 한다.
4. 성공률(`ok` / 전체)과 질문 하나의 걸린 시간은 프로필과 언어마다 적는다. 목표 비율은 두지 않는다. 첫 주 값을 보고 운영자가 정한다.
   - 같은 첫 주에 `keeper_code_query` 가 부른 judge 수와 판정 결과를 센다(D7).
   - 같은 첫 주에 `Server_unavailable` 을 센다(D2). microVM 은 이미지마다, remote_ssh 는 endpoint 마다 나누고, 없던 것(서버 실행 파일이나 그 interpreter)마다 나눈다. 운영자가 그 Keeper 의 `sandbox_image` 를 바꿀지, endpoint 에 서버를 깔지 정하는 근거다.

도구가 `defer_loading` 으로 숨어 있어서 자연 호출은 적을 수 있다. 그래서 1번을 끝 조건의 중심에 둔다.

## 3. 결정

### D1. 언어 서버는 그 Keeper 의 sandbox 안에서 돈다

- 길은 §1.5 의 interactive stdio 세션이다. 새 전송을 만들지 않는다.
- 명령은 `[lsp.servers]` 또는 기본 표다. Keeper 는 명령을 고르지 못한다.
- 상자는 `Effect` 다. media reader 와 Execute 의 Effect 요청이 쓰는 상자와 같다.
  - 열리는 곳은 요청 root(Keeper root), `/tmp`, endpoint 가 허락한 root, 시스템 읽기 root 다. 소켓은 막지 않는다(`exec_ssh_protocol.mli:61-72`).
  - 상자 안에서 언어 서버가 할 수 있는 일은 같은 명령을 Execute 의 Effect 로 돌릴 때와 같다.
  - 다른 점은 판정이다. Execute 와 media reader 는 Gate 를 거친다. 이 길도 거친다(D7).
- `Observe` 와 `Guest_local` 은 쓰지 않는다.
  - OpenSSH 의 `Observe` 상자는 계정 전체를 읽는다. 같은 endpoint 의 이웃 Keeper 토큰도 읽힌다.
  - Execute 는 `private_home` 이 없는 OpenSSH endpoint 의 `Observe`·`Guest_local` 을 `No_box` 로 보낸다. 그 요청은 judge 를 거쳐, 허락되면 Effect 상자에서 돈다(`lib/keeper/keeper_sandbox_shell_ir_target.ml:196-216`).
  - `Stdio_request.prepare` 에는 이 규칙이 없다(§1.5). 그래서 이 길은 상자를 Effect 하나로 못 박는다. 상자 종류는 호출자가 고르지 않는다.
- payload 환경은 비운다. media reader 와 같다(`~env:[||]`). endpoint 가 넣는 환경만 붙는다.
  - 빈 환경과 Effect 상자에서 언어 서버가 뜨고 답하는지는 아직 재지 않았다. A4 의 운영 확인과 A5 의 실측이 이것을 잰다.
- Docker 프로필은 이 세션이 없다. `keeper_code_query` 는 Docker 에서 typed 이유로 거절한다.
  - 이것은 퇴보다. Docker 는 `Shared_mount` 라, 오늘 호스트 경로가 맞는 트리를 읽는 유일한 프로필이다.
  - 그래도 호스트에서 대신 돌리지 않는다. 호스트 실행은 §1.3 의 환경 상속과 상자 없는 실행을 남긴다(D6).
  - 11-23~11-30 의 Docker Keeper 행은 0건이다.

### D2. 질문 하나에 세션 하나

- 한 질문은 세션 하나 안에서 끝난다. 순서는 이렇다.
  1. 서버 시작
  2. `initialize`(10초, `lsp_workspace_pool.ml:24`) → `initialized`
     - sandbox 세션에서는 `processId` 를 `null` 로 보낸다. `initialize` 의 호스트 pid 는 guest 나 endpoint 에 없으므로 보내지 않는다. 서버의 수명은 호스트 부모가 아니라 stdio 의 끝이 정한다: 세션 callback 이 끝나면 relay 가 shim 을 취소하고 세션이 닫힌다(행 위). masc 서버가 죽거나 carrier 가 끊기면 stdin 이 닫혀 guest·endpoint 의 언어 서버도 stdin EOF 로 끝난다. shim 이 세션 budget 으로도 끝낸다(D2: 그 안에 질문이 끝난다).
  3. `didOpen`
  4. Python `references` 는 그 버전의 `publishDiagnostics` 를 기다린다(`lsp_workspace_pool.mli:100-113`)
  5. 질문 → `didClose`
- `shutdown`·`exit` 는 보내지 않는다. `shutdown` 에 답하지 않는 서버는 이미 답을 받은 질문을 요청 기한까지 붙잡는다. 호스트 pool 도 보낸 적이 없다.
- callback 에서 돌아오면 세션이 닫힌다. 그때 서버가 살아 있으면 relay 가 shim 을 취소한다(`keeper_sandbox_remote_stdio.mli:37-41`).
- 세션 budget 은 `Shell_timeout` 의 `Io` 값이다(기본 30초, `lib/config/env_config_sandbox.ml:411`). media reader 와 같은 값이다. 새 숫자를 만들지 않는다.
  - 운영자는 `MASC_KEEPER_SHELL_TIMEOUT_IO_SEC` 로 이 값을 바꿀 수 있다(`:415-417`). 바꾸면 Execute 의 `Io` 와 같이 바뀐다.
- 세션 budget 이 질문의 기한이다. 시작, `initialize`, 진단 기다림, 질문이 모두 그 안에 든다.
  - 요청 기한 `request_timeout_sec`(30초, `lsp_workspace_pool.ml:29`)도 그대로 둔다. `Io` 를 30초보다 크게 두면 요청 기한이 먼저 온다.
  - 어느 쪽이 먼저 오든 질문은 typed 실패로 끝난다. 실패는 네 경우로 나눈다.
    - `Server_unavailable`: 서버 실행 파일이나 그 interpreter 가 sandbox 에 없다. 세션을 열기 전에 안다(D3 의 lease 전 명령이 `command -v <argv0>` 와 `#!` 줄의 interpreter 도 본다). 무엇이 없는지는 합타입으로 싣는다. 지금 pool 의 같은 이름 오류를 이어받는다. 그 오류는 「사고가 아니라 보통의 답」이다(`lib/lsp_client/lsp_workspace_pool.mli:16-32`).
    - `Session_budget_expired`: shim trailer 의 `timed_out = true`(`exec_ssh_protocol.mli:270`) 또는 `Host_timeout`(`keeper_sandbox_remote_stdio.mli:9`).
    - `Request_timed_out`: 요청 기한이 먼저 왔다.
    - `Server_exited`: 서버가 budget 전에 stdout 을 닫았다.
  - 서버 쪽이 먼저 끝난 실패(stdout 이 끝났거나 stdin 쓰기가 실패했다)만 shim trailer 로 가른다. trailer 의 `shim_error` 가 있으면 `Shim_failed` 다. shim 이 상자를 세우지 못했거나(#56621 의 `read_roots entry 1 cannot be granted`) 출력을 다 넘기지 못했다. masc 가 먼저 세션을 떠난 실패(오류 답, 요청 기한)는 trailer 로 바꾸지 않는다.
  - lease 전 명령이 `#!` 줄의 interpreter 를 확인하지 못하면(D3) 세션을 연다. 도구 결과에 「interpreter 를 확인하지 못함」을 남긴다. 그 세션이 127 로 끝나면 `Server_exited` 다.
  - `Server_unavailable` 을 따로 두는 이유: 실행 파일이 없으면 셸은 127 로 끝나고 stdout 이 닫힌다. 세션 안에서 보면 `Server_exited` 와 같다. 실행 파일은 있는데 `#!/usr/bin/env node` 의 `node` 가 없어도 `env` 가 127 로 끝나 똑같이 보인다. D8 은 이미지마다 깔린 서버가 다를 수 있어서 이 경우가 흔하다.
  - 도구 결과에는 실패 종류와 걸린 시간을 남긴다. 걸린 시간은 Gate 를 기다린 시간과 세션 시간을 나눠 적는다. 「서버가 없다」, 「서버가 죽었다」, 「시간이 모자랐다」를 Keeper 와 운영자가 나눠 읽는다.
- 그래서 `Lsp_turn_pool` 과 매 턴의 묶음(`keeper_agent_run.ml:755`)은 쓸모가 없어진다. 지운다(A3·B3).
- `lsp/question` 은 지금도 요청마다 pool 을 열고 닫는다(`server_routes_http_routes_workspace.ml:1943-1944`). 같은 길이 된다.

**턴마다 세션 하나를 고르지 않은 이유.**

| | 질문마다 | 턴마다 |
|---|---|---|
| 시작 비용 | 질문마다 서버를 띄우고 프로젝트를 다시 읽는다. 새 프로세스의 첫 답까지 걸린 시간은 재지 않았다(§1.6) | 턴 안 두 번째 질문부터 아낀다 |
| endpoint semaphore | 질문 동안만 한 자리 | 턴 내내 한 자리. 같은 endpoint 의 Execute·Read 가 그만큼 기다린다 |
| 세션 budget | 이미 있는 `Io` | 턴 길이를 덮는 새 숫자가 필요하다. 턴에는 시간 상한이 없다 |
| 실패 | 그 질문만 실패한다 | 죽은 서버를 알아채고 다시 띄우는 길이 필요하다 |

- 11월 8건 가운데 같은 Keeper 가 3~62초 뒤에 다시 물은 경우가 세 번 있었다. 모두 거절이라 시작 비용을 잴 수 없었다.
- 그래서 질문마다로 시작한다. 도구 결과에 질문 하나의 걸린 시간을 남긴다.
- 시작 비용이 걸린 시간 대부분이면 턴마다로 바꾼다. 근거는 그 시간 기록이다. `lsp_turn_pool.mli:14-18` 이 정한 규칙과 같다.

### D3. 경로·파일·root 는 Read 와 같은 길로 sandbox 쪽에서 푼다

- 경로: Read 의 `resolve_read_file_target` 를 쓴다(`keeper_tool_filesystem_runtime_read.ml:151`). endpoint 쪽 이름 투영과 endpoint 가 선언한 root 를 Read 와 똑같이 받는다.
- 파일 내용과 이름이 있는 줄: backend 로 읽는다(`Keeper_sandbox_read_backend.read_complete_file`, `lib/keeper/keeper_sandbox_read_backend.mli:232-233`).
- 프로젝트 root 와 참조 색인: 마커 파일과 `.ocaml-index` 를 sandbox 안 명령 하나로 찾는다(`run_command_with_status`, `:186-196`). Read·Grep 과 같은 backend 다.
  - 같은 명령이 서버 실행 파일이 있는지(`command -v <argv0>`)도 본다. backend 명령은 세션과 같은 빈 환경으로 돈다(`~env:[||]`, `lib/keeper/keeper_sandbox_read_backend.ml:246`). 없으면 세션을 열지 않고 `Server_unavailable` 로 끝난다(D2).
  - 찾은 파일의 첫 줄이 `#!` 이면 같은 명령이 그 interpreter 도 찾는다. 커널과 `env` 가 그 줄을 읽는 순서를 따른다(coreutils `env` 문서).
    - `#!` 뒤의 첫 낱말이 interpreter 경로다. 그 이름이 `env` 가 아니면 그 경로를 `test -x` 로 본다. 그 뒤는 보지 않는다.
    - `env` 면 줄의 나머지를 `env` 가 받는 대로 푼다. Linux 는 나머지를 인자 하나로 넘긴다. 그 인자가 `S` 가 든 짧은 옵션 묶음(`-S…`, `-vS…`)이나 `--split-string=` 으로 시작하면 `env` 가 그 문자열을 낱말로 나눈다. 따옴표와 `\` 규칙은 `env` 의 것이다. 아니면 나머지 전체가 낱말 하나다.
    - 낱말은 coreutils `env` 의 옵션 표대로 읽는다(`src/env.c`). 짧은 옵션은 `-a`·`-C`·`-u`·`-S` 가 값을 받고, 값은 붙여 쓰거나 다음 낱말로 온다. 긴 옵션 가운데 값이 꼭 필요한 것(`--argv0`, `--chdir`, `--unset`, `--split-string`, `--env0-from`, `--quoting-style`)은 `=값` 이나 다음 낱말로 받는다. signal 옵션 셋은 `=값` 만 받는다.
    - 옵션 다음의 `NAME=value` 꼴 환경 대입을 건너뛴다. 남은 첫 낱말이 명령이다.
      - 예: `#!/usr/bin/env -S LSP_MODE=stdio /bin/sh` 의 명령은 `LSP_MODE=stdio` 가 아니라 `/bin/sh` 다.
    - 명령에 `/` 가 있으면 `test -x` 로, 없으면 `command -v` 로 찾는다. `PATH=` 대입이 있으면 그 값으로 찾는다.
    - 아래 줄은 추측하지 않는다. 결과를 「interpreter 를 확인하지 못함」으로 남기고 세션을 연다(D2).
      - 모르는 옵션이 있다.
      - `-S` 문자열 안에 `${NAME}` 확장이 있다.
      - PATH 를 바꾸는 옵션(`-i`, 홀로 선 `-`, `--ignore-environment`, `-u PATH`·`--unset=PATH`, `--env0-from`)이 있는데 뒤에 `PATH=` 대입이 없다.
      - `-C`·`--chdir` 가 있고 명령이 `/` 가 든 상대 경로다. `env` 는 디렉터리를 바꾼 뒤에 그 명령을 찾는다.
    - npm 으로 까는 서버 다섯은 모두 `#!/usr/bin/env node` 로 시작한다(D8). 명령은 `node` 다.
    - interpreter 가 없으면 `Server_unavailable` 에 그 이름을 싣는다.
  - 같은 명령이 Keeper root 와 대상 파일의 `realpath` 도 돌려준다. 지금 코드가 양쪽을 `realpath` 로 맞추는 이유(`/var` 와 `/private/var`, `keeper_tool_code_query.ml:78-82`)는 endpoint 에서도 그대로다.
  - 답의 경로는 그 `realpath` 와 원래 root 둘 다와 글자로 비교한다. 둘 다 아니면 세션을 닫은 뒤 backend 명령 하나로 그 경로의 `realpath` 를 다시 묻는다. 호스트 `realpath` 는 쓰지 않는다.
- 파일 URI 는 endpoint 경로로 만든다(`confined_path_of_host`, `:60-64`).
- **읽기는 세션 lease 를 잡기 전에 끝낸다.** backend 읽기도 같은 endpoint semaphore 를 잡는다(`keeper_sandbox_read_backend.ml:243` → `keeper_sandbox_remote.ml:1566`).
  - `with_stdio` callback 안에서 읽으면 세션이 자리 하나를 든 채 자리 하나를 더 기다린다. `max_concurrent_sessions = 1` 인 endpoint 에서는 스스로를 기다리며 멈춘다.
  - 그래서 순서는 「경로 해석 → 파일·root 읽기 → 세션 → 답의 경로 확인」이다. 세션 callback 은 언어 서버와만 말한다.
- microVM endpoint 는 턴의 `turn_sandbox_factory` 로 잡는다(§1.5). A3 에서 `keeper_code_query` dispatch 가 factory 를 받게 한다.
- `Lsp_questions` 의 질문 해석, 답 해석, 참조 색인 확인(`reference_index_ready`)은 그대로 둔다. 읽는 곳만 바뀐다.

### D4. 같은 규칙: 주인, 기다림, 기한

| 쓰는 곳 | 세션 주인 | 세션 budget | 기다림 | 요청 기한 |
|---|---|---|---|---|
| `keeper_code_query` | 질문 하나 | `Io`(기본 30초) | endpoint semaphore | `initialize` 10초, 나머지 30초(`lsp_workspace_pool.ml:24,29`). budget 이 먼저 오면 budget |
| `GET /api/v1/lsp/question` | 요청 하나 | `Io` | endpoint semaphore | 같음 |
| `/api/v1/ide/lsp` | 연결 하나(언어마다 세션 하나) | 클라이언트가 생길 때 정한다(§9 4) | endpoint semaphore | 중계하는 요청마다 30초 |

- 상한·cooldown 을 새로 두지 않는다. 기다림은 endpoint 가 이미 가진 semaphore 다. 언어 서버는 Execute·Read 와 같은 줄에 선다. 줄이 길면 기다린다. 거절하지 않는다.
- 언어 서버의 메모리와 CPU 는 sandbox 의 것이다.
  - microVM 은 guest 크기(`Keeper_microvm_guest_size`)가 상한이다.
  - remote_ssh 는 endpoint 기계가 상한이다. 같은 endpoint 의 Keeper 들이 그 기계를 나눈다. 이 RFC 는 기계 안의 상한을 따로 만들지 않는다.
- proxy 의 요청 기한은 shim 규약 때문이 아니다. §1.4 의 일꾼 묶임 때문이다.
  - 중계한 요청은 답이 올 때까지 일꾼 하나를 묶는다. 기한이 없으면 답하지 않는 서버 하나가 연결 전체를 멈춘다.
  - 기한이 지나면 proxy 는 언어 서버에 그 요청의 router id 로 `$/cancelRequest` 를 보낸다. 늦게 온 답은 router 가 주인 없는 답으로 버린다.
  - 클라이언트에는 `RequestFailed`(-32803) 오류로 답한다. 명세의 뜻은 「문법은 맞았지만 요청이 실패했다」다.
  - 클라이언트가 보낸 `$/cancelRequest` 도 router id 로 바꿔 언어 서버에 보낸다. 지금은 버린다(§1.4). 취소는 명세가 정한 길이다.
- proxy 연결 수는 HTTP 서버 전체 상한에 맡긴다. 연결이 띄운 언어 서버는 endpoint semaphore 한 자리씩을 연결이 끝날 때까지 쓴다.

### D5. proxy 와 `lsp/question` 은 운영자만 연다

- 두 길의 권한을 `CanBroadcast` 에서 `CanAdmin` 으로 올린다.
  - 답에는 Keeper 트리의 파일 내용이 실린다(hover 글, 정의 위치).
  - Worker 토큰을 가진 누구나 다른 Keeper 의 sandbox 에 언어 서버를 띄우면 안 된다.
  - IDE REST 의 `repository-activity`·`file-activity`·`asks` 도 `CanAdmin` 이다(`lib/server/server_ide_http.ml:494,515,636`).
  - Keeper 는 REST 가 아니라 도구로 묻는다. 도구는 자기 sandbox 만 본다.
- 쿼리 문자열 토큰으로 들어오는 길을 없앤다(`server_auth.ml:158-162` `token_bound_auth_token_from_request` 의 `ide_lsp_query_token` 갈래).
  - 이 예외는 브라우저 WebSocket 때문에 있었다. 그 클라이언트는 #54560 이 지웠다.
  - 앞으로 붙을 네이티브 에디터와 TUI 는 `Authorization` 헤더를 붙일 수 있다.
  - RFC 6750 §2.3 은 URI 로 토큰을 보내는 길을 「SHOULD NOT」으로 둔다. 토큰이 든 URL 이 로그에 남기 쉽기 때문이다.
- 감지는 남긴다. `request_carries_query_credential`(`server_auth.ml:166-170`)은 이 경로의 `token` 을 계속 본다.
  - 그래야 브라우저 세션 검사가 URL 토큰을 typed `Query_credential` 로 거절한다(`lib/auth/authz_browser_request.ml:160-161`).
  - 들어오는 길만 막고 감지를 지우면, URL 에 토큰을 넣은 클라이언트는 이유 없는 401 만 받는다.

### D6. 호스트에서 언어 서버를 띄우지 않는다

- 모든 언어 서버는 Keeper sandbox 안에서 돈다. `lsp/question` 과 proxy 의 `keeper=` 는 그 Keeper 의 endpoint 를 가리킨다.
- REST 와 proxy 에는 턴이 없다. microVM 은 `attached_guest_endpoint` 로 잡는다(§1.5).
  - guest 가 꺼져 있으면 typed 오류로 거절한다. REST 와 proxy 는 guest 를 켜지 않는다. guest 의 수명은 그 Keeper 의 턴이 가진다.
- `repo_id`·project 로 고른 호스트 트리는 typed 오류로 거절한다.
- proxy 연결에는 Keeper root 의 endpoint 트리만 준다. 클라이언트에 알려 주는 root 는 endpoint 쪽 `realpath` 로 푼 Keeper root 다.
  - 들어오는 문서 URI 의 포함 검사는 세션을 열기 전에 끝낸다(D3 의 「읽기는 세션 lease 를 잡기 전에」). 세션이 쥔 자리가 있는 동안 backend 명령으로 다시 풀지 않는다. 세션이 열린 뒤에 오는 `didOpen` URI 는 세션 오픈 때 캐시한 endpoint 트리에 이름으로 포함만 검사한다. 트리가 열린 뒤 symlink 으로 바뀌어도 이미 열린 세션은 그대로 둔다.
  - `rootUri`·`rootPath` 로 서버에 보내는 값과 `didOpen` params·서버 답의 URI 는 endpoint 경로를 바꾸지 않고 중계한다. `initialize` 결과의 `masc.workspaceRoot` 도 endpoint 트리로 준다. B4 의 확인은 「didOpen 뒤 `definition` 이 endpoint 트리의 위치를 돌려준다」로 둔다. 상한 1인 endpoint 에서 `didOpen` 과 `definition` 이 끝나야 한다(추가 자리가 없다).
- 그러면 호스트 갈래가 통째로 빠진다. 호스트에서 `Lsp_process_manager.spawn` 을 부르는 곳(`server_ide_lsp_proxy.ml:792-797`, `lsp_turn_pool.ml:14`), 환경 상속 문제(§1.3)가 같이 없어진다.
- Docker 의 퇴보(D1)도 이 결정에서 나온다.
- 운영자가 2026-11-30 에 이 길을 골랐다. 호스트 트리의 언어 서버는 남기지 않는다.
- 운영자는 「서버가 여러 개가 돼도 상관없나」라고 물었다. 답은 이렇다.
  - 질문 하나에 세션 하나다(D2). 그래서 떠 있는 서버 수는 그 순간 도는 질문 수다.
  - proxy 연결(B4)은 연결 동안 언어마다 서버 하나를 든다. 이 서버도 같은 자리를 쓴다.
  - 그 수는 endpoint semaphore 가 막는다(D4). endpoint 마다 `max_concurrent_sessions` 를 넘지 않고, Execute·Read 와 자리를 나눈다.
  - 메모리는 sandbox 상한 안에서 쓴다. microVM 은 guest 크기, remote_ssh 는 endpoint 기계다(D4).
    - 상한에 닿으면 그 sandbox 의 커널이 프로세스를 골라 죽인다. 언어 서버가 죽으면 질문은 `Server_exited` 로 끝난다. 같은 guest 의 Keeper Execute 가 죽을 수도 있다. remote_ssh 는 기계를 나눠 쓰는 다른 Keeper 의 일도 같은 위험을 진다.
    - 이 RFC 는 서버마다 메모리 상한을 두지 않는다. 크기를 가늠할 값은 하나다: 호스트 ocamllsp 가 질문에 답한 뒤 155 MB 였다(§1.6). 기본 자리 8개가 모두 ocamllsp 면 약 1.2 GB 다. pyright·tsserver 는 재지 않았다.
    - A5 가 서버마다 가장 큰 RSS 를 잰다. 그 값이 guest 크기에 견줘 크면 그때 상한을 정한다.
  - 비용은 질문마다 서버를 처음부터 띄우는 시간이다. 아직 재지 않았다(§1.6). A5 가 잰다.

### D7. Keeper 의 질문은 Gate 를 거친다

- media reader 는 세션을 열기 전에 `Keeper_gate.decide ~intent:Request_effect` 를 부른다(§1.5). Execute 의 Effect 요청도 Gate 를 거친다.
- 언어 서버는 Effect 상자에서 Keeper 가 쓴 코드를 돌릴 수 있다(§1.3). Gate 를 건너뛰면 `keeper_code_query` 가 judge 를 비켜 가는 Effect 길이 된다.
- 그래서 Keeper 도구의 세션도 같은 Gate 호출을 거친다.
  - Gate 요청에는 서버 argv 와 cwd 를 싣는다. Always Allow 와 exact rule 은 지금처럼 Gate 안에서 통한다.
  - operation 이름은 `keeper_code_query` 다. 미뤄진 호출은 Keeper 가 다시 부르지 않는다. host 가 `keeper_code_query` 의 승인된 호출을 같은 입력으로 replay 한다(media reader `Keeper_media_reading_producer.replay` 와 같은 모양).
  - Gate 가 저장하는 입력은 질문 전체(document root, path, line, symbol, 질문 종류)다. 서버 argv 와 cwd 만으로는 replay 할 수 없다. 저장한 입력을 replay 에 쓰고, 바뀐 argv·cwd 로 실행하지 않는다.
  - 판정이 미뤄지면 질문은 approval id 를 담은 typed 결과로 끝난다. 승인 뒤 host 가 저장한 입력으로 replay 하고, Keeper 가 그 id 로 다시 부르지 않는다.
  - 미뤄진 호출의 표준 안내문으로 host replay 을 쓴다: "The host replays the parked call once the approval resolves, so do not call it again." Keeper 가 다시 부르면 replay 가 끝나고 idle 이 되며, 되풀이 호출로 답이 오지 않는다. A3 의 확인은 「미룸, 승인, 답 도착」 시험을 추가한다. 승인에서 Keeper 가 받는 답과 거절에서 Keeper 가 받는 답을 함께 단언한다.
- 비용: Auto Judge 모드에서는 질문마다 judge 를 한 번 부른다. Manual workspace 는 질문마다 사람이 본다.
  - 운영자는 2026-11-30 에 질문마다 부르기로 정했다.
  - 첫 주에 `keeper_code_query` 가 부른 judge 수를 센다(§2-4). 그 수를 보고 다시 정한다.
- 운영자의 `lsp/question`·proxy 는 Gate 를 거치지 않는다. Gate 는 Keeper 의 요청을 판정한다. 운영자 요청은 D5 의 `CanAdmin` 이 막는다.

### D8. 언어를 가리지 않는다

- 운영자 결정(2026-11-30): 「언어를 구별하지 말고 전체를 해야 하는 거 아닌지」. 첫 언어 하나를 고르지 않는다.
- 이 RFC 가 새로 만드는 부분은 언어를 보지 않는다. 세션(D2), 경로(D3), 기다림과 기한(D4), Gate(D7)가 그렇다.
- 언어마다 다른 규칙은 이미 `lsp_client` 의 표에 있다. 이 RFC 는 언어 갈래를 더하지 않는다.

  | 언어마다 다른 규칙 | 근거 |
  |---|---|
  | 서버 명령 기본값 | `lib/lsp_client/lsp_process_manager.ml:115-139` `command_of_language` |
  | 프로젝트 root 마커 | `:152-172` `root_rule_of_language` |
  | 참조 색인(OCaml 만) | `:183-194` `reference_index_of_language` |
  | 확장자 | `:217-242` `extensions_of_language` |
  | `references` 전 진단 기다림(Python 만) | `lib/lsp_client/lsp_questions.ml:218` |
  | 서버 환경에서 빼는 변수(OCaml 만) | `lib/lsp_client/lsp_process_manager.ml:206-212`, 쓰는 곳 `:621` |

- 마지막 줄은 호스트 환경을 물려받을 때만 뜻이 있다. sandbox 세션은 빈 환경으로 돈다(D1). 그래서 B5 가 호스트 갈래와 같이 지운다.
- 그래서 기본 표의 24 언어 가운데 하나를 쓸 때 운영자가 손대는 것은 둘이다.
  - `[lsp.servers]` 의 명령(runtime 필드 `lsp_servers`, `lib/runtime/runtime_schema.mli:676`). 없으면 기본 표를 쓴다. 표에 없는 언어 이름은 설정을 읽을 때 거절한다(`lib/runtime/runtime_toml_registries.ml:547-559`).
  - 이미지(remote_ssh 는 endpoint)에 깔 바이너리.
- 이미지에는 Keeper 가 실제로 다루는 언어의 서버를 모두 깐다. 근거는 tool call 장부다.
  - 「실제로 다루는」의 규칙: 아래 기간의 장부에 한 번이라도 나온 언어다. 비율 문턱은 두지 않는다. 문턱은 근거 없는 숫자가 된다.
  - Keeper checkout 은 microVM work volume 과 SSH endpoint 안에 있다. 호스트에서 바로 셀 수 없다. 그래서 Keeper 가 손댄 파일을 셌다.
  - 기간은 장부의 UTC 날짜 파일 11-16~11-30 이다. 2026-11-16 09:00 KST 부터 2026-11-30 19:48 KST 까지다.
  - Keeper `Read`·`Edit`·`Write` 호출 가운데 input 에서 경로를 읽을 수 있는 28,794건이다. Keeper 26명이 불렀다. 확장자는 위 표의 확장자 표로 언어에 맞췄다.
  - 빠진 호출이 2,272건 있다(Write 2,129, Edit 143). input 이 잘린 문자열이거나 blob 참조라 경로 칸을 읽을 수 없다. 그중 1,027건은 글자에서 경로를 되살릴 수 있다. 더하면 Markdown +765, OCaml +103, Python +87 이고 나머지는 15건 이하다. 언어 순서는 바뀌지 않는다.

  | 언어 | 호출 | 비율 | 손댄 Keeper | 서버(기본 표) | 까는 길 |
  |---|---|---|---|---|---|
  | OCaml | 8,557 | 29.7% | 19 | `ocamllsp` | opam `ocaml-lsp-server`. switch 마다 깐다 |
  | Markdown | 7,383 | 25.6% | 24 | `marksman server` | GitHub release 의 단일 바이너리. 최신 release 에 `marksman-linux-arm64`·`marksman-linux-x64` 가 있다 |
  | Python | 1,399 | 4.9% | 18 | `pyright-langserver --stdio` | npm `pyright` |
  | Bash | 1,140 | 4.0% | 20 | `bash-language-server start` | npm `bash-language-server`. `shellcheck` 가 있으면 진단을 더한다 |
  | TypeScript | 624 | 2.2% | 10 | `typescript-language-server --stdio` | npm `typescript-language-server` 와 `typescript` |
  | JSON | 295 | 1.0% | 17 | `vscode-json-language-server --stdio` | npm `vscode-langservers-extracted` |
  | YAML | 164 | 0.6% | 15 | `yaml-language-server --stdio` | npm `yaml-language-server` |
  | JavaScript | 80 | 0.3% | 10 | TypeScript 와 같은 서버 | 위와 같다 |
  | C | 5 | <0.1% | 4 | `clangd` | 배포판 패키지. `compile_commands.json` 이나 `compile_flags.txt` 가 없으면 build flag 를 몰라 답이 약하다 |
  | C++ | 1 | <0.1% | 1 | `clangd` | C 와 같다 |

  - 열 줄을 더하면 19,648건(68.2%)이다. 남은 9,146건(31.8%)은 어떤 언어도 갖지 않는 확장자다. 가장 많은 것은 `.diff`(20.5%), `.txt`(4.8%), `.patch`(2.1%)다.
  - 그래서 깔 실행 파일은 여덟이다: `ocamllsp`, `marksman`, `pyright-langserver`, `bash-language-server`, `typescript-language-server`, `vscode-json-language-server`, `yaml-language-server`, `clangd`. A4 는 언어 이미지에서, 운영자는 remote_ssh endpoint 에서 이 여덟을 찾는다.
  - npm 으로 까는 서버는 Node 가 필요하다. `ocaml` 이미지에는 Node 24 가 들어가고(nodesource `node_24.x`), `base` 이미지에는 Node 가 없다(`sandbox-images/ocaml/Dockerfile:24`, `sandbox-images/base/Dockerfile:12`).
    - 그 다섯(`pyright-langserver`, `bash-language-server`, `typescript-language-server`, `vscode-json-language-server`, `yaml-language-server`)의 실행 파일은 모두 `#!/usr/bin/env node` 로 시작한다(각 저장소의 bin 파일, 2026-12-01 확인). `env` 는 payload 의 PATH 에서 `node` 를 찾는다. 그래서 확인 목록에는 여덟과 `node` 가 같이 든다.
  - 이미지는 Keeper 마다 고른다. microVM Keeper 는 `sandbox_image` 로 카탈로그의 이름을 고르고, 없으면 부팅 전에 거절된다(`lib/keeper/keeper_sandbox_image_admission.mli:1-13`). 카탈로그에는 `base` 와 `ocaml` 이 있다(`config/sandbox-images.toml`).
    - 운영 Keeper 설정을 2026-12-01 에 읽어 셌다. microVM Keeper 18명 가운데 6명이 `base`, 12명이 `ocaml` 이다. remote_ssh 13명은 컨테이너를 띄우지 않는다.
    - `base` 이미지는 언어 toolchain 을 넣지 않는다고 스스로 적는다. toolchain 은 Keeper 마다 `sandbox_image` 로 고른다(`sandbox-images/base/Dockerfile:9-11`, `:36-39`).
    - 그래서 「모두 깐다」를 `base` 에 그대로 적용하면 그 약속과 부딪친다.
  - **이미지: 언어 이미지에만 넣는다(운영자 결정 2026-12-01).** 지금은 `ocaml` 이미지다. `base` 에는 넣지 않는다. `base` 의 약속은 그대로다.
    - `base` Keeper 의 질문은 `Server_unavailable` 로 끝난다(D2). 이유는 답에 보인다. 답에는 언어, 찾지 못한 실행 파일이나 interpreter, 그 Keeper 의 `sandbox_image` 이름, 「이 이미지에서 그 실행 파일을 찾지 못했다」는 문장이 실린다.
    - 그 문장은 D3 의 lease 전 명령이 낸 결과에서 나온다. 이미지 이름은 답에 싣는 값일 뿐이다. 이름이 `base` 인지로 갈래를 고르지 않는다. 그래서 서버가 들기 전의 옛 `ocaml` 빌드를 쓰는 Keeper 도 같은 답을 받는다(`lib/keeper/keeper_sandbox_image_catalog.mli:3-18`).
    - 첫 주 기록(§2-4)에서 이미지마다 `Server_unavailable` 수를 센다.
    - **이 답은 `base` guest 에서 Effect 상자가 만들어져야 나온다. 기본 설정에서는 만들어지지 않는다.**
      - guest shim 설정은 호스트에 하나이고 모든 guest 가 함께 붙인다(`lib/mcp_server.ml:1182-1186`). `path=`·`read_roots=` 는 이미지를 보지 않고 호스트 설정에서 나온다(`lib/keeper/keeper_sandbox_microvm_shim.ml:114-118`, `:154-161`).
      - payload path 가 기본값이고 `MASC_KEEPER_MICROVM_SHIM_READ_ROOTS` 가 비어 있으면 `read_roots=` 는 `/home/opam/.opam` 이다(`lib/config/env_config_sandbox.ml:353-364`).
      - shim 은 Effect 상자를 만들 때 `read_roots=` 의 디렉터리가 없으면 그 요청을 거절한다. 없는 시스템 읽기 root 는 넘기지만 `read_roots=` 는 넘기지 않는다(`lib/exec_shim/exec_shim.ml:1122-1126`, `:1138-1147`, `:1207`).
      - `base` 이미지는 `debian:bookworm-slim` 에서 시작하고 `/home/opam` 을 만들지 않는다(`sandbox-images/base/Dockerfile:12`).
      - D3 의 lease 전 명령은 runner 기본값 `Effect` 로 돈다(`lib/keeper/keeper_sandbox_read_backend.ml:243-246`, `lib/keeper/keeper_sandbox_remote.ml:1477`, `:1758-1760`). 그래서 기본 설정의 `base` guest 에서는 `command -v` 가 돌기 전에 `read_roots entry 1 cannot be granted` 로 끝난다. 답은 `Server_unavailable` 이 아니라 sandbox 실패다.
      - 같은 backend 를 쓰는 Read·Grep 도 기본 설정의 `base` guest 에서 같은 이유로 거절된다. 이 RFC 와 상관없이 #55599(Effect 상자의 Landlock 허용 목록, 11-30 병합) 뒤의 일이다.
        - 운영 호스트의 설정값은 읽지 않았다.
        - 장부에서 `base` Keeper 의 Read 가 끝난 3건은 모두 11-27, #55599 전이다. 그 뒤로는 끝난 Read 가 없다. 그래서 장부만으로는 맞다 아니다를 가르지 못한다.
      - 두 이미지가 함께 Effect 상자를 만드는 방법은 §9 「남은 질문」 1 이다. 그 답이 A3 의 선행 조건이다.
  - **remote_ssh endpoint: 운영자가 직접 깐다(운영자 결정 2026-12-01).** 깔 것은 위의 여덟과 npm 서버가 쓰는 `node` 다. 까는 길은 위 표와 같다.
    - shim 의 설정 파일은 `MASC_EXEC_SHIM_CONFIG` 가 가리키는 파일이고, 그 변수가 없으면 `/etc/masc-exec-shim.conf` 다(`lib/exec_shim/exec_shim.ml:346-347`, `:575-578`).
    - shim 은 이름에 `/` 가 없는 프로그램을 그 설정의 `path=` 에서만 찾는다. 기본값은 `/usr/local/bin:/usr/bin:/bin` 이다(`:96`, `:234-244`). `[lsp.servers]` 에 절대 경로로 적은 명령은 적힌 대로 돈다.
    - 그래서 여덟과 `node` 는 `path=` 의 디렉터리에 있어야 한다. `path=` 에 넣는 디렉터리에는 규칙이 있다. 어기면 shim 이 설정 전체를 거절하고, 그 endpoint 의 요청은 Execute·Read 까지 모두 실패한다(`:1920-1924`).
      - `path=` 의 항목은 시스템 읽기 root(`/usr`·`/bin`·`/sbin`·`/lib`·`/lib64`·`/etc`·`/opt`·`/proc`·`/sys`)나 `read_roots=` 항목 아래에 있어야 한다(`:377-378`, `:537-548`). `/home` 은 시스템 읽기 root 가 아니다.
      - `path=` 의 항목은 `write_roots` 아래에 있으면 안 된다(`:518-525`). Effect 요청을 돌릴 때는 실제 경로로 푼 항목이 `remote_root` 안이나 그 위, 공유 `/tmp` 아래여도 거절한다(`:1060-1077`).
      - `read_roots=` 항목은 `remote_root` 와 같거나, 그것을 품거나, 그 안에 있으면 안 된다(`:484-491`). 공유 `/tmp` 나 `write_roots` 항목 아래에 있어도 안 된다(`:500-509`).
    - opam 으로 깐 `ocamllsp` 는 switch 의 `bin` 만 읽지 않는다. 표준 라이브러리가 든 switch 의 `lib` 도 읽는다. 그래서 둘 중 하나로 깐다.
      - opam root 를 통째로 `read_roots=` 에 넣고, switch 의 `bin` 을 `path=` 에 넣는다. microVM 기본값도 opam root 를 통째로 연다(`lib/config/env_config_sandbox.ml:328-332`, `:352-357`). `remote_root` 를 품는 opam root 는 넣을 수 없다.
      - switch 를 `/opt` 같은 시스템 읽기 root 아래에 깐다.
      - nvm 이나 HOME 아래 npm prefix 로 깐 `node` 와 npm 서버도 같은 규칙을 따른다.
    - opam 변수가 필요하면 `env_file=` 로 준다. `path=` 와 같은 운영자 선언이다(`:114-121`). `env_file` 은 공유 `/tmp` 나 `write_roots` 아래에 둘 수 없다(`:527-535`).
    - 확인은 masc 를 거쳐 한다. 깐 뒤 그 endpoint 의 Keeper 에게 아래 반복문을 Execute `intent="request_effect"` 로 돌리게 한다(`config/tools/Execute.toml:14-20`, `:77-81`). 이 요청은 Gate 를 거친다.
      - 이 요청은 D3 의 lease 전 명령과 같은 shim, 같은 설정, 같은 Effect 상자로 돈다. D3 의 backend 명령도 runner 기본값 `Effect` 로 돈다(`lib/keeper/keeper_sandbox_remote.ml:1477`). 설정이 거절되면 이 요청부터 실패한다.
      - 기본값 `intent="auto"` 로 부르면 안 된다. `private_home = true` 인 endpoint 에서는 읽기만 하는 명령이 Keeper 의 observation 설정대로 Effect 가 아닌 상자(`Observe`·`Guest_local`)로 갈 수 있다(`lib/keeper/keeper_sandbox_shell_ir_target.ml:197-220`).

      ```sh
      for c in ocamllsp marksman pyright-langserver bash-language-server \
               typescript-language-server vscode-json-language-server \
               yaml-language-server clangd node; do
        command -v "$c" >/dev/null || echo "missing: $c"
      done
      ```

    - 아무것도 찍히지 않으면 아홉이 모두 있다.
    - 그 전에 endpoint 계정에서 `env -i PATH="<path=>" HOME="$HOME" sh -c '<위 반복문>'` 으로 먼저 볼 수 있다. `<path=>` 자리에 그 endpoint 의 `path=` 값을 넣는다. shim 은 HOME 을 자기 프로세스 환경에서 받는다(`:198-199`, `:1932-1935`).
      - 이 확인은 빠른 첫 확인일 뿐이다. 설정 파일을 읽지 않아 shim 이 거절할 `path=` 도 통과한다. Effect 상자 밖에서 돌아 읽기 root 를 벗어난 파일도 찾는다. `env_file=` 의 변수도 없다.
    - 깔리지 않은 서버의 질문은 `Server_unavailable` 로 끝난다(D2). 답에는 언어, 찾지 못한 실행 파일이나 interpreter, 「운영자가 이 endpoint 에 깔아야 한다」는 문장이 실린다.
    - 첫 주 기록(§2-4)에서 endpoint 마다 `Server_unavailable` 수를 센다.
  - **project root: `.git` 을 마커로 쓴다(운영자 결정 2026-12-01).** Python 은 마커에 `.git` 을 더한다. Markdown·Bash·JSON·YAML·C# 는 Keeper root 대신 `.git` 하나를 마커로 쓴다. 여섯 언어 모두 가장 가까운 마커로 root 를 찾고, 마커가 없으면 거절한다.
    - 지금 Python root 는 `pyproject.toml`·`setup.py`·`setup.cfg` 마커로만 찾는다(`lsp_process_manager.ml:156`). 마커가 없으면 질문이 서버에 닿기 전에 거절된다(`lib/lsp_client/lsp_project_root.ml:46-57`, `lib/lsp_client/lsp_position.ml:88-97`).
      - 운영 workspace 에 등록된 저장소 넷 어디에도 이 마커가 없다. masc 에는 `.py` 가 312개 있고 마커는 0개다(`git ls-files`). 지금 규칙이면 이 저장소들의 Python 질문은 모두 거절이다.
    - 다섯 언어는 지금 마커가 없다. `Boundary_root` 라서 Keeper root 를 그대로 root 로 쓴다(`lsp_process_manager.ml:166`, `lsp_project_root.ml:37`).
      - 호스트 playground 에서 clone 은 Keeper root 아래 `repos/<id>/` 에 있다. Keeper root 는 모든 clone 위다(`lib/config/playground_paths.ml:6-7`, `lib/lsp_client/lsp_project_root.mli:3-8`). 그래서 이 언어들의 서버는 상관없는 clone 까지 읽는다. endpoint 의 Keeper root 도 같은 모양인지는 확인하지 않았다.
      - Markdown 은 장부 2위다(25.6%, Keeper 24명). Marksman 은 저장소 root 가 있어야 파일을 넘어 답한다(아래).
    - 바뀌는 마커는 이렇다. 표에 없는 언어는 그대로다.

      | 언어 | 지금 | 바꾼 뒤 |
      |---|---|---|
      | Python | `pyproject.toml`·`setup.py`·`setup.cfg` | 그 셋과 `.git` |
      | Markdown·Bash·JSON·YAML·C# | 없음. Keeper root 를 쓴다(`Boundary_root`) | `.git` |

    - root 찾기는 파일에서 위로 올라가며 마커가 하나라도 있는 첫 디렉터리에 멈춘다(`lsp_project_root.ml:44-57`). 그래서 Python 은 다른 마커가 없으면 가장 가까운 checkout 이 root 다. 다섯 언어는 가장 가까운 checkout 이 root 다.
    - Keeper root 까지 올라가도 마커가 없으면 거절한다(`No_project_root`, `lsp_position.ml:88-98`). 다섯 언어도 Python 과 같다. 다섯 언어는 지금 checkout 밖의 파일에도 답하지만, 바꾼 뒤에는 거절한다.
      - `lsp/question` 은 Keeper root 대신 고른 base(Project·Repository·Playground)까지 올라간다(`lib/server/server_routes_http_routes_workspace.ml:1924`). 같은 함수라서 그 길에서도 checkout 밖의 다섯 언어 파일은 거절된다.
    - 마커를 요구한 이유(「workspace 에 root 를 둔 서버는 상관없는 트리까지 답한다」, `lsp_position.ml:88-97`)를 여섯 언어에 모두 적용한다. root 는 Keeper root 가 아니라 가장 가까운 checkout 이다.
      - 그 checkout 안에 다른 checkout(submodule, 중첩 clone)이 있으면 서버는 그것도 읽는다. `.worktrees/<branch>` 같은 숨은 디렉터리는 pyright 가 기본으로 뺀다(`**/.*`, pyright 설정 문서, 2026-12-01 확인). 다른 서버가 숨은 디렉터리를 빼는지는 재지 않았다.
    - `.git` 은 git worktree 에서 디렉터리가 아니라 파일이다. 그래서 있는지만 본다. 지금 코드도 `Sys.file_exists` 로 본다(`lsp_project_root.ml:41-42`). D3 의 sandbox 명령도 같은 조건(`test -e`)으로 본다.
    - 다섯 언어가 옮기면 `Boundary_root` 를 쓰는 언어가 없다. A3 에서 그 생성자와 갈래를 지운다(`lsp_process_manager.ml:148-150`, `lib/lsp_client/lsp_process_manager.mli:96-97`, `lsp_project_root.ml:37`, `test/test_lsp_workspace_pool.ml:104-106`). boundary root 를 설명하는 주석 셋도 같이 고친다: `lsp_process_manager.ml:141-147`(「서버가 checkout 전체를 본다」), `lsp_process_manager.mli:92-94`, `test/test_lsp_workspace_pool.ml:94-96`.
    - 지금 시험 `test_a_boundary_rooted_language_is_rooted_at_the_boundary`(`test/test_lsp_workspace_pool.ml:115-125`, 등록 `:658-661`)는 마커 없는 YAML 파일이 Keeper root 를 root 로 받는다고 단언한다. 바뀐 뒤에는 실패한다. 이 시험은 생성자 이름을 쓰지 않아 `rg Boundary_root` 로 잡히지 않는다. A3 에서 「`.git` 없는 YAML 파일은 `No_project_root`」로 뒤집는다.
    - 바꾸는 곳은 A3 다(§8). A5 의 pyright 실측은 A3 뒤에야 masc checkout 의 `.py` 로 할 수 있다.
  - 질문(정의·hover·참조)이 얼마나 쓸모 있는지는 언어마다 다르다. Marksman 은 링크와 heading 으로 답하고, 저장소 root(git 저장소나 `.marksman.toml`)가 있어야 파일을 넘어 답한다(marksman README). A3 뒤에는 Markdown root 가 가장 가까운 git checkout 이다. 쓸모는 첫 주 기록(§2-4)으로 본다.
  - 장부는 Keeper 가 손댄 파일이지 checkout 전체가 아니다. 2주 동안 손대지 않은 언어는 빠졌을 수 있다.

### 헌법과의 관계

- `budget_gate`: 세션 budget 은 shim 규약이 요구하는 자원 경계다. proxy 의 요청 기한은 중계 일꾼이 묶이지 않게 하는 경계다(D4). 둘 다 Keeper 행동을 누적 숫자로 막지 않는다.
- `magic_number`: 새 숫자가 없다. 30초·10초는 이미 있는 `request_timeout_sec`·`initialize_timeout_sec`·`Shell_timeout Io` 다.
- `closed_sum_over_string`: 세션 종류, 실패 종류(D2), 거절 이유는 합타입으로 둔다(§8 A1).
- `legacy_residue`: `Lsp_turn_pool` 과 호스트 갈래는 남기지 않고 지운다.
- Gate: D7 은 새 Gate 를 만들지 않는다. Execute 와 media reader 가 이미 쓰는 Gate 를 같은 Effect 실행에 쓴다.

## 4. 고르지 않은 길

### (b) 호스트에서 돌리고 VM 파일을 동기화한다

- 장점: 이미지를 바꾸지 않는다. 서버 바이너리를 호스트 한 곳에만 깐다. 호스트에서 잰 비용(§1.6)을 그대로 쓴다.
- 단점:
  - 동기화할 길이 없다. microVM 트리는 이름 붙은 work volume 이고, 호스트는 그것을 붙이지 않는다(§1.2). SSH endpoint 는 따로 복사해야 한다.
  - 사본이 둘이라 Keeper 가 고친 직후의 답이 낡는다.
  - 언어 서버가 Keeper 가 쓴 코드를 호스트에서, 서버 환경을 물려받은 채 돈다(§1.3).
  - 경로를 양쪽으로 번역해야 한다.
  - 호스트에 서버가 있는지도 시점마다 달랐다. 08-25 에는 ocamllsp 가 있었고, 11-06 에는 없었다(#49219).

### (c1) sandbox 안 서버에 TCP socket 으로 붙는다

- LSP 서버는 stdio 말고 socket 도 받는다(LSP 3.17 「Implementation Considerations」).
- 장점: 세션 하나를 여러 클라이언트가 나눌 수 있다.
- 단점: endpoint 에 listen 포트가 생긴다. 그 포트의 인증을 새로 만들어야 하고, microVM 네트워크 정책도 열어야 한다. interactive stdio 세션이 같은 일을 포트 없이 한다.

### (c2) Keeper 가 Execute 로 언어 서버를 한 번 돌린다

- framed stdin 한 덩어리에 `initialize` 부터 `exit` 까지 넣는다.
- 장점: 새 코드가 없다.
- 단점:
  - 명세는 `initialize` 답이 오기 전에 다른 요청이나 알림을 보내지 말라고 한다.
  - Keeper 가 JSON-RPC 와 Content-Length 를 다룬다. 지운 RFC 가 같은 이유로 거절했다.

### (c3) 미리 만든 색인을 읽는다

- `.ocaml-index` 나 SCIP 같은 색인을 sandbox 에서 만들고, 질문은 그 파일로 답한다.
- 장점: 언어 서버 프로세스가 없다.
- 단점: 언어마다 색인기가 다르다. 고친 뒤 다시 만들기 전까지 낡는다. hover 가 없다. OCaml 색인은 이 저장소에서 48.7초 걸렸다(§1.6).

### (c4) 기능을 접는다

- #49219 가 낸 다른 길이다. `lib/lsp_client/` 2,707줄과 proxy 1,523줄을 지운다.
- 운영자가 LSP 를 더하기로 해서 고르지 않는다.

### (c5) OCaml 만 `ocamlmerlin single` 로 한 번씩 묻는다

- Merlin 은 stdin 으로 파일을 받고 질문 하나에 답한 뒤 끝나는 `single` 모드가 있다(Merlin `PROTOCOL.md`, 2026-11-30 확인).
  - 정의는 `locate -position <줄:열>`, 타입은 `type-enclosing`, 문서는 `document`, 참조는 `occurrences -identifier-at <위치> -scope project` 다.
  - 예: `ocamlmerlin single locate -position '12:5' -filename foo.ml < foo.ml`.
- 장점:
  - 세션이 없다. Read·Grep 이 쓰는 backend 명령(`run_command_with_status`) 하나로 끝난다.
  - LSP 수명(`initialize`·`shutdown`·`exit`)과 서버 요청 응답이 없다. 세션 port 를 쓰지 않는다.
  - 답이 바로 JSON 이다.
- 단점:
  - OCaml 만 된다. 다른 언어는 LSP 세션 길을 따로 만들어야 한다. 길이 둘이 된다.
  - IDE proxy 는 LSP 를 말해야 해서 이 길을 쓸 수 없다. proxy 는 어차피 sandbox 세션이 필요하다(B4).
  - 질문마다 프로세스를 새로 띄우는 것은 D2 와 같다. 비용은 재지 않았다.
  - 이미지에는 지금 `ocamlmerlin` 도 `ocamllsp` 도 없다(`sandbox-images/ocaml/Dockerfile` 에 설치 줄이 없다).
- 고르지 않는 이유: 운영자는 2026-11-30 에 언어를 가리지 않기로 정했다(D8). (c5) 는 OCaml 전용이라 이 결정과 맞지 않는다.
  - Keeper 가 손댄 파일에서 OCaml 은 30% 가까이(29.7%)다. 언어가 있는 파일만 보면 43.6% 다(D8 의 언어별 호출 표). 나머지 언어에는 어차피 LSP 세션이 필요하다.
  - proxy 도 LSP 세션이 필요하다. Keeper 도구와 proxy 가 한 길을 쓰는 편이 단순하다.

## 5. 남는 위험

- **상자 안에서 프로젝트 코드가 돈다.** rust-analyzer 같은 서버는 `build.rs` 를 돌린다. 상자는 Execute 와 같은 Effect 상자다. D7 로 Keeper 의 질문은 judge 를 거친다. effect-mode RFC 는 judge 를 경계로 세지 않는다(그 RFC §1.1). 이 RFC 도 상자를 경계로 본다.
- **Effect 상자는 Keeper root 에 쓸 수 있다.** rust-analyzer 는 `target/` 에, 다른 서버는 캐시를 쓸 수 있다.
  - proxy 의 「관측 면은 workspace 를 바꾸지 않는다」(`server_ide_lsp_proxy.ml:1074-1077`)는 method 만 막는다. 서버 프로세스의 쓰기는 지금 호스트에서도 막지 못한다.
  - 이 RFC 는 그 규칙을 「클라이언트가 고른 편집은 중계하지 않는다」로 좁혀 읽는다. 서버가 스스로 쓰는 것은 Effect 상자 안에 머문다.
  - 쓰지 않는 상자는 microVM 의 `Observe` 다. 언어 서버가 쓰기 없이 뜨는지 재지 않아서 고르지 않았다.
- **Effect 상자의 남은 위험을 물려받는다.** 공유 `/tmp`, 같은 uid 의 신호, 로컬 IPC 다(effect-mode RFC §5). 이 RFC 는 그것을 넓히지 않는다.
- **semaphore 경쟁.** 질문 하나가 최대 `connect + budget + 4` 초 동안 한 자리를 쓴다(`keeper_sandbox_remote.ml:552-555`). 운영자가 IDE 로 언어를 여럿 열면 그 endpoint 의 Keeper 가 기다린다.
- **budget 안에 못 끝나는 첫 분석.** Pyright 는 workspace 를 다 훑은 뒤에 참조를 답한다(`lsp_workspace_pool.mli:107-111`). 큰 저장소에서 30초를 넘는지는 재지 않았다. 넘으면 `Session_budget_expired` 로 보인다(D2). A5 가 잰다.
- **설치와 버전.** 서버가 여럿이라 버전도 여럿이다.
  - ocamllsp 는 쓸 switch 마다 깔아야 한다(ocaml-lsp README, 2026-11-30 확인). 이미지의 compiler 를 바꾸면 같이 바꿔야 한다.
  - npm 서버는 이미지의 Node 판에 묶인다. `typescript-language-server` 는 `typescript` 를 따로 깔아야 한다(그 README).
  - 이미지가 커진다. 얼마나 커지는지는 재지 않았다. A4 의 이미지 빌드가 잰다.
  - remote_ssh endpoint 의 서버와 그 판은 운영자가 깔고 맞춘다(D8). 이미지와 판이 다를 수 있다.
- **`Stdio_request` 의 OpenSSH `Observe`·`Guest_local`.** `prepare` 는 `private_home` 없이 둘 다 받는다(§1.5). 지금 부르는 곳(media reader)과 이 RFC 는 Effect 만 쓴다. `prepare` 를 고칠지는 이 RFC 밖이다.

## 6. 미래 IDE 가 붙는 자리

| 길 | 지금 | 미래 클라이언트가 쓰는 뜻 | 이 RFC 에서 |
|---|---|---|---|
| `GET /api/v1/lsp/question` | 클라이언트 0 | TUI·네이티브 에디터가 질문 하나를 묻는다. Keeper 도구와 같은 길이다 | `keeper=` 를 sandbox 로, `CanAdmin`(D5·D6) |
| `/api/v1/ide/lsp` | 클라이언트 0 | 에디터 세션 하나. 문서 동기화, completion 같은 편집기 기능 | 권한·토큰·기한·취소·sandbox(D4~D6) |
| `GET /api/v1/ide/events` (`Public_read`) | 클라이언트 0. 웹 IDE 가 썼다 | Keeper 작업을 에디터에 비춘다(헌법 로드맵 「IDE」) | 바꾸지 않는다 |
| `GET /api/v1/ide/file-activity` (`CanAdmin`) | 클라이언트 0. 옛 TUI 가 썼다 | 파일마다 Keeper 의 변경을 비춘다 | 바꾸지 않는다 |
| `GET /api/v1/ide/presence` (`Public_read`) | 클라이언트 0 | 누가 어디를 보고 있는지 | 바꾸지 않는다 |
| `POST /api/v1/ide/asks` (`CanAdmin`) | 클라이언트 0. `created_by = ide` Task 는 4,011건 중 0건 | 에디터에서 일을 맡긴다 | 바꾸지 않는다 |
| `GET /api/v1/ide/repository-activity` (`CanAdmin`) | TUI Infra > Repos, 대시보드 | 그대로 | 바꾸지 않는다 |

- 이 REST 계약은 #41416 에서 에디터 확장용 M1 으로 시작했다. 그 계약 문서(`IDE-CONSUMER.md`)는 #53438 이 지웠다.
- TUI Infra > Code 는 LSP 를 쓰지 않는다. `workspace/*` 와 `git/*` 만 쓴다.
- 규칙을 하나 둔다. 미래 IDE 클라이언트의 RFC 가 위의 각 길을 쓸지 정한다. 쓰지 않기로 한 길은 그 RFC 에서 지운다(§9 5, 운영자 결정).

## 7. 하지 않는 것

- Keeper 도구에 completion·formatting·rename 을 더하지 않는다. 질문은 셋 그대로다(`lsp_questions.mli:1-5`).
- Keeper 가 언어 서버를 깔게 하지 않는다. microVM rootfs 는 읽기 전용이다.
- 턴을 넘어 사는 언어 서버를 두지 않는다.
- REST 와 proxy 가 microVM guest 를 켜지 않는다(D6).
- IDE REST 다섯 길은 바꾸지 않는다(§6).

## 8. 층

두 stack 으로 나눈다. Stack A 는 Keeper 길이고, Stack B 는 proxy·REST 다. B3 는 A2 뒤에 온다.

Stack B 의 순서는 B1 → B3 → B5 다. B2 는 B4 와 같이 클라이언트가 생길 때 올린다.

- B5 뒤 B4 전에는 proxy 가 모든 연결을 typed 오류로 거절한다. `repo_id`·project 는 D6 이, `keeper=` 는 B4 가 없어서 거절된다.
- 중계할 요청이 없으니 B2 의 기한과 취소는 그동안 쓰이지 않는다. 그래서 B2 는 B4 와 같이 간다.
- B1 은 먼저 한다. 지금 이 경로는 Worker 토큰으로 호스트에 서버를 띄운다(§1.4). B5 전까지 그 길을 막는다.

| 층 | 한 일 | 확인 |
|---|---|---|
| 0 (끝남) | router 가 서버 요청을 응답과 나눠 읽고 답한다(#55817) | 병합됨. 그 PR 의 시험 |
| A1 | `lsp_process` 가 호스트 프로세스 대신 「서버 stdin·stdout·끝내기」를 든다. 세션 종류와 실패 종류(D2)는 합타입이다. 동작은 그대로다 | type-check. hosted Test 의 `test_lsp_workspace_pool`·`test_lsp_message_router`·`test_lsp_process_manager`·`test_server_ide_lsp_proxy` 통과 |
| A2 | sandbox 세션: `Stdio_request` 하나로 서버 하나를 열고 질문 하나를 묻는다(D1·D2). 상자는 Effect 로 못 박는다 | `test_keeper_sandbox_remote_stdio.ml` 처럼 실제 shim 과 로컬 carrier 로 가짜 언어 서버를 돌린다. definition 답이 온다. `workspace/configuration` 서버 요청에 답한다. 답하지 않는 가짜 서버는 budget 뒤 `Session_budget_expired` 를, 먼저 끝나는 가짜 서버는 `Server_exited` 를 받는다. Python `references` 는 가짜 서버가 그 버전의 `publishDiagnostics` 를 보낸 뒤에만 묻는다(`Versioned_diagnostics`). 돌아온 뒤 서버 프로세스가 없고 semaphore 가 풀린다 |
| A3 | `keeper_code_query` 가 Read 의 경로 해석, lease 전 backend 읽기, endpoint 쪽 `realpath`, A2 세션, Gate(D3·D7)를 쓴다. dispatch 가 `turn_sandbox_factory` 를 받는다. Docker 는 typed 거절. `keeper_agent_run.ml:755` 의 묶음을 지운다. Python 마커에 `.git` 을 더하고, Markdown·Bash·JSON·YAML·C# 의 root 규칙을 `.git` 마커로 바꾼다(`lsp_process_manager.ml:156`, `:166`, D8). 쓰는 언어가 없어진 `Boundary_root` 를 지운다 | 선행 조건: §9 「남은 질문」 1 로 고른 길이 A3 전에 들어가서, `base`·`ocaml` guest 가 모두 Effect 상자를 만든다. (a)·(b) 를 고르면 A4 의 그 이미지 일을 A3 앞으로 당긴다. endpoint 쪽 절대 경로와 상대 경로가 같은 파일로 풀리는 시험. Python 마커가 없는 checkout 에서 가장 가까운 `.git`(디렉터리와 worktree 의 파일 둘 다)이 root 로 잡히고, 그보다 가까운 `pyproject.toml` 이 있으면 그것이 root 인 시험. 다섯 언어(Markdown·Bash·JSON·YAML·C#)마다 가장 가까운 `.git`(디렉터리와 worktree 의 파일 둘 다)이 root 로 잡히고, Keeper root 까지 `.git` 이 없으면 Python 과 같이 `No_project_root` 로 거절되는 시험. 마커도 `.git` 도 없는 Python 파일이 거절되는 시험. `test_a_boundary_rooted_language_is_rooted_at_the_boundary` 를 「`.git` 없는 YAML 파일은 `No_project_root`」로 뒤집는다. `rg Boundary_root lib test` 0건. `max_concurrent_sessions = 1` endpoint 에서 질문이 끝나는 시험. Gate 가 미루면 approval id 가 돌아오고, 승인 뒤 host replay 로 답이 오며, 거절로 끝나면 Keeper 가 답을 받는 시험. Docker 메타가 거절 이유를 받는 시험. 실행 파일이 없는 서버는 세션을 열지 않고 `Server_unavailable` 을 받고, 답에 언어·실행 파일·이미지 이름(microVM) 또는 endpoint 안내(remote_ssh)가 실리는 시험. `#!/usr/bin/env node` 로 시작하는 가짜 서버가 있고 `node` 가 없을 때도 세션을 열지 않고 `Server_unavailable` 에 interpreter 이름이 실리는 시험. `#!/usr/bin/env -S LSP_MODE=stdio /bin/sh` 처럼 옵션과 환경 대입이 있는 줄에서 명령 `/bin/sh` 를 찾는 시험. `PATH=` 대입이 있는 줄은 그 PATH 로 명령을 찾는 시험. 명령을 정할 수 없는 줄은 「interpreter 를 확인하지 못함」으로 세션을 열고 도구 결과에 그 표시가 남는 시험. 이미지 이름이 `base` 가 아닌 서버 없는 이미지도 같은 답을 받는 시험. `rg Lsp_turn_pool lib/keeper` 0건 |
| A4 | D8 의 실행 파일 여덟을 언어 이미지(`ocaml`)에 넣는다. `base` 에는 넣지 않는다(§9 6) | `ocaml` 이미지의 빌드가 CI 에서 돈다. 지금 `sandbox-image.yml` 은 `base` 만 빌드한다(`.github/workflows/sandbox-image.yml:24-27`). 그래서 이 workflow 에 `ocaml` 을 더한다. 이 workflow 는 손으로만 돌고(`workflow_dispatch`, `:3-4`) amd64 와 arm64 로 빌드한다(`:13-17`). 빌드한 이미지 안에서 D8 의 실행 파일 여덟과 `node` 가 모두 찾아진다. 찾는 조건은 guest shim 과 같다: `env -i PATH="<microVM payload path>"` 로 PATH 하나만 두고, 계정 없는 uid 60123 으로 `command -v` 를 돌린다(그 uid 는 `sandbox-images/ocaml/Dockerfile:150-153` 이 쓰는 값이다). microVM payload path 는 호스트 전체의 설정 하나이고, 기본값은 `/home/opam/.opam/5.5/bin:/usr/local/bin:/usr/bin:/bin` 이다(`lib/config/env_config_sandbox.ml:330-338`). 이 값이 guest shim 설정의 `path=` 가 된다(`lib/keeper/keeper_sandbox_microvm_shim.ml:154-161`). 그래서 여덟과 `node` 는 이 경로 안에 있어야 한다: marksman 은 `/usr/local/bin`, ocamllsp 는 5.5 switch 의 `bin`, npm 서버는 npm 전역 설치의 bin 디렉터리가 이 경로 안이어야 한다. 이미지 ENV 의 PATH(`:125-132`)로만 찾아지는 것은 통과가 아니다. `Dockerfile:150-153` 의 `dune` 확인은 이 조건이 아니다. 그 줄은 이미지 ENV 를 쓰는 `opam exec` 이다. 운영 확인: 새 이미지로 뜬 Keeper 가 §2-1 의 질문에 답한다. 이것이 빈 환경과 Effect 상자에서 서버가 도는지(D1)를 처음 잰다. `base` guest 에서도 D3 의 backend 명령이 실제로 돌고, 질문이 `Server_unavailable` 로 끝난다(§2-1). sandbox 실패로 끝나면 통과가 아니다 |
| A5 (실측, PR 아님) | A3·A4 뒤, 새 `ocaml` 이미지로 뜬 Keeper 에서 언어마다 첫 질문의 걸린 시간과 서버의 가장 큰 RSS 를 잰다. 중심은 pyright 의 첫 분석이 세션 budget(`Io`) 안에 끝나는지다 | 운영자가 Keeper 에게 질문을 시킨다. Gate 가 켜진 실제 길이다. 시간은 D2 대로 Gate 를 기다린 시간과 세션 시간을 나눠 적는다. Python 은 masc checkout 의 `.py` 파일 하나에 `definition` 과 `references` 를 묻는다. A3 의 `.git` 마커 변경 전에는 root 가 잡히지 않아 잴 수 없다(D8). D8 의 언어별 호출 표에 있는 다른 언어도 파일 하나씩 `definition` 을 묻는다. 걸린 시간, 실패 종류(D2), 가장 큰 RSS 를 적는다. `Session_budget_expired` 가 나오면 budget 을 어떻게 할지 따로 정한다. 이 값이 D6 의 「질문마다 띄우는 비용」과 메모리 크기다. A5 는 remote_ssh endpoint 에 운영자가 깐 서버를 재지 않는다. 그 판은 이미지와 다를 수 있다(§5). 그 값은 첫 주 기록(§2-4)의 걸린 시간으로 본다. masc 의 `.py` 312개로 잰 값은 더 큰 저장소의 값을 말하지 않는다 |
| B1 | proxy·`lsp/question` 권한을 `CanAdmin` 으로 올리고 쿼리 토큰으로 들어오는 길을 지운다(D5) | 헤더 없이 `?token=` 만 붙인 upgrade 가 401 을 받는다. Worker 토큰의 upgrade 가 403 을 받는다. `test_server_login_http.ml` 의 감지기 행(`request_carries_query_credential`)은 그대로 `true` 다 |
| B2 | proxy 의 중계 요청마다 30초 기한, 기한 뒤 `$/cancelRequest` 와 `RequestFailed`, 클라이언트 취소의 id 변환(D4) | 답하지 않는 가짜 서버로 mock clock 30초 뒤 오류 답. 늦은 답은 클라이언트에 가지 않는다. 클라이언트가 보낸 취소가 router id 로 서버에 닿는다. 답하지 않는 요청 4개 뒤에도 `masc/lspStatus` 가 답한다 |
| B3 | `lsp/question` 의 `keeper=` 를 A2 세션으로 묻는다. microVM 은 `attached_guest_endpoint`. `Lsp_turn_pool` 모듈을 지운다 | A2 시험을 REST 핸들러로 다시 돌린다. 꺼진 guest 는 typed 거절이고 guest 를 켜지 않는다. `rg Lsp_turn_pool lib test` 0건 |
| B4 | proxy 의 `keeper=` 연결을 sandbox 세션으로 연다. 클라이언트가 생길 때까지 미룬다(§9 4) | 연결 하나에 언어 둘이 세션 둘을 연다. 연결이 닫히면 둘 다 끝나고 semaphore 가 풀린다. `didOpen` 뒤 `definition` 이 endpoint 트리의 위치를 돌려준다 |
| B5 | 호스트 갈래를 지운다(D6) | `rg 'Lsp_process_manager.spawn' lib/server lib/lsp_client` 가 sandbox 세션 안의 호출만 찾는다. `server_ide_lsp_proxy.ml` 에 `state.Mcp_server.proc_mgr` 가 없다. `redirecting_variables_of_language` 가 없다. `repo_id` 연결과, B4 전의 `keeper=` 연결이 각각 typed 오류를 받는다 |

- 운영 확인은 PR 이 아니다. A4 이미지를 다시 만들고 Keeper 가 새 이미지로 뜬 뒤 A5 와 §2 를 잰다.
- B4 는 클라이언트가 생길 때까지 미룬다. 그동안 proxy 는 `keeper=` 의 endpoint Keeper 연결을 typed 오류로 거절한다. 지금처럼 비어 있는 호스트 폴더에서 서버를 띄우지 않는다.

## 9. 정한 것(2026-11-30·12-01)

운영자가 2026-11-30 에 1~5 를, 2026-12-01 에 6~8 을 답했다. 9 는 같은 날 두 번째 답이다. 리뷰가 Python 과 같은 문제를 다섯 언어에서 찾은 뒤에 받았다. 결정마다의 기록은 PR #55897 본문의 「운영자 결정 기록」에 있다.

1. **언어: 가리지 않는다(D8).** 운영자의 말은 「언어를 구별하지 말고 전체를 해야 하는 거 아닌지」였다.
   - 첫 언어 하나를 고르지 않는다. Keeper 가 실제로 다루는 언어의 서버 여덟을 깐다(D8 의 언어별 호출 표).
   - OCaml 전용인 §4 (c5) 는 고르지 않는다.
   - pyright 첫 분석이 세션 budget 안에 끝나는지는 A5 에서 잰다. 8 의 변경(A3) 뒤에 잴 수 있다.
2. **호스트 트리의 언어 서버: 없앤다(D6, B5).** 서버가 여러 개 뜨는 일은 D6 에 적었다. 수는 endpoint semaphore 가 막는다. 메모리가 모자라면 sandbox 커널이 프로세스를 죽이고, 질문은 `Server_exited` 로 끝난다.
3. **Gate: 질문마다 부른다(D7).** 첫 주에 judge 호출 수를 센다(§2-4).
4. **proxy 의 sandbox 세션 budget: 클라이언트가 생길 때까지 미룬다(B4).** 그때 정할 것은 이렇다.
   - shim 은 끝이 있는 값을 요구한다. 값이 끝나면 서버가 내려간다. proxy 는 지금처럼 `masc/lspStatus` 로 알린 뒤 다음 요청에서 다시 띄운다.
   - 다시 뜬 서버는 열린 문서를 모른다. proxy 는 열린 문서를 기억하지 않는다. 클라이언트가 `didOpen` 을 다시 보내야 하고, 그 신호를 `masc/lspStatus` 에 실어야 한다.
5. **클라이언트 없는 IDE REST 넷(`events`·`file-activity`·`presence`·`asks`): IDE 클라이언트 RFC 까지 둔다(§6).** 그 RFC 가 쓰지 않기로 한 길은 그때 지운다.
6. **이미지: 언어 이미지에만 넣는다(D8, A4).** 지금은 `ocaml` 이미지다. `base` 의 「언어 toolchain 을 넣지 않는다」는 약속은 그대로다.
   - 고르지 않은 길은 `base` 에도 넣기와 언어 서버 전용 이미지 만들기다.
   - `base` Keeper(지금 microVM 6명)의 질문은 `Server_unavailable` 로 끝나고, 답에 이유가 보인다(D8). 기본 설정에서 이 답이 나오려면 「남은 질문」 1 의 답이 먼저다.
7. **remote_ssh endpoint: 운영자가 직접 깐다(D8).** 깔 실행 파일 여덟과 `node`, `path=`·`read_roots=` 규칙, 확인 명령은 D8 에 있다. 깔리지 않은 endpoint 의 질문은 `Server_unavailable` 이다.
8. **Python root: 마커에 `.git` 을 더한다(D8, A3).** 다른 마커가 없으면 가장 가까운 checkout 이 root 다.
   - 고르지 않은 길은 지금처럼 두기(등록된 저장소에서 모두 거절)와 Keeper root 쓰기(상관없는 트리까지 답함)다.
9. **다섯 언어의 root: `.git` 하나를 마커로 쓴다(D8, A3, 2026-12-01 두 번째 답).** Markdown·Bash·JSON·YAML·C# 는 Keeper root 대신 가장 가까운 checkout 이 root 다. `.git` 이 없으면 Python 처럼 거절한다.
   - 8 을 받은 뒤 리뷰가 같은 이유(Keeper root 는 모든 clone 위다)를 이 다섯 언어에서 찾았고, 운영자가 따로 답했다.
   - 고르지 않은 길은 지금처럼 Keeper root 를 쓰기다.

### 남은 질문

1. **`base`·`ocaml` 두 이미지가 함께 Effect 상자를 만들게 하려면 무엇을 바꿀까(D8, A3 의 선행 조건).** 지금 guest shim 설정은 호스트에 하나다. 기본값의 `read_roots=` 인 `/home/opam/.opam` 이 `base` 에 없어서, `base` guest 의 Effect 요청은 모두 거절된다(D8). 고를 수 있는 길은 다섯이다.
   - (a) `base` 이미지에 빈 `/home/opam/.opam` 을 만든다.
     - 장점: 이미지 한 줄이다. 코드와 설정은 그대로다. A4 에서 같이 한다.
     - 단점: `base` 에 `ocaml` 이미지의 배치가 들어간다. 언어 이미지가 늘면 그 이미지의 읽기 root 를 모든 이미지가 가져야 한다. 기본값을 이미지 하나에 맞춰 잰 설정(`env_config_sandbox.ml:347-350`)의 뜻과도 어긋난다.
   - (b) `ocaml` 이미지의 opam root 를 시스템 읽기 root(`/opt`) 아래로 옮기고, payload path 기본값에서 `/home/opam/.opam` 을 뺀다. `read_roots=` 는 비게 된다.
     - 장점: 공유 설정 하나로 두 이미지가 맞는다. 이미지끼리 배치를 나누지 않는다.
     - 단점: 이미지 일만으로 끝나지 않는다. 기본 payload path 에서는 `guest_read_roots` 가 opam root 상수를 돌려준다(`env_config_sandbox.ml:328-331`, `:353-357`). 그래서 그 상수와 기본값 코드도 바꿔야 한다. 상수만 `/opt/…` 로 옮기면 `base` 에 그 디렉터리가 없어 같은 거절이 돌아온다. opam switch 는 옮길 수 없어 다시 깔아야 하고, `ocaml` Keeper 의 Execute 환경과 이미지 README 도 바뀐다.
   - (c) guest shim 설정을 이미지마다 쓴다. 카탈로그(`config/sandbox-images.toml`)가 이미지마다 `path=`·`read_roots=` 를 갖고, 호스트가 guest 에 그 이미지의 설정을 붙인다.
     - 장점: 「이미지가 자기 payload path 와 읽기 root 를 말한다」는 설정 주석의 뜻(`env_config_sandbox.ml:347-350`)과 맞는다. 언어 이미지가 늘어도 다른 이미지를 건드리지 않는다.
     - 단점: 하나의 공유 설정(`mcp_server.ml:1182-1186`, `keeper_microvm_shim_readiness.ml`)을 바꾸는 일이라 이 RFC 범위를 넘는다. 따로 RFC 가 필요하다.
   - (d) shim 이 없는 `read_roots=` 를 시스템 읽기 root 처럼 넘긴다.
     - 장점: 코드 몇 줄이다.
     - 단점: effect-mode RFC 가 일부러 정한 거절을 되돌린다(`exec_shim.ml:1122-1126`). toolchain 이 빠진 이미지가 「그 root 가 없다」가 아니라 「프로그램을 못 찾았다」로 보인다. 이 RFC 범위를 넘는다.
   - (e) 운영자가 `MASC_KEEPER_MICROVM_SHIM_READ_ROOTS=/home` 을 둔다. 적은 값이 기본값을 대신한다(`env_config_sandbox.ml:355`).
     - 장점: 코드도 이미지도 바꾸지 않는다. `/home` 은 두 이미지에 다 있다(`sandbox-images/base/Dockerfile:77`, `sandbox-images/ocaml/Dockerfile:137-138`). `path=` 의 `/home/opam/.opam/5.5/bin` 이 그 아래라 설정 검사를 통과한다(`exec_shim.ml:537-548`). `/home` 은 `remote_root=/masc-work` 나 쓰기 root 와 겹치지 않는다(`exec_shim.ml:484-509`, `lib/keeper/keeper_sandbox_microvm_base.ml:75`).
     - 단점: 모든 guest 의 Effect 상자가 `/home` 전체를 읽고 실행한다. 새 언어 이미지도 toolchain 을 `/home` 이나 시스템 읽기 root 아래에 둬야 한다.
   - 이 RFC 는 고르지 않는다. (a)·(e) 는 코드를 바꾸지 않는다. (b) 는 이미지와 기본값 코드를 같이 바꾼다. (c)·(d) 는 다른 RFC 의 일이다.
   - 어느 길이든 확인은 같다. `base` guest 에서 D3 의 backend 명령이 돌고 질문이 `Server_unavailable` 로 끝난다. `ocaml` guest 에서는 실행 파일 여덟과 `node` 가 찾아진다(§2-1, A4).

## 출처

- 운영자 결정(2026-11-30, 2026-12-01 두 번): 공개 링크가 없는 대화에서 받았다. 결정마다 한 줄씩 PR #55897 본문의 「운영자 결정 기록」에 적었다.
- coreutils `env` 문서(`doc/coreutils.texi` 의 「env invocation」, GitHub `coreutils/coreutils` 기본 가지, 2026-12-01 확인). 옵션과 `NAME=VALUE` 가 명령보다 앞에 온다. `-S` 는 문자열을 따옴표·`\` 규칙으로 나누고 `${VARNAME}` 을 펼친다. 옵션 표는 `src/env.c` 의 `shortopts`(`+a:C:iS:u:v0`)와 `longopts` 다. 홀로 선 `-` 는 `-i` 와 같다.
- LSP 3.17 명세, https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/ (2026-11-30 확인). Header Part(Content-Length), Cancellation Support(「A request that got canceled still needs to return from the server」), Initialize Request, Shutdown Request, Exit Notification, ErrorCodes(`RequestFailed` -32803), Implementation Considerations(stdio·pipe·socket·node-ipc).
- RFC 6750 §2.3, https://www.rfc-editor.org/rfc/rfc6750#section-2.3 (2026-11-30 확인).
- rust-analyzer 설정 문서, https://rust-analyzer.github.io/book/configuration.html (2026-11-30 확인).
- ocaml-lsp README, https://github.com/ocaml/ocaml-lsp (2026-11-30 확인). 패키지 `ocaml-lsp-server`, 실행 파일 `ocamllsp`, switch 마다 설치.
- Merlin `doc/dev/PROTOCOL.md`, https://github.com/ocaml/merlin/blob/main/doc/dev/PROTOCOL.md (2026-11-30 확인). `single` 모드, `locate`·`type-enclosing`·`document`·`occurrences -scope <buffer|project>`.
- typescript-language-server README, https://github.com/typescript-language-server/typescript-language-server (2026-11-30 확인). `--stdio` 는 필수 옵션. 설치는 `npm install -g typescript-language-server typescript`.
- bash-language-server README, https://github.com/bash-lsp/bash-language-server (2026-11-30 확인). `npm i -g bash-language-server`, `shellcheck` 가 있으면 진단.
- vscode-langservers-extracted README, https://github.com/hrsh7th/vscode-langservers-extracted (2026-11-30 확인). `npm i -g vscode-langservers-extracted`.
- yaml-language-server README, https://github.com/redhat-developer/yaml-language-server (2026-11-30 확인). `npm install -g yaml-language-server`.
- marksman README, https://github.com/artempyanykh/marksman (2026-11-30 확인). OS 마다 단일 바이너리. 최신 release(2026-02-08) 자산에 `marksman-linux-arm64`·`marksman-linux-x64` 가 있다(GitHub releases API, 2026-12-01 확인). 파일을 넘는 참조는 저장소 root(`.marksman.toml` 이나 git 저장소)가 있어야 한다.
- clangd 설치 문서, https://clangd.llvm.org/installation (2026-11-30 확인). 배포판 패키지로 깐다. `compile_commands.json` 이나 `compile_flags.txt` 로 build flag 를 받는다.
- pyright `package.json`, https://github.com/microsoft/pyright/blob/main/packages/pyright/package.json (2026-11-30 확인). 실행 파일 `pyright-langserver`.
- pyright 설정 문서, https://github.com/microsoft/pyright/blob/main/docs/configuration.md (2026-12-01 확인). `exclude` 기본값에 `**/node_modules`, `**/__pycache__`, `**/.*`(숨은 디렉터리)가 든다.
- npm 서버 다섯의 실행 파일 첫 줄(각 GitHub 저장소의 기본 가지, 2026-12-01 확인). 모두 `#!/usr/bin/env node` 다. pyright `packages/pyright/langserver.index.js`, bash-language-server `server/src/cli.ts`(bin 은 `out/cli.js`), typescript-language-server `rollup.config.ts` 의 `banner`(bin 은 `lib/cli.mjs`), vscode-langservers-extracted `bin/vscode-json-language-server`, yaml-language-server `bin/yaml-language-server`.
