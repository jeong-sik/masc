---
rfc: "a-keeper-reads-a-services-rest-api-with-a-key-of-its-own"
title: "Keeper 가 서비스의 REST 를 도구로 읽는다 — 키는 Keeper 비밀에, 부르는 곳은 서버"
status: Draft
created: 2026-12-19
updated: 2026-12-24
author: claude
related: ["a-keeper-uses-any-mcp-server-through-masc"]
---

# RFC: Keeper 가 서비스의 REST 를 도구로 읽는다 — 키는 Keeper 비밀에, 부르는 곳은 서버

2026-12-19 21:45 KST 에 사람이 Figma Keeper 에게 「Figma 조회 가능한 전체 프로젝트는?」라고 물었다.
Keeper 는 답했다. 내 Figma 도구에는 팀이나 프로젝트의 파일 목록을 주는 기능이 없고, 실행 환경에 Figma REST 토큰도 없다고.
둘 다 사실이었다. Figma MCP 서버에는 나열하는 도구가 없고, REST 에는 있다.

사람이 Keeper 마다 Figma API 키를 넣을 수 있으면 좋겠다고 했다. 이어서 셸이 아니라 도구로 달라고 했다(2026-12-19 밤).
이 판은 서비스 선언에 REST 읽기 작업을 적고, Keeper 도구 하나가 그것을 서버에서 부른다.
독립 리뷰가 세 판을 읽었다. 넷째 판(2026-12-20)은 셋째 판의 틀린 주장 두 개를 바로잡고(요청 인자, 실패의 처분), 키를 그 Keeper 의 명령이 받는 값으로 좁히고(§2.3), 가린 뒤에 자른다(§2.5).
첫 층의 독립 리뷰가 두 번 §2.1 의 검사 목록이 실제 읽기보다 짧다고 보였다. 다섯째 판(2026-12-20)은 목록을 읽기와 맞춘다. 호스트와 포트는 클라이언트가 읽는 대로여야 하고, 키 이름은 비밀 칸의 꼴이다. `path` 에는 제어문자가 없고 중괄호는 짝을 이룬다. 읽기 설명은 필수다. 인자는 `required` 를 적지 않으면 필수다. 같은 판은 승인 기록의 지문이 `rest` 를 넣지 않는다고 §2.2 에 적는다.
여섯째 판(2026-12-24)은 L2~L6·L8 을 구현하며 정한 것을 적는다. path 인자는 한 칸이고(§2.4), 가림은 다른 비밀값이 먼저고 키가 나중이며(§2.5), 나중에 될 수 있는 실패는 의존 대상의 실패로 적는다(§2.5). 한 서비스에만 맞는 안내는 도구 설명이 아니라 그 서비스의 선언에 둔다(§2.2). 읽기는 답에서 남길 칸을 `fields` 로 적을 수 있다(§2.1, §2.5).

- 근거 기준: 코드는 main `88d7981dafb` 에서 읽었다. Figma 쪽은 `figma/rest-api-spec` 의 `openapi/openapi.yaml`(0.47.0, 저장소 마지막 push 2026-10-30)와 REST scopes·authentication 문서, MCP tools 문서다(2026-12-19 확인). 라이브러리는 설치된 소스(uri 4.4.0, piaf 0.2.0)에서 읽었다.
- MCP 서버 RFC 의 층으로 넣지 않고 따로 쓴다. 그 RFC 는 MCP 서비스를 다루고 이것은 MCP 가 아닌 REST 면이다. 읽기의 선례는 그 RFC 의 L5b 다(#60852).

## 0. 요약

- **[사실]** Figma REST 에는 팀의 폴더와 그 안의 파일을 나열하는 엔드포인트가 있고 personal access token 을 받는다. 팀 ID 는 REST 로 못 찾는다(§1.1).
- **[사실]** Figma MCP 서버에는 나열하는 도구가 없다. `whoami` 가 속한 플랜을 준다(§1.1).
- **[사실]** 붙은 로그인의 토큰으로는 REST 를 읽을 수 없다. 그 토큰의 스코프는 `mcp:connect` 다(§1.1).
- **[사실]** Keeper 의 비밀 env 는 `remote_ssh` Keeper 의 셸에도 끝점이 허용한 이름으로 간다(#60845). 그래서 셸만으로도 REST 를 부를 수 있다(§1.2).
- **[사실]** 서버가 토큰으로 GET 하는 길, Keeper 비밀에서 이름 하나를 읽는 길, path 의 인코딩을 지키는 요청 인자가 이미 있다(§1.2).
- **[결정]** 서비스 선언에 `[rest]` 표를 더한다. 기준 주소·키의 env 이름·머리말과 읽기 작업을 적는다(§2.1).
- **[결정]** 도구 `keeper_identity_rest` 하나를 더한다. `list` 는 선언된 읽기를 요청 없이 알려 주고, `read` 는 GET 한 번을 서버에서 보낸다(§2.2).
- **[결정]** 모델은 주소도 머리말도 고르지 않는다. 주소는 선언과 인자의 인코딩으로 정해진다. 인자는 unreserved 글자만 그대로 둔다. `https` 만, GET 만, 리다이렉트는 따라가지 않는다(§2.4).
- **[결정]** 호출 때 정한다. 선언됨, 꺼지지 않음, `read` 는 키가 있음, 작업과 인자가 맞음(§2.3).
- **[결정]** Keeper 자리의 키는 어느 런타임이든 쓴다. `shared` 자리의 키는 그 Keeper 의 명령이 그 이름을 받을 때만 쓴다(§2.3).
- **[결정]** Keeper 의 비밀값을 먼저 가리고, 읽은 토큰 값을 그 다음에 지운다. 실패의 본문은 가린 뒤에 자른다. 성공한 응답은 L5b 와 같은 길로 모델에게 간다. 실패 자리마다 효과 전으로 적는다(§2.5).
- **[결정]** 읽기는 자기 transport 를 갖는다. 붙은 서비스의 `transports` 는 넓히지 않는다(§2.8).

## 1. 사실

### 1.1 Figma

| 하려는 일 | REST | MCP |
|---|---|---|
| 내 사용자 정보 | `GET /v1/me` → `id`·`handle`·`img_url` | `whoami`: 이메일·플랜·좌석 |
| 내 팀 목록 | 없다(`POST /v1/teams` 는 팀 만들기만) | 없다. `whoami` 의 플랜 목록에서 팀 ID 를 얻는다 |
| 팀의 폴더(옛 프로젝트) 목록 | `GET /v2/teams/{team_id}/folders` | 없다 |
| 폴더 안의 폴더 | `GET /v2/folders/{folder_id}/folders` | 없다 |
| 폴더 안의 파일 | `GET /v2/folders/{folder_id}/files` | 없다 |
| 파일 안의 노드 | `GET /v1/files/{file_key}` 등 | `get_metadata`·`get_design_context` |

- v1 의 `GET /v1/teams/{team_id}/projects` 와 `GET /v1/projects/{project_id}/files` 는 deprecated 지만 스펙에 남아 있다.
- personal access token 은 `X-Figma-Token` 머리말로 보낸다(스펙의 `securitySchemes.PersonalAccessToken`). 새 토큰의 스코프는 `folders:read` 다. `projects:read` 는 deprecated 다.
- MCP 서버는 자기 OAuth 로 인증하고 REST 스코프를 따로 정하지 않는다(scopes 문서). `config/identity/figma.toml:31` 의 `[oauth] scope` 는 `mcp:connect` 다. REST 엔드포인트는 `folders:read` 같은 스코프를 요구한다.
- 스코프는 권한을 넘지 않는다. vincent 계정은 kidsnote 팀에서 guest 다(`figma_whoami`, 2026-12-19 21:45 KST). 나열 결과는 공유된 것만일 수 있다. 토큰이 없어 확인하지 못했다.

### 1.2 masc

- Keeper 비밀 env 는 `secrets/base/env` 위에 `secrets/<keeper>/env` 를 덮는다. 넣는 곳은 대시보드 설정 탭이다(`POST /api/v1/keepers/<name>/secrets`, `set_env`). 자리는 둘 중 하나다(`shared`·`keeper`, `lib/server/server_dashboard_http_keeper_api_post.ml:1281`).
- Keeper 의 명령이 받는 비밀 값은 런타임마다 다르다. docker 실행은 모든 값을 받는다(`Keeper_secret_projection.docker_args_for_keeper`). `remote_ssh` 셸은 끝점의 `env_allowlist` 에 적힌 이름만 받는다(`lib/keeper/keeper_sandbox_ssh.ml:468-488`, #60845). 적는 법은 `docs/operations/ssh-endpoints-runbook.md` 이다. Figma 를 쓰는 Keeper 는 `remote_ssh` 다.
- 그래서 셸만으로도 REST 를 부를 수 있다. 다만 모델이 주소를 조립하고, 머리말 이름을 기억하고, 응답 JSON 을 읽는 길이다. 어느 요청이 갔는지 선언에는 남지 않는다.
- 도구가 서버에서 부르면 모델이 그런 일을 하지 않는다.
- 값을 읽는 길은 있다. `projected_env_value`(`lib/keeper/keeper_identity_tools.ml:370`)가 이름 하나를 읽는다. `operator_bearer` 가 이 길로 토큰을 얻는다(`presented_for`, `:416`). 이 길은 끝점의 허용 목록을 보지 않는다.
- 서버가 토큰으로 GET 하는 선례는 `lib/server/server_keeper_oauth.ml:1088` 의 `get_response_sync ~clock ~timeout_sec ~max_body_bytes ~url ~headers` 호출이다.
- `Masc_http_client`(`lib/masc_http_client/masc_http_client.mli:46`)의 사실.
  - `request` 는 typed 실패를 준다. `get_response_sync` 는 그것을 글로 눌러 버린다(`lib/masc_http_client/masc_http_client.ml:184-187`). 본문이 상한을 넘으면 `HTTP %d: body exceeds %d bytes` 한 글자가 된다(`lib/masc_http_client/pool.ml:624`).
  - `?path_encoding` 은 `request` 에 있다(`.mli:51`, `.ml:138-143`). `` `Unreserved `` 는 path 안의 이스케이프된 문장부호를 지킨다(`lib/masc_http_client/pool.mli:184`). 기본값은 pool 이 path 를 다시 인코딩하는 것이라(`pool.ml:791-800`) 도구가 `%2B` 로 인코딩해도 `+` 로 나간다. query 는 그대로 간다(`:803`). 이 성질의 pool 시험은 이미 있다(`test/keeper_storage/test_keeper_storage.ml:929,936`).
  - 클라이언트는 `User-Agent: masc/<버전>` 를 더한다(`masc_http_client.ml:129-133`).
  - 호스트가 빈 주소는 `localhost` 로 간다(`pool.ml:71-77`).
  - 리다이렉트는 따라가지 않는다. `pool.ml:259` 가 piaf 0.2.0 의 기본값으로 클라이언트를 만들고 그 기본값이 `follow_redirects = false` 다. pool 이 그 값을 정하지는 않는다. piaf 가 따라간다면 머리말을 그대로 다시 보낸다(piaf `client.ml`).
  - 시간 제한은 clock 과 `timeout_sec` 이 둘 다 있어야 건다. 기본값은 없다. `max_body_bytes` 를 빼면 본문에 상한이 없다. scheme 을 보지 않는다.
- 퍼센트 인코딩. `Uri.pct_encode` 의 어느 성분도 unreserved 글자만 남기지 않는다. `` `Generic `` 이 남긴다(uri 4.4.0 `uri.ml:177-178`).
- 붙은 서비스의 `transports`(`lib/keeper/keeper_identity_tools.mli:137-145`)에는 GET 자리가 없다. 시험 일곱 파일이 이 레코드를 만든다.
- 선언 파서(`lib/keeper_identity/keeper_oauth_provider.ml`)의 사실.
  - 모르는 key 를 거절한다(`only_fields`, `:248-251`).
  - `https_field`(`:176-180`)는 `https://` 접두사만 본다. userinfo·query·단편이 있어도 지나간다.
  - 「복사해 쓸 공개 주소」(`public_mcp_url`, `:346-361`)는 `https://` 뒤에 `A-Z a-z 0-9 - _ . / :` 만 남긴다. `@`·`?`·`#`·`\` 가 있으면 주소를 내놓지 않는다. 호스트가 없는 `https:///v2` 도 지나간다. `Uri.host` 가 빈 호스트를 `Some ""` 로 주기 때문이다.
  - 표와 표 배열은 `classify`(`:96-108`)가 `S_other` 로 접는다. 표를 읽는 독자는 표마다 따로 있다.
  - `t` 는 private record 다(`lib/keeper_identity/keeper_oauth_provider.mli:134`). `mcp_url` 이 「선언된 유일한 끝점」이다(`:155`).
- 노출. L5b 는 올릴 때 묻는다. 붙은 서비스의 도구가 하나라도 올라와야 이 도구도 올라온다(`Requires_attached_service`, `lib/keeper/keeper_tools_agent_core_bundle.ml:18,27`, 거름 `:1046`; `descriptor_admitted ~attached_service`, `lib/keeper/keeper_tools_agent_core.ml:42-45`; 호출 `lib/keeper/keeper_run_tools_setup.ml:772`). 자리는 둘이다.
- `tools.deny` 에 이름이 있거나 `masc_enabled` 가 거짓이면 도구는 올라오지 않는다(`lib/keeper/keeper_capability_surface.ml:132-146,229-247`).
- 등록. L5b 의 `Tool_identity_resource` 는 시험 아닌 파일 14개의 23곳에 있다. catalog 행은 `Own_keepers` 와 `keeper_shard_read` 다(`lib/tool/tool_catalog.ml:515`).
- 가림. `Keeper_secret_redaction.snapshot`(`:493`)은 비밀 파일을 다시 읽는다. 8바이트 미만의 값, 64KiB 넘는 파일, 읽지 못한 파일은 조용히 건너뛴다(`lib/keeper/keeper_secret_redaction.ml:47-48,62-83`). 토큰은 다른 독자가 읽는다(`projected_env_value`). 둘이 읽는 것이 다를 수 있다.
- in-process 도구의 결과에 Keeper 비밀값 가림은 자동으로 붙지 않는다.
- 글의 형식. 저장소의 분류기는 형식 머리말이 없으면 글로 보고(`lib/tool_misc_web_fetch.ml:292`), `text/*`·JSON·XML 을 글로 본다(`Plain_text`·`Json_text`·`Xml_text`).
- 실패의 처분. 도구가 낸 실패의 처분은 handler 가 넘기는 값이고 기본은 `Effect_outcome_unknown` 이다(`lib/keeper/keeper_tool_execution.ml:46,66`). L5b 는 실패 자리마다 `Proven_pre_effect` 를 넘긴다(`lib/keeper/keeper_identity_resource.ml:74,109`).
- 세션 기록의 글쓴이(#60743). 호출 전에 적을 글쓴이는 `writers_before_call` 이 정한다. 처리기가 글쓴이를 이름대는 효과(`At_handler`)와 알 수 없는 효과는 `{Unknown}` 이다(`lib/keeper/keeper_tool_effect.ml:141-145`). 읽기(`Within`)만 호출 뒤에 이름대기를 기다린다(`lib/keeper/keeper_tool_entry.ml:22-63`). 기록에 못 쓰면 호출은 돌지 않고 실패는 효과 전으로 적힌다(`lib/keeper/keeper_tool_runtime.ml:796-861`, 거절은 `:825-831`).
- L5b(#60852, `lib/keeper/keeper_identity_resource.ml`)의 선례. 모델이 서비스를 이름으로 고르고(`Keeper_identity_tools.read_admission`), 호출 때 허용하고, Gate 에 묻지 않고, 성공한 결과는 `project` 로 간다. `read_admission` 은 붙은 서비스와 프로필의 선택을 요구해서 이 도구에 그대로는 쓰지 못한다.
- 자격 있는 서비스의 *호출*은 Gate 를 지난다(`lib/keeper/keeper_identity_gate.mli:1-23`). 호출과 읽기의 차이는 효과다.

## 2. 설계

### 2.1 L1 — 선언에 `[rest]` 표를 더한다

```toml
[rest]
base_url = "https://api.figma.com"
token_env = "FIGMA_API_KEY"
token_header = "X-Figma-Token"
token_prefix = ""

[[rest.reads]]
name = "list_team_folders"
description = "The top-level folders of one team."
path = "/v2/teams/{team_id}/folders"
fields = ["name", "folders", "id", "parent_folder_id"]

  [[rest.reads.params]]
  name = "team_id"
  in = "path"
  required = true
  description = "The team's numeric ID."
```

- Figma 전용 코드는 넣지 않는다. 서비스마다 다른 것은 이 표에 적는다.
- 선언을 읽을 때 하는 검사. 하나라도 어긋나면 선언을 읽지 못한 것으로 한다.
  - `base_url` 은 `https://` 로 시작하고 뒤에 `A-Z a-z 0-9 - _ . / :` 만 있다. `public_mcp_url` 과 같은 글자 규칙이다. userinfo·query·단편·`\` 는 그 규칙에서 지나가지 못한다.
  - `base_url` 에 호스트가 있어야 한다. 권한부를 직접 읽는다. `Uri.host` 는 `https:///v2` 에 빈 글자를 주고, pool 은 빈 호스트를 `localhost` 로 바꾼다. 그대로 두면 토큰이 이 기계로 간다.
  - `base_url` 의 호스트는 클라이언트가 읽는 호스트와 같아야 한다. pool 은 주소를 `Uri.of_string` 으로 읽는데, 그 읽기가 글과 다를 때가 있다. `https://1.2.3.4.5/x` 의 호스트는 `1.2.3.4` 이고 path 는 `.5/x` 다. 정수 범위를 넘는 숫자로 된 호스트는 읽을 때 `Failure` 를 던진다. 둘 다 선언을 읽을 때 거절한다. 내버려 두면 전자는 토큰을 적지 않은 호스트로 보내고, 후자는 요청 때 예외가 된다.
  - `base_url` 에 포트를 적으면 1~5 자리 숫자여야 하고 65535 를 넘지 않는다. 클라이언트는 포트를 숫자로 읽고 그 번호로 연결한다. 20자리 포트는 포트로 읽지 않아서 443 으로 연결한다. `:-1` 은 path 의 일부가 된다.
  - `token_env` 는 Keeper 비밀 env 의 이름이다. 선언에 값을 적지 않는다. 이름의 꼴은 비밀 칸이 저장하는 꼴이다(`valid_env_name`, `lib/keeper/keeper_secret_projection.ml`): `A-Z a-z _` 로 시작하고 `A-Z a-z 0-9 _` 만 있다. 그 밖의 이름으로는 키를 넣을 수 없으니 선언도 받지 않는다.
  - `token_header` 는 HTTP 머리말 이름이다. RFC 9110 의 token, 곧 `A-Z a-z 0-9` 와 `` !#$%&'*+-.^_`|~ `` 다. 기본값은 `Authorization` 이다.
  - `token_prefix` 에는 ASCII 제어문자가 없어야 한다. 머리말 줄은 거기서 끝난다. 기본값은 머리말이 `Authorization` 이면 `"Bearer "` 이고 다른 머리말이면 빈 문자열이다.
  - `reads` 는 한 개 이상이다. 방법은 GET 하나라 적는 자리가 없다.
  - 읽기의 `name` 은 고유하고 `[a-z][a-z0-9_]*` 여야 한다.
  - 읽기의 `description` 은 필수이고 공백이면 안 된다. 모델은 이 글을 읽고 읽기를 고른다.
  - `path` 는 `/` 로 시작하고 `//` 로 시작하지 않는다. `?`·`#`·ASCII 제어문자는 없어야 한다. 클라이언트는 주소를 줄바꿈까지만 읽는다.
  - `path` 의 `{` 와 `}` 는 `{이름}` 을 여닫는 짝이어야 한다. 열린 채로 끝나거나, 열 것 없이 닫히거나, 이름 안에서 열리면 거절한다.
  - 인자는 이름의 집합이다. 인자의 `name` 도 `[a-z][a-z0-9_]*` 여야 하고 읽기 안에서 고유하다. `path` 의 `{이름}` 마다 `in = "path"` 인 인자가 하나 있어야 하고, 그 반대도 성립한다. 같은 이름이 `path` 에 두 번 있어도 된다. 두 자리에 같은 인코딩 조각이 들어간다. `in = "query"` 인 인자는 `path` 에 없어야 한다.
  - `required` 를 적지 않은 인자는 필수다. path 인자는 늘 필수라 `required = false` 면 거절한다.
  - 인자의 `description` 은 선택이다. 없거나 빈 값이면 빈 문자열이다.
  - 읽기의 `fields` 는 선택이다. 답에서 남길 칸의 이름을 적은 글자열 배열이다. 빈 배열, 빈 이름, 두 번 적은 이름은 거절한다. 없으면 답을 그대로 준다.
  - 인자의 값은 글자열이다. L5b 와 같다. 다른 형은 받지 않는다.
  - 필수인 글자열은 `base_url`·`token_env`·`reads`·읽기의 `name`·`description`·`path`·인자의 `name`·`in` 이다. 글자열이어야 하는 자리에 다른 형이 있어도 거절한다.
  - 모르는 key 와 모르는 `in` 은 거절한다. 파서가 지금 그렇게 한다.
- 파서에 드는 일. 표 셋(`[rest]`, `[[rest.reads]]`, 그 안의 `[[rest.reads.params]]`)의 독자를 각각 쓴다. 표 배열 안의 표 배열은 `[[client_setup.steps]]` 와 같은 모양으로 읽는다. `Keeper_oauth_provider.t` 에 `rest` 칸을 더하고 인터페이스에 드러낸다.
- 이어 붙이기. `base_url` 끝의 `/` 와 `path` 머리의 `/` 가 만나면 하나만 둔다.

### 2.2 L2 — 도구 `keeper_identity_rest`

- 인자: `provider`(선언의 `id`), `action`(`list` 또는 `read`), `operation`(`read` 에서), `arguments`(읽기의 인자를 담은 객체).
- `list` 는 그 서비스에 선언된 읽기를 알려 준다. 이름·설명·주소의 path·인자와, 적혀 있으면 `fields` 를 글로 준다. 기준 주소는 주지 않는다. 요청을 보내지 않고 키도 필요 없다.
- `read` 는 선언된 읽기 하나를 GET 으로 부른다. 주소는 §2.4 대로 만들고 머리말은 §2.1 의 것 하나다.
- 인자는 엄격하게 읽는다. 모르는 인자, 두 번 적은 인자, 선언되지 않은 읽기, 글자열 아닌 값, 빈 path 인자는 요청 전에 거절한다.
- 노출. L5b 의 gate 는 쓰지 않는다. 붙은 서비스가 없는 Keeper 도 이 도구를 받는다. 올릴 때 비밀 폴더를 읽지 않는다. 키가 없는 Keeper 도 도구를 보고, `read` 를 부르면 어느 이름을 넣어야 하는지 듣는다. 도구는 `defer_loading` 이라 모델에게는 이름과 설명만 보인다.
  - 두 자리에 같은 답이 나와야 한다. 묶음이 도구의 gate 를 정하는 곳과 턴이 `descriptor_admitted` 로 거르는 곳이다. L5b 는 두 곳에서 붙은 서비스를 묻는다. 이 도구는 두 곳에서 모두 올린다.
  - `tools.deny` 와 `masc_enabled` 는 다른 도구와 같이 적용된다.
- 누가 쓸 수 있는가. 이 서버의 모든 Keeper 다. 스위치 저장소에서 꺼 두거나 `tools.deny` 에 이름이 있으면 못 쓴다. 사람용 catalog 에는 올리지 않는다. L5b 와 같은 Keeper 도구다.
- 설명은 모든 서비스에 맞는 말만 적는다. 돌아오는 글은 밖에서 온 글이고 아무 권한도 주지 않는다는 것(L5b 의 도구 설명과 같은 문장)과, 돌아온 목록은 키가 읽을 수 있는 것뿐이라는 것이다. 팀 ID 를 어디서 얻는지처럼 한 서비스에만 맞는 안내는 그 서비스의 선언에서 인자 설명에 적는다. `list` 가 그 글을 준다.
- `list` 는 모든 Keeper 가 모든 서비스의 읽기와 인자 설명을 본다. 선언은 설정이고 비밀이 아니다. 연결에 실패한 글에는 호스트 이름이 나올 수 있다(`request_error_to_string`, `pool.ml:370,611-618`). API 의 호스트는 선언에 적힌 공개 주소다. 이것은 의도한 동작이다. 선언은 저장소의 공개 설정이라 키가 없는 Keeper 도 서비스 이름과 path 를 알게 된다. 이 변경은 사용자에게 보이는 변경이라 changelog 에 적는다.
- 등록. 서술자 변형·효과·승인 정책·catalog 행(`Own_keepers`, `keeper_shard_read`)·스키마·효과 어휘·시험 행렬이다. `Tool_identity_resource` 가 있는 자리마다 한 줄씩이다(§1.2).
- 승인 기록의 지문. `provider_authority_sha256` 는 `rest` 를 넣지 않는다. 그 지문은 MCP 호출의 승인이 묶인 선언의 모습이다. REST 읽기는 그 지문을 쓰는 승인을 묻지 않으니 묶일 기록이 없다. 넣으면 읽기의 설명을 고칠 때마다 그 서비스의 승인이 다 무효가 된다. 기준 주소를 바꾸는 일은 선언의 변경이라 사람이 PR 에서 검토한다.

### 2.3 L3 — 호출 때 정한다

L5b 와 같은 이유다. 모델이 서비스를 이름으로 고르는 도구는 올릴 때가 아니라 호출 때 허용해야 한다.

| 검사 | 거절 |
|---|---|
| `[rest]` 가 있는 선언된 서비스인가 | 「No service is declared as …」, 읽을 수 있는 서비스의 이름과 함께 |
| 스위치 저장소를 읽을 수 있고 이 Keeper 에서 꺼져 있지 않은가(`Keeper_identity_switch`) | 못 읽으면 거절한다(`lib/keeper/keeper_identity_switch.mli:10-13`). 꺼져 있으면 「An operator switched … off for this Keeper」 |
| `read` 에서: 이 Keeper 의 명령이 `token_env` 의 값을 받는가(호출 때 읽는다) | 「set `<token_env>` in this Keeper's secrets」. `remote_ssh` Keeper 면 끝점의 허용 목록에 그 이름이 있어야 한다고 덧붙인다 |
| `operation` 이 선언되었고 인자가 맞는가 | 그 이유 |

- 넷 다 요청을 보내기 전에 결정난다. `list` 는 앞의 둘만 지난다.
- **[결정]** 어느 키를 쓰는가는 키가 놓인 자리로 정한다.
  - Keeper 자리의 키는 어느 런타임이든 쓴다. 그 Keeper 의 것이기 때문이다. `remote_ssh` 끝점의 허용 목록에 이름이 없어 셸이 못 받는 키도 도구는 쓴다.
  - `shared` 자리의 키는 그 Keeper 의 명령이 그 이름을 받을 때만 쓴다. docker 는 늘 받는다. `remote_ssh` 는 끝점의 `env_allowlist` 에 이름이 있을 때 받는다. `micro_vm` 은 받지 않는다. 선언을 읽지 못해 런타임을 모르는 Keeper 도 받지 않는 것으로 본다. 허용 목록은 셸이 받는 길과 같은 함수로 묻는다(`admitted_secret_name`, `lib/keeper/keeper_sandbox_ssh.ml`).
  - `token_env` 가 GitHub 토큰 이름이거나 와이어가 거절하는 이름이면 어느 런타임에서도 읽지 않는다. 같은 선언은 어느 Keeper 에게나 같은 답을 낸다.
  - 빈 값과 제어문자가 든 값은 보내기 전에 거절한다. 머리말이 실어 나를 수 없다.
  - Keeper 자리를 먼저 읽는다. `shared` 자리는 Keeper 자리에 키가 없고 그 Keeper 의 명령이 이름을 받을 때만 연다. 그래서 `shared` 자리가 깨져도 자기 키는 쓴다.
  - 받지 못하는 Keeper 를 거절하는 글은 `shared` 자리에 그 이름이 있는지, 그 자리가 읽히는지, 허용 목록에 무엇이 있는지 말하지 않는다. 어느 쪽이든 같은 글이다.
  - 이유. 다른 사람의 Keeper 가 `shared` 키로 읽고 제 채널에 올리는 일을 막는다. 셸의 길은 끝점의 허용 목록이 이미 막는다. 도구도 같은 답을 내야 한다.
  - 키를 넣은 사람이 모든 Keeper 에 열려도 좋다고 하면 `shared` 자리에 넣고 각 끝점의 허용 목록에 이름을 적는다. 한 Keeper 만 쓰게 하려면 그 Keeper 의 자리에 넣는다.
- 키의 스코프가 부족하면 서비스가 403 으로 답한다. 그때는 키를 넣은 사람이 스코프를 넓혀야 한다.
- 토큰은 다른 검사가 모두 지난 뒤, 요청을 보내기 직전에 한 번만 읽는다. 머리말에 실은 값과 본문에서 지우는 값이 같은 값이다.

### 2.4 L4 — 주소와 요청의 한계

- 모델은 주소도 머리말도 고르지 않는다. 주소는 `base_url` 과 선언된 `path` 에서 시작하고, 인자는 그 자리를 채울 뿐이다.
- 인코딩. 인자의 값은 `` `Generic `` 성분으로 퍼센트 인코딩한다. unreserved 글자(`A-Z a-z 0-9 - . _ ~`)만 그대로 남는다.
- path 인자는 path 의 한 칸이다. 값이 `.` 이나 `..` 이거나 `/` 나 `\` 를 담으면 보내기 전에 거절한다. 길을 고르기 전에 `%2F` 를 푸는 서비스에서는 그 인자가 주소를 고르게 된다. 빈 값도 거절한다. 빈 값은 `//` 를 만든다.
- query 인자. 같은 인코딩이다. `&`·`=`·`+` 도 인코딩되어 값 하나가 인자를 더 만들지 못한다. pool 은 query 를 그대로 보낸다.
- 요청은 `Masc_http_client.request` 로 보내고 `?path_encoding:`Unreserved` 를 넘긴다. 인자는 이미 있다. 그래야 pool 이 path 를 다시 인코딩해도 인자의 `%2B` 가 `+` 로 풀리지 않는다. `get_response_sync` 는 쓰지 않는다. 실패를 글로 누르기 때문이다.
- `https` 만, GET 만.
- 리다이렉트는 따라가지 않는다. 이 층이 pool 이 클라이언트를 만들 때 `follow_redirects = false` 를 명시하게 고친다(`pool.ml:258-262`). 오늘 코드는 그 값을 정하지 않고 piaf 0.2.0 의 기본값에 기댄다(§1.2). 그 한 줄이 들어간 뒤에는 라이브러리의 기본값이 바뀌어도 그대로다. 3xx 는 실패로 돌아오고 선언의 주소가 틀렸다고 말한다. 토큰이 다른 호스트로 가지 않는다. 리다이렉트를 따라가면 piaf 는 머리말을 그대로 다시 보낸다(piaf `client.ml`). 이 도구는 토큰을 머리말에 실으므로 이 값은 도구의 안전의 일부다.
- 시간 제한은 붙은 서비스의 요청과 같은 설정값이다(`Env_config_runtime.Keeper_oauth.request_timeout_sec`). clock 이 없는 프로세스는 요청을 만들지 않는다(L5b 와 같다).
- 본문의 상한은 `Tool_blob_store.max_served_bytes` 다(32MiB, `lib/tool_blob_store/tool_blob_store.ml:404`). 넘으면 `Body_limit_exceeded` 로 본문 없이 거절하고 한도를 말한다. 인라인 한도는 별개다. 상한 안의 긴 본문은 `project` 가 저장하고 앞부분 블록을 모델에게 준다(#60732).
- 토큰은 `base_url` 의 호스트에만 간다. 인자에도 결과에도 적히지 않는다. 응답의 머리말은 모델에게 가지 않는다. 429 의 `Retry-After` 만 읽고, 숫자일 때만 준다(§2.5).
- masc 가 더하는 머리말은 `token_header` 하나다. 클라이언트가 `Host` 와 `User-Agent: masc/<버전>` 를 더한다.

### 2.5 L5 — 결과

- 가림이 먼저고 둘이다. 둘 다 본문 전체에, 앞부분·저장·아티팩트로 나누기 전에 한다. 실패의 본문도 같다. 자르기는 가림 뒤에 온다. 먼저 자르면 잘린 자리에 걸린 토큰의 앞조각이 모델에게 간다.
  0. 읽기에 `fields` 가 있으면 그 칸만 남긴다. JSON 답의 모든 객체에서, 깊이와 상관없이, 적힌 이름의 칸만 남고 나머지는 그 안의 것까지 빠진다. 저장하는 원본도 남긴 것뿐이다. 뺄 이름이 아니라 남길 이름을 적는 까닭은 서비스가 나중에 더하는 칸이 저절로 나가지 않게 하려는 것이다. JSON 이 아닌 답은 무엇이 들었는지 알 수 없어 거절한다. Figma 의 답에는 미리보기 그림의 주소와 파일을 만들고 고친 사람이 들어 있어서 넷 다 `fields` 를 적는다. 거절 응답(4xx·5xx)의 본문은 서비스의 말이라 거르지 않는다.
  1. Keeper 의 비밀값을 가린다. `Keeper_secret_redaction.snapshot ~base_path ~keeper_name` 과 `redact_text`. 이것이 먼저다. 키를 먼저 지우면 키를 품은 더 긴 비밀값이 쪼개져 앞조각이 남는다.
  2. 읽은 그 토큰 값을 본문에서 지운다. 그 값을 그대로 찾아 바꾼다. 비밀 폴더를 다시 읽는 snapshot 에 토큰이 없어도(키가 바뀌었거나 파일을 읽지 못해도) 지워진다. 저장된 값(8바이트 이상)은 JSON 문자열로 쓰인 철자도 1 에서 가려진다. `\/`·퍼센트·base64 로 쓰인 철자는 못 지운다. Figma 의 personal access token 이 그 글자를 쓰는지는 공식 문서에서 확인하지 못했다.
- 성공. 가린 본문을 글 블록 하나로 만들어 L5b 처럼 `project` 로 보낸다. 인라인 한도, 저장, 앞부분 블록(#60732), 사람이 읽는 글의 분리가 도구 호출과 같다. `project` 에 들어가는 값은 이미 가린 것이다. 비공개 영수증과 아티팩트도 가린 본문을 담는다.
- 본문의 형식이 글이 아니면 바이트 아티팩트로 저장하고 모델에게는 주소를 준다. L5b 의 이미지 문서와 같다. 글은 `text/*`(HTML 포함)·JSON·XML 이고, 형식 머리말이 없으면 글이다. 본문이 비어 있으면(204 처럼) 빈 글이다. 바이트의 형식은 `type/subtype` 만 가려서 모델에게 준다. 서비스가 그 뒤에 무엇이든 적을 수 있기 때문이다.
- 압축된 본문(`Content-Encoding` 이 `identity` 가 아닌 것)은 거절한다. 이 읽기는 압축을 청하지 않아서 클라이언트가 풀지 않고, 압축된 채로는 가릴 수 없다.
- 실패의 본문은 가린 뒤 앞의 512바이트까지만 준다. 자르는 자리는 글자 경계다(`String_util.utf8_prefix`, `lib/string_util/string_util.mli:121`).
- 실패의 처분. 실패 자리마다 `~effect_disposition:Proven_pre_effect` 를 넘긴다. 기본값은 `Effect_outcome_unknown` 이라서 적지 않으면 다르게 적힌다. 시간 초과와 5xx 는 요청이 나간 뒤의 실패다. GET 은 서비스를 바꾸지 않으니 처분은 같다. L5b 도 같다. handler 를 빠져나가는 예외는 없게 한다. 도구 안에서 잡아서 같은 자리로 적는다.

| 응답 | 분류 | 모델에게 |
|---|---|---|
| 401 | 다시 해도 안 됨 | 이 Keeper 의 키가 거절됐다. 운영자가 키를 넣는다 |
| 403 | 다시 해도 안 됨 | 거절됐다. 키의 스코프가 부족하거나 키가 거절됐다. 본문의 앞부분 |
| 400·404·422 등 나머지 4xx | 다시 해도 안 됨 | 상태 코드와 본문의 앞부분 |
| 3xx | 다시 해도 안 됨 | 선언의 주소가 틀렸다 |
| 429 | 나중에 될 수 있음 | 상태 코드, `Retry-After` 가 초를 적은 숫자면 그 값(64자리까지), 본문의 앞부분 |
| 5xx | 나중에 될 수 있음 | 상태 코드와 본문의 앞부분 |
| 시간 초과·연결 실패 | 나중에 될 수 있음 | 그 사실 |
| 본문이 상한을 넘음 | 다시 해도 안 됨 | 한도 |
| 본문이 압축됨 | 다시 해도 안 됨 | 그 사실 |
| `fields` 를 적은 읽기의 답이 JSON 이 아님 | 다시 해도 안 됨 | 그 사실 |

- 「나중에 될 수 있음」 은 `Dependency_unavailable` 로, 「다시 해도 안 됨」 은 `Runtime_failure` 로 적는다. 보내기 전에 거절한 호출은 `Policy_rejection` 이다.
- 403 은 스코프 부족과 키 거절 둘이다. 운영자가 멀쩡한 키를 바꾸지 않게 둘 다 적고 본문을 함께 준다.
- 서비스가 로그인 페이지를 200 으로 주면 그 글이 모델에게 간다. 도구 설명에 밖에서 온 글이라고 적는다(§2.2). 그 글은 아무 권한도 주지 않는다.
- 효과는 `Sends_to_network` 이고 읽기 전용이다. 이 도구의 정책은 승인을 묻지 않는다. L5b 와 같은 이유다. Patchbay 의 `[[outside_text]]` 규칙이 `sends_to_network` 를 묻게 하면 이 도구도 묻는다. `list` 도 같은 도구라 같이 묻는다.
- 세션 기록(#60743). 효과를 L5b 처럼 적으면(`Sends_to_network`, 글쓴이를 처리기가 이름댄다는 꼴) 호출 전에 `{Unknown}` 이 적힌다. `list` 도 같은 도구라 같다. 기록에 쓰지 못하면 호출은 돌지 않고 그 실패는 효과 전으로 적힌다. 호출 뒤에는 아무것도 더 적지 않는다. 서비스의 응답은 누가 썼는지 모르는 글이고 그 사실은 호출 전에 이미 기록에 있다.
- 반복. 같은 읽기를 모델이 되풀이해도 이 설계는 막지 않는다. 횟수로 멈추는 것은 헌법이 금지한다(`magic_number`). 같은 결과의 반복은 RFC-0510 의 일이다.
- 행·telemetry 의 글은 가린 본문이다.

### 2.6 L6 — Figma 선언

`config/identity/figma.toml` 에 §2.1 의 `[rest]` 를 넣고 읽기 넷을 적는다: `list_team_folders`, `list_folder_folders`, `list_folder_files`, `file_metadata`(`GET /v1/files/{file_key}/meta`).

### 2.7 L7 — 대시보드

설정 탭의 서비스 목록에서 `[rest]` 가 있는 서비스에 이 Keeper 의 키가 있는지 보여 주고, 그 자리에서 Keeper 의 자리로 `token_env` 를 넣게 한다. 지금은 비밀 env 의 일반 칸으로 넣는다.

### 2.8 L8 — 읽기의 transport

- 읽기는 자기 transport 를 갖는다. 길 하나다. 주소·머리말·시간 제한을 받아 `Masc_http_client.request` 의 typed 결과를 돌려주는 것. clock 이 있으면 만들고 없으면 요청을 만들지 않는다(L5b 의 `read_transports` 와 같은 꼴).
- 붙은 서비스의 `transports` 에 칸을 더하지 않는다. 그 레코드를 만드는 시험이 일곱 파일이다.
- 생산 transport 는 요청 함수를 인자로 받는다. 시험은 그 자리에 기록하는 함수를 넣어 생산 transport 가 넘기는 것을 본다. `path_encoding` 이 `` `Unreserved `` 인 것과 머리말에 토큰 하나뿐인 것이 그것이다. pool 의 시험만으로는 도구가 인자를 넘기는지 알 수 없다.
- 시험은 둘로 나뉜다. 도구의 논리(호출 때 허용, 주소 조립, 가림, 실패 분류)는 주입한 transport 로 돈다. 전선의 두 성질(인자의 `%2B` 가 그대로 가는 것, pool 이 리다이렉트를 따라가지 않는 것)은 pool 의 시험으로 따로 둔다.
- pool 고침. `lib/masc_http_client/pool.ml` 의 클라이언트 설정에 `follow_redirects = false` 를 명시한다(§2.4). 기본값과 같은 값이라 다른 호출자는 바뀌지 않는다. 이 시험은 pool 이 만드는 클라이언트 설정에 그 값이 있는지를 본다. piaf 의 기본값을 관찰하는 것이 아니다.

## 3. 확인

- 선언 파서. `https` 아닌 주소, `@`·`?`·`#`·`\` 가 있는 `base_url`(그중 `https://evil.com\@api.figma.com`), 호스트가 없는 `https:///v2`, 클라이언트가 다르게 읽는 호스트(`https://1.2.3.4.5/x`)와 읽지 못하는 호스트, 숫자가 아니거나 65535 를 넘는 포트, 꼴이 다른 `token_env`, 머리말 이름이 아닌 `token_header`, 제어문자가 든 `token_prefix`, 모르는 key, 빈 `reads`, `path` 의 `?`·`#`·제어문자, 짝이 맞지 않는 중괄호, `path` 의 `{x}` 와 인자의 불일치, 중복 이름, 모르는 `in`, 글자열 아닌 인자를 거절한다. `base_url` 끝의 `/` 유무가 주소를 바꾸지 않는다. 머리말이 `Authorization` 이면 접두사는 `"Bearer "` 고 다른 머리말이면 비어 있다.
- 노출. 붙은 서비스가 없는 Keeper 도 도구를 받는다. 두 자리의 답이 같다. 키가 없는 Keeper 도 도구를 받는다. `list` 에 답한다. `read` 는 거절하고 env 이름을 말한다. `list` 는 기준 주소를 주지 않는다. `tools.deny` 에 이름이 있으면 올라오지 않는다.
- 호출 때 허용. 선언되지 않은 서비스, 꺼진 서비스, 스위치 저장소를 못 읽은 경우, 키 없음, 선언되지 않은 작업, 모르는 인자, 빈 path 인자는 요청 전에 거절하고 이유를 말한다.
- 키. Keeper 자리의 키는 어느 런타임이든 쓴다. `shared` 자리의 키는 docker Keeper 는 쓰고, 허용 목록에 이름이 없는 `remote_ssh` Keeper 는 거절한다. 목록에 이름이 있으면 쓴다. 머리말의 값과 지우는 값이 같다.
- 주소. `? # % + & = ;` 가 든 path 인자와 `/ & = +` 가 든 query 인자는 인코딩된다. `/`·`\`·`.`·`..`·빈 값인 path 인자는 거절된다.
- 요청. 생산 transport 가 `path_encoding` 으로 `` `Unreserved `` 를 넘기고 머리말은 토큰 하나다. pool 의 시험이 pool 이 만드는 클라이언트 설정에 `follow_redirects = false` 가 있음을 본다.
- 결과. 본문에 토큰이 되돌아오면 snapshot 에 그 토큰이 없어도 인라인 글·앞부분·아티팩트·영수증 어디에도 없다. 본문에 Keeper 의 다른 비밀값이 있어도 없다. 한도 안의 본문은 그대로, 넘는 본문은 저장되고 앞부분 블록이 모델에게 간다. 글이 아닌 본문은 아티팩트다. 형식 머리말이 없는 본문은 글이다. 빈 본문은 빈 글이다. 상한을 넘은 본문은 거절되고 한도가 나온다.
- 실패. 표의 열 경우가 각각의 분류로 기록되고 모두 `Proven_pre_effect` 다. 본문의 512바째에서 시작하는 토큰은 모델에게 가지 않는다. 실패의 본문은 512바이트를 넘지 않고 가려져 있다. `Retry-After` 는 숫자일 때만 보인다.
- 세션 기록. 호출 전에 `{Unknown}` 이 적힌다. 기록에 쓰지 못하면 요청이 나가지 않는다.
- 도구의 시험은 주입한 transport 로 돌고, pool 의 전선 시험 둘은 loopback 으로 돈다. 진짜 Figma 는 부르지 않는다. 배포된 Figma 선언의 읽기 넷이 Figma 의 주소와 머리말로 나가는지도 주입한 transport 로 본다.

## 4. 하지 않는 것

- 쓰기(POST·PUT·PATCH·DELETE). 이 층은 읽기만 한다.
- 모델이 주소나 머리말을 고르는 것. 임의의 URL 을 부르는 도구는 만들지 않는다.
- 리다이렉트 따라가기.
- MCP 가 없는 서비스만을 위한 선언. `mcp_url` 없는 선언은 읽지 않는다. 필요해지면 그때 묻는다.
- 토큰 갱신·만료·삭제. 키는 운영자의 것이다.
- `network_read` Gate. 붙은 서비스의 읽기는 Gate 에 묻지 않는다(L5b).
- 턴당 호출 상한. 이유는 §2.5 에 있다.
- 다른 철자로 쓰인 토큰 가림. 이유는 §2.5 에 있다.

## 5. 열린 질문

- 읽기마다 도구를 하나씩 두는 것이 나은가(`figma_rest_list_team_folders` 처럼). 인자의 스키마가 모델에게 바로 보이지만 선언에서 도구를 만드는 길이 새로 필요하다. 지금은 `list` 한 번으로 알게 한다.
- Figma REST 의 요청 한도와 쪽내기(응답 머리말의 `X-Items-Count`). 공식 문서에서 확인하지 못했다.
- Figma personal access token 의 글자 집합. 공식 문서에서 확인하지 못했다. `/ + =` 가 들어 있으면 `\/`·퍼센트·base64 로 쓰인 토큰은 못 지운다(§2.5).
- L7 대시보드를 할 것인가. 지금은 Keeper 설정의 비밀값 칸에 이름을 적어 넣는다.

## 6. 출처

- 코드 main `88d7981dafb`: `lib/keeper_identity/keeper_oauth_provider.ml`, `lib/keeper/keeper_identity_tools.ml`, `lib/keeper/keeper_identity_resource.ml`, `lib/keeper/keeper_identity_gate.mli`, `lib/keeper/keeper_identity_switch.mli`, `lib/keeper/keeper_sandbox_ssh.ml`, `lib/keeper/keeper_secret_projection.mli`, `lib/keeper/keeper_secret_redaction.ml`, `lib/keeper/keeper_tool_effect.ml`, `lib/keeper/keeper_tool_entry.ml`, `lib/keeper/keeper_tool_execution.ml`, `lib/keeper/keeper_tool_runtime.ml`, `lib/keeper/keeper_capability_surface.ml`, `lib/keeper/keeper_tools_agent_core.ml`, `lib/keeper/keeper_tools_agent_core_bundle.ml`, `lib/keeper/keeper_run_tools_setup.ml`, `lib/masc_http_client/masc_http_client.mli`, `lib/masc_http_client/masc_http_client.ml`, `lib/masc_http_client/pool.mli`, `lib/masc_http_client/pool.ml`, `lib/string_util/string_util.mli`, `lib/tool/tool_catalog.ml`, `lib/tool_blob_store/tool_blob_store.ml`, `lib/tool_misc_web_fetch.ml`, `lib/server/server_keeper_oauth.ml`, `lib/server/server_dashboard_http_keeper_api_post.ml`, `test/keeper_storage/test_keeper_storage.ml`, `docs/operations/ssh-endpoints-runbook.md`, `config/identity/figma.toml`.
- 라이브러리(설치된 소스): piaf 0.2.0 `config.ml`·`client.ml`, uri 4.4.0 `uri.ml`.
- #60845(remote_ssh Keeper 명령이 끝점이 허용한 자기 비밀값 env 를 받는다), #60743(도구 호출이 결과의 글쓴이를 세션 기록에 남긴다), #60732(저장된 응답의 앞부분을 모델 블록으로 준다), #60852(L5b `keeper_identity_resource`).
- Figma: `github.com/figma/rest-api-spec` 의 `openapi/openapi.yaml`(0.47.0), `https://developers.figma.com/docs/rest-api/scopes/`, `https://developers.figma.com/docs/rest-api/authentication/`, `https://developers.figma.com/docs/figma-mcp-server/tools-and-prompts/`. 2026-12-19 확인.
- 실측(2026-12-19): `figma_whoami` 의 계정·플랜, Keeper `kidsnote-vincent-agent-leader` 의 `sandbox_profile = "remote_ssh"`.
