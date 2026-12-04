---
rfc: "sign-in-after-rbac"
title: "RBAC 뒤에는 로컬 운영자도 한 길로 들어오고, 옛 bearer 의 흔적은 지운다"
status: Draft
created: 2026-12-03
updated: 2026-12-03
author: claude
related: []
---

# RBAC 뒤에는 로컬 운영자도 한 길로 들어오고, 옛 bearer 의 흔적은 지운다 (sign-in-after-rbac)

- 근거는 main `5ea0654a7d01` 의 코드와 `~/me` 서버(0.83.26)에 보낸 읽기 요청이다. 서버 상태를 바꾸는 요청은 보내지 않았다.
- #56638 이 `masc login`·`masc mcp-config` 를 다계정으로 바꾸고, `masc token`·`masc oauth-client` 를 지우고, 셋업 재개의 403 을 고쳤다. 이 RFC 는 그 뒤에 남은 것을 다룬다.
- RBAC 스택(#56520~#56530)은 단일 사용자 서버를 지웠다. 모든 서버가 다계정 RBAC 로 뜬다. 그런데 사람에게 「어떻게 들어오는지」를 알려 주는 명령·화면·문서는 옛 서버를 기준으로 남아 있다.

## 0. 요약

- 로컬 운영자는 브라우저에서 `masc dashboard` 한 번으로 로그인한다. 명령이 한 번만 쓰는 로그인 링크를 받아 브라우저로 연다(§3.1).
- `127.0.0.1` 의 `/` 화면은 「GitHub 로그인이 없어요, 운영자에게 알려 주세요」 대신 로컬 운영자가 들어오는 길을 보여 준다(§3.2).
- `masc mcp-config` 는 #56638 부터 PAT 를 발급한다. `quickstart.sh` 와 문서를 그 명령에 맞춘다(§3.3).
- 아무 데서도 닿지 않는 서버 코드는 지운다(§3.4).
- 옛 credential 저장소(`.masc/auth/agents/`)는 인증에 쓰이지 않지만 명부로는 아직 읽힌다. 읽는 곳을 authz 상태로 옮기고 저장소를 지운다(§3.5).
- 옛 방식을 가르치는 문서는 지우고, 지금 방식을 한 가이드로 쓴다(§3.6).

## 1. 지금 무엇이 깨졌나

### 1.1 사람이 겪는 것

| 하려는 일 | 지금 일어나는 일 | 근거 |
|---|---|---|
| 브라우저로 `http://127.0.0.1:8935/` 를 연다 | 「이 서버에는 GitHub 로그인이 설정되어 있지 않아요. 이 서버를 운영하는 사람에게 알려 주세요」. 로컬 운영자 로그인은 화면에 없다. 운영자가 바로 그 사람이다 | `GET /` 응답 본문. `Auth_preview.home_page` 는 `google`·`github` 만 받는다 |
| 대시보드에 로그인한다 | `#account` 화면에 `local-operator.key` 의 내용을 붙여 넣어야 한다. 키 파일의 위치는 화면 어디에도 없다 | `dashboard/src/workspaces/account/index.ts` 의 `Local Operator Key (Loopback Only)` 칸 |
| 옛 runbook 대로 `masc login` 토큰이나 `?token=` URL 로 연다 | 401 `multi-account mode refuses a legacy bearer` | `lib/auth_gate.ml:259`, `lib/auth/authz_credential_presentation.ml:80-82` |
| `./quickstart.sh` 를 돌린다 | `mcp-client.env` 가 생기지 않는다. `masc login` 에 #56638 이 지운 `--agent`·`--role`·`--shell` 을 넘겨 Cmdliner 가 거절한다. release CI 의 `scripts/quickstart-smoke.sh` 단계는 이 파일과 옛 raw token 파일을 읽는다 | `quickstart.sh:96-104`, `.github/workflows/release-build.yml:298-299` |
| README 대로 `masc mcp-config --agent …` 를 친다 | Cmdliner 가 모르는 플래그로 거절한다 | `README.md` 「MCP client setup」, `docs/MCP-TEMPLATE.md` |
| `masc_status` 를 본다 | User·Service 호출자에게 「Lifecycle actions are credential-blocked」 | `lib/tool_workspace.ml:37-74` 가 옛 저장소에서 호출자 이름의 credential 을 찾는다 |

### 1.2 코드에 남은 것

- 서버가 받는 credential 은 넷뿐이다: 브라우저 세션 쿠키, PAT, Service credential, Player credential. 나머지 bearer, `x-masc-internal-token` 헤더, query credential, `mat_` OAuth 토큰은 판정 전에 거절한다(`lib/auth_gate.ml:220-262`).
- 옛 bearer 를 만드는 `Auth_login` 과 `Auth_token_inventory` 는 이제 시험과 `Auth_token_prune` 만 부른다. 옛 저장소 시험이 `Auth_login.mint` 로 fixture 를 만들어서, 옛 저장소(§3.5)와 함께 지운다.
- 시험 harness 의 `harness_mint_admin_token`(`scripts/harness/lib/server_bootstrap.sh`)은 `masc login --role admin --json` 의 `bearer_token` 을 읽는다. 그 명령은 이제 bearer 를 내지 않고, Admin 은 PAT 로 받을 수 없다(`Pat_admin_permission`). `lane-addon-images.yml` 의 host lifecycle 확인이 이 함수를 부른다.
- MCP OAuth 서버(`Server_oauth_service`, `Auth_oauth`)는 등록된 route 가 없다(`server_account_table.ml:46`).
- dev-token 은 `Route_access.Loopback_dev_token` 이라는 이름과 `/health` 의 `dev_token: false` 만 남았다.
- TUI 는 서버가 보내지 않는 `"single_user"` 모드를 아직 해석하고, 그 분기에서 `admin.token` 을 찾는다(`lib/masc_tui/protocol/wire_common.ml:393-396`, `lib/masc_tui/app/cmd_executor.ml`).
- `/auth/session` 은 #56529 가 지운 공유 원본의 `reads_shared_source` 를 아직 답한다.
- 옛 계정 콘솔 번들(`dashboard/src/accounts/`, `vite.accounts.config.ts`)이 아직 빌드되고 `/accounts/console/assets/` 로 나간다. `/accounts/console` 자체는 `/dashboard#account` 로 보낸다.

## 2. 사람이 하는 일 — 목표 상태

| 누가·어디서 | 하는 일 | 무엇이 credential 이 되나 |
|---|---|---|
| 서버를 띄운 사람, 같은 컴퓨터의 브라우저 | `masc dashboard` | 한 번만 쓰는 링크 → 브라우저 세션 쿠키(7일) |
| 같은 사람, TUI | `masc` 또는 `masc-tui` | TUI 가 `local-operator.session` 을 읽고, 끝나면 키로 다시 받는다(지금과 같다) |
| 같은 사람, MCP 클라이언트 | `masc mcp-config --client <client>` | PAT. 설정에 그대로 붙여 넣는다 |
| 다른 사람, 다른 컴퓨터 | 초대 링크 → GitHub·Google 로그인 | 브라우저 세션. MCP 는 대시보드에서 만든 PAT |

밖에서 들어오는 길(OAuth·초대)은 이미 있고 [account-server-setup](../guides/account-server-setup.md) 이 설명한다. 이 RFC 는 그 길을 바꾸지 않는다.

## 3. 설계

### 3.1 한 번만 쓰는 로그인 링크 — `masc dashboard`

브라우저는 파일을 읽지 못한다. 그래서 지금은 사람이 키 파일을 열어 내용을 붙여 넣는다. 키를 가진 쪽은 터미널이다. 터미널이 키를 한 번만 쓰는 코드로 바꿔 브라우저에 넘긴다.

흐름:

1. `masc dashboard [--base-path] [--port]` 가 커널에 이 작업 공간의 lease owner 와 그 포트를 두 번 묻는다(`Server_upgrade_preparation.owner_without_making`, `confirm`). 확인된 서버가 없으면 키를 보내지 않고 끝난다.
2. 명령이 `<base>/.masc/auth/local-operator.key` 를 읽어 `POST /api/v1/auth/local-login-links` 에 `{"key": "<key>"}` 를 보낸다. `Origin` 헤더는 보내지 않는다.
3. 서버가 `local-login` 과 같은 조건으로 판정한다. 연결이 loopback 이고, Host 가 loopback 이고, 다른 origin 이 아니고, 키가 맞고, `Local_operator` 가 활성 Admin 이어야 한다.
4. 서버는 32바이트 무작위 코드를 만들어 그 digest 를 메모리에 둔다. 답은 `{"code": …, "expires_at_ms": …}` 다.
5. 명령은 `<origin>/auth/local#<code>` 를 터미널에 출력한다. 그리고 그 주소로 넘기는 페이지를 `<base>/.masc/auth/local-operator-link.html`(0600)에 쓰고, 이 파일 경로를 브라우저로 연다(macOS `open`, 그 밖은 `xdg-open`). 열지 못하면 출력한 링크를 사람이 연다.
6. `GET /auth/local` 은 `Account_page` 틀의 페이지다. nonce 가 붙은 스크립트가 다음을 한다.
   - fragment 를 읽고 `history.replaceState` 로 주소에서 지운다.
   - `POST /api/v1/auth/local-login` 에 `{"link": "<code>"}` 를 보낸다.
   - 200 이면 `/auth/session` 을 읽어 쿠키가 남았는지 본다. 남았으면 `/dashboard` 로 가고, 아니면(http 의 Safari) 다른 브라우저로 열라고 말한다.
   - 아니면 「링크가 만료됐거나 이미 쓰였어요. 터미널에서 `masc dashboard` 를 다시 실행해 주세요」를 보여 준다.
7. 서버는 `Local_operator` 가 활성 Admin 인지, 세션 쿠키가 둘 이상 오지 않았는지 먼저 본다. 그 뒤에 코드의 digest 를 표에서 꺼내면서 지운다. 만료 전이면 `local-login` 과 같은 세션을 발급한다. 그래서 거절된 요청은 코드를 쓰지 않는다.

정한 것과 이유:

- **코드는 fragment 에 둔다.** 브라우저는 fragment 를 서버로 보내지 않는다. 그래서 코드가 접근 로그와 프록시 로그에 남지 않는다. 초대 링크(`/accounts/invite#<token>`)와 같은 방식이다.
- **한 번만 쓰고, 2분 뒤 만료한다.** 링크는 브라우저 기록에 남을 수 있다. 쓴 코드는 표에서 사라지고, 안 쓴 코드도 2분 뒤 받지 않는다. 시간 만료는 domain 상태가 아니라 credential 의 안전 경계다(헌장 `budget_gate` 의 예외).
- **표는 메모리에만 둔다.** 서버가 다시 시작하면 표가 비고, 받아 둔 링크도 쓸 수 없다. 사람이 명령을 다시 실행하면 된다. 디스크에 두면 지울 일과 손상 정책이 생긴다.
- **코드를 만들 권한은 키와 같다.** 링크는 키로 할 수 있는 일(local-login)만 한다. 키를 가진 터미널이 키를 브라우저에 직접 붙여 넣는 대신 일회용 값으로 바꾸는 것뿐이다. 새 권한은 생기지 않는다.
- **코드는 프로세스 인자에 나오지 않는다.** 같은 컴퓨터의 다른 계정도 `ps` 로 모든 프로세스의 인자를 읽는다. 링크를 `open` 의 인자로 넘기면 그 계정이 코드를 먼저 쓸 수 있다. 키 파일이 0600 인 이유가 그 계정을 막는 것이니, 링크가 그 벽을 넘으면 새 권한이 생긴다. 그래서 브라우저에는 주인만 읽는 리다이렉트 파일의 경로만 넘긴다(Jupyter 와 같은 방식). 한계: Linux 의 snap Firefox 는 숨김 디렉터리를 읽지 못한다. 그때는 터미널에 출력한 링크를 쓴다.
- **키는 커널이 확인한 서버에만 보낸다.** 서버가 꺼진 사이 다른 프로세스가 그 포트를 잡았으면, 키를 받은 그 프로세스가 영구 Admin 이 된다. 명령은 커널이 이 작업 공간의 lease owner 로 부르는 서버에만 보낸다. 모델 재개(`masc_cli_model_resume.ml`)와 같은 방식이다.
- **`local-login` 의 body 는 닫힌 합이 된다.** `{"key": …}` 또는 `{"link": …}` 둘 중 하나이고, 다른 모양은 400 이다. 세션을 발급하는 코드는 한 곳에 둔다.
- **표에 상한을 두지 않는다.** 코드를 만들려면 loopback 에서 키를 가져야 한다. 만들 때마다 만료된 코드를 지운다.

### 3.2 `/` 화면

- `Auth_preview.home_page` 가 `local_operator : bool` 을 받는다. 값은 요청이 loopback 이고 `Login_routes.local_operator_available` 일 때 참이다.
- 참이면 화면이 「이 컴퓨터에서 서버를 띄운 사람이라면」을 먼저 보여 준다. 터미널에서 `masc dashboard` 를 실행하라는 안내다. 키를 직접 붙여 넣는 길(`/dashboard#account`)도 같이 적는다.
- GitHub·Google 이 둘 다 없고 로컬 운영자 길이 있으면 「운영자에게 알려 주세요」 문단을 내지 않는다. 둘 다 없고 로컬 길도 없을 때만 낸다.
- 대시보드의 계정 화면(`#account`)도 키 칸 위에 같은 안내 한 줄과 키 파일 경로를 보여 준다.

### 3.3 `quickstart.sh` 와 MCP 연결 안내

- `masc mcp-config` 는 #56638 부터 로컬 운영자의 PAT 를 발급한다. 서버가 떠 있으면 커널이 확인한 서버에서 받고, 없으면 작업 공간 lease 아래에서 바로 발급한다. PAT 는 `.masc/auth/local-operator.pat`(0600)에 저장한다. 이 RFC 는 이 명령을 바꾸지 않는다.
- `quickstart.sh` 는 서버가 준비된 뒤 `masc mcp-config --client env --client-env MASC_TOKEN` 의 출력을 `mcp-client.env`(0600)에 쓴다. 브라우저는 `masc dashboard` 로 연다(§3.1).
- `scripts/quickstart-smoke.sh` 는 옛 raw token 파일 대신 `local-operator.pat` 를 읽고, 그 값이 export 된 `MASC_TOKEN` 과 같은지 본 뒤 MCP `initialize` 를 보낸다.
- README·README.ko·`docs/MCP-TEMPLATE.md` 의 `--agent` 예시를 지금 명령으로 바꾼다. Claude Code 는 header 가 `${MASC_TOKEN}` 을 읽는 `.mcp.json` 항목으로 안내한다. `claude mcp add … --header "Authorization: Bearer <PAT>"` 는 만료 없는 PAT 를 `claude` 프로세스 인자에 넣으니(§3.1 과 같은 노출) 권하지 않는다. Claude Code 는 `.mcp.json` 의 `headers` 에서 `${VAR}` 를 펼친다(code.claude.com/docs/en/mcp, 2026-12-03 확인).

### 3.4 지우는 것

| 지우는 것 | 이유 |
|---|---|
| `Auth_login`, `Auth_token_inventory`, `Auth_token_prune`, 그 시험 | 만드는 credential 을 서버가 거절한다. 옛 저장소 fixture 와 묶여 §3.5 에서 지운다 |
| `Server_oauth_service`, `Server_oauth_client_metadata_fetch`, `Server_oauth_step_up`, `Auth_oauth`(PKCE 함수는 쓰는 곳 옆으로 옮긴다), `Auth_oauth_client_metadata`, `Presentation.Mcp_oauth_token`, `Route_access.Oauth_protocol`, 그 시험 | 등록된 route 가 없다. `mat_` 토큰은 판정 전에 거절한다 |
| `Route_access.Loopback_dev_token`, `/health` 와 TUI 의 `dev_token` | 경로가 없고 값은 늘 `false` 다 |
| `MASC_HTTP_AUTH_STRICT` 를 보는 `ensure_strict_http_token_auth` 와 그것만 부르는 옛 authorizer(`Server_auth.authorize_*`, `verify_mcp_*`, `verify_or_legacy`) | 읽는 코드가 없거나 판정이 먼저 거절한다 |
| TUI 의 `Host_shell` 분기와 `admin.token` 찾기 | 서버는 늘 `Multi_account` 를 보낸다 |
| `/auth/session` 의 `reads_shared_source`, 대시보드의 해석 | 공유 원본은 #56529 가 지웠다 |
| 옛 계정 콘솔 번들(`dashboard/src/accounts/`, `vite.accounts.config.ts`, `/accounts/console/assets/`) | `/accounts/console` 은 대시보드로 보낸다. 번들을 여는 화면이 없다 |
| `Server_oauth_metadata` 의 `WWW-Authenticate` 도전 | 서버가 내지 않는 `/.well-known/oauth-protected-resource` 를 가리킨다 |

### 3.5 옛 credential 명부를 authz 상태로 옮긴다

옛 저장소는 `.masc/auth/` 의 credential 파일, token 파일, 그 transaction 과 색인이다. 이제 아무도 이 저장소로 인증하지 않는다. 입구는 legacy bearer 를 받지 않는다. 그래도 아래 자리는 여전히 이 저장소를 읽거나 쓴다. 부팅이 읽는 `config.json` 은 옛 저장소가 아니라서 남긴다.

| 자리 | 지금 하는 일 | 옮길 곳 |
|---|---|---|
| Play 명부(`Play_seat.hand_to`) | 옛 Admin·Player credential 이름을 넘겨받을 사람으로 센다 | Keeper, 활성 사람(User_id), 활성 Player credential 의 손님 |
| DOS 보유자 이탈·호출자 참여 | 저장소에 credential 파일이 있으면 그것으로 판정한다 | 권한 기록의 사람·Player credential |
| Play SSE 좌석 만료 | 옛 credential 의 만료 시각으로 깬다 | 활성 Player credential 의 가장 이른 만료 |
| `masc_status` 의 credential 줄 | PAT·사람 호출자를 credential-blocked 로 보고한다 | 지운다. 입구가 이미 받아들였다 |
| fleet scan, 대시보드 purge | 저장소 파일로 외부 클라이언트를 가르고 지운다 | 권한 기록 또는 지움 |
| `/health` 의 `internal_mcp_auth`, 부팅의 credential 쓰기·감사·prune | 내부 Keeper token 과 Admin credential 을 만든다 | 지운다 |
| `Server_auth` 의 `None` 갈래, `sse.ml` 의 token 읽기, 옛 `Play_invite` 함수 | 입구가 bearer 를 받지 않아 닿지 않는다 | 지운다 |

결정:

- 넘겨받을 사람 명부에는 Keeper, 활성 사람, 활성 Player credential 의 손님이 든다. 사람은 User_id 로 보인다. 권한 기록에는 표시 이름이 없다. Member 도 사람이라 든다(사용자 결정 2026-12-04). 브라우저 좌석에서 나간 이름은 지금처럼 다시 들어올 때까지 빠진다.
- 보유자 이탈은 #56848 의 판정을 따른다. 활성 사람과 활성 Player credential 은 컨트롤러를 지킨다. 열려 있지만 모두 만료된 Player credential 은 `Credential_expired` 다. 권한 기록이 모르는 이름은 `No_credential` 이다. 기록을 읽을 수 없으면 보유자를 지킨다.
- 브라우저에서 나간 좌석은 MCP 로도 기계를 움직이지 못한다. 어느 길로 오든 같은 참여 기록을 읽는다.
- 지운 운영자 Keeper 의 엔진 이름 예약은 이 일의 범위 밖이다. 권한 기록에 예약을 푸는 기록이 없다.
- 디스크에 남은 옛 파일은 지우지 않는다. 읽는 코드가 없어진다는 것을 CHANGELOG 에 적는다.

PR 순서는 C1(Play 명부·보유자·좌석 만료) → C2(닿지 않는 Play 경로) → C7(Play 좌석 잠금)이 한 줄이다. C3(status·fleet·purge), C4(부팅 쓰기·`/health`), C5(`Server_auth` 의 `None` 갈래), C6(SSE)은 따로 간다. C8 은 fixture 를 옮긴 뒤 저장소 모듈과 그 시험을 지운다. C9 는 남은 타입·스크립트·문서를 정리한다. C8 에서 `config.json` 의 `workspace_secret_hash`·`token_expiry_hours` 를 어떻게 할지 묻는다. 디코더가 모르는 필드를 거절하기 때문이다.

### 3.6 문서

- 지운다: `docs/LOCAL-DASHBOARD-AUTH-RUNBOOK.md`.
- 새로 쓴다: `docs/guides/sign-in.md` 와 `docs/guides/sign-in.ko.md`. §2 의 네 줄을 사람 순서대로 설명하고, 자주 보는 오류(401 legacy bearer, Safari 의 http 쿠키, 터널 주소에서 거절되는 로컬 로그인)를 표로 둔다.
- 고친다: `README.md`·`README.ko.md` 의 「MCP client setup」과 `/health` 문단, `docs/INSTALL.md`·`INSTALL.ko.md` 에 「대시보드 열기」, `docs/TUI-GUIDE.md` 의 인증 순서, `docs/MCP-TEMPLATE.md`, `docs/DASHBOARD-INTEGRATION.md`, `docs/spec/09-server-transport.md`, `docs/VOICE-RUNBOOK.md`, `docs/CHECKPOINT-PURGE-RUNBOOK.md`, `docs/LOGGING.md`, `docs/guides/account-server-mcp.md` 의 단일 사용자 문장.

## 4. 하지 않는 것

- 밖에서 들어오는 OAuth·초대 흐름은 바꾸지 않는다.
- PAT 에 이름표를 붙이지 않는다. 서버의 PAT 기록에 그런 칸이 없고, 이 RFC 의 문제를 푸는 데 필요하지 않다.
- 로컬 운영자를 위한 별도 역할을 만들지 않는다. 지금처럼 Admin 이다.
- `harness_mint_admin_token` 은 고치지 않는다. 스크립트가 Admin 으로 붙는 길(로컬 운영자 세션 쿠키와 CSRF, 또는 Service credential)을 고르는 일이라 따로 이슈로 다룬다.
- `masc mcp-config` 의 PAT 범위와 동작은 #56638 그대로 둔다.

## 5. PR 나누기

두 스택으로 나눈다. 사람이 쓰는 길(A)을 먼저 착지시키고, 안쪽 정리(B)는 따로 간다.

스택 A — 들어오는 길

1. 이 RFC.
2. `feat(auth)`: 한 번만 쓰는 로그인 링크, `masc dashboard`, `/auth/local` 페이지, `/` 와 `#account` 의 안내(§3.1, §3.2).
3. `fix(quickstart)`: `quickstart.sh`·`scripts/quickstart-smoke.sh` 와 README·`docs/MCP-TEMPLATE.md` 의 MCP 연결 안내(§3.3).
4. `docs`: §3.6 의 나머지.

스택 B — 안쪽 정리

1. `refactor(auth)`: MCP OAuth 서버·dev-token·`MASC_HTTP_AUTH_STRICT`·옛 authorizer 삭제.
2. `refactor(tui,dashboard)`: `Host_shell`, `reads_shared_source`, 옛 계정 콘솔 번들 삭제.
3. 이후: §3.5 의 명부 이전과 `Auth_login`·`Auth_token_inventory` 삭제.

## 6. 확인 방법

- 링크: 서버 시험이 키 → 코드 → 세션을 지나고, 같은 코드의 두 번째 사용과 만료된 코드가 401 인지 본다. loopback 이 아닌 Host 와 다른 origin 은 코드를 만들지 못한다.
- `/`: loopback 요청에만 로컬 안내가 나오는지 본다.
- quickstart: `quickstart-smoke.sh` 가 `mcp-client.env` 와 `local-operator.pat` 를 찾고 MCP `initialize` 에 200 을 받는지 release CI 단계로 본다.
- 브라우저: `masc dashboard` 로 Chrome 에서 대시보드가 로그인된 채 열리는지 화면으로 확인하고 PR 본문에 남긴다.
