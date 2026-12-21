# 로그인하기

MASC 서버는 모두 다계정 서버입니다. 클라이언트마다 들어오는 길이 하나씩 있습니다.
그 밖의 자격은 서버가 `401`로 거절합니다. 옛 `masc login --agent`가 만든 토큰과
`admin.token` 파일이 그렇습니다.

[English](sign-in.md)

## 어느 길로 들어오나

| 누가, 어디서 | 실행할 것 | 받는 것 |
|---|---|---|
| 서버를 띄운 사람, 같은 컴퓨터의 브라우저 | `masc dashboard` | 7일 동안 유지되는 브라우저 로그인 |
| 같은 사람, 터미널 UI | `masc` 또는 `masc-tui` | TUI가 알아서 로그인합니다 |
| 같은 사람, MCP 클라이언트(Claude Code, Codex, Claude Desktop) | `masc mcp-config --client …` | 개인 액세스 토큰(PAT) |
| 같은 사람, 스크립트와 `curl` | `masc login` | `.masc/auth/local-operator.session`의 새 세션 |
| 다른 컴퓨터의 사람 | 초대 링크를 연 뒤 GitHub나 Google로 로그인 | 브라우저 로그인 |

여러분은 *로컬 운영자*입니다. 작업 공간을 처음 띄울 때 이 컴퓨터에 만들어지는
Admin입니다. 다른 컴퓨터의 사람은 Admin이 만든 초대로 들어옵니다.

## 이 컴퓨터의 브라우저

```bash
masc dashboard
```

작업 공간이나 포트가 기본값이 아니면 `--base-path`와 `--port`를 붙입니다.
`--page patchbay`를 붙이면 첫 화면 대신 패치베이가 열립니다.

1. 명령이 커널에 이 작업 공간의 서버가 누구인지 묻습니다. 키는 그 서버에만 보냅니다.
2. 서버가 한 번만, 2분 안에 쓸 수 있는 로그인 링크를 돌려줍니다.
3. 명령이 링크를 출력하고 브라우저로 엽니다. 페이지가 로그인한 뒤 `/dashboard`로
   넘어갑니다. `--page patchbay`면 패치베이로 넘어갑니다.

대시보드가 보이지 않으면 출력된 링크를 이 컴퓨터의 Chrome이나 Firefox에 직접
엽니다. 2분이 지났으면 `masc dashboard`를 다시 실행합니다.

- **Safari**는 `http://` 주소에서 로그인을 남기지 않습니다. 페이지가 그렇게
  알려 줍니다. Chrome이나 Firefox를 쓰세요.
- **이 컴퓨터에서만 됩니다.** 링크는 `127.0.0.1`이나 `localhost` 주소에서만
  열립니다. 터널이나 다른 호스트 이름으로 열면 서버가 거절합니다. 그때는 초대로
  로그인합니다.
- **명령 없이.** `http://127.0.0.1:8935/dashboard#account`를 열고
  `.masc/auth/local-operator.key`의 내용을 Local operator key 칸에 붙여 넣습니다.

## 터미널 UI

`masc`(터미널에서 하위 명령 없이)와 `masc-tui`는 알아서 로그인합니다. 아래에서
먼저 있는 것을 씁니다.

1. `masc-tui`의 `--token <token>`
2. 환경 변수 `MASC_TOKEN`
3. `.masc/auth/local-operator.session`
4. `.masc/auth/local-operator.pat`

TUI는 루프백 주소에서만 작업 공간의 파일을 읽습니다. `--url`로 주소를
직접 지정했다면 `--base-path`도 지정합니다. 로컬 서버가 로그인을 지원하면
거절된 저장 세션을 `.masc/auth/local-operator.key`로 다시 발급받을 수 있습니다.

원격 서버에 연결하려면 그 서버의 대시보드에 로그인해 본인의 PAT를 발급받고
`MASC_TOKEN`이나 `masc-tui --token`으로 넘깁니다. 관찰 이벤트에는 세션
쿠키가 필요하므로 TUI에서는 PAT 권한으로 가능한 조회를 사용합니다.

## MCP 클라이언트

```bash
masc mcp-config --client codex           # claude-desktop, env 도 있습니다
```

명령은 여러분에게 PAT를 발급하고 `.masc/auth/local-operator.pat`에 저장한 뒤
클라이언트 설정을 출력합니다. PAT로는 읽고 도구를 쓸 수 있지만 Admin 권한은
없습니다. 클라이언트별 설정과 Claude Code의 `.mcp.json` 항목은
[MCP 템플릿](../MCP-TEMPLATE.md)에 있습니다.

PAT는 대시보드의 Account → Personal Access Tokens에서 폐기합니다.

## 스크립트와 `curl`

**읽기**는 PAT로 합니다.

```bash
curl -fsS -H "Authorization: Bearer $MASC_TOKEN" \
  http://127.0.0.1:8935/health | jq '.paths'
```

자격 없이 부르면 `/health`는 `server`, `version`, `account_mode`,
`auth_methods`만 답합니다.

**Admin 요청**(`/health?full=1`, Keeper directive, 음성 설정, 설정 변경)은
CLI처럼 로컬 운영자의 세션으로 보냅니다. 세션 쿠키, 서버의 `Origin`, 세션의
CSRF 토큰을 같이 보냅니다.

```bash
MASC=http://127.0.0.1:8935
BASE=/path/to/workspace
masc login --base-path "$BASE"   # 서버가 떠 있으면 key 로 로그인해 새 세션을 저장합니다
COOKIE="__Host-masc_session=$(cat "$BASE/.masc/auth/local-operator.session")"
CSRF=$(curl -fsS -H "Cookie: $COOKIE" "$MASC/auth/session" | jq -er .csrf_token)
admin_curl() {
  curl -fsS -H "Cookie: $COOKIE" -H "Origin: $MASC" -H "x-masc-csrf-token: $CSRF" "$@"
}

admin_curl "$MASC/health?full=1" | jq '.paths'
```

세션은 7일 동안 유지됩니다. `masc login`은 비밀 값을 출력하지 않습니다.

## 다른 컴퓨터의 사람

Admin이 대시보드의 Account → Invites에서 초대를 만들고 링크를 보냅니다. 받은
사람이 링크를 열고 GitHub나 Google로 로그인합니다. 서버에는 먼저 https 주소와
GitHub나 Google 로그인 클라이언트가 있어야 합니다.
[계정 서버 설정](account-server-setup.md)과 [초대](account-server-invitations.md)를
보세요.

## `.masc/auth/` 아래 파일

모두 권한 `0600`이고, 여러분만 읽을 수 있는 디렉터리에 있습니다. Git이나
메시지에 넣지 않습니다.

| 파일 | 무엇인가 |
|---|---|
| `local-operator.key` | 로컬 운영자를 로그인시키는 비밀 값. 작업 공간을 처음 띄울 때 한 번 만들어집니다. |
| `local-operator.session` | 로컬 운영자의 지금 세션. TUI와 CLI가 보냅니다. |
| `local-operator.pat` | `masc mcp-config`가 마지막으로 발급한 PAT. |
| `local-operator-link.html` | `masc dashboard`가 마지막으로 연 페이지. 한 번 쓰였거나 2분이 지나면 링크가 죽습니다. |

## 안 될 때

| 보이는 것 | 이유 | 할 일 |
|---|---|---|
| `401` `multi-account mode refuses a legacy bearer` | 옛 토큰입니다: `masc login --agent`, `admin.token` | 위의 길 중 하나를 씁니다. MCP 클라이언트는 `masc mcp-config`를 다시 실행합니다. |
| `/mcp`에서 `401` `multi-account mode reads no credential from a query string` | 주소에 토큰을 넣었습니다(`?token=`) | PAT를 `Authorization` 헤더로 보냅니다. |
| `/api/v1/auth/events`에서 `?token=`으로 `401` 또는 PAT로 `403` | 관찰 이벤트에는 세션 쿠키가 필요합니다 | 같은 출처의 대시보드에 로그인하면 브라우저가 세션 쿠키를 보냅니다. |
| 첫 화면 `/`에 「이 컴퓨터에서 로그인」 카드가 없다 | 이 컴퓨터에서 온 요청이 아니거나, 작업 공간에 `local-operator.key`가 없거나, 로컬 운영자가 꺼졌거나 Admin이 아닙니다 | 서버를 띄운 컴퓨터에서 `http://127.0.0.1:8935/`를 엽니다. 다른 곳에서는 초대로 들어옵니다. |
| `masc dashboard`: `no local operator key is installed` 또는 `the server has no local operator sign-in` | 키 파일이 없습니다. 처음 띄울 때만 만들어집니다. | 다른 Admin의 초대로 로그인합니다. |
| `masc dashboard`: `refused the local operator: it is disabled or no longer an Admin` | 로컬 운영자가 꺼졌거나 Admin이 아닙니다 | 다른 Admin이 Account → Members에서 켜거나 Admin을 다시 줍니다. |
| `masc dashboard`가 `Nothing was sent.`로 끝난다 | 커널이 그 포트에서 이 작업 공간의 서버를 찾지 못했습니다 | 서버를 띄우거나, 서버가 쓰는 `--base-path`와 `--port`를 넘깁니다. |
| 링크 페이지: 링크가 만료됐거나 이미 쓰였다 | 링크는 한 번만, 2분 안에 씁니다 | `masc dashboard`를 다시 실행합니다. |
| 링크 페이지: 브라우저가 로그인 쿠키를 저장하지 않았다 | `http://`의 Safari | 링크를 Chrome이나 Firefox로 엽니다. |
| Admin 경로에서 PAT가 `403` | PAT는 Admin 권한이 없습니다 | [스크립트와 `curl`](#스크립트와-curl)처럼 세션을 보냅니다. |
