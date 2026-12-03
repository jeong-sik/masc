---
rfc: "before-the-first-invite-an-outsider-reads-only-what-was-chosen"
title: "첫 초대 전에, 바깥 사람은 운영자가 고른 것만 읽게 한다"
status: Draft
created: 2026-12-03
updated: 2026-12-03
author: claude
related: ["accounts-read-a-running-installation", "a-person-reads-their-own-and-the-shared"]
---

# 첫 초대 전에, 바깥 사람은 운영자가 고른 것만 읽게 한다 (before-the-first-invite-an-outsider-reads-only-what-was-chosen)

- 통합 RBAC(#56520~#56530, 2026-12-02 병합) 뒤에 사람이 읽을 수 있는 범위를 재서 적고, 「고른 것만 읽기」를 어디에 둘지 정한다.
- 이 RFC 는 코드를 바꾸지 않는다. 사람을 `~/me` 서버에 들이기 전에 무엇이 서 있어야 하는지를 적는다.
- 사용자가 2026-12-03 에 정했다. 「일단 좁은 읽기는 rfc 로 하고」, 「일단 열어두고 차차 올바르게 계정하고 마이그레이션 하는걸로」.
- `docs/rfc/` 에 Draft RFC 둘이 있다. 단일 사용자 서버와 계정 서버가 따로 있던 때 쓴 글이다.
  - `accounts-read-a-running-installation` 이 만든 `Reader` 역할과 `/api/v1/shared/*` 는 #56525·#56529 가 지웠다.
  - `a-person-reads-their-own-and-the-shared` §3.2 는 작업 폴더·저장소·language server 를 호스트의 것으로 보고 구성원에게 닫는다고 적는다. 통합 RBAC 는 다르게 정했다(§3).
  - 이 RFC 는 두 RFC 의 규칙을 쓰지 않는다. 둘을 지우는 일은 이 PR 의 범위 밖이다. 지울 때 이 RFC 의 `related` 도 같은 변경에서 고친다.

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
| 소스 | main `997c288d9f51` 의 코드를 읽어서 얻은 값. 실행하지 않았다 |

## 0. 요약

- 지금 `~/me` 서버에는 구성원이 들어올 길이 없다. 로그인 방법이 `local_operator` 뿐이다(실측). 그래서 지금의 읽기 범위는 노출이 아니다.
- 구성원이 한 명 들어오면 GET 147개를 부른다. 그 가운데 137개가 `CanReadState` 를 요구하고, 작업 폴더의 파일과 git 이력 11개 경로가 여기에 든다(소스). 막는 것은 이름 다섯 가지뿐이다. 격리한 scratch 서버에서 Service 자격이 `memory/private.md` 를 읽었다(실측, §1.4). 그 자격은 `role_of` 가 `Worker` 로 판정한다(소스). `~/me` 의 `common/user-info.md` 와 `memory/` 도 같은 처지다(소스).
- 실수로 보이지 않는다. #56525 본문이 `/api/v1/workspace/*` 를 `Workspace_read` 로 그대로 둔다고 적는다. 이유는 적지 않는다. 팀 workspace 에서 구성원이 파일과 diff 를 보는 일에는 맞아 보인다. 개인 기록이 든 `~/me` 에 구성원을 들이면 같은 설정이 노출이 된다.
- 운영자가 고른 것만 읽는 길은 artifact 공유 하나뿐이다. 같은 스택의 #56529 는 같은 뜻의 역할(`Reader`, `CanReadShared`)을 지웠다.
- 제안: 지금은 아무것도 만들지 않는다. 바깥 사람에게 보여 줄 것이 생기면 artifact 공유나 별도 workspace 로 한다. `~/me` 안에 토큰을 가진 바깥 사람을 들여야 할 때만 `Viewer` 를 만든다(§4).
- 사용자가 정할 것은 §6 에 셋이다. 1번은 2026-12-03 에 정해졌다(필요가 보일 때 연다).

## 1. 지금

2026-12-03 에 main `997c288d9f51` 의 소스와 `~/me` 서버(0.83.26, 127.0.0.1:8935)로 쟀다.
역할 표는 `permissions_for_role` 에서 읽었다. 경로 표는 `Server_route` 등록 호출 411곳(파일 53개)을 읽는 스크립트로 만들었다. 서버는 `curl` 로 불러 상태 코드만 봤다. 스크립트와 결과는 PR 본문에 있다.
코드를 읽은 값은 먼저 main `a406ec48061b` 에서 읽었다. 그 뒤 main 이 23 commit 움직여서, 이름을 적은 `.ml`·`.mli` 20개가 바뀌었는지 `git diff` 로 확인했다. 바뀐 것은 `lib/server/server_ide_lsp_proxy.ml` 하나이고, 언어 서버 요청 실패를 문자열 대신 타입으로 나눈 줄이라 이 RFC 의 주장과 닿지 않는다. 같은 구간에 등록 3행이 더해졌다(`/api/v1/music/*`).

### 1.1 역할과 로그인

- 역할은 셋이다. `Admin` 은 권한 열 개를 모두 갖는다. `Worker` 는 `CanInit`·`CanReset`·`CanAdmin` 만 빼고 갖는다. `Player` 는 `CanPlayMachine` 하나다(`lib/types/types_auth.ml`, 소스).
- 사람의 역할은 주체 상태로 정한다. Admin 표시가 있으면 `Admin`, Player 표시가 있으면 `Player`, 아니면 `Worker` 다. Service 주체는 `role_of` 로 `Worker` 다. 손님 토큰만 주체가 Service 인 채로 인증할 때 역할을 `Player` 로 직접 정한다(`lib/auth_gate.ml`, 소스).
- Member 는 allowlist 에 올린 사람의 첫 로그인으로 생긴다(`lib/auth/authz_types.mli`, 소스). 초대로도 생긴다. 초대는 역할을 `member`·`admin`·`player` 중에서 고른다(`POST /api/v1/auth/invites`, `lib/auth/authz_invite_event.mli`, 소스). 가입할 때 묶는 identity 는 Google 이나 GitHub 다. `Local_operator` identity 는 서버가 시작할 때 자동으로 넣는다. OIDC 흐름과 allowlist 입력으로는 받지 않는다(`lib/auth/authz_external_identity.mli`, 소스). 이 identity 는 loopback 로그인(`POST /api/v1/auth/local-login`)으로 쓴다. 그래서 바깥 사람의 로그인은 OAuth 로 한다.
- `/health` 는 `account_mode: Multi_account` 와 `auth_methods: {google: false, github: false, local_operator: true, dev_token: false}` 를 돌려준다(실측). OAuth 클라이언트가 없어서 운영자 말고는 로그인할 수 없다.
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
- artifact: `/api/v1/published-artifacts/` 는 자격 없이 열린 경로다. 핸들러가 공유로 표시된 것만 자격 없이 내준다. 공유가 아닌 것은 자격이 없으면 401 이고 Human 구성원에게는 열린다. Service·Player 자격으로 부르면 공유된 것도 403 이다(`lib/server/server_routes_http_routes_published_artifacts.ml` `capability_read`, 소스). 링크만 가진 사람(자격 없음)은 공유된 것을 읽는다. 공유 표시는 artifact 마다 Admin 이 정한다(`POST /api/v1/published-artifact-shares`).

### 1.4 작업 폴더와 git

- `GET /api/v1/workspace/{tree,files,children,search,file}` 5개와 `GET /api/v1/git/{branches,worktrees,status,blame,log,diff}` 6개는 `Public_read` 로 등록돼 `CanReadState` 를 요구한다. 구성원이 가진 권한이다. 쓰기(`POST /api/v1/workspace/file`)는 `CanAdmin` 이다(소스).
- 파일 경로의 조각 하나라도 아래 다섯 가지에 걸리면 거절한다. 대소문자는 구별하지 않는다. `..` 와 base path 밖으로 나가는 symlink 도 거절한다(`resolve_workspace_file`, 소스).
  - 이름이 `.git` 이거나 `.ssh` 인 것
  - `.masc` 나 `.env` 로 시작하는 것
  - 이름에 `credentials` 가 든 것
- 내용 검색은 git 으로 찾은 줄마다 같은 규칙으로 파일을 다시 검증하고, 읽을 수 있는 것만 돌려준다(`workspace_search`, 소스).
- `git/diff` 는 내용 검색과 달리 파일마다 검사하지 않는다. 디렉터리 경로도 받고, 규칙은 요청한 경로의 조각만 본다. 결과에는 파일 이름이 없고 바뀐 줄만 이어서 나온다(`Git_unified_diff.parse` 가 파일 머리를 건너뛴다). git 에 올라간 `credentials*` 파일의 바뀐 줄이 diff 로 나올 수 있다(소스, 실행하지 않았다).
- 이 규칙은 「비밀 이름 거부 목록」이다. 「보여도 되는 곳 허용 목록」이 아니다. 이름이 비밀처럼 보이지 않는 개인 기록은 막지 않는다.
- 실측: 운영 서버와 같은 0.83.26 빌드로 임시 폴더에 scratch 서버를 띄웠다(`--port 18950`, 운영 서버는 건드리지 않았다). 폴더에 `memory/private.md`, `docs/public.md`, `.env` 를 두고, 서버를 멈춘 사이에 Service 자격을 발급해서(`masc auth service-credential issue`) 그 자격으로 불렀다.
  - 200: `workspace/file?path=memory/private.md` 가 파일 내용을 돌려줬다. `workspace/search`, `workspace/tree`, `git/log`, `git/branches`, `git/diff` 도 200 이었다.
  - 200: `wiki`, `board`, `dashboard/config`(72660 B), `status` 도 열렸다.
  - 400 `Invalid path`: `.env`, `.masc/auth/admin.token`, `.git/config`, `../../etc/hosts`.
  - 403 `the principal does not hold CanAdmin`: `POST /api/v1/workspace/file`.
  - 401: 같은 파일을 자격 없이 불렀을 때.

### 1.5 자격 없이 부른 결과

- 127.0.0.1:8935 에 자격 없이 GET 했다(상태 코드만, 실측). 401 이 12개다. `/api/v1/board`, `/api/v1/wiki`, `/api/v1/workspace/{tree,file,search}`, `/api/v1/git/{log,branches}`, `/api/v1/dashboard/{config,workspace}`, `/api/v1/status`, `/api/v1/openapi.json`, `/graphql`.
- 200 은 `/health`, `/api/v1/board/flairs`(고정 말머리 목록), `/api/v1/msx/carts`(ROM 파일 이름 목록)다.
- `https://masc.crying.pictures/health` 와 `/api/v1/workspace/tree` 는 404 를 돌려줬다. 터널이 이 서버로 이어져 있지 않거나 이 경로를 가린다. 확인 필요.

### 1.6 못 본 것

- 로그인한 사람(Member)이 읽는 것은 실행해 보지 않았다. OAuth 가 없어서 Member 를 만들 수 없었다. Service 자격과 Member 는 둘 다 `Worker` 역할이다. `Public_read` 경로는 역할이 아니라 `CanReadState` 만 본다(`role_of`, `need_of`, 소스).
- 그래서 이 측정은 구성원이 읽는 범위의 하한이다. 작업 폴더 핸들러는 호출자를 읽지 않아서(`server_routes_http_routes_workspace.ml` 코드에 `Server_auth_context`·`Principal.Human` 이 없다, `rg`) 구성원도 같은 11경로를 읽는다. 사람 전용 핸들러(구성원 artifact, Dashboard 의 `Member_read`, `with_human_member`)는 Service 자격을 거절해서 이 측정으로 보지 못했다. 구성원은 그 경로도 읽는다. PAT 로 들어오면 scope 에 `Read_state` 가 있어야 한다(`lib/auth_gate.ml` `holds`).
- 경로 표는 `Server_route.<등록 함수>` 호출만 센다. 파일은 lib 와 bin 에서 `rg` 로 모았고, 등록 함수를 감싸는 별칭은 찾지 못했다. 경로를 상수로 풀지 못한 행이 42개다(`<이름>` 으로 표시하고, 구성원이 부르는 GET 7개를 포함한다). 시험이 `Http.Router.routes`(`lib/http_server_eio.mli`)로 등록 표를 직접 읽으면 이 한계가 없어진다.
- MCP 도구는 세지 않았다. `/mcp` 는 `Read_auth` 로 들어오고 도구마다 `Tool_catalog` 의 `required_permission` 으로 판정한다. 읽기 도구는 기본이 `CanReadState` 라서(`readonly_tool`) 구성원이 부른다(`lib/tool/tool_catalog.ml`, 소스). 구성원이 MCP 도구로 읽는 것은 이 하한에 들어 있지 않다.
- `GET /api/v1/ide/lsp`(websocket)는 핸들러가 `CanBroadcast` 를 요구해서 구성원이 연다(§1.2). language server 의 루트는 작업 폴더 안으로 막지만(`fpath_within`), 이 파일에서 비밀 이름 거부 목록을 찾지 못했다(`rg`). language server 가 파일 내용을 어디까지 돌려주는지는 실행해 보지 않았다.
- 운영 서버에 대고 `masc auth service-credential list` 를 돌리지 않았다. Service 자격이 이미 있는지 모른다.

## 2. 문제

1. **구성원은 작업 폴더까지 읽고 손님은 공유 기계만 한다. 그 사이에 등급이 없다.** 개인 기록이 든 workspace 에 들일 사람에게 줄 역할이 없다. 고른 것만 읽는 길은 artifact 공유 하나다(§1.3).
2. **구성원의 읽기는 기본으로 열린다.** 경로를 `Public_read` 로 등록하면 구성원이 읽는다. 등록하는 사람이 몰라도 열린다. HTTP 에서 구성원 범위를 정하는 곳은 읽기 등록 144곳(GET 137, POST 7) 하나하나다. MCP 도구는 `Tool_catalog` 의 `required_permission` 으로 따로 판정하고, 읽기 도구는 기본이 `CanReadState` 다(`readonly_tool`, 소스). 이 숫자에 도구는 없다.

고칠 고장의 빈도는 지금 0이다. 구성원이 없다. 고장이 나면 비용은 되돌릴 수 없다. 초대받은 사람이 읽은 개인 기록은 되가져올 수 없다.

## 3. 후보

| 안 | 바깥 사람 | 고르는 방식 | 새 읽기 경로가 생기면 | 비용 |
|---|---|---|---|---|
| E. artifact 공유 | 계정 없이 링크로 | artifact 마다 공유 표시 | 해당 없음 | 이미 있다. 서버가 바깥에서 닿아야 한다(§1.5 확인 필요). 쓰는 길(CLI, 화면)은 읽지 않았다 |
| D. 별도 workspace | 그 workspace 의 구성원 | 그 workspace 에 넣은 것 | 해당 없음 | 코드 0. 사람이 로그인하려면 그 workspace 에 OAuth 클라이언트와 바깥에서 닿는 주소가 필요하다(§4.2). 복사는 손으로 한다 |
| C. 읽기 손님 | 만료되는 토큰 | 종류마다 고른 값 | 닫혀 있다 | §4.3 |
| A. 작업 폴더·git 11경로를 Admin 전용으로 | - | - | 열려 있다 | 작다. #56525 가 그대로 둔 `Workspace_read` 와 반대다. 팀 workspace 의 구성원이 파일과 diff 를 못 본다 |
| B. 등록마다 읽기 등급 타입 | - | - | 컴파일이 깨진다 | 읽기 등록 144행(GET 137, POST 7), 파일 30개. HTTP 등록만이다 |
| F. 범위를 좁힌 PAT | 계정이 있는 사람 | effect 단위. `Read_state` 하나가 읽기 경로 전부를 덮는다 | 열려 있다 | 폴더·artifact 단위로 좁힐 수 없다 |

- A 는 고르지 않는다. #56525 가 그대로 둔 `Workspace_read` 를 뒤집고, 닫는 것도 파일 11경로뿐이다. Dashboard 47개와 wiki 는 그대로 열린다.
- B 는 보류한다. 기반은 있다. TUI 는 route 등급 18개를 닫힌 타입으로 갖는다(`lib/masc_tui/core/rbac.ml` `route_access`). 서버 등록은 읽기 종류 넷(`Public_read`, `Read_auth`, `Permission CanReadState`, `Token_permission CanReadState`)이 모두 `CanReadState` 로 줄어든다(`lib/auth_gate.ml` `need_of`, 소스). B 는 이 둘을 한 타입으로 합친다. 합쳐도 구성원에게 여는 범위는 달라지지 않는다. B 는 HTTP 등록만 덮는다. MCP 도구는 `Tool_catalog` 가 따로 판정하는 두 번째 표면이다(§1.6). 시작 조건은 §4.4.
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

1. 한 artifact 면 E 를 쓴다. 계정이 필요 없다. 서버가 바깥에서 닿아야 한다.
2. 여러 개거나 계정이 필요하면 D 를 쓴다. workspace 를 따로 띄우고 거기에만 사람을 들인다. `~/me` 에는 들이지 않는다. 사람이 로그인하려면 그 workspace 에 OAuth 클라이언트와 바깥에서 닿는 주소가 필요하다. `local_operator` 로그인은 loopback 에서만 된다(`local_login`, 소스). Service 자격을 나눠 주면 `CanReadState` 경로는 읽지만 사람 전용 핸들러가 거절한다(구성원 artifact, `Member_read`, `with_human_member`).
3. 1 과 2 로 안 되고 `~/me` 안의 일부만 토큰을 가진 바깥 사람이 읽어야 하면 C 를 만든다. C 는 #56529 가 지운 `Reader`·`CanReadShared` 와 뜻이 같다. 그래서 사용자 결정이 필요하다. §6 의 1 은 2026-12-03 에 「필요가 보일 때 연다」로 정해졌다.

### 4.3 C 의 모양

- 새 자격 종류 `Viewer_credential`. `Player` 자격(`Authz_player_credential`)과 같은 모양이다. 만료되는 토큰이고 권한이 하나다. 운영자가 발급하고(`issue` 의 `author` 는 `Local_operator` 나 Admin) 받는 사람은 OAuth 가 필요 없다. `~/me` 에는 지금 OAuth 가 없다. `Player` 초대는 이 모양의 선례가 아니다. 초대는 받는 사람이 Google 이나 GitHub identity 로 가입하게 하고 그 사람을 `players` 에 넣는다(`Authz_principal_state.admit`, 소스). 초대는 §6.2 의 로그인한 사람 모양의 선례다.
- 새 권한 `CanViewChosen`. 새 역할 `Viewer` 는 이 권한 하나를 갖는다. `Worker` 와 `Admin` 도 가진다. `has_permission` 은 Admin 을 `_` 한 줄로 모두 허용하고 Worker 와 Player 는 (역할, 권한) 쌍을 모두 적는다(`lib/types/types_auth.ml`). 새 권한을 넣으면 컴파일러가 Worker·Player 의 빠진 쌍을 찾는다. Admin 은 자동으로 갖는다. `Viewer` 줄에는 `_ ->` 를 쓰지 않는다.
- 고른 것을 돌려주는 경로만 `CanViewChosen` 으로 등록한다. `Viewer` 는 `CanReadState` 가 없어서 나머지는 열리지 않는다.
- `Viewer` 자격은 `Player` 처럼 인증할 때 역할을 직접 정한다. 주체는 `Principal.Service` 다(`lib/auth_gate.ml`). 그래서 구성원 artifact 같은 사람 전용 핸들러가 거절한다. `Viewer` 가 artifact 를 읽을 필요는 없다. 링크를 가진 사람은 E 로 읽는다.
- Board 의 글 필터는 역할을 보지 않는다. `board_reader_of` 가 모든 호출자를 `Workspace_member` 로 바꾼다(`lib/server/server_auth_context.ml`). 고른 글만 읽게 하려면 읽는 사람 타입이 하나 더 필요하다(S3).
- 이름은 지운 `Reader`·`CanReadShared` 와 겹치지 않게 쓴다. 옛 `Reader` 는 다른 프로세스의 저장소(`shared_source`)를 읽는 역할이었고, `Viewer` 는 이 서버가 가진 것 가운데 고른 것을 읽는다. 「운영자가 고른 것만 읽는다」는 목적만 같다. `shared_source` 는 다시 만들지 않는다.
- 고른 것은 코드 상수가 아니라 운영자가 설정 파일에 적는 값이다. 파일은 S1 에서 정한다. 후보는 둘이다.
  - `runtime.toml` 의 새 표. 기능별 표(`[wiki_contents]`, `[board]`)가 이미 있다. 2026-12-02 사용자 원칙이 운영 값을 TOML 에 두라는 것이라 이쪽을 추천한다.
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
| OAuth 클라이언트(Google, GitHub) | 운영자가 설정 | 사용자 | 없음(`/health`) |
| 사람 초대 | allowlist 에 올리면 첫 로그인에 Member. 초대(`POST /api/v1/auth/invites`)는 역할 `member`·`admin`·`player` 를 고른다. `masc auth invite` 는 Admin 초대만 쓴다 | 사용자 | 초대를 받는 사람은 Google 이나 GitHub identity 로 가입한다(`Authz_admission_event`, 소스). `~/me` 에는 OAuth 클라이언트가 없다(`/health`) |

첫 초대 전에 사람이 확인한다. 막는 장치가 아니다.

1. 초대받는 사람이 E 나 D 의 사람인가, `Viewer` 인가. 구성원이면 §1.4 의 파일을 읽는다는 것을 알고 있는가.
2. `/health` 의 `auth_methods` 가 의도한 로그인 방법만 켜는가.
3. 초대한 직후 그 사람의 자격으로 §1.5 의 경로를 불러 닫혔는지 본다.

## 6. 사용자가 정할 것

1번은 2026-12-03 에 정해졌다. 2번과 3번은 S1 을 시작할 때 정한다.

1. 지운 `Reader` 와 뜻이 같은 길(C)을 다시 열어도 되는가. 열지 않으면 바깥 사람은 E 와 D 로만 읽는다.
   - 추천: E·D 로 모자란 것이 보일 때 연다. 지금은 요구가 없다.
   - 결정(2026-12-03, 사용자): 필요가 보일 때 연다. 지금은 코드를 만들지 않는다.
2. C 를 만든다면 바깥 사람의 모양은 무엇인가. 만료되는 토큰(`Viewer_credential`)과 로그인한 사람의 역할 중 하나다.
   - 토큰은 OAuth 클라이언트와 로그인 흐름이 필요 없다. 대신 발급·만료·회수 길을 새로 만든다(`Player` 자격과 같은 모양).
   - 로그인한 사람의 모양은 OAuth 클라이언트와 바깥에서 닿는 주소가 필요하다(D 와 같은 비용). 대신 계정이 남는다. `Player` 초대가 이 모양이다. 사람이 Google·GitHub identity 로 가입하고 `players` 에 든다.
   - 추천: 토큰. `~/me` 에 OAuth 가 없다.
3. 헌법 `<gates>` 는 「게이트 강화·추가는 success_bar 를 전부 도달한 이후에 하나씩」이라고 적는다. `Viewer` 가 게이트 추가인지는 S1 을 시작할 때 정한다. 지금은 코드를 만들지 않아서 순서가 걸리지 않는다. 게이트로 읽으면 S1 은 success_bar 다섯 항목을 모두 이룬 뒤로 미룬다.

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
