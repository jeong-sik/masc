---
rfc: "remote-keeper-github-mcp-runs-on-its-endpoint"
title: "원격 Keeper 의 GitHub MCP 요청은 그 Keeper 의 기기에서 나간다"
status: Draft
created: 2026-12-11
updated: 2026-12-11
author: claude
related: ["the-server-names-no-keeper-for-its-own-work"]
---

# RFC: 원격 Keeper 의 GitHub MCP 요청은 그 Keeper 의 기기에서 나간다

## 0. 요약

- remote_ssh Keeper 에 GitHub 을 붙이면 로그인은 끝나고, 그다음 도구 연결이 늘 실패한다.
- 로그인 토큰은 원격 기기에 있고, GitHub MCP 요청은 서버 호스트에서 나가기 때문이다.
- 토큰은 호스트로 가져오지 않는다. 요청을 원격 기기에서 보낸다.
- 원격 기기가 자기 `gh` 토큰으로 `Authorization` 줄을 붙인다. 호스트는 토큰을 보지 않는다.
- 원격 기기에서 생긴 실패는 타입으로 나눈다. 로그인이 없거나 프로그램이 없으면 「다시 해도 같다」고 말한다.
- 원격 runner 는 요청의 deadline 안에서만 기다린다. 기다리다 넘기면 요청을 보내지 않는다.
- 사용자 결정(2026-12-11): 원격 기기에서 MCP 를 부른다.

## 1. 무엇이 일어났나

대시보드 Keeper 화면의 OAuth Identity 패널에서 remote_ssh Keeper `<remote_keeper>` 에 GitHub 을 붙였다.
디바이스 로그인은 끝났고, 다음 단계에서 이 문구가 떴다.

```
GitHub CLI 인증은 완료되었으나 MCP 도구 연결 실패: remote_ssh_github_token_not_on_host: keeper "<remote_keeper>" is a Remote_ssh Keeper; its GitHub CLI login lives on its endpoint and masc does not copy that token back to this host, so a GitHub identity that calls from this host cannot use it
```

일은 이 순서로 일어났다.

1. 대시보드가 GitHub 디바이스 로그인을 연다. remote_ssh Keeper 면 `gh auth login` 이 원격 기기에서 돈다(`Keeper_github_login_lane.remote_lane`, `lib/keeper/keeper_github_login_lane.ml:165`). 로그인은 원격 기기의 `<keeper_control_root>/.config/gh` 에 남는다(`Keeper_sandbox_remote.gh_config_dir`).
2. 로그인이 끝나면 대시보드가 `POST /api/v1/keepers/:k/oauth-login {provider: "github"}` 를 부른다(`dashboard/src/core/keeper-oauth-flow.ts:577`). 서버는 GitHub 의 MCP 서버(`config/identity/github.toml:24`, `https://api.githubcopilot.com/mcp/`)에 이 Keeper 로 붙어 도구 목록을 적는다(`Server_keeper_oauth.start` → `Keeper_identity_tools.refresh`).
3. 서버는 토큰을 `Keeper_github_login_lane.stored_token`(`:268`)으로 읽는다. remote_ssh Keeper 면 `Remote_ssh_identity_on_endpoint` 로 거절한다. `Server_keeper_oauth.start` 는 이 거절을 그대로 돌려준다(`lib/server/server_keeper_oauth.ml:291-295`).

붙은 뒤의 도구 호출도 같은 자리에서 막힌다.
`Keeper_identity_tools.run_call` 은 호출마다 `access_token_for`(`lib/keeper/keeper_identity_tools.ml:288`)로 토큰을 다시 읽는다.
그래서 remote_ssh Keeper 는 GitHub MCP 도구를 붙일 수도, 부를 수도 없다.

Keeper 가 원격 기기에서 직접 돌리는 `gh` 명령은 이 로그인을 쓴다. 막힌 것은 서버가 Keeper 대신 보내는 MCP 요청뿐이다.

## 2. 원칙

- 토큰은 로그인이 있는 기기를 떠나지 않는다. 지금의 거절도 이 원칙 때문이고, 원칙은 그대로 둔다.
- 토큰이 못 오면 요청이 토큰 쪽으로 간다.
- Keeper 가 받는 도구 목록, Gate, 도구 결과의 모양은 그대로다. 바뀌는 것은 요청을 나르는 길(transport)뿐이다.
- 호스트에 토큰 사본이 남는 경우가 하나 있다. 처음 설치(`bin/masc_exec_ssh_bootstrap.ml`)로 토큰을 넣으면 출력 가리기용 사본을 호스트에 쓴다(`:675-679`). 이 RFC 는 그 사본을 자격으로 읽지 않는다(7장).

## 3. 바꾸는 것

### 3.1 GitHub 자격이 어디 있는지를 타입으로 나눈다

`Keeper_github_login_lane.stored_token` 을 `credential` 로 바꾼다.

```ocaml
type endpoint
(** 로그인 lane 의 [resolve] 만 만든다. 늘 OpenSSH 기기다. *)

type github_credential =
  | Host_token of string
      (** Docker·Micro_vm Keeper, 또는 meta 가 없는 Keeper: 이 호스트의 gh 로그인 *)
  | Endpoint_login of endpoint
      (** remote_ssh Keeper: 원격 기기의 gh 로그인. 토큰 문자열은 없다 *)

type credential_error =
  | Keeper_meta_unreadable of string
  | Endpoint_unresolved of string
  | Host_identity_unavailable of string

val credential :
  config:Workspace.config -> keeper_name:string -> hostname:string ->
  (github_credential, credential_error) result
```

- remote_ssh Keeper 면 endpoint 를 찾아 돌려준다. 찾는 길은 로그인 lane 의 `resolve`(`keeper_github_login_lane.ml:22`)와 같다. `resolve` 는 `Keeper_sandbox_ssh.create` 로 OpenSSH 기기를 만든다.
- `endpoint` 를 추상 타입으로 두어 다른 기기 종류가 이 자리에 들어오지 못하게 한다. Docker 기기는 Effect 실행을 거절한다(`keeper_sandbox_remote.ml:1595-1596`).
- `stored_token` 을 부르는 곳은 둘뿐이다. `Keeper_identity_tools.access_token_for`(`:294`)와 `Server_keeper_oauth.start`(`:290`)다. 둘 다 `credential` 로 옮긴다.
- 그래서 `stored_token`, `Remote_ssh_identity_on_endpoint`, 문구 `remote_ssh_github_token_not_on_host` 를 지운다.
- 그 거절을 확인하는 시험(`test/test_keeper_github_login_lane.ml` 의 `test_remote_stored_token_is_refused_by_name`)도 지운다. 호스트 토큰을 읽는 시험(`test_stored_token_without_meta_reads_the_host`)은 `credential` 을 부르게 고친다.
- `stored_token` 을 이름으로 부르는 문서 셋도 `credential` 로 고친다. `keeper_github_identity.mli:141-143`, `keeper_identity_tools.mli:132-133`, `docs/rfc/RFC-the-server-names-no-keeper-for-its-own-work.md:116` 이다.
- 서버 자신의 GitHub 읽기는 Keeper 토큰을 읽지 않는다. `[repositories] github_token_file` 을 읽는다(`Server_repository_pulls.reader_of_declaration`). 이 변경과 닿지 않는다.

### 3.2 `Mcp_client`: Authorization 과 send 실패

두 가지를 바꾼다.

**Authorization 을 넣지 않는 연결.**
지금 `Mcp_client.connect ~access_token` 은 요청마다 `Authorization: Bearer <token>` 을 넣는다(`lib/mcp_client/mcp_client.ml:212`).

- 새 함수 `Mcp_client.connect_authorized_by_transport ~post ~url ()` 를 둔다. 이 연결은 `Authorization` 을 넣지 않는다. 그 줄은 `post` 가 넣는다.
- 안에서는 `t.access_token : string` 을 `Bearer of string | By_transport` 로 바꾼다. `connect ~access_token` 은 `Bearer` 로 연다.
- 이 변경으로는 기존 호출 세 곳(`keeper_identity_tools.ml:312`, `:996`, `tool_misc_web_search.ml:727`)이 바뀌지 않는다.
- `By_transport` 연결을 호스트 HTTP transport 로 보내면 `Authorization` 없이 나간다. GitHub 이 401 로 거절하고, 다른 자격으로 조용히 바뀌지 않는다.

**send 실패의 종류.**
지금 `post.send` 는 실패를 문자열로 돌려준다.
`Mcp_client` 는 그것을 `Transport` 로 감싼다(`mcp_client.ml:237`).
`Keeper_identity_tools` 는 세션을 열다 생긴 `Transport` 를 다시 해 볼 일시적 실패로 본다(`keeper_identity_tools.ml:714`, `:721-723`).
`call_tool` 안에서 도구 목록을 읽다 생긴 실패는 「보내지 않았다, 다시 해 볼 수 있다」가 된다(`:700-703`).
그대로 두면 원격 기기에 로그인이 없을 때도 「다시 해 보라」는 말이 된다.

```ocaml
type send_error =
  | Uncertain of string
      (** 요청이 서버에 닿았을 수 있다. 호스트 HTTP post 의 실패는 모두 이것이다 *)
  | Unsent of string
      (** 요청이 나가지 않았다. 같은 요청이 나중에는 될 수 있다 *)
  | Unsendable of string
      (** 요청이 나가지 않았다. 원격 기기를 고치기 전에는 다시 해도 같다 *)
```

- `post.send` 는 `(Masc_http_client.response, send_error) result` 를 돌려준다.
- `Mcp_client.error` 에 `Unsent of string` 과 `Unsendable of string` 을 더한다. `Transport of string` 은 `Uncertain` 의 자리로 남는다.
- `http_post`(`mcp_client.ml:87`)와 `curl_mcp_post`(`tool_misc_web_search.ml:753`)는 실패를 지금처럼 `Uncertain` 으로 돌려준다. 호스트 요청의 동작은 바뀌지 않는다.
- `Mcp_client.error` 를 빠짐없이 나누는 곳은 컴파일러가 모두 짚는다. `mcp_client.ml:43`, `:325-329`, `:436`, `:817-818`, `tool_misc_web_search.ml:664`, `:723`, `keeper_identity_tools.ml:346-365`, `:496-509`, `:683-736`, `:1058-1063` 이다.
- `mcp_client.ml:436` 근처에는 옛 서버 방식으로 다시 묻는 `fallback ()` 갈래가 있다. 새 두 실패는 여기서 다시 묻지 않고 그대로 돌려준다. 다시 물으면 같은 원격 실패를 한 번 더 겪는다.
- 컴파일러가 짚지 못하는 자리가 하나 있다. `Before_tool_call error` 를 한 갈래로 받는 곳(`keeper_identity_tools.ml:700-703`)이다. 3.4 에서 따로 다룬다.
- post 를 만드는 시험은 열두 곳이다. 가짜 `send` 가 `Error "…"` 를 돌려주는 곳만 `Error (Uncertain "…")` 로 바뀐다.

### 3.3 원격 기기에서 도는 MCP transport

새 모듈 `Keeper_github_endpoint_mcp` 가 `Mcp_client.post` 를 만든다.
`send ~deadline ~url ~headers ~body` 는 원격 runner(`Keeper_sandbox_remote.runner`)로 원격 기기에서 curl 을 돌린다.

- curl 명령은 `Tool_local_runtime_http` 의 도우미로 만든다. `curl_post_json_response_argv_with_timeout`(`:249`)와 `curl_post_json_config`(`:119`)를 밖으로 내어 같이 쓴다. z.ai MCP 요청(`curl_mcp_post`)도 이 도우미를 쓴다. 호스트의 GitHub MCP 요청은 curl 이 아니라 `Masc_http_client` 로 나간다(`mcp_client.ml:87-93`).
- 헤더와 본문은 stdin 의 curl 설정(`-K -`)으로 간다. 도우미가 쓰는 `Content-Type` 은 헤더 목록에서 뺀다. `tool_misc_web_search.ml` 의 `curl_mcp_post` 와 같다.
- `headers` 에 `Authorization` 이 있으면 보내지 않고 `Unsendable` 로 끝난다. 한 요청에 자격 둘이 섞이지 않는다.

원격 기기에서는 작은 `sh` 스크립트 하나가 curl 앞에 선다.

```sh
set -eu
export LC_ALL=C
host=$1
shift
token=$(gh auth token --hostname "$host" </dev/null)
case $token in
  '' | *[!A-Za-z0-9_.-]*)
    printf '%s\n' masc-endpoint-token-shape
    exit 1 ;;
esac
printf '%s\n' masc-endpoint-curl
{ cat; printf 'header = "Authorization: Bearer %s"\n' "$token"; } | "$@"
printf '\n%s\n' masc-endpoint-end
```

argv 는 `sh -c <스크립트> masc-github-mcp <hostname> <curl argv…>` 다.

- `gh auth token` 은 gh 가 토큰을 둔 곳에서 읽는다. Keeper 가 원격에서 돌리는 `gh` 명령과 같은 곳이다.
  - 로그인 lane 은 `--insecure-storage` 로 로그인해 `GH_CONFIG_DIR` 의 `hosts.yml` 에 둔다(`Keeper_github_identity.login_argv`).
  - 처음 설치는 이 플래그 없이 로그인한다(`bin/masc_exec_ssh_bootstrap.ml:667-668`). 기기에 keyring 이 있으면 토큰은 keyring 에 있다.
- `GH_CONFIG_DIR` 는 runner 가 모든 요청에 넣는다(`Keeper_sandbox_remote.injected_env`, `.mli:148`). 그래서 `gh` 는 이 Keeper 의 로그인을 읽는다.
- `gh` 의 stdin 은 `/dev/null` 이다. gh 가 stdin 을 읽어도 curl 설정을 먹지 않는다.
- 토큰은 argv 에 없다. shell 변수와 pipe 에만 있다. `printf` 가 `sh` builtin 이면 프로세스 목록에도 보이지 않는다(8장).
- 토큰 모양 검사는 curl 설정에 다른 줄이 끼어드는 것을 막는다.
  - 받는 글자는 `[A-Za-z0-9_.-]` 다. GitHub 의 stateless 설치 토큰(`ghs_APPID_JWT`)은 JWT 를 담아 `.` 과 `-` 를 쓴다(`secret_patterns.ml:327-330`).
  - 따옴표, 역슬래시, 공백, 줄바꿈, ASCII 밖 글자는 받지 않는다. `LC_ALL=C` 는 대괄호 범위를 ASCII 로 읽게 한다.
  - 모양이 다르면 stdout 첫 줄에 `masc-endpoint-token-shape` 를 찍고 끝난다.

stdout 첫 줄 `masc-endpoint-curl` 은 curl 이 곧 시작된다는 표지다.

- 표지를 받았으면 curl 이 시작됐다. 요청이 나갔을 수 있다.
- 표지를 못 받았다고 요청이 안 나간 것은 아니다. SSH 가 도중에 끊기면 표지는 호스트에 오지 않는다. 그래도 원격의 curl 은 요청을 보냈을 수 있다.
- 표지는 스크립트가 stdout 에 처음 쓰는 줄이다. 그 앞에 쌓인 출력이 없어서 shim 은 표지를 곧바로 내보낸다. trailer 는 스크립트가 끝난 뒤에 나간다.
- 그래서 runner 가 trailer 를 읽었는데 stdout 이 비어 있으면, 스크립트는 표지를 쓰기 전에 끝났다. curl 은 돌지 않았다. 이것은 runner 의 receipt(`?on_receipt`)로 안다.
- trailer 를 읽었다고 stdout 을 끝까지 받은 것은 아니다. shim 은 자식이 끝나고 1초 뒤 아직 못 내보낸 stdout 을 버리고 trailer 를 쓴다(`exec_shim.ml:1597-1603`). 그래서 응답의 끝이 잘릴 수 있다.
- ssh 는 shim 을 원격 사용자의 셸로 띄운다. 셸 설정 파일이 stdout 에 쓰면 그 출력이 표지 앞에 온다.
- curl(1) EXIT CODES 는 99 까지의 숫자에 뜻을 붙인다. 스크립트가 자기 실패에 어떤 숫자를 골라도 curl 의 숫자와 겹칠 수 있다. 그래서 종료 코드가 어느 프로그램의 것인지는 표지로 가른다.
- post 는 표지를 `on_stdout_chunk` 로 받는 대로 본다. runner 가 `Transport_failed` 로 끝나도 표지를 받았는지 안다.

send 결과는 이 순서로 정한다.

1. stdout 이 `masc-endpoint-curl` 줄로 시작한다. curl 이 시작됐다.
   - `Ran` 0: 표지 뒤를 HTTP 응답으로 읽는다. 끝 줄 `masc-endpoint-end` 로 끝나지 않으면 응답이 잘렸다. `Uncertain` 이다.
   - `Ran` 127: curl 이 없다. `Unsendable`.
   - 그 밖의 종료, 신호, `Transport_failed`: curl 이 도는 중 실패했다. `Uncertain`.
2. stdout 이 `masc-endpoint-token-shape` 줄로 시작한다. 스크립트는 curl 앞에서 끝났다. runner 결과와 상관없이 `Unsendable`.
3. stdout 이 비어 있지 않은데 표지로 시작하지 않는다. 그 출력 뒤에 표지가 있었는지 알 수 없다. `Uncertain`.
4. stdout 이 비어 있다. receipt 로 가른다.
   - `Request_withheld_at_deadline`: deadline 이 남긴 시간으로는 요청을 시작할 수 없어서 runner 가 보내지 않았다(3.6). `Unsent`.
   - `Request_not_sent`: runner 가 frame 을 쓰기 전에 거절했다(`keeper_sandbox_remote.ml:1594-1616`). OpenSSH 기기에서는 env·cwd 검사와, 이 요청을 담지 못하는 옛 shim 의 거절(`exec_ssh_protocol.ml:220-227`)이 여기 온다. 다시 해도 같다. `Unsendable`.
   - `Transport_unavailable _`, `Invalid_receipt _`: frame 은 나갔고, trailer 는 믿을 수 없다. 원격에서 curl 이 돌았을 수 있다. `Uncertain`.
   - `Execution_observed _`, `Peer_receipt_missing`, `Shim_refused_without_receipt`: runner 가 trailer 를 읽었다(`completed_execution_observation`, `:1052-1068`). 스크립트는 표지를 쓰기 전에 끝났다. runner 결과로 가른다.
     - `Ran` 1~127: gh 가 없거나 로그인을 읽지 못했다. shim 이 스크립트를 시작하지 못한 경우도 여기 온다. `Unsendable`.
     - `Ran` 128 이상, 신호: 표지 전에 멈췄다. `Unsent`.
     - `Transport_failed` 의 `Payload_timed_out`(원격 시간 초과): 표지 전에 시간이 다 됐다. `Unsent`.
     - `Transport_failed` 의 `Lane_unavailable`(shim 거절): `Unsendable`.
     - `Ran` 0: 스크립트는 표지 없이 0 으로 끝나지 않는다. 받은 출력을 믿을 수 없다. `Uncertain`.

사람이 보는 말은 이렇게 정한다.

- `curl` 이 없다: 원격 기기에 curl 을 설치한다.
- curl 의 실패: `Tool_local_runtime_http.transport_failure_cause` 의 말이다. 예: `curl exit 6 (could not resolve host)`.
- 모양이 다른 토큰: 원격 기기의 gh 가 토큰이 아닌 것을 찍었다. 다시 로그인한다.
- 표지 앞의 출력: 원격 기기가 표지 앞에 다른 출력을 냈다. 원격 사용자의 셸 설정 파일이 stdout 에 쓰는지 본다.
- 잘린 응답: 끝 줄이 오지 않았다. 원격 기기와 이 서버 사이가 느리면 shim 이 응답 끝을 버릴 수 있다.
- deadline 거절: 세션 자리나 버전 확인을 기다리다 시간이 다 됐다. 요청은 보내지 않았다.
- 표지 없는 1~127 은 receipt 의 child 경계(`exec_shim.ml:1416`)로 말을 가른다. 경계는 말만 가르고, send 결과는 바꾸지 않는다.
  - `Sandbox_applied` 에 127: 원격 기기에 gh 가 없다.
  - `Sandbox_applied` 에 그 밖의 종료: 원격 기기의 GitHub 로그인이 없거나 만료됐다. 다시 로그인한다.
  - shim 의 거절(`Exec_failed`, `Setup_failed`, `Refused_socket`, `Refused_write`): 경계 이름을 말에 넣는다. shim 은 이때도 127 로 끝날 수 있다(`exec_shim.ml:1305`, `:1326`, `:1330`, `:1343`).
  - receipt 가 경계를 담지 않았으면 두 뜻을 같이 말한다.
- 표지 전에 멈춤, 원격 시간 초과: 원격 기기의 gh 가 끝나기 전에 멈췄다.
- 그 밖의 runner 실패: runner 의 말 그대로다.
- 어느 경우든 원격 stderr 는 로그인 lane 처럼 `Keeper_secret_redaction` 으로 가린 뒤 잘라 붙인다.

응답은 이렇게 받는다.

- post 가 stdout 을 `on_stdout_chunk` 로 직접 모은다. runner 는 받은 조각을 모두 바꾸지 않고 이 callback 에 넘긴다(`keeper_sandbox_remote.ml:1652-1658`).
- runner 의 capture 는 `Text_capture` 로 둔다. 이 모드는 머리와 꼬리만 남기므로 runner 쪽 메모리가 묶인다(`keeper_sandbox_remote.mli:487-490`). post 는 그 잘린 stdout 을 쓰지 않는다.
- post 가 모으는 양의 상한은 curl 도우미와 같은 `default_json_max_response_bytes`(16 MiB, `tool_local_runtime_http.ml:166`)다.
  - curl 에도 `--max-filesize` 로 같은 값을 준다. curl 8.4.0 전에는 크기를 모르는 응답에 이 값이 듣지 않는다(man curl 8.7.1). post 의 상한은 curl 판과 상관없이 지켜진다.
  - 상한을 넘으면 상한까지의 앞부분만 남기고 더 모으지 않는다. curl 이 끝난 뒤 `Uncertain` 으로 끝난다. 요청은 이미 나갔다.
  - 앞부분을 남기는 것은 첫 줄 표지 때문이다. 한 조각이 상한을 넘을 때 표지까지 버리면, curl 이 시작된 요청을 표지 없는 실패(`Unsendable`)로 읽는다.
  - runner 는 상한을 모른다. 그래서 큰 응답이 lane 실패로 적히지 않는다.
  - 모으는 callback 은 예외를 던지지 않는다. runner 는 callback 의 예외를 로그만 남기고 삼킨다(`eio_process_capture.ml:234-240`). 그래서 상한을 넘으면 예외 대신, 더 모으지 않고 넘었다는 것만 적는다.
- 스크립트는 curl 이 0 으로 끝나면 마지막 줄에 `masc-endpoint-end` 를 찍는다. 이 줄은 curl 의 출력이 모두 나간 뒤에 나간다. 그래서 이 줄을 받았으면 응답을 다 받았다.
  - shim 은 payload 가 끝난 뒤 다 못 보낸 stdout 을 버리고, trailer 에 그 사실을 적지 않는다. 그래서 runner 결과만으로는 잘림을 모른다.
  - `Content-Length` 로는 이것을 다 잡지 못한다. SSE 응답처럼 길이 헤더가 없는 응답이 있고, 머리부터 잘리면 길이를 읽을 수도 없다.
- 표지와 끝 줄 사이의 바이트는 `Tool_local_runtime_http.split_http_response_with_headers`(`.mli:201`)로 나눈다. 세션 id 헤더도 그대로 읽힌다.

deadline 은 이렇게 지킨다.

- `send` 는 받은 `deadline` 을 runner 에 넘긴다. runner 는 세션 자리와 처음 버전 확인을 그 안에서만 기다린다(3.6).
- 남은 시간이 runner 의 더한 몫(3.6)과 curl 의 여유를 남기지 않으면 runner 를 부르지 않고 `Unsent` 로 끝난다.
- curl `--max-time` 은 send 가 시작할 때 남은 시간에서 더한 몫과 작은 여유를 뺀 값이다. 여유는 이름 있는 상수로 둔다. 시간이 다 되면 curl 이 먼저 exit 28 로 끝난다.
- 자리를 기다린 만큼 runner 의 시간이 curl 보다 짧아질 수 있다. 그때는 shim 이 curl 을 멈춘다. 표지 뒤라서 결과는 같은 `Uncertain` 이다.
- 요청마다 더한 몫을 남은 시간에서 뗀다. deadline 은 30초보다 짧을 수 없다(`env_config_keeper.ml:802`).
- 그래도 기기의 연결 timeout 이 25초 이상이면 deadline 전체가 더한 몫과 여유를 남기지 않는다. 설정 문제라 다시 해도 같다. 그래서 runner 를 부르지 않고 `Unsendable` 로 끝난다. 말은 기기의 연결 timeout 을 줄이라고 한다.

### 3.4 `Keeper_identity_tools` 가 자격 자리로 transport 를 고른다

- `access_token_for` 를 둘로 나눈다. `presented_for` 는 자격을 읽고, `connect_presented` 는 그 자격으로 연결한다. 도구 호출의 순서는 자격 읽기, 갱신, 연결이다(`keeper_identity_tools.ml:975-997`).
  - `Github_cli` 제공자면 3.1 의 `credential` 을 읽는다.
  - `Host_token t` 면 `transports.mcp_post` 로 `connect ~access_token:t` 한다.
  - `Endpoint_login e` 면 `transports.endpoint_post e` 로 `connect_authorized_by_transport` 한다. hostname 은 `e` 가 든다.
- `connect_presented` 는 연결과 그 post 를 같이 돌려준다. 연결 뒤의 요청은 모두 그 post 로 보낸다.
  - 지금 받은 `mcp_post` 를 그대로 쓰는 곳은 셋이다. `refresh` 의 `list_tools`(`keeper_identity_tools.ml:315`), `call_tool`(`:1004`), `rediscover_catalog`(`:1013`, 정의 `:411`)다.
- 읽은 자격은 새 타입 `presented`(`Bearer of string | Endpoint of endpoint`)로 든다. `run_call_once` 의 `credential` 레코드(`access_token : string`, `:796`)는 갱신 결과로만 남는다.
  - 갱신(`renew_if_needed`, `:947`)은 `Bearer` 만 거친다. 원격 기기의 로그인은 호스트가 갱신하지 않는다. `Github_cli` 는 지금도 갱신하지 않는다(`:958`).
- `transports` 에 `endpoint_post` 를 더한다. 운영 값은 3.3 의 모듈로 만들고, 시험은 가짜를 넣는다.
  - `transports` 를 만드는 곳은 운영 `http_transports` 하나와 시험 아홉 곳이다.
- `refresh` 는 `~mcp_post` 대신 `~transports` 를 받는다. 지금처럼 갱신하지 않고, 읽은 자격으로 바로 연결한다. 부르는 곳은 `server_keeper_oauth.ml:304`, `:347`(`refresh_tools`), `:537` 과 시험 하나(`test/test_keeper_identity_tools.ml:1558`)다.
- send 실패의 새 종류를 이렇게 읽는다. 단계(`Session_open`, `Tool_call`)와 상관없이 같다.
  - `Unsendable`: 다시 해도 같다(`recoverable:false`, `Deterministic`). 요청은 나가지 않았다(`Effect_never_began`).
  - `Unsent`: 다시 해 볼 수 있다(`recoverable:true`, `Transient`). 요청은 나가지 않았다(`Effect_never_began`).
  - `call_proof_of_call_error`(`:496`)와 실패 말 만들기(`:683-736`)에 갈래를 더한다.
- Gate 가 묶은 도구면 `call_tool` 은 먼저 도구 목록을 읽는다(`mcp_client.ml:701-704`). 그 실패는 `Before_tool_call` 로 감싸인다(`:727`).
  - 지금 `Before_tool_call error` 는 한 갈래에서 「보내지 않았다, 다시 해 볼 수 있다」가 된다(`keeper_identity_tools.ml:700-703`). 안에 든 `Unsendable` 도 그 갈래로 빠지고, 컴파일러는 이것을 짚지 못한다.
  - 그래서 그 갈래 위에 `Before_tool_call (Unsendable _)` 과 `Before_tool_call (Unsent _)` 갈래를 따로 둔다. `Before_tool_call (Unauthorized _)` 를 따로 두는 것(`:687`)과 같다.
- 401 이 와도 `Github_cli` 는 갱신해서 다시 보내지 않는다(`:1048`). 원격이면 「원격 기기의 GitHub 로그인이 거절됐다. 다시 로그인한다」로 말한다.
  - 이 말은 자격 종류를 알아야 한다. 지금 `call_error` 는 자격 종류를 담지 않는다. `run_call_once` 가 연결의 자격 종류를 실패 말 만들기에 넘긴다.

### 3.5 서버의 붙이기 단계

- `Server_keeper_oauth.start` 는 `stored_token` 대신 `credential` 을 부른다. remote_ssh 거절 갈래(`server_keeper_oauth.ml:291-295`)가 없어진다.
- meta 를 못 읽거나 endpoint 를 못 찾으면 지금처럼 다시 로그인하라는 말 없이 거절한다. 호스트 로그인이 없으면 지금처럼 로그인하라고 말한다.
- 대시보드는 바꾸지 않는다. 서버가 `attached: true` 를 돌려주면 지금 흐름대로 연결 완료가 뜬다.

### 3.6 원격 runner 가 deadline 을 받는다

`Mcp_client.post` 는 「deadline 이 지나면 요청을 시작하지 않는다」고 약속한다(`mcp_client.mli:95-97`).
지금 runner 는 이 약속을 지킬 수 없다. 예산을 재기 전에 두 군데서 기다린다.

- 처음 쓰는 기기면 버전을 확인한다(`wire_major`, `keeper_sandbox_remote.ml:1620`). 확인은 최대 「연결 timeout + 5초」가 걸린다(`preflight_timeout_sec`, `:614`). 확인 차례를 기다리는 `probe_lock` 에는 끝이 없다.
- 세션 자리를 끝없이 기다린다(`:1644`). 자리는 그 기기를 쓰는 모든 Keeper 가 나눠 쓴다(기본 8, `exec_ssh_endpoint.ml:31`).

버전 확인 자체의 시간은 줄이지 않는다. 확인 결과는 그 기기를 쓰는 모든 Keeper 가 같이 쓰기 때문이다.

- 확인을 기다리던 다른 호출도 그 결과를 받는다(`run_probe_coalescing`, `:822-841`).
- 실패는 `Lane_failed` 로 적히고(`run_probe_recording`, `:890-899`), 상태 화면에 막힘으로 뜬다(`keeper_status_bridge.ml:125-142`).
- 한 MCP 요청의 deadline 으로 확인을 자르면, 그 기기를 쓰는 모든 Keeper 의 실패가 된다.

그래서 runner 를 이렇게 바꾼다.

- `runner` 가 `?deadline:Monotonic_deadline.t` 를 받는다. `timeout_sec`, `on_receipt` 처럼 runner 를 만들 때 정한다(`:1555-1556`). 주지 않는 호출은 지금과 같다.
- 받으면 이 호출의 기다림만 묶는다. `wire_major` 와 `Semaphore.acquire` 를 timeout 하나로 감싼다.
  - timeout 은 deadline 이 아니라 「남은 시간 − 더한 몫」에서 끝난다. 그 뒤에 자리를 얻어도 요청을 시작할 시간이 없기 때문이다.
  - 이 호출이 취소돼도 확인 결과는 적히지 않는다. 취소된 확인은 결과를 내지 않는다(`:145-148`).
  - 이 호출이 확인을 맡아 돌리던 중이면, 취소된 확인은 자식 프로세스를 거두느라 2초까지 더 걸린다(`eio_process_capture.ml:56`, `:213-231`). 그만큼 deadline 을 넘겨 돌아올 수 있다. 요청은 그래도 시작하지 않는다.
- frame 은 자리를 잡은 뒤에 만든다. 지금은 자리를 잡기 전에 만든다(`:1626-1638`). frame 이 payload 시간(`timeout_sec`)을 싣기 때문이다.
- 자리를 잡은 뒤에 payload 시간을 정한다. `timeout_sec` 과 「남은 시간 − 더한 몫」 가운데 작은 값이다. 남은 시간이 더한 몫보다 짧으면 시작하지 않는다.
- deadline 때문에 시작하지 않으면 새 receipt `Request_withheld_at_deadline` 을 남기고 `Transport_failed` 로 끝난다.
  - `Request_not_sent` 와 나누는 것은 그쪽이 다시 해도 같은 거절이기 때문이다(3.3).
  - `receipt_unavailable` 에 이 종류를 더한다. 이 타입을 다 나누는 곳은 시험 셋이다(`test_keeper_sandbox_remote.ml:1520`, `test_keeper_sandbox_remote_stdio.ml:371-372`, `:399-400`).
  - 이때 lane 실패를 적지 않는다(`record_dispatch_for` 를 부르지 않는다). 한 요청의 deadline 은 기기의 고장이 아니다.
- 더한 몫은 지금 `local_wall_budget` 안에만 있다(`:551`, 연결 timeout + 4초). runner 가 이 값을 함수로 내준다. 계산은 한 곳에 남는다.
- stdout 을 모으는 방식은 바꾸지 않는다. 응답 상한은 post 가 지킨다(3.3).

## 4. 안 바꾸는 것

- 토큰을 호스트로 가져오는 길은 만들지 않는다.
- 원격 기기에 masc 의 새 프로그램을 깔지 않는다. `sh`, `gh`, `curl`, `cat` 만 쓴다.
- 서버 자신의 GitHub 읽기(PR 목록, CI run 읽기)는 RFC the-server-names-no-keeper-for-its-own-work(#57721)가 다룬다.
- `Oauth_exchange` 제공자는 토큰이 호스트에 있으므로 그대로다.
- Docker·Micro_vm Keeper 의 GitHub 은 그대로다.
- 호스트 HTTP post 의 실패는 지금처럼 `Uncertain` 이다. 호스트 쪽 응답 크기도 지금처럼 묶지 않는다.
- runner 가 stdout 을 모으는 방식(`Text_capture`, `Binary_bytes`)과 버전 확인 시간은 그대로다.

## 5. 비용 (측정 전)

- 세션을 여는 데 MCP 요청이 한두 번 간다. `server/discover` 이거나, 옛 서버면 `initialize` 와 `notifications/initialized` 다.
- 도구 목록을 한 번 읽으면 요청 2~3번이다. 세션 열기 뒤에 `tools/list` 가 한 번 이상 간다.
- 도구 호출 한 번은 요청 3~5번이다.
  - 호출마다 새 세션을 연다(1~2번).
  - Gate 가 묶은 도구면 호출 전에 `tools/list` 를 한 번 이상 한다(`keeper_identity_gate.ml:236-238`, `mcp_client.ml:701-704`).
  - 그다음 `tools/call` 이 간다(1번).
- 원격이면 요청마다 SSH 실행 하나, `gh auth token` 한 번, 원격 기기의 TLS 연결 하나가 더해진다.
- 요청은 그 기기의 세션 자리를 그 기기를 쓰는 모든 Keeper 의 원격 명령과 나눠 쓴다. 자리가 다 차면 deadline 까지 기다린다.
- 측정하지 않았다. 구현 PR 에서 붙이기 한 번과 도구 호출 한 번의 걸린 시간을 재서 PR 본문에 적는다.

## 6. 층

1. 3.1~3.6 을 한 PR 로 낸다. `Mcp_client` 의 새 연결과 실패 종류만으로는 쓰는 곳이 없다.
   - 자격 시험: meta 가 remote_ssh 인 Keeper 면 `credential` 이 `Endpoint_login` 을 돌려준다.
   - 가짜 runner 시험(`Keeper_github_endpoint_mcp`)
     - argv 에 토큰이 없다. stdin 설정에 호스트가 만든 헤더와 본문이 있고, `Authorization` 은 없다.
     - 3.3 의 갈래마다 send 결과와 말이 맞다. 표지 없이 `Transport_unavailable` 로 끝나면 `Uncertain` 이다. 표지 앞에 출력이 있으면 `Uncertain`, `Request_not_sent` 는 `Unsendable`, `Request_withheld_at_deadline` 은 `Unsent` 다.
     - 표지 뒤 응답을 나눠 세션 id 를 읽는다.
     - 응답이 상한을 넘으면 `Uncertain` 으로 끝난다. 끝 줄이 없는 응답도 `Uncertain` 이다.
     - 남은 시간이 더한 몫보다 짧으면 runner 를 부르지 않는다.
   - 도구 시험
     - `Unsendable` 은 다시 할 수 없는 실패, `Unsent` 는 다시 할 수 있는 실패가 된다. 둘 다 「요청이 나가지 않았다」를 남긴다.
     - `call_tool` 안의 도구 목록 읽기가 `Unsendable` 로 실패해도 다시 할 수 없는 실패가 된다.
   - runner 시험: 자리가 다 찬 기기에서 deadline 이 지나면 시작하지 않는다. receipt 는 `Request_withheld_at_deadline` 이고, lane 실패는 적히지 않는다.
   - 스크립트 시험: 로컬 `sh` 로 3.3 스크립트를 돌린다. `gh` 자리에는 토큰을 찍는 가짜, curl 자리에는 받은 설정을 그대로 찍는 가짜를 둔다.
     - 표지 다음에 설정이 나오고, 끝에 `Authorization` 줄이 붙는다.
     - `.`·`-` 가 든 JWT 꼴 토큰을 받는다.
     - 모양이 다른 토큰은 모양 표지로 끝난다.
     - stdin 을 읽는 gh 가 curl 설정을 먹지 않는다.
2. 실제 remote_ssh Keeper 로 붙이기와 호출을 한 번씩 하고, 걸린 시간을 적는다.

## 7. 다른 길

- **토큰을 호스트로 가져온다.** 2장 원칙을 깬다. 원격에서 로그아웃해도 호스트에 토큰이 남는다.
- **처음 설치가 남긴 가리기용 사본을 자격으로 읽는다.** 사본은 출력 가리기 목록이다. 자격으로도 쓰면 한 파일이 두 뜻을 갖는다. 원격에서 다시 로그인하면 사본은 낡는다. 로그인 lane 으로 로그인한 Keeper 에는 사본이 없다. 사본을 쓰는 곳은 처음 설치 하나뿐이다(`ssh_remote_token_file`).
- **호스트에서 따로 로그인한다.** 한 Keeper 가 자격 둘을 가진다. 원격에서 쓰는 계정과 다를 수 있다.
- **토큰을 `post` 안에 넣고 `connect` 에서 `~access_token` 을 뺀다.** 호출처 셋과 시험 스무 곳 남짓이 바뀐다. 잘못 고른 transport 가 401 로 끝나는 것은 3.2 와 같다. 바뀌는 곳이 적은 3.2 를 고른다.
- **실패 종류를 ref 로 옆길에 넘긴다.** `lift_zai_failure_code`(`tool_misc_web_search.ml:679`)처럼 post 가 ref 에 종류를 적고, 부른 쪽이 나중에 읽는다. `send` 의 타입은 그대로다. 대신 부른 쪽이 ref 를 읽지 않아도 컴파일된다. 3.2 의 타입은 읽기를 강제한다.
- **원격 shim 에 HTTP 요청 기능을 더한다.** 원격 기기마다 shim 을 다시 올려야 한다. `sh`·`gh`·`curl` 로 되므로 지금은 필요 없다.
- **`gh api` 로 보낸다.** `gh api` 가 GitHub API 밖 호스트(`api.githubcopilot.com`)에 토큰을 붙이는지 확인하지 않았다. z.ai MCP 요청과 로컬 runtime HTTP 가 이미 쓰는 curl 도우미로 한다.
- **remote_ssh Keeper 에는 GitHub MCP 를 내지 않고 화면만 고친다.** 2026-12-11 에 사용자가 고르지 않았다.

## 8. 구현 PR 에서 확인할 것

- 원격 기기에서 `api.githubcopilot.com` 에 닿는지. 로그인 상태 확인(`remote_observation`)은 이미 원격 기기에서 `gh api --hostname <host> --include user` 를 돌린다(`Keeper_github_identity.auth_probe_argv`). 같은 기본 Effect box 에서 GitHub API 로 나가는 HTTPS 는 열려 있다. MCP 호스트는 따로 잰다.
- 원격 기기의 `sh` 에서 `printf` 가 builtin 인지(`command -V printf`). 흔한 `sh` 는 builtin 으로 두지만 POSIX 가 요구하지는 않는다.
- curl 이 Effect box 안에서 CA 인증서를 읽는지. `gh` 는 같은 box 에서 TLS 로 GitHub 에 닿는다.
- 원격 기기의 `gh` 에 `gh auth token --hostname` 이 있는지. 로컬 gh 2.106.0 에는 있다(2026-12-11, `gh auth token --help`).
- 원격 기기의 curl 판. `--suppress-connect-headers` 는 7.54.0 부터 있다. `--max-filesize` 는 8.4.0 부터 크기를 모르는 응답도 멈춘다(man curl 8.7.1, 2026-12-11). 그 전 판이어도 post 의 상한이 메모리를 묶는다.
- 처음 설치로 로그인한 기기는 토큰이 keyring 에 있을 수 있다. 그 기기에서 Keeper 의 원격 `gh` 명령과 `gh auth token` 이 SSH 세션에서 같이 되는지 본다.
