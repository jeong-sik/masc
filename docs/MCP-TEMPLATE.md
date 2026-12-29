---
status: reference
---

# MCP 클라이언트 연결

MASC의 공개 MCP 경로는 `http://127.0.0.1:8935/mcp`입니다. 기본 로컬 실행도
토큰 인증을 요구합니다. URL만 등록하면 `401 Unauthorized`가 정상 동작입니다.

## 토큰 받기

MCP 클라이언트는 로컬 운영자의 개인 액세스 토큰(PAT)으로 붙습니다.
`masc mcp-config`가 PAT를 발급하고 클라이언트 설정을 출력합니다. 서버를 띄운
작업 공간과 포트를 그대로 지정합니다.

```bash
masc mcp-config --base-path /path/to/project --port 8935 --client codex
masc mcp-config --base-path /path/to/project --port 8935 --client claude-desktop
masc mcp-config --base-path /path/to/project --port 8935 --client env
```

- 서버가 떠 있으면 커널이 작업 공간의 주인으로 확인한 그 서버에서 PAT를 받습니다.
  서버가 없으면 작업 공간에서 바로 발급합니다.
- PAT는 `<base-path>/.masc/auth/local-operator.pat`(권한 `0600`)에 저장되고 출력에도
  나옵니다. 출력을 저장소나 이슈에 붙여 넣지 않습니다.
- 범위는 모든 런타임, `direct` 채널, `read_state`·`invoke_model`·`use_tool`·
  `manage_own_keeper`·`manage_operator_keeper`입니다. Admin 권한은 없습니다.
- `manage_operator_keeper`가 있어서 운영자 계정이 Admin인 동안 이 PAT로 운영 Keeper를
  읽고 다룹니다. 이 효과가 없는 예전 PAT는 `masc mcp-config`로 다시 받습니다.
  이 효과가 없는 PAT로 운영 Keeper를 부르면 거절 문장이 `manage_operator_keeper`를 말합니다.
- `masc_keeper_up`·`masc_keeper_down`·`masc_keeper_reset`처럼 Admin 권한이 필요한 도구는
  예외입니다. 운영자 계정이 Admin이어도, PAT의 범위를 넓혀도 거절됩니다. 그런 일은
  Admin으로 로그인한 대시보드에서 합니다.
- 90일 뒤에 만료됩니다. `--expiring`(24시간), `--expiry-hours N`,
  `--no-expiry`(만료 없음)로 기간을 바꿉니다. 서버를 다시 시작해도 그대로 씁니다.
- 이름은 `mcp-config codex`처럼 클라이언트를 따라 붙습니다. `--name NAME`을 주면 그
  이름을 씁니다.
- 실행할 때마다 새 PAT가 발급되고 저장된 파일을 바꿉니다. 이전 PAT는 계속 쓸 수
  있습니다. 이름이 같은 PAT가 살아 있으면 명령이 id와 마지막으로 쓰인 시각을 알려
  줍니다. `--replace`를 붙이면 새 PAT를 저장한 뒤 이전 것을 폐기합니다.
- `masc auth pat list`는 PAT를 모두 보여 주고, `masc auth pat revoke PAT_ID`는 하나를
  폐기합니다. 대시보드의 내 계정 · 구성원 → 액세스 토큰에서도 할 수 있습니다.

## quickstart로 실행한 경우

`quickstart.sh`는 서버가 뜬 뒤 `masc mcp-config --client env`의 출력을 env 파일에
씁니다. MASC를 실행한 셸과 MCP 클라이언트를 실행할 셸이 다르면 그 파일을 먼저
읽습니다.

```bash
BASE_PATH="${MASC_QUICKSTART_HOME:-$HOME/masc-quickstart}"
source "$BASE_PATH/.masc/config/mcp-client.env"
```

다른 `--base-path`를 사용했다면 그 경로 아래 `.masc/config/mcp-client.env`를
읽습니다. 파일 권한은 `0600`이며 Git에 넣으면 안 됩니다.

## 클라이언트별 설정

Codex처럼 bearer 환경 변수를 지원하는 클라이언트에는 다음 형태로 등록합니다.

```toml
[mcp_servers.masc]
url = "http://127.0.0.1:8935/mcp"
bearer_token_env_var = "MASC_TOKEN"
http_headers = { "Accept" = "application/json, text/event-stream" }
```

Claude Code는 프로젝트의 `.mcp.json`에 다음을 넣습니다. Claude Code가 header의
`${MASC_TOKEN}`을 환경 변수에서 읽으니 파일에는 토큰이 들어가지 않습니다.

```json
{
  "mcpServers": {
    "masc": {
      "type": "http",
      "url": "http://127.0.0.1:8935/mcp",
      "headers": { "Authorization": "Bearer ${MASC_TOKEN}" }
    }
  }
}
```

다른 클라이언트에서는 그 클라이언트의 secret이나 환경 변수 기능으로
`Authorization: Bearer <MASC_TOKEN>`을 보냅니다. PAT를 저장소의 JSON이나 TOML에
직접 쓰지 않습니다.

PAT의 수명과 MCP 세션의 수명도 별개입니다. 연결이 끊겼거나 서버가 이전
세션을 받지 않으면 클라이언트는 같은 PAT로 새 `initialize`를 보내고,
반환된 `Mcp-Session-Id`를 후속 요청에 사용합니다. 서버가 시작 중에 반환한
`503`을 토큰 만료로 해석하지 않습니다. 준비 상태는 `/health/ready`, 실제
작업 공간은 PAT를 붙여 부른 `/health`의 `paths`로 확인합니다.

## 연결 확인

다음 요청은 HTTP `200`과 `result.serverInfo.name = "masc"`를 반환해야 합니다.

```bash
curl -sS \
  -H "Accept: application/json, text/event-stream" \
  -H "Content-Type: application/json" \
  -H "MCP-Protocol-Version: 2025-11-25" \
  -H "Authorization: Bearer ${MASC_TOKEN}" \
  --data '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"local-smoke","version":"1.0"}}}' \
  http://127.0.0.1:8935/mcp
```

연결 후 첫 작업은 다음 두 도구로 시작합니다.

```text
masc_status()
masc_add_task(title="첫 작업 설명")
```

작업 공간은 서버를 시작할 때 정한 하나입니다. PAT를 붙여 부른 `/health`의 `paths`에 그
경로가 나옵니다. `masc_start`는 Admin 권한이 필요해서 PAT로 부르면 거절됩니다.

대시보드·TUI 로그인과 Admin 요청은 [로그인 가이드(영문)](guides/sign-in.md)를 참고하세요.
