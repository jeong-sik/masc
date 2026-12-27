---
rfc: "before-the-first-invite-an-outsider-reads-only-what-was-chosen"
title: "첫 초대 전에, 바깥 사람은 운영자가 고른 것만 읽게 한다"
status: Draft
created: 2026-12-03
updated: 2026-12-26
author: claude
related: []
---

# 첫 초대 전에, 바깥 사람은 운영자가 고른 것만 읽게 한다 (before-the-first-invite-an-outsider-reads-only-what-was-chosen)

- 통합 RBAC(#56520~#56530, 2026-12-02 병합) 뒤에 사람이 읽을 수 있는 범위를 재서 적고, 「고른 것만 읽기」를 어디에 둘지 정한다.
- 이 RFC 는 코드를 바꾸지 않는다. 사람을 `~/me` 서버에 들이기 전에 무엇이 서 있어야 하는지를 적는다.
- 사용자가 2026-12-03 에 정했다. 「일단 좁은 읽기는 rfc 로 하고」, 「일단 열어두고 차차 올바르게 계정하고 마이그레이션 하는걸로」.

## 읽기 전에 — 말의 뜻

| 말 | 뜻 |
|---|---|
| 운영자 | 서버를 띄운 사람. 코드의 `Admin`. `~/me` 서버에는 `Local_operator` 하나가 있다 |
| 구성원 | 로그인했고 Admin 도 Player 도 아닌 사람. 코드의 `Worker`. Service 자격도 `role_of` 로 `Worker` 다 |
| 손님 | `Player`. 공유 기계만 하고, 권한은 `CanPlayMachine` 하나다. 만료되는 토큰(주체는 Service 이고 인증할 때 역할을 `Player` 로 정한다)이나 `player` 초대로 가입한 사람이다 |
| 작업 폴더 | 서버의 base path. `~/me` 서버에서는 `~/me` 전체다 |
| 문 | 라우터가 핸들러를 부르기 전에 하는 권한 검사. 등록한 접근 종류(`Public_read`, `Permission` 등)가 정한다. `Always_public` 과 `Self_authenticated` 로 등록한 경로에는 문이 없다. 앞의 것은 아무도 판정하지 않고, 뒤의 것은 핸들러가 판정한다(`lib/http_server_eio.ml` `wrapped`, 소스) |
| 고른 것 | 운영자가 읽어도 된다고 따로 적은 것 |
| 실측 | 서버를 불러서 얻은 값 |
| 소스 | main `997c288d9f51` 의 코드를 읽어서 얻은 값. 실행하지 않았다. §1.6~§1.9 는 main `30f433a6fcb6` 에서, §1.10 은 main `6ae52616089` 에서 읽었다 |
| lane | 서버에 붙이는 도구의 통로. 이 RFC 에서는 브라우저 lane 하나를 말한다 |
| Add-on | lane 에 붙는 패키지. 운영자가 `lane-addons/` 의 선언 파일로 켠다 |
| task space | ego lite 가 Add-on 에 열어 주는 탭 묶음. 운영자의 ego 프로필 쿠키를 같이 쓴다(`lib/browser_capabilities.ml` 의 도구 설명) |

## 0. 요약

- 지금 `~/me` 서버에는 구성원(Member)이 없다. 로그인 방법은 `local_operator` 와 GitHub 둘이다(§1.1, 실측). 원장에 든 사람 둘은 모두 운영자 본인이다. 초대도 allowlist 항목도 없는 GitHub 계정은 로그인 끝에서 403 을 받는다(소스). 그래서 지금의 읽기 범위는 노출이 아니다.
- 구성원이 한 명 들어오면 GET 147개를 부른다. 그 가운데 137개가 `CanReadState` 를 요구하고, 작업 폴더의 파일과 git 이력 11개 경로가 여기에 든다(소스). 막는 것은 이름 다섯 가지뿐이다. 격리한 scratch 서버에서 Service 자격이 `memory/private.md` 를 읽었다(실측, §1.4). 그 자격은 `role_of` 가 `Worker` 로 판정한다(소스). `~/me` 의 `common/user-info.md` 와 `memory/` 도 같은 처지다(소스).
- 실수로 보이지 않는다. #56525 본문이 `/api/v1/workspace/*` 를 `Workspace_read` 로 그대로 둔다고 적는다. 이유는 적지 않는다. 팀 workspace 에서 구성원이 파일과 diff 를 보는 일에는 맞아 보인다. 개인 기록이 든 `~/me` 에 구성원을 들이면 같은 설정이 노출이 된다.
- 운영자가 고른 것만 읽는 길은 artifact 공유 하나뿐이다. 같은 스택의 #56529 는 같은 뜻의 역할(`Reader`, `CanReadShared`)을 지웠다.
- 제안: 지금은 아무것도 만들지 않는다. 바깥 사람에게 보여 줄 것이 생기면 artifact 공유나 별도 workspace 로 한다. `~/me` 안에 토큰을 가진 바깥 사람을 들여야 할 때만 `Viewer` 를 만든다(§4).
- ego lane 을 setup 이 쓰는 빈 `sources` 로 이은 서버에서는 `Worker` 자격이 lane 공간의 탭을 읽고 옮긴다(§1.6). 그 탭은 운영자의 ego 프로필 쿠키로 열린다. scratch 서버에서 읽어 본 페이지는 빈 탭과 `/health` 뿐이다. `masc_browser_act` 에는 프로필 전체의 쿠키를 바꾸는 동작이 있다(소스, 부르지 않았다).
- 살아 있는 Admin 세션 쿠키가 lane 탭에 실리면 `Worker` 가 Admin 전용 읽기까지 닿을 수 있다. 재지 않았다(§1.8).
- 기억 큐레이터는 Keeper 들의 기억을 읽어 분류하는 작업이다. 서버는 시작할 때 workspace 기억 큐레이터를 켜고, 이 큐레이터는 주인을 가리지 않고 모든 Keeper 의 기억을 읽는다(소스, §1.8). 큐레이터용 runtime 표가 있어야 분류한다.
- 분류한 결과는 Dashboard GET(`/api/v1/dashboard/workspace-memory-ledger`, `CanReadState`)로 온다(소스). `/mcp` 의 `claims` resource 도 World Memory 저장소 파일이 없는 동안에는 같은 원장의 claim 글을 읽는다(§1.8). 구성원의 Keeper 가 읽는 길은 읽지 않았다.
- 바깥에서는 운영자의 공개 호스트(`[transport] http_base_url` 의 호스트)의 모든 경로가 서버에 닿는다. 이 호스트에서 터널은 경로를 거르지 않고, 막는 것은 경로마다 서버가 요구하는 자격이다(§1.7). 개발용 호스트는 `/mcp` 만 같은 서버로 보낸다. E 는 지금 바깥에서 쓰인다. D 는 그 workspace 의 호스트를 터널에 더해야 한다.
- scratch 서버의 `/mcp` 에서 `Worker`(Service 자격)는 `status`·`tasks`·`who`·`messages`·`events`·wiki resource 와 World Memory resource(변경 이력은 뺀다)를 읽었고, `masc_wiki_*` 도구로 wiki 를 읽고 썼다. `claims` resource 는 World Memory 저장소 파일이 있으면 저장소를, 없으면 원장을 읽는다(소스). 원장을 읽을 때 `Worker` 는 claim 글과 충돌 설명, 뒷받침한 Keeper 이름을 받는다(§1.8). scratch 서버는 저장소가 생긴 뒤에 쟀고 저장소 쪽을 읽었다(`backend` 가 `sqlite_wal_mvcc`, 실측). `tools/list` 의 62개는 호출 범위가 아니다(실측, §1.7).
- 같은 설치 바이너리로 띄운 두 번째 scratch 서버에서 `Worker` 는 Board 도 `/mcp` 로 읽고 썼다. 글쓴이는 인자가 아니라 자격 이름으로 기록됐고, 투표는 인자 `voter` 를 바꿔도 한 번만 셌다. `masc_board_delete` 는 거절됐다(실측, §1.7). `keeper_artifact_publish`·`keeper_artifact_read`·`keeper_artifact_draft` 는 `/mcp` 에서 거절된다(실측, §1.7).
- 설치 바이너리로 띄운 셋째 scratch 서버(새 작업 폴더, 127.0.0.1:18953)에서는 계정 둘이 한 작업 폴더를 쓰는 모습을 쟀다. 새 작업 폴더의 첫 부팅이 로컬 operator 를 만들었다. 그 operator 로 로그인한 세션(이하 운영자 세션)과 Service 자격(`Worker`)이 Board 글과 wiki 페이지를 서로 읽었다(실측, §1.9).
- artifact 는 운영자가 올려 공유를 켜면 자격 없는 GET 이 200 이고, 끄면 다시 401 이다. Service 자격은 공유된 것도 403 이라서, 링크를 읽는 쪽이 Service 자격을 붙이면 안 된다(실측, §1.9). publish 응답의 `url` 은 dashboard 의 artifact 상세 주소이고 로그인한 구성원만 연다(소스, §1.9).
- 구성원이 읽는 것을 계정 서버에서 쟀다. Google 로 가입한 구성원(`Worker`)이 읽기 전용 PAT 로 읽기 19곳을 불렀다. 운영자 세션이 200 으로 읽는 18곳 가운데 16곳을 200 으로 읽고, 공유를 켜지 않은 artifact 도 읽는다. 못 읽는 둘(`/api/v1/auth/invites`, `/api/v1/auth/members`)은 세션 쿠키가 있어야 하는 경로라서 PAT 는 401 이다. 자격 없이 부르면 19곳 모두 401 이다. `/mcp` 는 세션을 열고(`Mcp-Session-Id`) `tools/list` 71개를 받는다. 읽는 도구 여섯은 불러지고 `masc_my_keepers`·`masc_my_runtimes` 는 PAT 의 scope 로 거절된다(실측, §1.10).
- 사용자가 정할 것은 §6 에 넷이다. 1번은 2026-12-03 에 정해졌다(필요가 보일 때 연다).

## 1. 지금

2026-12-03 에 main `997c288d9f51` 의 소스와 `~/me` 서버(0.83.26, 127.0.0.1:8935)로 쟀다.
역할 표는 `permissions_for_role` 에서 읽었다. 경로 표는 `Server_route` 등록 호출 411곳(파일 53개)을 읽는 스크립트로 만들었다. 서버는 `curl` 로 불러 상태 코드만 봤다. 스크립트와 결과는 PR 본문에 있다.
코드를 읽은 값은 먼저 main `a406ec48061b` 에서 읽었다. 그 뒤 main 이 23 commit 움직여서, 이름을 적은 `.ml`·`.mli` 20개가 바뀌었는지 `git diff` 로 확인했다. 바뀐 것은 `lib/server/server_ide_lsp_proxy.ml` 하나이고, 언어 서버 요청 실패를 문자열 대신 타입으로 나눈 줄이라 이 RFC 의 주장과 닿지 않는다. 같은 구간에 등록 3행이 더해졌다(`/api/v1/music/*`).
§1.6 과 §1.7 은 이 RFC 를 병합한 뒤(main `b2ac3bc6814f`) 같은 날 더 쟀다. §1.9 는 그 뒤에 쟀다. §1.6~§1.9 와 §6 의 4 가 경로로 적은 소스 파일은 main `30f433a6fcb6` 에서 읽었다. 그 가운데 `lib/` 아래 43개는 고정점과 이 main 사이에서 바뀌지 않았다(`git diff --name-status`). 고정점 뒤에 #56669 가 더한 파일은 `bin/masc_cli_dashboard.ml`, `lib/auth/local_login_link.ml` 이고, 고친 파일은 `lib/auth/login_routes.ml` 이다.

### 1.1 역할과 로그인

- 역할은 셋이다. `Admin` 은 권한 열 개를 모두 갖는다. `Worker` 는 `CanInit`·`CanReset`·`CanAdmin` 만 빼고 갖는다. `Player` 는 `CanPlayMachine` 하나다(`lib/types/types_auth.ml`, 소스).
- 사람의 역할은 주체 상태로 정한다. Admin 표시가 있으면 `Admin`, Player 표시가 있으면 `Player`, 아니면 `Worker` 다. Service 주체는 `role_of` 로 `Worker` 다. 손님 토큰만 주체가 Service 인 채로 인증할 때 역할을 `Player` 로 직접 정한다(`lib/auth_gate.ml`, 소스).
- Member 는 allowlist 에 올린 사람의 첫 로그인으로 생긴다(`lib/auth/authz_types.mli`, 소스). 초대로도 생긴다. 초대는 역할을 `member`·`admin`·`player` 중에서 고른다(`POST /api/v1/auth/invites`, `lib/auth/authz_invite_event.mli`, 소스). 가입할 때 묶는 identity 는 Google 이나 GitHub 다. `Local_operator` identity 는 서버가 시작할 때 자동으로 넣는다. OIDC 흐름과 allowlist 입력으로는 받지 않는다(`lib/auth/authz_external_identity.mli`, 소스). 이 identity 는 loopback 로그인(`POST /api/v1/auth/local-login`)으로 쓴다. 그래서 바깥 사람의 로그인은 OAuth 로 한다.
- `/health` 는 `account_mode: Multi_account` 와 `auth_methods: {google: false, github: true, local_operator: true}` 를 돌려준다(2026-12-18 실측). GitHub 로그인 클라이언트는 2026-12-15 에 인증 설정 `config.json` 에 들어갔다(파일 시각).
- 인증 원장(`authz.jsonl`)의 가입은 둘이다. 2026-12-03 의 `local_operator` 와 2026-12-07 의 GitHub 계정이다. 둘 다 Admin 초대로 들어왔고, 그 GitHub 계정은 운영자 본인이다. Member 는 없다(실측, 사건 종류와 provider 만 셌다).
- 초대도 allowlist 항목도 없는 GitHub 계정은 로그인 끝에서 403 이다(`Authz_login.Not_invited` → `login_failure`, 소스). 그래서 지금은 운영자 말고는 들어올 수 없다.
- 옛 형식의 bearer 로 `POST /mcp` 를 부르면 `401 multi-account mode refuses a legacy bearer` 가 온다(실측).

### 1.2 구성원이 읽는 경로

등록은 415행이다. `dos` 의 호출 하나가 POST 경로 넷을, `/graphql` 의 `add` 하나가 GET·POST 둘을 등록해서 호출 411곳이 415행이 된다. 같은 method·경로를 두 번 등록한 것이 10쌍이다. 공개 GET 9개는 두 파일이 등록하고, `POST /mcp` 는 `Mcp_transport`(MCP 전송)와 `Person_mcp`(사람의 MCP)로 등록한다. 요청은 뒤에 등록한 쪽이 받는다(`Http.Router` 의 `add_to_method_routes`, 계정 서버는 `add_routes_of_people` 를 뒤에 붙인다, 소스). 표는 등록한 행을 모두 센다. GET 246행은 고유 경로 237개다.

| 판정하는 곳 | 부를 수 있는 사람 | GET | POST | PUT | DELETE |
|---|---|---|---|---|---|
| 문 없음 | 자격 없음. `Always_public` 이라 핸들러가 자격을 보지 않는다. `/health` 만 자격을 보내면 다시 판정한다 | 23 | 0 | 0 | 0 |
| 문 | 자격 없음. 문이 `Nothing_needed` 라서 어떤 자격이든 문은 지난다. 공유 artifact 링크는 핸들러가 Service·Player 를 거절한다 | 8 | 0 | 0 | 0 |
| 문 | 손님 이상(공유 기계, `CanPlayMachine`) | 9 | 2 | 0 | 0 |
| 문 | 구성원 이상 | 138 | 10 | 0 | 0 |
| 문 | Admin 만 | 40 | 81 | 3 | 4 |
| 핸들러 | MCP 전송, keeper 하위 경로, websocket(아래 표) | 6 | 9 | 0 | 4 |
| 핸들러 | 로그인, OAuth, 브라우저 세션, 사람의 MCP(`POST /mcp`), 계정 이벤트 스트림 | 16 | 17 | 1 | 6 |
| 문(도구 정책) | 도구마다 다르다(`Tool_catalog` 의 `required_permission`) | 6 | 32 | 0 | 0 |

구성원이 부르는 GET 은 손님 이상 9개와 구성원 이상 138개를 합친 147개다. 138개 가운데 137개가 `CanReadState` 를, 1개(`/api/v1/lsp/question`)가 `CanBroadcast` 를 요구한다. 손님은 공유 기계의 GET 9개와 POST 2개(`/api/v1/play/room`, `/api/v1/play/session`)를 부른다. 손님은 `/mcp/play` 의 POST·DELETE 도 부른다. 핸들러가 `CanPlayMachine` 을 요구한다(소스).

핸들러가 판정하는 첫 묶음 19행은 라우터가 핸들러를 그대로 부르고(`wrapped` 의 `Self_authenticated _ -> handler`) 핸들러가 `Auth_gate.decide` 로 판정한다. 각 핸들러가 요구하는 권한은 이렇다(소스).

| 경로 | 방법 | 핸들러가 요구하는 권한 | 읽은 곳 |
|---|---|---|---|
| `/mcp` | GET·POST·DELETE | `Read_auth`(`CanReadState`) | `server_routes_http_common.ml` `mcp_profile_access` 의 `Full` |
| `/mcp/managed` | POST·DELETE | `Read_auth` | 같은 곳 `Managed_agent` |
| `/mcp/operator` | GET·POST·DELETE | `CanAdmin` | 같은 곳 `Operator_remote` |
| `/mcp/play` | POST·DELETE | `CanPlayMachine` | 같은 곳 `Seat` |
| `/ag-ui/events`, `/events/presence` | GET | `Read_auth` | 같은 파일 `handle_ag_ui_events`, `handle_presence_events` |
| `/api/v1/ide/lsp` | GET(websocket) | `CanBroadcast` | `server_ide_lsp_proxy.ml` |
| `/api/v1/keepers/` 하위 | GET 1, POST 5 | 이름이 정해진 POST 넷은 `Read_auth` 에 PAT 의 `Manage_own_keeper` 를 더 본다. 접두사 GET·POST 둘은 하위 경로마다 달라서 읽지 않았다 | `server_auth_gate_wrappers.ml` `with_keeper_body_mutation_auth` |

keeper 하위 경로의 래퍼 `with_keeper_subpath_auth` 는 범위가 `Operator_admin` 이면 `CanAdmin`, 아니면 `Read_auth` 를 본다(`server_auth_gate_wrappers.ml`, 소스). Person Keeper 는 주인만, Operator Keeper 는 Admin 만 통과한다고 코드 주석이 적는다. 주석에 적힌 것이고 실행하지 않았다.

구성원은 이 가운데 `/mcp/operator` 를 못 부르고 나머지는 핸들러의 첫 검사를 지난다. `/api/v1/keepers/` 하위는 안에서 더 가르는데 읽지 않았다. 그래서 이 19행을 147개에 넣지 않았다. `POST /mcp` 는 뒤에 등록한 `Person_mcp` 가 받고, 두 핸들러 모두 `handle_unified_post_mcp` 를 부른다(소스).

구성원이 부르는 GET 147개는 이렇게 나뉜다. 경로의 첫 조각으로 센 값이라 한 묶음에 여러 종류가 섞인다.

| 묶음 | 개수 |
|---|---|
| `/api/v1/dashboard` | 47 |
| `/api/v1/board` | 9 |
| `/api/v1/gate` | 8 |
| `/api/v1/lane-addons` | 7 |
| 경로를 상수로 적은 것(첨부, 미디어, 스트림, sub-board 상세 등) | 7 |
| `/api/v1/play`, `/api/v1/git` | 6, 6 |
| `/api/v1/workspace`, `/api/v1/wiki`, `/api/v1/keepers` | 5, 5, 5 |
| 나머지 28묶음 | 42 |

구성원이 부르는 POST 12개 가운데 7개는 읽기 권한(`CanReadState` 4, `Read_auth` 3)으로 등록돼 있다. browser lane 화면을 읽는 `read`·`scene`·`screenshot` 셋과 `/graphql` 이 들어 있다. 2개는 손님도 부른다(`CanPlayMachine`).

### 1.3 같이 쓰는 것

- Board: 읽는 사람 타입은 `Anonymous | Named | Operator | Workspace_member` 이다. HTTP 로 부르면 Admin 도 구성원도 `Workspace_member` 다. 지금 가르는 것은 받는 사람을 지정한 글(`Direct`) 하나다(`lib/board/board_access.mli`, 소스). 나머지 글은 구성원이 모두 읽는다.
- wiki: 5개 경로가 `CanReadState` 만 본다(소스). 글마다 읽는 사람을 가르는 곳은 경로 쪽에 없다. 저장소 쪽은 읽지 않았다.
- artifact: `/api/v1/published-artifacts/` 는 자격 없이 열린 경로다. 핸들러가 공유로 표시된 것만 자격 없이 내준다. 공유가 아닌 것은 자격이 없으면 401 이고 Human 구성원에게는 열린다. Service·Player 자격으로 부르면 공유된 것도 403 이다(`lib/server/server_routes_http_routes_published_artifacts.ml` `capability_read`, 소스). 링크만 가진 사람(자격 없음)은 공유된 것을 읽는다. 공유 표시는 artifact 마다 Admin 이 정한다(`POST /api/v1/published-artifact-shares`). 공유를 켜고 끄는 실측은 §1.9 에 있다.

### 1.4 작업 폴더와 git

- `GET /api/v1/workspace/{tree,files,children,search,file}` 5개와 `GET /api/v1/git/{branches,worktrees,status,blame,log,diff}` 6개는 `Public_read` 로 등록돼 `CanReadState` 를 요구한다. 구성원이 가진 권한이다. 쓰기(`POST /api/v1/workspace/file`)는 `CanAdmin` 이다(소스).
- 파일 경로의 조각 하나라도 아래 다섯 가지에 걸리면 거절한다. 대소문자는 구별하지 않는다. `..` 와 base path 밖으로 나가는 symlink 도 거절한다(`resolve_workspace_file`, 소스).
  - 이름이 `.git` 이거나 `.ssh` 인 것
  - `.masc` 나 `.env` 로 시작하는 것
  - 이름에 `credentials` 가 든 것
- 내용 검색은 git 으로 찾은 줄마다 같은 규칙으로 파일을 다시 검증하고, 읽을 수 있는 것만 돌려준다(`workspace_search`, 소스).
- `git/diff` 는 파일 하나의 바뀐 줄만 돌려준다. git 이 먼저 적는 「바뀐 파일 목록」에 요청한 파일 말고 다른 것이 있으면 400 `Invalid path` 로 거절한다. 그래서 폴더 경로로는 그 아래 `credentials*` 의 줄을 볼 수 없다. 경로에 든 `*` 같은 글자는 글자 그대로 읽는다(`Git_unified_diff.patch_of_file`, 소스).
- 이 규칙은 「비밀 이름 거부 목록」이다. 「보여도 되는 곳 허용 목록」이 아니다. 이름이 비밀처럼 보이지 않는 개인 기록은 막지 않는다.
- 실측: 운영 서버와 같은 0.83.26 빌드로 임시 폴더에 scratch 서버를 띄웠다(`--port 18950`, 운영 서버는 건드리지 않았다). 폴더에 `memory/private.md`, `docs/public.md`, `.env` 를 두고, 서버를 멈춘 사이에 Service 자격을 발급해서(`masc auth service-credential issue`) 그 자격으로 불렀다.
  - 200: `workspace/file?path=memory/private.md` 가 파일 내용을 돌려줬다. `workspace/search`, `workspace/tree`, `git/log`, `git/branches`, `git/diff` 도 200 이었다.
  - 200: `wiki`, `board`, `dashboard/config`(72660 B), `status` 도 열렸다.
  - 400 `Invalid path`: `.env`, `.masc/auth/admin.token`, `.git/config`, `../../etc/hosts`.
  - 403 `the principal does not hold CanAdmin`: `POST /api/v1/workspace/file`.
  - 401: 같은 파일을 자격 없이 불렀을 때.

### 1.5 자격 없이 부른 결과

- 127.0.0.1:8935 에 자격 없이 GET 했다(상태 코드만, 실측). 401 이 12개다. `/api/v1/board`, `/api/v1/wiki`, `/api/v1/workspace/{tree,file,search}`, `/api/v1/git/{log,branches}`, `/api/v1/dashboard/{config,workspace}`, `/api/v1/status`, `/api/v1/openapi.json`, `/graphql`.
- 200 은 `/health` 다.
- 터널을 지나 공개 호스트로 부르면 `/health` 와 `/` 는 200, `/api/v1/workspace/tree` 는 401 이다(2026-12-18 실측, §1.7).

### 1.6 브라우저 lane

운영자가 `masc browser-lane-setup --mode ego` 로 ego lite 를 이으면 서버에 browser Add-on 이 붙고, Add-on 은 task space 하나를 연다. 그 공간의 페이지는 ego lite 프로필의 쿠키로 열린다. setup 이 끝나면 화면에 이 경고가 나온다. 「Keepers act only on the pages the space opens, with the cookies of your ego lite profile: they can read and post as you on the sites you are logged in to there.」

- 자기 서버에 붙어 있는지는 `masc_lane_inspect` 로 본다. `browser-ego` 선언이 `enabled = true` 이고 instance 가 `attached`, `visibility: shared` 이면 아래가 그대로 해당한다.
- `masc browser-lane-setup` 이 쓰는 선언은 `[binding] sources = []` 이다(`lib/browser_addon_setup.ml`). `sources` 는 Add-on 이 관찰할 자료 목록이다. 설치가 보이는 범위는 `Shared`·`Operator_only`·`Keeper_only <이름>` 셋 가운데 하나이고, 자료가 없으면 `Shared` 다(`binding_visibility`, `can_read`, `lib/lane_addon/lane_addon_runtime.ml`, 소스). 선언 형식에는 보이는 범위를 적는 필드가 없고, 모르는 키는 `unknown declaration field` 로 거절된다(`lib/lane_addon/lane_addon_config.ml`, 소스). 범위는 `sources` 에서만 정해진다. scratch 서버가 쓴 선언 파일도 같은 모양이었다(파일을 읽었다).
- Dashboard 의 브라우저 화면은 `Shared` 설치만 본다(`view_access`, `lib/server/server_routes_http_browser_surface.ml`). 그 화면 가운데 `clients`·`read`·`scene`·`screenshot` 넷은 `CanReadState` 로 등록돼 있고 `interact`·`command` 는 `CanAdmin` 이다(같은 파일의 등록 호출, 소스).
- MCP 의 브라우저 도구는 `lib/tool/tool_catalog.ml` 에서 `masc_browser_tabs`·`masc_browser_read` 가 `CanReadState`, `masc_browser_session`·`goto`·`act`·`interact` 가 `CanBroadcast` 다(소스). `/mcp` 의 `tools/list` 에도 나온다.
- MCP 로 부르면 호출자의 lane 접근은 자격이 정한다(`lane_access_for_caller`, `lib/mcp_server_eio_execute.ml`, 소스). 내부 Keeper 와, 주인 이름이 Keeper 와 같은 `Worker` 자격은 `Keeper <이름>` 이다. 그런 주인이 없는 `Worker` 자격(Service·Member)은 `Unauthenticated` 다. PAT 가 아닌 Admin 자격은 `Operator_configuration` 이다. Admin PAT 는 도구 역할이 `Worker` 라서(`effective_tool_role`, `lib/server/server_auth_context.ml`) `Worker` 와 같다. `Unauthenticated` 는 `Shared` 설치만 본다. 그래서 ego 설치가 `Shared` 이면 모든 `Worker` 자격이 그 설치를 쓴다.
- `masc_browser_act` 의 `set_cookie`·`delete_cookie` 는 프로필 전체의 쿠키를 바꾼다. 도구 설명이 「Both change the operator's ego profile: the operator's own tabs and every task space on that profile see the change」 라고 적는다(`lib/browser_capabilities.ml`, 소스). 도구 권한은 `CanBroadcast` 다. 부르지 않았다.
- 실측: scratch 서버에서 표준 setup 을 한 뒤 Service 자격(역할 `Worker`, `CanAdmin` 없음)으로 불렀다. Service 자격과 Member 는 같은 `Worker` 역할이다(용어표).

| 호출 | 결과 |
|---|---|
| HTTP `GET browser-lane/clients` | 200. ego lite client 1개와 space 이름 |
| HTTP `POST browser-lane/read` | 200. 탭 목록(id·제목·URL)과 페이지 본문(새 탭이라 0자) |
| HTTP `POST browser-lane/scene`, `screenshot` (`tabId` 지정) | 200. `screenshot` 은 base64 PNG(213,556자) |
| HTTP `POST browser-lane/interact`, `command` | 403 `the principal does not hold CanAdmin` |
| MCP `masc_browser_tabs`, `masc_browser_read` | 200 |
| MCP `masc_browser_goto` | 200, `isError` false. Service 자격이 lane 탭을 옮겼다 |

- 옮긴 탭을 `masc_browser_read` 로 읽으면 URL 이 `http://127.0.0.1:18950/health`, 본문이 `{"error":"no session has the id of the cookie"}` 다. scratch 서버가 이 요청에서 masc 세션 쿠키를 받았다. ego 프로필에 `127.0.0.1` 용 masc 세션 쿠키가 있고 lane 페이지 요청에 실린다. 누구의 세션인지, 아직 살아 있는지는 보지 않았다. 살아 있는 Admin 세션이면 어떻게 되는지는 §1.8 에 적었다.
- 읽은 페이지는 새 탭과 scratch 서버의 `/health` 뿐이다. 내용이 있는 페이지를 읽는 것은 재지 않았다.

### 1.7 터널과 `/mcp` 에서 읽는 것

운영자의 cloudflared 설정(`~/.cloudflared/config.yml`)을 2026-12-18 에 읽었다. 이 파일은 2026-12-11 에 마지막으로 바뀌었다(파일 시각). 지금 도는 cloudflared 는 이 파일을 `--config` 로 받아 2026-12-18 04:40 에 시작했다(`ps`).

- 공개 호스트의 모든 경로가 `https://127.0.0.1:8938` 로 간다. 이 호스트에는 경로로 거르는 항목이 없다.
- 개발용 호스트는 `^/mcp(/|$)` 만 같은 `https://127.0.0.1:8938` 로 보내고, 나머지 경로는 404 다.
- masc 와 무관한 항목(ssh 등)은 적지 않았다.
- 서버는 127.0.0.1:8935 와 127.0.0.1:8938 에서 듣는다(`lsof`, 실측).
- 터널을 지난 요청은 서버가 보기에 loopback 에서 온다. 그래서 `local_operator` 로그인을 막는 것은 Host 검사다. local 경로는 peer 와 Host 가 모두 loopback 이어야 열린다(`server_login_http.ml` 의 `local_peer`, 소스). 설정 파일의 주석도 `httpHostHeader` 에 loopback 이름을 넣지 말라고 적는다.
- 터널로 `POST /api/v1/auth/local-login` 을 자격 없이 부르면 403 `local operator login is only allowed from a loopback connection` 이다(2026-12-18 12:51 KST, 실측).
- 실측(자격 없이, 상태 코드와 헤더만, 2026-12-18 11:25 KST): `GET /health`·`GET /`·`GET /dashboard/` 는 200 이다. `GET /api/v1/workspace/tree`·`GET /api/v1/board`·`POST /mcp` 는 401 이다. 공유를 켠 artifact 는 `/api/v1/published-artifacts/<id>`, 그 `?revision=1`, `/shared/artifacts/<id>` 가 모두 200 이다. 응답은 모두 `server: cloudflare` 를 달고 온다.

바깥에서 닿는 길은 공개 호스트의 모든 경로다. Dashboard 로그인(OAuth callback), artifact 공유 링크, HTTP 로 읽는 경로가 모두 서버까지 닿는다. 그래서 바깥 사람이 무엇을 읽는지는 터널이 아니라 서버가 경로마다 요구하는 자격이 정한다(§1.5).

`/mcp` 에서 `Worker` 가 읽는 것도 쟀다. 격리한 scratch 서버(지금 설치된 `masc` 0.83.28, 빈 작업 폴더, 127.0.0.1:18951)에서 Service 자격으로 `/mcp` 를 불렀다(2026-12-03 15:47~15:54 KST, 실측). 운영 서버가 아니라서 내용은 비어 있고, 무엇이 열리는지만 말한다. `tools/list` 의 `include_hidden`·`include_usage` 인자, Board 도구, Keeper 전용 도구는 같은 바이너리로 띄운 두 번째 scratch 서버(빈 작업 폴더, 127.0.0.1:18952, HTTPS 끔, 2026-12-03 16:52~17:14 KST, 실측)에서 쟀다. 이 절 아래 scratch 서버 실측의 나머지는 첫 서버 값이다.

- `resources/list` 가 138개, `resources/templates/list` 가 11개를 돌려준다.
- 읽혔다: `masc://status`, `status.json`, `tasks`, `tasks.json`, `who`, `who.json`, `messages`, `messages.json`, `events`, `events.json`, `tool-help-index`, `world-memory/claims`·`digest`·`index`, `wiki`, `wiki.json`. `status.json` 의 최상위 키는 `backlog`·`base_path`·`connected_agents`·`state`·`state_read` 이고, `base_path` 는 작업 폴더의 절대 경로다.
- 거절됐다: `world-memory/log` 는 Admin 이 필요하다. `keepers/<이름>/memory` 와 `memory/health` 는 호출자가 그 Keeper 에 `Private_read` 를 할 수 있어야 한다(셋 다 -32007, 이름은 `none` 으로 불렀다. `authorize_keeper_memory_caller`, `lib/mcp_server_eio_resource.ml`, 소스).
- wiki: `masc_wiki_*` 도구는 `tools/list` 의 62개에 없다(쪽 크기 기본값이 512 라서 62개는 한 쪽에 든 전체다, `lib/config/env_config_runtime.ml`, 소스). 그런데 `masc_wiki_list`·`masc_wiki_read`·`masc_wiki_search` 가 성공했다. `masc_wiki_create` 는 페이지 한 장을 썼고(글쓴이 칸에 자격 이름이 들어갔다) 그 페이지가 `masc://wiki/<페이지>` 로 되읽혔다. 도구 여섯 가운데 `masc_wiki_update`·`masc_wiki_lint` 는 부르지 않았다. 도구의 권한은 `read_state_tool`(list·read·search·lint)과 `broadcast_tool`(create·update)이다(`lib/tool/tool_catalog.ml`, 소스).
- `tools/list` 는 권한 경계가 아니다. 목록에 없는 쓰기 도구 `masc_wiki_create` 가 실행됐고, 목록에 있는 Admin 도구 `masc_keeper_down` 은 `[AuthError] Forbidden` 으로 거절됐다. 목록에 없는 `masc_board_cleanup`·`masc_gc` 도 `Forbidden` 이다. `masc_prompt_override` 는 이 MCP endpoint 에서 쓸 수 없다고 답했다(-32601).
- 호출은 두 번 거른다. 먼저 이 endpoint 의 도구인지 본다(`tool_allowed_in_profile`, 아니면 -32601, `lib/mcp_server_eio_tool_profile.ml`, `lib/mcp_server_eio_protocol.ml`). 그다음 `required_permission` 을 본다(`authorize_tool_for_principal`, `lib/mcp_server_eio_execute.ml`, §1.8). `masc_prompt_override` 는 MCP 도구 목록(`Config.raw_all_tool_schemas`)에 없어서 첫 거름에서 떨어진다(`Config.is_raw_tool_name`, `lib/config.ml`). `config/tools/` 에 정의 파일이 없고 이름은 catalog(`lib/tool/tool_catalog.ml`)와 HTTP route(`lib/server/server_routes_http_routes_activity.ml`)에만 있다(`rg`). `masc_board_cleanup`·`masc_gc` 는 정의 파일이 있어서 첫 거름을 지나고 둘째 거름에서 `Forbidden` 이다(소스).
- `tools/list` 는 같은 후보에 공개 목록(`is_public_mcp`)을 하나 더 건다. 그 목록(`public_mcp_surface_tools`, `lib/tool_catalog_surfaces/tool_catalog_surfaces.ml`)에 `masc_keeper_down` 은 들고 `masc_wiki_*` 는 들지 않는다. 요청 인자 `include_hidden` 은 호출자 권한을 따로 보지 않고 받는다(`lib/mcp_server_eio_protocol.ml`, 소스). `include_hidden: true` 로 부르면 공개 목록 거름이 빠져서 177개가 나왔다(첫 거름을 지나는 도구 전체다, 소스). 기본 62개에 없던 115개가 더 있고, `masc_wiki_*` 여섯과 Admin 도구 `masc_board_cleanup`·`masc_gc`·`masc_board_delete` 가 들어 있었다(실측). 기본 62개에 artifact 도구는 없다(실측). `masc_prompt_override` 는 두 목록에 모두 없다(실측).
- 요청 인자 `include_usage: true` 도 `Worker` 에게 통한다. 응답 `_meta` 에 텔레메트리 폴더의 절대 경로(`usageTelemetryPath`)와 전체 호출 횟수(`usageTotalCalls`)가 실린다. 처음에는 `usageTelemetryAvailable: false`, `usageTotalCalls: 0` 이었고, 도구를 부른 뒤에는 `true` 와 14 였다(실측). Seat endpoint 만 이 인자를 거절한다(`lib/mcp_server_eio_protocol.ml`, 소스). 운영 서버의 값은 재지 않았다.
- Board: `Worker` 는 `masc_board_stats`·`masc_board_list`·`masc_board_search`·`masc_board_post_get` 로 읽고 `masc_board_post`·`masc_board_comment`·`masc_board_vote` 로 썼다(실측). 글과 댓글의 글쓴이는 인자 `author` 로 준 다른 이름이 아니라 자격 이름(`scratch-reader`)으로 기록됐다. 투표는 인자 `voter` 를 바꿔도 같은 자격으로 한 번만 셌다. `masc_board_delete` 는 `Forbidden` 이었다. `masc_board_stats` 는 기본 목록에 없는데 실행됐다. Keeper 가 딸려 있지 않은 `Worker` 는 `Named` reader 로 들어간다(`board_reader_for_caller`, `lib/mcp_server_eio_execute.ml`, 소스). `visibility` 가 `Direct`(받는 사람을 지정한 글)인 글은 이 reader 에게 작성자와 지정된 받는 사람이 아니면 가려지고, `Public`·`Unlisted`·`Internal` 글은 reader 를 가리지 않고 읽힌다(`can_read_fields`, `lib/board/board_access.ml`, 소스). 이번에 쓴 글은 `visibility` 를 주지 않아서 `internal` 이었다(`post_kind` 는 `direct`, 실측). `visibility` 가 `Direct` 인 글이 실제로 가려지는지는 재지 않았다. Direct 글을 쓰는 조건은 §1.9 에 있다.
- `include_hidden` 목록에 있는 Keeper 전용 도구를 실제 인자로 부르면 두 거름을 지난 뒤 실행할 곳이 없어서 거절된다. `keeper_artifact_publish`·`keeper_artifact_read`·`keeper_artifact_draft`(`find`·`open`·`read`)·`keeper_broadcast` 는 `keeper-internal; not available on this MCP endpoint` 라고 답했다(실측). 거절하는 곳은 `lib/mcp_server_eio_execute.ml` 이다(소스). 권한을 확인한 뒤 `Tool_dispatch.guarded_mcp_dispatch` 가 먼저 이 endpoint 에서 거절할 도구를 가린다. 나머지는 `Tool_input_validation` 이 등록한 훅에서 인자를 검사한다(`lib/tool/tool_dispatch.ml`, `lib/mcp_server_eio.ml`, 소스). 필수 인자나 택일 규칙(`exactly one of`)이 있는 도구를 빈 인자로 부르면 여기서 멈춘다. 첫 서버에서 빈 인자로 부른 `masc_keeper_down`·`masc_gc` 는 인자 오류가 아니라 `Forbidden` 을 받았다(실측). 그래서 빈 인자 오류(`received an empty input object`)는 호출자가 권한을 지났다는 것만 말하고, 이 endpoint 가 실행하는지는 말하지 않는다.
- World Memory 저장소 파일(`.masc/world_memory.db`)은 서버가 `started_at`(15:48:05)을 적은 4초 뒤에 생겼다. 서버 프로세스를 띄운 때(15:47:26)부터는 43초다.

### 1.8 못 본 것

- 로그인한 사람(Member)이 읽는 것은 처음에 실행해 보지 않았다. 2026-12-03 에는 `~/me` 서버와 scratch 서버에 OAuth 가 없어서 Member 를 만들 수 없었다. OAuth 서버 주소가 코드에 상수로 있어서(`lib/auth/github_oauth.ml` 의 `authorize_url`·`token_url`·`user_url`, `lib/auth/oidc_google.ml` 의 `discovery_url`) 로컬 가짜 서버로 대신할 수 없다. OAuth 클라이언트가 있는 계정 서버에서는 Google 로 가입한 Member 로 쟀다(§1.10). 로그인으로 사람을 만드는 callback(`complete`, `lib/auth/login_routes.ml`)은 Google 과 GitHub 두 갈래뿐이다(소스). Service 자격과 Member 는 둘 다 `Worker` 역할이다. `Public_read` 경로는 역할이 아니라 `CanReadState` 만 본다(`role_of`, `need_of`, 소스).
- 그래서 이 측정은 구성원이 읽는 범위의 하한이다. 작업 폴더 핸들러는 프로젝트 폴더와 `?repo_id=` 에서는 호출자를 가리지 않아서 구성원도 같은 11경로를 읽는다. `?keeper=` 는 2026-12-25 부터 호출자를 판정한다(`resolve_workspace_base`). 그 Keeper 의 주인과 Admin 세션에게 열고, PAT 는 `Manage_own_keeper` 도 있어야 한다. 나머지는 없는 이름과 같은 404 를 받는다. 사람 전용 핸들러(구성원 artifact, Dashboard 의 `Member_read`, `with_human_member`)는 Service 자격을 거절해서 이 측정으로 보지 못했다. 구성원은 그 경로도 읽는다. PAT 로 들어오면 scope 에 `Read_state` 가 있어야 한다(`lib/auth_gate.ml` `holds`). 구성원 artifact 셋과 Board 둘은 §1.10 에서 구성원의 읽기 PAT 로 쟀다. Dashboard 의 `Member_read`(`/api/v1/keeper-relationships/direct-request-peers`)는 재지 않았다.
- 경로 표는 `Server_route.<등록 함수>` 호출만 센다. 파일은 lib 와 bin 에서 `rg` 로 모았고, 등록 함수를 감싸는 별칭은 찾지 못했다. 경로를 상수로 풀지 못한 행이 42개다(`<이름>` 으로 표시하고, 구성원이 부르는 GET 7개를 포함한다). 시험이 `Http.Router.routes`(`lib/http_server_eio.mli`)로 등록 표를 직접 읽으면 이 한계가 없어진다.
- MCP 도구는 하나씩 부르지 않았다. `/mcp` 는 `Read_auth` 로 들어오고 도구마다 `Tool_catalog` 의 `required_permission` 으로 판정한다(그 앞에 이 endpoint 의 도구인지 보는 거름이 하나 더 있다, §1.7). 읽기 도구는 기본이 `CanReadState` 라서(`readonly_tool`) 구성원이 부른다(`lib/tool/tool_catalog.ml`, 소스). Service 자격으로 `tools/list` 를 불렀더니 62개가 나왔다(서버 로그는 도구 178개 등록, 실측). 그 목록은 권한 경계가 아니다(§1.7). 브라우저 도구 여섯은 §1.6 에, wiki 도구와 MCP resource 는 §1.7 에 적었다. 나머지 도구가 구성원에게 무엇을 읽어 주는지는 이 하한에 들어 있지 않다. 사람 설치(`person_installation`)가 있는 Full `/mcp` 에서 호출자가 `Principal.Human`(Admin·Worker)이면 `tools/list` 응답에 사람용 도구 아홉(`masc_whoami` 와 `masc_my_*` 여덟)이 합쳐진다(`lib/server/server_routes_http_common.ml`, `lib/server/server_person_mcp.ml`, 소스). Service 자격의 `tools/list` 에는 이 아홉이 합쳐지지 않아서 §1.7 의 62개와 177개는 구성원이 받는 목록의 하한이다(셋째 서버에서 운영자 세션은 71개와 186개를 받았다, 실측, §1.9. 계정 서버에서 구성원의 읽기 PAT 는 71개를 받았다, 실측, §1.10). 호출은 목록과 따로 간다. 사람 설치가 있는 `Full` `/mcp` 는 사람용 도구 이름이면 호출자의 principal 을 가르지 않고 `Server_person_mcp` 로 보낸다(`lib/server/server_routes_http_common.ml`, 소스). Service 자격이 `masc_whoami` 를 불러 성공했다(실측). `masc_my_keepers` 를 Service 자격이 부르면 `isError` 로 답한다(실측, §1.9). 나머지 일곱을 Service 자격이 부르는 것은 재지 않았다. 구성원이 자기 Keeper 의 turn 으로 `keeper_artifact_*` 에 닿는지는 읽지 않았다.
- `GET /api/v1/ide/lsp`(websocket)는 핸들러가 `CanBroadcast` 를 요구해서 구성원이 연다(§1.2). language server 의 루트는 작업 폴더 안으로 막지만(`fpath_within`), 이 파일에서 비밀 이름 거부 목록을 찾지 못했다(`rg`). language server 가 파일 내용을 어디까지 돌려주는지는 실행해 보지 않았다.
- 운영 서버에 대고 `masc auth service-credential list` 를 돌리지 않았다. Service 자격이 이미 있는지 모른다.
- 재지 않은 가능성: lane 탭에 살아 있는 Admin 세션 쿠키가 실리면 `Worker` 가 §1.2 의 Admin 전용 GET 40개를 읽을 수 있다. 쿠키가 살아 있는 Admin 세션인지는 보지 않았다. 보려면 그 프로필 주인의 세션으로 운영 서버를 불러야 해서 재지 않았다. `act`·`interact` 로 그 화면을 조작하는 길은 읽지 않았다. 이 가능성의 근거는 넷이다.
  - 세션 쿠키는 `127.0.0.1` 에 묶이고 포트를 가리지 않는다(§1.6).
  - Origin 이 없는 GET 은 CSRF 검사를 받지 않는다(`unsafe_needs`, `lib/auth/authz_browser_request.ml`, 소스).
  - `masc_browser_goto` 는 loopback 주소를 막지 않았다(§1.6, 실측).
  - 운영자가 `masc dashboard` 를 실행하면 로컬 운영자(Admin)로 로그인하는 한 번용 링크(2분)가 나온다. 링크는 활성 로컬 운영자 Admin 이 있을 때만 나온다. 링크 페이지(.html)는 시스템이 .html 에 정한 앱(보통 기본 브라우저)이 연다. 링크를 연 브라우저가 ego lite 이면 그 프로필에 Admin 세션 쿠키가 생긴다(`bin/masc_cli_dashboard.ml`, `lib/auth/login_routes.ml`, `lib/auth/local_login_link.ml`, #56669, 소스).
- 서버는 시작할 때 기억 큐레이터 둘을 켠다. 하나는 workspace 기억 큐레이터이고 하나는 World Memory 큐레이터다. `Multi_account` 에서만 켜진다(`runs_memory_lanes`, `lib/server/server_runtime_bootstrap.ml`, 소스). 서버 프로세스는 `Multi_account` 를 게시(publish)하고 `Host_tool` 은 호스트 CLI 도구가 게시한다(`lib/runtime/runtime_account_access.mli`).
  - workspace 기억 큐레이터(`Server_workspace_memory_curator`)는 Keeper 들이 남긴 기억을 읽고 모델로 분류해 원장(ledger)에 적는다. 큐레이터용 runtime 표가 없으면 모델을 부르지 않는다. 그러면 새 사실을 분류하지 않아서 원장에 새 사실이 들어가지 않는다(`lib/server/server_workspace_memory_curator.mli`). 원장의 `reconcile` 은 모델을 부르지 않고 사라진 사실만 지운다(`lib/workspace_memory/workspace_memory_ledger.mli`). 운영 서버에 그 표가 있는지는 읽지 않았다.
  - 원장은 설치에 하나다(`Workspace_memory_ledger.directory` 는 `base_path` 만 받는다).
  - 원장에는 큐레이터가 쓴 claim(같은 내용끼리 묶은 주장) 글과 충돌 설명이 들어 있다(`claims`, `conflicts`, `lib/workspace_memory/workspace_memory_ledger.mli`). claim 하나에 여러 Keeper 의 사실이 묶일 수 있다(같은 파일의 `reconcile` 설명).
  - 사실마다 참조와 처분이 붙는다. 참조는 `keeper_id`, 사실 글의 해시, 출처에 묶인 사실이면 파일 경로다. 처분은 어느 claim 이나 충돌에 묶였는지, 아니면 제외됐는지다. 사실의 원문은 읽을 때 Keeper 저장소에서 가져온다(`lib/workspace_memory/workspace_memory_ledger_view.ml`).
  - 기억을 모으는 `Workspace_memory_context.collect` 와 `Workspace_memory_ledger.observe_keeper` 에는 주인을 가리는 줄이 없다(소스).
  - `GET /api/v1/dashboard/workspace-memory-ledger`(`CanReadState`)는 원장의 claim 글·충돌 설명과, 사실마다 `keeper_id` 와 현재 글(`current_claim`)을 돌려준다(`lib/server/server_routes_http_routes_dashboard.ml`, `Workspace_memory_ledger_view.read`, 소스). 구성원이 부르는 GET 147개 가운데 `/api/v1/dashboard` 47개(§1.2)에 이 경로가 든다. 바깥에는 `/mcp` 만 닿는다(§1.7). 그래서 구성원이 HTTP 로 들어오는 길이 생긴 뒤에 해당한다. 다만 World Memory 저장소 파일이 없는 동안에는 같은 원장의 claim 글이 `/mcp` 의 `claims` resource 로도 나간다(아래 `/mcp` 항목, 소스). 위의 재지 않은 가능성처럼 lane 탭에 살아 있는 Admin 쿠키가 실리면 `/mcp` 로 들어온 `Worker` 도 이 loopback GET 에 닿을 수 있다.
  - World Memory 큐레이터(`World_memory.start_workspace_curator`)는 같은 조건에서 시작한다.
    - 시작하는 함수(`start_memory_writers`)가 색인 동기화도 건다(`lib/server/server_runtime_bootstrap.ml`, `lib/world_memory/world_memory_curator.ml`, 소스).
    - 동기화가 폴더를 만들고 DB 를 열면 저장소 파일이 생긴다. 폴더나 DB 를 여는 데서 실패하면 파일이 생기지 않는다(`open_db`, `lib/world_memory/world_memory_store.ml`, 소스). scratch 서버에서는 `started_at` 4초 뒤에 파일이 생겼다(실측, §1.7).
    - Keeper 도구 `keeper_workspace_memory_read`(`CanReadState`)는 그 저장소가 있으면 그 저장소를 읽고, 없을 때만 원장을 읽는다(`lib/keeper/keeper_workspace_memory_read.ml`, 소스). 이름이 `keeper:`·`private:` 으로 시작하는 scope 는 거른다(`lib/world_memory/world_memory_types.ml`, 소스).
  - `/mcp` 로 지금 닿는 길도 있다. MCP resource `masc://world-memory/` 아래 `claims`·`digest`·`index` 와 사실 하나를 읽는 `fact` 는 역할을 묻지 않아서 인증된 호출자가 통과한다. 변경 이력(`log`)만 Admin 이 필요하다. 내용은 호출자마다 다르다. 사실은 그것을 낸 Keeper 를 모두 `Private_read` 로 읽는 호출자에게만 나가고, `log` 도 그런 사실의 변경만 싣는다. `digest` 는 그 호출자가 읽는 사실로 만든다(`World_memory_types.fact_readable`, `World_memory_store.digest_for_reader`, 소스). Service 자격으로 scratch 서버에서 쟀다(§1.7).
    - `claims` 는 저장소 파일이 있을 때만 저장소를 읽는다(`World_memory_store.exists`). 파일이 없으면 원장을 읽는다(`read_world_memory_claims_json`, 소스). `digest`·`index`·`fact` 에는 원장으로 내려가는 길이 없다(소스).
    - 원장에서도 읽을 수 없는 Keeper의 사실이 하나라도 있는 claim과 충돌은 빠진다(`Workspace_memory_ledger.for_reader`, 소스). World Memory 저장소가 없으면 `briefing`의 상태는 `pending`이다.
    - 저장소 파일은 처음으로 쓰는 쪽이 DB 를 열 때까지 없다. 부팅 때는 색인 동기화가 먼저 쓴다. 읽는 쪽(`digest`·`index`·`fact`, `claims` 의 저장소 쪽)은 `create_if_missing:false` 라서 읽기만으로는 파일이 생기지 않는다(`lib/world_memory/world_memory_store.ml`, 소스). 폴더나 DB 를 여는 데서 계속 실패해도 없다. scratch 서버는 listen(15:47:58)한 뒤 11초 동안 파일이 없었고 15:48:09 에 생겼다. 쟀을 때 `claims` 응답의 `backend` 는 `sqlite_wal_mvcc` 라서 저장소 쪽을 읽었다(실측). 원장 쪽으로 내려가는 응답은 재지 않았다.
  - 읽지 않은 것: 구성원의 Keeper 기억이 같은 `keepers` 폴더에 있는지, `keeper_workspace_memory_read` 가 구성원의 Keeper 에게 열리는지, 다른 Keeper 의 사실이 World Memory 의 공유 범위로 올라가는 길, 운영 서버의 resource 가 돌려주는 내용(scratch 는 비어 있었다), 운영 서버에 World Memory 저장소 파일이 있는지(없으면 `claims` 가 원장을 읽는다), `/mcp` 의 하위 경로(`/mcp/operator`·`/mcp/managed`·`/mcp/play`)에서 부른 도구와 resource(`/mcp` 만 불렀다).

### 1.9 계정 둘이 한 작업 폴더를 쓸 때

셋째 scratch 서버로 쟀다. 새 작업 폴더에서 `masc init` 하고 `masc start` 로 띄웠다(127.0.0.1:18953, HTTPS 끔, 2026-12-03 19:33~19:59 KST, 부팅 세 번). 바이너리는 설치된 `masc` 이고 `masc --version` 은 0.83.28 이다. 이 값은 실행 때 적어 두지 않았다. 실행 뒤인 20:15 에 설치 파일이 바뀌었고 그 뒤에 읽은 값이다. 로그인 설정을 손으로 쓰지 않았다. 설치 홈은 임시 폴더이고 환경은 비웠다. 운영 서버와 사용자의 자격은 건드리지 않았다.

순서는 이렇다. `masc init` 이 `.masc/config/keepers/imp.toml` 에 Keeper 정의 하나를 심는다. Keeper 가 시작되지 않게 하려고 이것을 옆으로 옮겨 두었다. 첫 부팅 뒤 서버를 멈추고 Service 자격 `scratch-reader` 를 발급해 다시 띄웠다. 다시 멈추고 `imp.toml` 을 되돌려 `masc auth register-operator-keepers` 로 등록한 다음 셋째로 띄웠다. 셋째 부팅 중에는 사람 Keeper `probe` 를 `masc_my_keeper_create` 로 만들고 `masc_keeper_up` 을 두 번 불렀다.

- 로컬 계정: 첫 부팅이 multi-account 로 자동 bootstrap 해서 `.masc/auth/` 에 `authz.jsonl`, `local-operator.key`, `local-operator.session`, `local-operator.initial-setup` 을 썼다(`lib/auth/authz_activation.ml` `auto_bootstrap`, 소스). 첫 부팅은 다른 네 파일이 생긴 19:33:07 보다 19초 뒤인 19:33:26(파일 시각)에 `admin.token`(64바이트)도 썼다. 이 다섯 파일의 권한은 모두 `rw-------` 다(실측, 서버를 멈춘 뒤 읽은 목록). 키는 64자다. `GET /health` 의 `auth_methods` 는 `local_operator` 만 참이다(실측). `admin.token` 의 값을 bearer 로 보내면 어떻게 되는지는 재지 않았다.
- 로그인: `POST /api/v1/auth/local-login` 에 `{"key": ...}` 를 JSON 으로, 루프백에서, `Origin` 을 서버 자신으로 보내면 200 이다(`lib/auth/login_routes.ml`, 실측). 응답 본문의 키는 `csrf_token`·`expires_at_ms`·`user_id` 뿐이고 세션은 `Set-Cookie` 로만 온다. 쿠키는 `__Host-masc_session`, `Path=/`, `Secure`, `HttpOnly`, `SameSite=Strict`, `Max-Age=604800` 이다. 이 세션(이하 운영자 세션)으로 `GET /api/v1/auth/whoami` 를 부르면 `principal.kind` 가 `human`, `role` 이 `admin`, `binding.kind` 가 `session` 이다.
- 사람 계정의 도구 목록: 운영자 세션과 Service 자격으로 `tools/list` 를 불러 이름으로 견줬다. 기본 목록은 71개 대 62개, `include_hidden` 목록은 186개 대 177개다. 앞의 수는 Member 가 아니라 운영자 세션이 받은 수다. 차이는 두 목록 모두 같은 아홉 이름이다: `masc_whoami`, `masc_my_keeper_assign`, `masc_my_keeper_conversation`, `masc_my_keeper_conversation_delete`, `masc_my_keeper_conversation_new`, `masc_my_keeper_create`, `masc_my_keeper_turn`, `masc_my_keepers`, `masc_my_runtimes`. Service 자격에만 있는 이름은 없다(실측). 이 아홉은 §1.8 이 소스에서 읽은 것과 같다. 운영자가 `masc_my_keepers` 를 부르면 `{"keepers":[]}` 이고, Service 자격이 부르면 `isError` 와 함께 `the service scratch-reader manages no Keeper: a person makes their own` 라고 답한다. `masc_whoami` 는 Service 자격에게 `principal.kind` `service`, `role` `worker` 를 돌려준다(실측). 나머지 일곱(`masc_my_keeper_*` 여섯과 `masc_my_runtimes`)을 Service 자격이 부르는 것은 재지 않았다.
- 서로 읽는다: 운영자와 Service 자격이 각자 `visibility: internal` Board 글을 쓰고 서로의 글을 `masc_board_post_get` 으로 읽었다. `masc_board_search` 는 두 계정 모두에게 두 글을 돌려줬다. 글쓴이는 운영자 글이 사용자 id(32자 hex)로, Service 글이 `scratch-reader` 로 기록됐다. wiki 도 같다. 각자 `masc_wiki_create` 로 페이지를 만들고 서로의 페이지를 `masc_wiki_read` 로 읽었고 `masc_wiki_search` 가 두 페이지를 돌려줬다(실측). 쓴 쪽은 읽는 사람을 고르지 않았다. Board 에는 고르는 길이 `direct` 하나 있다(아래).
- Direct: `visibility: direct` 글은 받는 사람을 `@이름` 으로만 지정하고, 받는 사람은 선언된 Keeper 여야 한다(`lib/board/board_audience.ml` `audience_for_post`, `lib/keeper/keeper_board_recipient_lookup.ml`, 소스). 운영자가 받는 사람 없이 쓰면 `Direct Board posts require explicit targets` 로 거절됐다. `@scratch-reader`·`@third-person`·`@imp` 로 쓰면 `Direct Board posts require a declared target, and no Keeper declares @이름` 으로 거절됐다(실측). `imp` 는 `masc init` 이 `.masc/config/keepers/imp.toml` 로 심은 Keeper 이고 `masc auth register-operator-keepers` 로 등록했다. 그런데도 `@imp` 는 선언된 것으로 읽히지 않았다. 받는 사람 조회는 저장된 Keeper 메타를 읽는다(`Keeper_meta_store.persisted_keeper_names_result`, `lib/keeper/keeper_meta_store.ml`, 소스). 이 서버의 `.masc/keepers/` 는 비어 있었고, 셋째 부팅 로그는 `imp=declarative_autoboot_disabled` 라고 했다(실측). `imp.toml` 의 `activation_mode` 는 `manual` 이고(실측), 소스는 `manual` 이면 정의만으로 autoboot 하지 않는다고 본다(`declarative_autoboot_enabled_by_default`). 이것이 메타가 없는 이유인지는 `activation_mode` 를 바꿔 재지 않았다. 선언된 Keeper 를 만드는 길로 두 가지를 시도했다. `masc_my_keeper_create` 로 사람 Keeper `probe` 를 만들었고 authz 에 `keeper` 기록(`keeper_id` 가 `probe`, `event` 가 `made`)이 남았다. 그런데도 `@probe` 는 같은 문장으로 거절됐다(실측, 운영자 세션으로 만든 직후이고 Member 는 재지 않았다). `masc_keeper_up` 은 두 번 불렀다. 첫 호출은 `person_keeper_not_registered`(`keeper is not registered in authz.jsonl`)로 거절됐고 어느 이름이었는지는 로그에도 원문에도 남지 않았다. 둘째 호출(`imp`)은 `sandbox_image_unresolved`(docker 의 `base` 이미지가 승격되지 않았다)로 막혔다(실측). 그래서 Direct 글이 `Worker` 에게 가려지는지는 재지 못했다. Service 자격의 이름이 선언된 Keeper 의 이름과 겹치면 어떻게 되는지도 읽지 않았다.
- artifact 공유 링크: 운영자 세션으로 `POST /api/v1/published-artifacts`(markdown)를 부르면 201 과 `artifact-<32 hex>` id 가 온다(`lib/server/server_routes_http_routes_published_artifacts.ml`, 실측). 같은 artifact 를 읽은 상태 코드는 아래와 같다(실측).

| 상태 | 자격 없음 | Service 자격 | 운영자 세션 |
|---|---|---|---|
| 공유 전 | 401 | 403 | 200 (`shared: false`) |
| 공유 켠 뒤 | 200 (`shared: true`) | 403 | 200 |
| 공유 끈 뒤 | 401 | 재지 않음 | 재지 않음 |

- 공유를 바꾸는 `POST /api/v1/published-artifact-shares` 는 본문에 `expected_workspace`, `id`, `shared`, `operation_id`(UUID v7), `expected_version`, `expected_artifact_revision`, `expected_artifact_sha256` 이 모두 있어야 한다(소스). 켜면 `current` 가 `{version: 1, shared: true}`, 끄면 `{version: 2, shared: false}` 였다.
- 공유한 artifact 에 자격 없이 `?revision=1` 은 200, `?revision=2` 는 404 다. 형식은 맞지만 없는 id 는 비공개 artifact 와 같은 401 이라서 있는지 없는지가 드러나지 않는다. 형식이 틀린 id 는 400 이다.
- 목록 `GET /api/v1/published-artifacts` 는 자격 없음 401, Service 자격 403(`member access requires an active workspace member`), 운영자 200 이다.
- `GET /api/v1/artifacts/<id>` 와 `/api/v1/artifact-bytes/<id>` 는 없는 id 로 불렀을 때 Service 자격이 403(`the principal does not hold CanAdmin`), 자격 없음이 401 이다.
- 링크의 모양: publish 응답의 `url` 과 `revision_url` 은 API 경로가 아니라 dashboard 주소다. `/dashboard/#/knowledge/artifacts/artifact-<32 hex>` 이고 리비전은 `?revision=1` 을 붙인다(`lib/published_artifact.ml` `url`, 소스). 위 측정의 scratch 서버는 `/dashboard/#/workspace?section=artifacts&artifact=...` 를 돌려줬다(실측). dashboard 라우터는 그 옛 주소를 지금도 `/pulse` 로 해석하므로, 이미 대화나 Board 에 남은 옛 링크는 그대로 `/pulse` 로 간다(`dashboard/src/routes/router.ts`, 소스). 위 표의 자격 없는 읽기는 API 경로 `/api/v1/published-artifacts/<id>` 를 불렀고, 응답은 화면이 아니라 JSON 이다(키는 `artifact`·`content`·`media_refs`·`revisions`·`share_version`·`shared`, 실측). 계정 서버는 `/dashboard`, `/dashboard/assets/`, `/dashboard/` 를 `Always_public` 으로 등록한다(`lib/server/server_account_console.ml` `add_routes`, 소스). 이 등록은 `Server_routes_http` 의 라우트 뒤에 오고, 같은 경로에는 나중에 등록한 것이 쓰인다(`lib/server/server_accounts.ml`, `lib/http_server_eio.mli` `resolve`, 소스). 그래서 dashboard 의 화면 파일은 자격 없이 열린다. artifact 상세 경로 `#/knowledge/artifacts/<id>` 는 구성원 전용이고, 세션이 없으면 로그인 필요 안내가 뜬다(`dashboard/src/routes/router.ts`, `dashboard/src/app.ts`, 소스). Artifacts 탭은 `?revision=` 이 가리키는 리비전을 연다(`dashboard/src/workspaces/knowledge/artifacts-tab.ts`, 소스). 브라우저로는 재지 않았다.
- 링크로 읽는 쪽이 Service 자격을 같이 보내면 공유된 것도 403 이다(실측). Player 역할의 사람 자격도 같다(`service and player credentials do not read member artifacts`, 소스). 운영자 세션은 같은 요청에 200 이다(표).
- 이 서버는 터널 뒤가 아니다. 터널을 지난 값은 §1.10(2026-12-06, 공유를 켜면 200, 끄면 401)과 §1.7(2026-12-18, 공유를 켠 것 200)에 있다.

### 1.10 구성원이 읽는 것

§1.8 이 못 본 것으로 적은 「로그인한 사람(Member)이 읽는 것」을 계정 서버에서 쟀다. 서버는 `~/me` 와 다른 작업 폴더에서 도는 0.83.38 이고(측정을 시작하기 전에 `initialize` 응답의 `serverInfo.version` 으로 한 번 읽었다) 터널 뒤에 있다. 호스트와 작업 폴더 경로는 적지 않는다. 운영자(Admin)가 초대(`POST /api/v1/auth/invites`, 역할 `member`)를 만들었고 받는 사람이 Google 로 가입했다(2026-12-05 밤). 가입한 사람의 `GET /api/v1/auth/whoami` 는 `principal.kind` 가 `human`, `role` 이 `worker` 다(실측).

구성원 열은 그 사람의 브라우저 세션이 아니라, 그 사람이 발급한 읽기 전용 PAT(effect `read_state` 하나)를 `Authorization: Bearer` 로 보낸 값이다. 운영자 열은 운영자 브라우저 세션이다. 세 열은 같은 읽기 목록 19행을 GET 으로 불렀다. 대상은 운영자가 쓴 Board 글 하나, wiki 페이지 하나, artifact 하나(공유 끔)다. 운영자 열과 자격 없음 열은 2026-12-05 에, 구성원 열은 2026-12-06 에 쟀다(날짜는 KST 다).

| 읽기 (`GET`) | 운영자 세션 | 구성원 PAT | 자격 없음 |
|---|---|---|---|
| `/api/v1/auth/whoami` | 200 · 218 B | 200 · 215 B | 401 |
| `/api/v1/board/<글 id>?format=flat` | 200 · 1,429 B | 200 · 1,429 B | 401 |
| `/api/v1/board/hearths` | 200 · 14 B | 200 · 14 B | 401 |
| `/api/v1/wiki/<페이지>` | 200 · 1,025 B | 200 · 1,026 B | 401 |
| `/api/v1/wiki` | 200 · 1,482 B | 200 · 1,483 B | 401 |
| `/api/v1/wiki/search?q=<낱말>` | 200 · 506 B | 200 · 507 B | 401 |
| `/api/v1/published-artifacts/<id>` (공유 끔) | 200 · 1,422 B | 200 · 1,422 B | 401 |
| `/api/v1/published-artifacts/<id>?revision=1` | 200 · 1,422 B | 200 · 1,422 B | 401 |
| `/api/v1/published-artifacts` | 200 · 711 B | 200 · 711 B | 401 |
| `/api/v1/workspace/tree` | 200 · 2 B | 200 · 2 B | 401 |
| `/api/v1/workspace/file?path=.masc/config/runtime.toml` | 400 | 400 | 401 |
| `/api/v1/dashboard/config` | 200 · 71,869 B | 200 · 71,869 B | 401 |
| `/api/v1/status` | 200 · 76 B | 200 · 76 B | 401 |
| `/api/v1/dashboard/workspace` | 200 · 194 B | 200 · 194 B | 401 |
| `/api/v1/dashboard/workspace-memory-ledger` | 200 · 20 B | 200 · 20 B | 401 |
| `/api/v1/keepers/turns` | 200 · 165 B | 200 · 165 B | 401 |
| `/api/v1/keepers/tool-approvals` | 200 · 14 B | 200 · 14 B | 401 |
| `/api/v1/auth/invites` | 200 · 485 B | 401 | 401 |
| `/api/v1/auth/members` | 200 · 187 B | 401 | 401 |

2xx 는 운영자 세션 18/19, 구성원 PAT 16/19, 자격 없음 0/19 다(실측).

- 구성원 PAT 는 운영자 세션이 200 으로 읽는 18곳 가운데 16곳을 200 으로 읽는다. 열두 곳은 바이트 수까지 같다. wiki 셋은 1바이트 길고, `whoami` 는 3바이트 짧다. `whoami` 는 `role`(`admin` 대 `worker`)과 `binding`(`session` 대 `pat`)이 달라서 글자 수가 다르다. wiki 는 본문을 견주지 않았다. 공유를 켜지 않은 artifact 와 그 리비전, 목록도 구성원이 읽는다.
- 못 읽는 둘은 `/api/v1/auth/invites` 와 `/api/v1/auth/members` 다. 구성원 PAT 에 401 `no session cookie came with the request` 가 온다. 응답 문장이 세션 쿠키가 없다고 말한다. PAT 에는 쿠키가 없으므로 이 401 은 구성원 역할을 판정한 결과가 아니다.
- `.masc` 아래 파일은 운영자 세션도 구성원 PAT 도 400 `Invalid path` 다(§1.4 의 거부 목록).
- 자격 없이 부르면 19곳 모두 401 이다. artifact 공유를 켜면 `/api/v1/published-artifacts/<id>` 와 `?revision=1` 이 자격 없이 200 이고(`share_version` 1), 끄면 다시 401 이다(`share_version` 2). 공유를 켠 동안에도 Board 는 401 이었다. 이 값은 터널을 지나 불렀다.

`/mcp` 는 같은 읽기 PAT 로 불렀다(2026-12-06 새벽). 세션 규칙은 `docs/guides/account-server-mcp.md` 에 있다.

- `initialize` 가 응답 헤더 `Mcp-Session-Id` 를 준다. 그 세션으로 `tools/list` 는 71개를 돌려준다. 사람용 아홉(`masc_whoami` 와 `masc_my_*` 여덟)이 들어 있다. §1.9 의 운영자 세션이 받은 71개와 개수가 같다. 그 값은 0.83.28 scratch 서버의 값이고 이 서버는 0.83.38 이다. 이름은 견주지 않았다.
- 200 으로 읽은 도구는 `masc_whoami`(`role` 이 `worker`, `binding.kind` 가 `pat`), `masc_board_list`, `masc_board_post_get`, `masc_wiki_read`, `masc_wiki_search`, `masc_status` 다. 모두 `isError` 가 거짓이었다. 글과 페이지는 운영자가 쓴 것을 id 로 불렀고 결과에 내용이 있었다. 응답 본문은 적어 두지 않았다.
- `masc_my_keepers` 와 `masc_my_runtimes` 는 목록에 있지만 부르면 `isError` 로 `the scope of the PAT does not allow manage_own_keeper`, `the scope of the PAT does not allow manage_own_provider` 라고 거절된다. 읽기 PAT 의 scope 에 그 effect 가 없다. §1.7 의 「`tools/list` 는 권한 경계가 아니다」와 같은 모양이다.

재지 않은 것:

- 구성원의 브라우저 세션이 받는 상태. 구성원 열은 PAT 로 쟀다. 세션 전용 둘이 세션에 403 을 주는지, `Worker` 의 쓰기 권한이 세션에서 어떻게 보이는지는 모른다.
- 읽기 PAT 로 쓰기 도구를 부르는 것. 구성원이 쓰는 길은 §1.7 에서 Service 자격으로 쟀다. 나머지 `masc_my_*` 여섯도 부르지 않았다.
- 구성원의 Keeper. 구독을 연결하지 않아서 Keeper 를 만들지 않았다. `Direct` 글이 가려지는지(§1.9)와 Keeper 기억(§1.8)도 이 서버에서 재지 않았다. 기억 원장 응답(`/api/v1/dashboard/workspace-memory-ledger`)은 20바이트이고 본문은 적어 두지 않았다.
- `~/me` 서버. 그 서버에는 구성원이 없다. 이 절의 값은 계정 서버의 값이다.

## 2. 문제

1. **구성원은 작업 폴더까지 읽고 손님은 공유 기계만 한다. 그 사이에 등급이 없다.** 개인 기록이 든 workspace 에 들일 사람에게 줄 역할이 없다. 고른 것만 읽는 길은 artifact 공유 하나다(§1.3).
2. **구성원의 읽기는 기본으로 열린다.** 경로를 `Public_read` 로 등록하면 구성원이 읽는다. 등록하는 사람이 몰라도 열린다. HTTP 에서 구성원 범위를 정하는 곳은 읽기 등록 144곳(GET 137, POST 7) 하나하나다. MCP 도구는 `Tool_catalog` 의 `required_permission` 으로 따로 판정하고, 읽기 도구는 기본이 `CanReadState` 다(`readonly_tool`, 소스). 이 숫자에 도구는 없다.
3. **`Worker` 자격이 ego lane 공간의 탭을 읽고 옮긴다.** ego lane 이 붙어 있고 `shared` 이면 `CanReadState` 자격이 탭 본문과 스크린샷을 읽는다. `CanBroadcast` 자격은 MCP 로 탭을 옮긴다(§1.6). 그 탭은 운영자의 ego 프로필 쿠키로 열린다. 같은 권한으로 프로필 쿠키를 바꾸는 동작도 있다(소스, 부르지 않았다). Member 는 `Worker` 라서 같다(소스). HTTP 의 `interact`·`command` 는 `CanAdmin` 인데 MCP 의 `goto`·`act`·`interact` 는 `CanBroadcast` 다. 살아 있는 Admin 세션 쿠키가 탭에 실리면 Admin 전용 읽기까지 이어질 수 있다. 재지 않았다(§1.8).

고칠 고장의 빈도는 지금 0이다. 구성원이 없다. 고장이 나면 비용은 되돌릴 수 없다. 초대받은 사람이 읽은 개인 기록은 되가져올 수 없다. 3번은 구성원이 아니어도 `Worker` 자격이면 해당한다. 운영 서버에 Service 자격이 있는지는 모른다(§1.8).

## 3. 후보

| 안 | 바깥 사람 | 고르는 방식 | 새 읽기 경로가 생기면 | 비용 |
|---|---|---|---|---|
| E. artifact 공유 | 계정 없이 API 링크로 | artifact 마다 공유 표시 | 해당 없음 | 이미 있고 바깥에서 닿는다(§1.7). HTTP 로 올리고 공유를 켜고 끄는 길은 scratch 서버에서 쟀다(§1.9). API 는 JSON 을 돌려준다. publish 응답의 dashboard 주소는 구성원에게 artifact 상세를 연다(소스, §1.9). CLI 와 artifacts 탭의 공유 화면은 읽지 않았다 |
| D. 별도 workspace | 그 workspace 의 구성원 | 그 workspace 에 넣은 것 | 해당 없음 | 코드 0. 사람이 로그인하려면 그 workspace 에 OAuth 클라이언트와 바깥에서 닿는 주소가 필요하다(§4.2). 그 workspace 의 호스트를 터널에 더해야 한다(§1.7). 복사는 손으로 한다 |
| C. 읽기 손님 | 만료되는 토큰 | 종류마다 고른 값 | 닫혀 있다 | §4.3 |
| A. 작업 폴더·git 11경로를 Admin 전용으로 | - | - | 열려 있다 | 작다. #56525 가 그대로 둔 `Workspace_read` 와 반대다. 팀 workspace 의 구성원이 파일과 diff 를 못 본다 |
| B. 등록마다 읽기 등급 타입 | - | - | 컴파일이 깨진다 | 읽기 등록 144행(GET 137, POST 7), 파일 30개. HTTP 등록만이다 |
| F. 범위를 좁힌 PAT | 계정이 있는 사람 | effect 단위. `Read_state` 하나가 읽기 경로 전부를 덮는다 | 열려 있다 | 폴더·artifact 단위로 좁힐 수 없다 |

- A 는 고르지 않는다. #56525 가 그대로 둔 `Workspace_read` 를 뒤집고, 닫는 것도 파일 11경로뿐이다. Dashboard 47개와 wiki 는 그대로 열린다.
- B 는 보류한다. 기반은 있다. TUI 는 route 등급 18개를 닫힌 타입으로 갖는다(`lib/masc_tui/core/rbac.ml` `route_access`). 서버 등록은 읽기 종류 넷(`Public_read`, `Read_auth`, `Permission CanReadState`, `Token_permission CanReadState`)이 모두 `CanReadState` 로 줄어든다(`lib/auth_gate.ml` `need_of`, 소스). B 는 이 둘을 한 타입으로 합친다. 합쳐도 구성원에게 여는 범위는 달라지지 않는다. B 는 HTTP 등록만 덮는다. MCP 도구는 `Tool_catalog` 가 따로 판정하는 두 번째 표면이다(§1.8). 시작 조건은 §4.4.
- C 의 새 역할은 `CanReadState` 를 갖지 않는다. 등록이 `CanReadState` 를 요구하는 경로는 문에서 모두 닫히고, 앞으로 등록할 경로도 그렇다. 열리는 경로는 `CanViewChosen` 으로 등록한 것뿐이다. 핸들러가 판정하는 59행 가운데 MCP·keeper 하위·websocket 19행에서 17행은 핸들러가 `Read_auth`·`CanAdmin`·`CanBroadcast`·`CanPlayMachine` 을 요구해서 닫힌다(§1.2 표, 소스). keeper 하위 접두사 2행과 로그인·OAuth·브라우저 세션 40행(GET 16, POST 17, PUT 1, DELETE 6)은 핸들러마다 읽어야 한다. S1 은 그 42행의 핸들러가 `Viewer` 자격을 받아들이지 않는지 하나씩 본다.
- F 는 고르지 않는다. PAT 의 scope 는 effect 로 좁힌다. `CanReadState` 는 effect `Read_state` 하나에 대응해서(`lib/auth_gate.ml` `pat_effect`, 소스) 폴더나 artifact 단위로는 좁힐 수 없다.
  - 로그인한 사람의 모양으로 C 를 만든다면 새 effect 하나를 더한다. `Effect` 는 닫힌 집합이라 `is_management` 의 exhaustive match 가 새 effect 를 management 로 둘지 컴파일할 때 묻는다(`lib/auth/authz_types.mli`).
  - `is_management` 를 쓰는 곳은 Keeper 가 한 턴을 돌릴 때의 판정 하나다(`pat_names_management`, `lib/auth/authz_decision.ml`, 부르는 곳은 `Authz_keeper_turn.decide`). HTTP 문 `holds` 는 `is_management` 를 보지 않는다. HTTP 에서는 scope 가 `All` 인 PAT 가 새 effect 도 갖는다(`Effect_scope.mem`, `lib/auth/authz_scope.ml`, 소스).
  - 문제가 되지 않는다. `holds` 는 역할을 먼저 거른다. 역할이 새 권한을 갖지 않으면 PAT 로도 못 읽는다.

## 4. 제안

### 4.1 지금

아무것도 만들지 않는다. 사용자가 「일단 열어두고」라고 정했다. 구성원이 없는 동안 읽기 범위는 노출이 아니다.

### 4.2 첫 초대 전에

바깥 사람에게 보여 줄 것이 생기면 순서대로 본다.

1. 한 artifact 면 E 를 쓴다. 계정이 필요 없다. 서버는 바깥에서 닿는다(§1.7). 공유한 artifact 는 자격 없이 200 으로 읽히고 공유를 끄면 401 로 돌아온다. 링크를 읽는 쪽이 Service 자격을 같이 보내면 거절된다(§1.9). 받는 사람에게 API 경로를 건네면 JSON 을 받고, `/shared/artifacts/<id>` 를 건네면 페이지를 받는다(2026-12-18 실측). publish 응답의 dashboard 주소는 구성원에게만 artifact 상세를 연다(소스, §1.9).
2. 여러 개거나 계정이 필요하면 D 를 쓴다. workspace 를 따로 띄우고 거기에만 사람을 들인다. `~/me` 에는 들이지 않는다. 사람이 로그인하려면 그 workspace 에 OAuth 클라이언트와 바깥에서 닿는 주소가 필요하다. 터널에 그 workspace 의 호스트를 더해야 한다(§1.7). `local_operator` 로그인은 loopback 에서만 된다(`local_login`, 소스). 터널을 지난 요청은 Host 검사가 막는다(§1.7). Service 자격을 나눠 주면 `CanReadState` 경로는 읽지만 사람 전용 핸들러가 거절한다(구성원 artifact, `Member_read`, `with_human_member`).
3. 1 과 2 로 안 되고 `~/me` 안의 일부만 토큰을 가진 바깥 사람이 읽어야 하면 C 를 만든다. C 는 #56529 가 지운 `Reader`·`CanReadShared` 와 뜻이 같다. 그래서 사용자 결정이 필요하다. §6 의 1 은 2026-12-03 에 「필요가 보일 때 연다」로 정해졌다.

### 4.3 C 의 모양

- 새 자격 종류 `Viewer_credential`. `Player` 자격(`Authz_player_credential`)과 같은 모양이다. 만료되는 토큰이고 권한이 하나다. 운영자가 발급하고(`issue` 의 `author` 는 `Local_operator` 나 Admin) 받는 사람은 OAuth 가 필요 없다. `~/me` 의 OAuth 는 GitHub 하나다(§1.1). `Player` 초대는 이 모양의 선례가 아니다. 초대는 받는 사람이 Google 이나 GitHub identity 로 가입하게 하고 그 사람을 `players` 에 넣는다(`Authz_principal_state.admit`, 소스). 초대는 §6.2 의 로그인한 사람 모양의 선례다.
- 새 권한 `CanViewChosen`. 새 역할 `Viewer` 는 이 권한 하나를 갖는다. `Worker` 와 `Admin` 도 가진다. `has_permission` 은 Admin 을 `_` 한 줄로 모두 허용하고 Worker 와 Player 는 (역할, 권한) 쌍을 모두 적는다(`lib/types/types_auth.ml`). 새 권한을 넣으면 컴파일러가 Worker·Player 의 빠진 쌍을 찾는다. Admin 은 자동으로 갖는다. `Viewer` 줄에는 `_ ->` 를 쓰지 않는다.
- 고른 것을 돌려주는 경로만 `CanViewChosen` 으로 등록한다. `Viewer` 는 `CanReadState` 가 없어서 나머지는 열리지 않는다.
- `Viewer` 자격은 `Player` 처럼 인증할 때 역할을 직접 정한다. 주체는 `Principal.Service` 다(`lib/auth_gate.ml`). 그래서 구성원 artifact 같은 사람 전용 핸들러가 거절한다. `Viewer` 가 artifact 를 읽을 필요는 없다. 링크를 가진 사람은 E 로 읽는다.
- Board 의 글 필터는 역할을 보지 않는다. `Keeper_access.board_reader` 가 모든 호출자를 `Workspace_member` 로 바꾼다(`lib/keeper_access.ml`). 고른 글만 읽게 하려면 읽는 사람 타입이 하나 더 필요하다(S3).
- 이름은 지운 `Reader`·`CanReadShared` 와 겹치지 않게 쓴다. 옛 `Reader` 는 다른 프로세스의 저장소(`shared_source`)를 읽는 역할이었고, `Viewer` 는 이 서버가 가진 것 가운데 고른 것을 읽는다. 「운영자가 고른 것만 읽는다」는 목적만 같다. `shared_source` 는 다시 만들지 않는다.
- 고른 것은 코드 상수가 아니라 운영자가 설정 파일에 적는 값이다. 파일은 S1 에서 정한다. 후보는 둘이다.
  - `runtime.toml` 의 새 표. 기능별 표(`[wiki_contents]`)가 이미 있다. 2026-12-02 사용자 원칙이 운영 값을 TOML 에 두라는 것이라 이쪽을 추천한다.
  - 인증 설정 `config.json`(auth 디렉터리, `Auth_credential_base.auth_config_file`). OAuth 클라이언트와 `account_mode` 가 여기 있다.
- 값이 없으면 `Viewer` 는 그 종류를 읽지 못한다. 코드 기본값을 두지 않는다.

| 종류 | 고르는 단위 | 이미 있나 |
|---|---|---|
| artifact | artifact 하나 | 있다. 공유 표시. 링크를 가진 사람은 이미 읽어서 `Viewer` 가 더하는 것이 없다 |
| 작업 폴더 파일 | 폴더 | 없다. TOML 에 폴더 목록을 적고 `resolve_workspace_file` 의 `..`·symlink 거부를 그대로 쓴다 |
| Board | 정하지 않았다. 후보는 sub-board | 글마다 받는 사람 지정(`Direct`)만 있다 |
| wiki | 정하지 않았다. 후보는 글 경로 | 없다 |

### 4.4 단계

| 단계 | 하는 일 | 시작 조건 | 끝나면 보이는 것 |
|---|---|---|---|
| S0 | 이 RFC. 코드 변경 없음 | 지금 | 숫자와 측정 방법이 남는다 |
| S1 | `Viewer` 자격, 역할, 권한. 시험: 등록된 모든 경로를 `Viewer` 토큰으로 부르면 자격 없음 경로(GET 31행)와 `CanViewChosen` 경로를 뺀 나머지는 모두 닫힌다. 핸들러가 판정하는 59행(§1.2)은 핸들러별로 본다 | 첫 바깥 사람이 정해지고 E·D 로 모자랄 때(§6 의 1 은 2026-12-03 에 승인) | `Viewer` 는 기본으로 아무것도 읽지 못한다 |
| S2 | 작업 폴더를 `Viewer` 에게 연다. artifact 는 E 가 이미 연다 | S1 뒤 | 바깥 사람이 고른 폴더를 읽는다 |
| S3 | Board, wiki 의 고르는 단위를 정하고 연다 | 바깥 사람이 Board·wiki 를 읽어야 한다고 할 때 | 위와 같다 |
| 보류 | B. 등록마다 읽기 등급 타입 | 구성원 읽기를 잘못 단 고침이 같은 원인으로 두 번째 나올 때 | 등급 없는 새 경로가 컴파일되지 않는다 |

S1 시험이 예상하는 거절은 셋이다.

- `/health` 는 자격을 보내면 `Read_auth` 로 다시 판정한다(`lib/server/server_routes_http_runtime.ml`).
- `GET /api/v1/auth/whoami` 도 `Read_auth` 로 판정한다(`lib/auth_preview.ml`). 이 경로는 자격 없음 경로가 아니라 핸들러가 판정하는 40행에 든다.
- 공유 artifact 링크는 Service 자격이면 공유된 것도 거절한다(§1.3).

자격 없음 경로 31행은 `/health` 와 공유 artifact 링크 말고는 자격을 보내도 열린다. 23행(`Always_public`)은 문이 없고 핸들러가 자격을 보지 않는다. 8행은 문이 `Nothing_needed` 로 판정해서 어떤 자격이든 문은 지난다(`wrapped`, `need_of`, 소스).

S1 의 크기는 재지 않았다. 비교할 값으로, `Player` 와 `Local_operator` 와 local-login 을 한꺼번에 넣은 #56520 은 파일 80개, +3238 −101 줄이다.

## 5. 계정과 이관

이관 코드는 만들지 않는다. 운영자가 자격을 다시 발급하는 hard cut 이다.

| 옛 것 | 새 것 | 맡은 쪽 | 지금 |
|---|---|---|---|
| Claude Code 의 MCP bearer(`~/me` 의 `scripts/masc-claude-mcp-headers.sh` 가 만든 worker token) | PAT. `masc mcp-config` 가 운영자(Admin) 주체의 PAT 를 발급하고 effect 를 `Read_state`·`Invoke_model`·`Use_tool`·`Manage_own_keeper` 넷으로, 채널을 `Direct` 하나로 좁힌다(#56638 병합, `Authz_local_operator.mcp_pat_scope`, 소스). PAT 는 `CanAdmin` 을 못 쓴다(`pat_effect`) | `~/me` 쪽 별도 작업 | Claude Code 세션은 지금 운영자(Admin) 주체의 PAT 로 붙는다(`masc_whoami` 가 `role: admin`, `binding: pat` 을 돌려준다, 실측). 옛 bearer 는 401(실측). `~/me` 의 스크립트가 새 PAT 로 옮겼는지는 읽지 않았다 |
| TUI 의 자격 찾기 | `MASC_TOKEN` → `local-operator.session` → `local-operator.pat` 순서 | - | 소스에 있다 |
| `docs/LOCAL-DASHBOARD-AUTH-RUNBOOK.md` | bearer 설명을 session·PAT 로 | 후속 PR | 아직 `bearer` 가 42줄에 나온다(소스) |
| OAuth 클라이언트(Google, GitHub) | 운영자가 설정 | 사용자 | GitHub 만 있다(2026-12-15 부터, `/health`). Google 은 없다 |
| 사람 초대 | allowlist 에 올리면 첫 로그인에 Member. 초대(`POST /api/v1/auth/invites`)는 역할 `member`·`admin`·`player` 를 고른다. `masc auth invite` 는 Admin 초대만 쓴다 | 사용자 | 초대를 받는 사람은 Google 이나 GitHub identity 로 가입한다(`Authz_admission_event`, 소스). `~/me` 에서는 GitHub identity 로만 가입한다(`/health`) |

첫 초대 전에 사람이 확인한다. 막는 장치가 아니다.

1. 초대받는 사람이 E 나 D 의 사람인가, `Viewer` 인가. 구성원이면 §1.4 의 파일을 읽는다는 것을 알고 있는가.
2. `/health` 의 `auth_methods` 가 의도한 로그인 방법만 켜는가.
3. 초대한 직후 그 사람의 자격으로 §1.5 의 경로를 불러 닫혔는지 본다.
4. `masc_lane_inspect` 로 ego lane 이 붙어 있는지 본다. 붙어 있고 `shared` 이면 구성원이 그 공간의 탭을 읽고 옮긴다(§1.6). 떼거나(`enabled = false`) §6 의 4 를 먼저 정한다.
5. 초대하기 전에 운영자 자격으로 `GET /api/v1/dashboard/workspace-memory-ledger` 를 불러 사실이 들어 있는지 본다(§1.8). 들어 있으면 구성원도 같은 글을 읽는다(소스, `CanReadState`). 비어 있으면 이 확인은 아무것도 말하지 않는다. 같은 때 운영 서버에 비어 있지 않은 `.masc/world_memory.db` 가 있는지도 본다. 없으면 `claims` resource 가 원장을 읽어서 `/mcp` 의 `Worker` 가 그 claim 글을 받는다(§1.8).
6. wiki 에 구성원이 읽어도 되는 글만 있는지 본다. 글을 만들 때 읽는 사람을 정하는 값이 없고(`masc_wiki_create` 의 인자는 `page`·`title`·`summary`·`source`·`tags`·`body` 다), `/mcp` 로도 읽힌다(§1.7).

## 6. 사용자가 정할 것

1번은 2026-12-03 에 정해졌다. 2번과 3번은 S1 을 시작할 때, 4번은 첫 Member 를 들이기 전에 정한다.

1. 지운 `Reader` 와 뜻이 같은 길(C)을 다시 열어도 되는가. 열지 않으면 바깥 사람은 E 와 D 로만 읽는다.
   - 추천: E·D 로 모자란 것이 보일 때 연다. 지금은 요구가 없다.
   - 결정(2026-12-03, 사용자): 필요가 보일 때 연다. 지금은 코드를 만들지 않는다.
2. C 를 만든다면 바깥 사람의 모양은 무엇인가. 만료되는 토큰(`Viewer_credential`)과 로그인한 사람의 역할 중 하나다.
   - 토큰은 OAuth 클라이언트와 로그인 흐름이 필요 없다. 대신 발급·만료·회수 길을 새로 만든다(`Player` 자격과 같은 모양).
   - 로그인한 사람의 모양은 OAuth 클라이언트와 바깥에서 닿는 주소가 필요하다(D 와 같은 비용). 대신 계정이 남는다. `Player` 초대가 이 모양이다. 사람이 Google·GitHub identity 로 가입하고 `players` 에 든다.
   - 추천: 토큰. 2026-12-03 에는 `~/me` 에 OAuth 가 없어서 토큰을 골랐다. 2026-12-15 부터 GitHub 로그인이 켜져서(§1.1) 이 이유는 약해졌다. 다시 고를지는 C 를 만들 때 정한다.
3. 헌법 `<gates>` 는 「게이트 강화·추가는 success_bar 를 전부 도달한 이후에 하나씩」이라고 적는다. `Viewer` 가 게이트 추가인지는 S1 을 시작할 때 정한다. 지금은 코드를 만들지 않아서 순서가 걸리지 않는다. 게이트로 읽으면 S1 은 success_bar 다섯 항목을 모두 이룬 뒤로 미룬다.
4. ego lane 이 붙은 서버에 Member 를 들이기 전에 무엇을 하는가(§1.6).
   - (a) Add-on 을 뗀다(`enabled = false`). 코드 변경이 없다. Keeper 가 브라우저를 못 쓴다.
   - (b) 화면 읽기 넷(`clients`·`read`·`scene`·`screenshot`)과 MCP 브라우저 도구 여섯을 `CanAdmin` 으로 올린다. HTTP 의 `interact`·`command` 와 같아진다. 그러나 PAT 는 `CanAdmin` 을 가질 수 없다(`pat_effect_of_permission`, `lib/auth/auth.ml`, 소스). PAT 로 `/mcp` 에 붙는 호출자가 모두 브라우저 도구를 잃는다. 운영자의 Claude Code 세션(§5)도 포함한다. 내부 bearer 로 `/mcp` 에 붙는 Keeper 도 `Worker` 라서 잃는다. Keeper 가 프로세스 안에서 부르는 경로는 이 판정을 거치지 않는 것으로 읽힌다(`lib/keeper/keeper_tool_in_process_runtime.ml`, 위쪽에서 권한을 보는지는 읽지 않았다).
   - (c) 역할이 아니라 설치가 보이는 범위로 가른다. Keeper 의 내부 bearer 도, Member 와 Service 자격도 `Worker` 라서 역할 권한으로는 Keeper 만 가를 수 없다. 코드에서 Keeper 를 가르는 것은 lane 접근 `Keeper` 이고, 설치가 보이는 범위는 `Shared`·`Operator_only`·`Keeper_only <이름>` 이다(`can_read`). 선언 형식에는 이 값을 적는 필드가 없어서 빈 `sources` 의 설치는 `Shared` 가 된다(§1.6). (c) 는 선언 형식에 그 필드를 새로 만들고 runtime 이 읽게 하는 코드 변경이다. 모든 Keeper 가 쓰고 `Worker` 는 못 쓰는 값은 아직 없다.
   - 추천: 지금은 하지 않는다. §5 의 확인에 넣고, 첫 Member 를 정할 때 (a) 를 하거나 (c) 를 별도 RFC 로 본다. (b) 는 운영자의 Claude Code 세션이 브라우저 도구를 잃어서 추천하지 않는다. 구성원이 없는 동안 이 길을 부르는 쪽은 Keeper, 운영자의 PAT, Service 자격이다.

## 7. 하지 않는 것

- 지금 어떤 읽기도 좁히지 않는다.
- `Worker`·`Admin` 의 권한을 바꾸지 않는다.
- 사람마다 다른 고른 것을 만들지 않는다. 고른 것은 `Viewer` 전체가 같이 쓴다.
- `Viewer` 에게 쓰기를 주지 않는다.
- workspace 사이에서 자동으로 복사하지 않는다.
- 옛 데이터를 읽는 reader 나 converter 를 만들지 않는다. hard cut 이다.

## 8. 이력

- 2026-12-03: 처음 쓴다.
- 2026-12-03: 사용자가 §6 의 1 을 「필요가 보일 때 연다」로 정했다.
- 2026-12-03: 고정점을 main `997c288d9f51` 로 옮겼다. 경로 표에 `/api/v1/music/*` 3행이 더해졌다(자격 없음 GET 1, Admin GET 1·POST 1).
- 2026-12-03: 병합 뒤 터널(§1.7)과 브라우저 lane(§1.6)을 쟀다. §1.5 의 「확인 필요」를 풀고 §6 에 4번을 더했다.
- 2026-12-03: `/mcp` 위에서 `Worker` 가 읽는 resource, wiki 도구, Board 도구를 쟀다(§1.7). 독립 검토의 지적을 고쳤다.
- 2026-12-03: 셋째 scratch 서버에서 운영자 세션과 Service 자격으로 artifact 공유 링크(publish 응답의 주소가 dashboard 주소인 것 포함), 계정 둘 사이의 Board·wiki 공유, 사람용 도구 아홉을 쟀다(§1.9).
- 2026-12-04: publish 응답의 `url` 이 dashboard 의 artifact 상세 주소를 돌려주게 되어 §0, §1.9, §3 의 E, §4.2 의 1 을 고쳤다.
- 2026-12-06: 계정 서버에서 Google 로 가입한 구성원이 읽기 전용 PAT 로 읽는 것과 `/mcp` 의 도구를 쟀다(§1.10). §0 과 §1.8 의 「못 본 것」을 고쳤다.
- 2026-12-18: 터널이 공개 호스트의 모든 경로를 서버로 보내는 것을 설정에서 읽고 바깥에서 다시 쟀다. §0, §1.5, §1.7, §1.9, §3 의 E·D, §4.2 의 1 을 고쳤다.
- 2026-12-18: 독립 검토의 지적을 고쳤다. `~/me` 에 GitHub 로그인이 켜진 것과 가입이 운영자 본인 둘뿐인 것을 적었다(§0, §1.1, §1.8, §4.3, §5, §6 의 2). 개발용 호스트, 터널 요청의 loopback 과 Host 검사를 적었다(§0, §1.7). 운영자 로컬 설정의 호스트 이름은 적지 않는다. §1.9 와 §4.2 의 2 의 문장을 고쳤다.
