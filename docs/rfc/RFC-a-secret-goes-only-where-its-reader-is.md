---
rfc: "a-secret-goes-only-where-its-reader-is"
title: "A Secret Goes Only Where Its Reader Is"
status: Draft
created: 2026-12-20
updated: 2026-12-20
author: vincent
related:
  - "a-keeper-built-in-tool-reads-only-its-own-folder"
  - "a-keeper-uses-any-mcp-server-through-masc"
  - "a-persons-api-key-is-their-own-provider-account"
  - "a-keeper-connects-several-accounts-of-one-service"
---

# RFC a-secret-goes-only-where-its-reader-is: 비밀값은 그 값을 읽는 쪽에만 간다

## 0. 요약

Keeper 가 MCP 커넥터에 OAuth 로 로그인하면 서버가 토큰을 받아 Keeper 비밀값 저장소에 env 처럼 쓴다.
커넥터를 부를 때는 서버가 그 토큰을 직접 Bearer 헤더에 싣는다. Keeper 명령은 이 토큰을 쓰지 않는다.
그런데 저장소에 env 처럼 있으니, Docker 로 도는 Keeper 명령에도 env 와 읽기 전용 파일로 들어간다.
그러면 Keeper 는 access token 을 찍어 볼 수 있고, refresh token 으로 새 토큰을 받을 수도 있다.

이 RFC 를 쓴 설치에는 Docker Keeper 가 없다. 그래서 지금 명령에 들어가는 토큰은 0개다.
그래도 access token 170개와 refresh token 파일 170개가 명령용 값과 같은 자리에 있다.
Keeper 하나를 Docker 로 바꾸거나 remote_ssh endpoint 가 그 이름을 허용하면, 그 Keeper 의 토큰은 바로 명령에 들어간다.
지워진 Keeper 다섯의 자리에도 토큰 10개와 refresh token 파일 10개가 남아 있다.

원인은 서버가 쓰는 자격 증명을 「Keeper 명령의 env」라는 모양으로 저장한 데 있다.
이 RFC 는 비밀값을 읽는 쪽에 따라 자리를 나눈다.

1. **서버가 내미는 자격 증명은 자기 자리에 둔다.** OAuth 토큰과 운영자가 넣는 bearer 는 `<base>/.masc/identity` 아래 파일에 산다. 이 자리는 설정 폴더 밖이고 `secrets/` 밖이다. Keeper 명령으로 넘기는 길은 이 자리를 읽지 않는다. 그래서 무엇을 뺄지 셀 필요가 없다.
2. **운영자 값의 출처로 1Password 를 쓸 수 있다.** Keeper 저장소에 값 대신 `op://` 참조를 적는다. 서버는 읽은 값을 메모리에만 둔다. Docker 에는 env 파일을 디스크가 아닌 파이프로 준다. 그래서 masc 저장소와 임시 폴더에 그 값의 평문이 남지 않는다.
3. **흩어진 운영자 값을 종류마다 한 자리로 모은다.** 출처는 로컬 파일이나 1Password 다. 읽을 때 검사는 함수 하나가 하고, 가리기는 모든 값을 안다.

「Keeper 가 값을 못 보게」가 지킬 수 있는 범위는 다음과 같다.

- 격리된 Keeper 의 명령은 넘겨받은 값만 본다. Docker 와 remote_ssh 가 여기에 든다. microVM 은 Keeper 비밀값을 받지 않는다. 층 1 은 서버 자격 증명을 넘기지 않는다.
- Keeper 명령이 쓰는 값은 그 명령을 쓴 Keeper 가 볼 수 있다. 출력 가리기는 같은 문자열만 지운다. 그래서 경계가 아니다.
- 호스트에서 서버와 같은 OS 사용자로 도는 런타임은, 내장 도구가 그 자리를 읽을 수 있으면 무엇이든 읽는다. `.masc` 와 1Password 토큰의 자리가 그 예다. 내장 도구 읽기 경계 RFC 가 이 길을 닫는다. 이 RFC 는 그 RFC 에 막을 자리를 더한다(§3.2).

새 Gate 나 승인 절차는 없다.

- 근거 기준: 코드는 main `25fbddc6a05` 에서 읽었다. 운영 수치는 `<base>/.masc` 의 이름과 개수만 셌다. 값은 읽지 않았다.
- 독립 리뷰(새 맥락, 읽기만) 세 번을 거쳤다.
  - 첫 번째(P1 둘, P2 넷): 브라우저에 이름으로 넣은 값은 같은 origin 의 `evaluate` 로 되읽힌다. 토큰을 옮기면 webhook 등록이 깨진다.
  - 두 번째(P1 셋, P2 셋): 오래 사는 컨테이너는 만들 때의 env 를 들고 있다. `--env-file` 은 `.masc/tmp` 에 쓴다. 1Password 토큰이 뿌리 비밀값이 된다. 연결 목록으로 셈하면 도구 탐색이 실패한 계정이 빠진다.
  - 세 번째(P2 여섯): `identity` 폴더가 둘이고 설정 폴더는 컨테이너에 mount 된다. Keeper 지우기가 새 자리를 놓친다. 「연결됨」은 카탈로그만 본다. `-e NAME` 은 docker CLI 자신의 env 와 겹친다. 실패한 참조를 명령마다 다시 읽으면 하루 한도를 태운다.

## 1. 지금

### 1.1 비밀값이 사는 곳

| 종류 | 자리 | 읽을 때 검사 | Keeper 명령에 가나 | 출력 가리기 |
|---|---|---|---|---|
| Keeper 저장소 env·파일 | `secrets/base/`, `secrets/<keeper>/` 아래 `env/<NAME>`, `files/<path>` | 링크 거부, 이름·값 검사. 소유자·mode 는 안 본다 | Docker: 전부. remote_ssh: endpoint `env_allowlist` 이름만. microVM: 없음 | 값으로 |
| OAuth 토큰 | 위 저장소. access token·만료는 env, refresh token 은 files | 위와 같다 | Docker: 전부 | 값으로 |
| 운영자가 넣는 bearer(`Operator_bearer`) | 위 저장소 env. base 에 두면 모든 Keeper 가 쓴다 | 위와 같다 | Docker: 전부 | 값으로 |
| 모델 provider 키 | runtime.toml `credentials` 의 `env`·`file`·`inline` | `file` 만 일부 | 아니다. 그 provider 를 쓰는 런타임 자식 env 에는 간다 | 생김새로만 |
| OAuth client secret | `identity/apps/…json`, `identity/clients/…` | 없음 | 아니다 | 생김새로만 |
| Slack 앱 토큰 | `connectors/slack/apps/<keeper>.toml` | 없음 | 아니다 | 값으로 |
| Discord·Telegram 봇 토큰 | `connectors/{discord,telegram}/credentials.toml` 또는 서버 env | 없음 | 아니다 | 파일 값만 |
| S3·R2 키 | `storage/.credentials/<name>.toml` | 없음 | 아니다 | 생김새로만 |
| 웹 검색·음성 키 | 서버 env | — | 아니다 | 생김새로만 |
| 로그인 client secret | `auth/config.json` 이 가리키는 env 나 파일 | 없음 | 아니다 | 생김새로만 |

「생김새로만」은 `sk-`, `AKIA`, GitHub·Slack 토큰, PEM 같은 모양에 걸릴 때만 가린다는 뜻이다(`lib/secret_patterns/secret_patterns.mli:10-16`).
Discord·Telegram 토큰, OAuth client secret, S3 secret key, 웹 검색·음성 키는 이 모양에 걸리지 않는다.

### 1.2 OAuth 자격 증명을 쓰고 읽는 곳

| 단계 | 위치 | 하는 일 |
|---|---|---|
| 자리 | `lib/keeper_identity/keeper_oauth_provider.ml:614-620` (`places`) | provider 선언의 `access_token_env`·`expires_at_env`·`refresh_token_file` 과 account 로 env 이름과 컨테이너 경로를 낸다 |
| 쓰기 | `lib/server/server_keeper_oauth.ml:819-857` (`write_finished_credential`) | 로그인으로 받은 토큰을 쓴다. 도구 탐색보다 먼저 쓰고, 탐색이 실패해도 남는다(`:1176-1213`) |
| 쓰기 | `lib/keeper/keeper_identity_tools.ml:1536-1555` (`store_tokens`) | 갱신한 토큰을 쓴다 |
| 쓰기 | `lib/keeper/keeper_identity_link.ml:44-51` | `Operator_bearer` 는 운영자에게 Keeper 비밀값 env 로 넣으라고 안내한다 |
| 읽기 | `lib/keeper/keeper_identity_tools.ml:370`, `:416-437` (`presented_for`) | 저장소에서 읽어 Bearer 로 보낸다. 실패하면 env 이름을 담아 답한다(`:390-393`, `:432-436`) |
| 읽기 | `lib/keeper/keeper_identity_tools.ml:314`, `:1606` (`read_file_entry`) | refresh token 파일을 읽는다 |
| 읽기 | `lib/server/server_webhook_remote_register.ml:101`, `:754-772`, `:948-961`, `:1055-1066` | Linear webhook 의 등록, 대상 고르기, 대상 목록이 env 이름 상수로 토큰을 읽는다 |
| 상태 | `lib/keeper/keeper_identity_tools.ml:111-112`, `lib/keeper/keeper_identity_link.ml:28-31` | 「연결됨」은 도구 카탈로그 파일이 있는지만 본다 |
| 지우기 | `lib/keeper/keeper_identity_tools.ml:308-331` (`detach_local`), `lib/server/server_keeper_oauth.ml:1540-1542` | 연결을 끊으면 env 와 refresh 파일을 지운다 |
| 지우기 | `lib/server/server_dashboard_http_delete_actions.ml:518-536` | Keeper 를 지우면 `secrets/<keeper>`, 카탈로그, client 를 지운다 |
| 명령으로 | `lib/keeper/keeper_secret_projection.ml:918-943` (`docker_args_for_keeper`) | env 전부를 `--env-file` 로, 파일 전부를 `-v …:ro` 로 넘긴다 |
| 명령으로 | `lib/keeper/keeper_sandbox_ssh.ml:474-486` | endpoint 가 허용한 이름만 넘긴다 |

OAuth 자격 증명은 「Keeper 명령의 env」 모양으로 저장된다. 그래서 명령으로 넘기는 길이 다른 값과 구별하지 못하고 모두 넘긴다.

### 1.3 컨테이너가 받는 것

- 오래 사는 Keeper 컨테이너는 만들 때 받은 env 와 mount 를 그대로 들고 있다. 다음 턴과 서버 재시작 뒤에도 같은 컨테이너를 다시 쓴다(`lib/keeper/keeper_turn_sandbox_runtime_start.ml:44-63`, `:118-121`).
  - 그래서 운영자가 비밀값을 바꾸거나 넣어도, 그 컨테이너를 다시 만들 때까지 Keeper 는 옛 값을 쓴다.
- `--env-file` 은 `<base>/.masc/tmp` 에 쓰고 나서 지운다(`lib/keeper/keeper_secret_projection.ml:814-855`).
- Docker 는 컨테이너 설정에 env 를 저장한다. `docker inspect` 로 보인다.
- 설정 폴더(`<config_root>`)는 Docker Keeper 에 읽기 전용으로 통째로 mount 된다(`lib/keeper/keeper_sandbox_runtime_setup.ml:344-358`). microVM 손님도 받는다(`lib/keeper/keeper_sandbox_microvm_guest_argv.ml:25-27`). 그래서 비밀값은 설정 폴더 안에 두면 안 된다.
  - `identity` 라는 폴더가 둘 있다. `<config_root>/identity` 는 provider 선언이라 mount 된다. `<base>/.masc/identity` 는 런타임 저장소라 mount 되지 않는다(`lib/keeper/keeper_identity_tools.ml:56-59`).

### 1.4 운영 수치 (2026-12-20, 이름과 개수만)

| 항목 | 값 |
|---|---|
| env 가 있는 저장소 범위(base 포함) | 23 |
| 저장된 env | 341 |
| access token (있는 Keeper, 기본 account) | 63 |
| access token (있는 Keeper, 이름 있는 account) | 97 |
| refresh token 파일 (있는 Keeper) | 160 |
| access token·refresh token 파일 (설정이 없는 Keeper 다섯) | 10·10 |
| Keeper 샌드박스 | remote_ssh 50, microVM 8, Docker 0 |
| remote_ssh endpoint `env_allowlist` 중 OAuth 토큰 이름 | 0 |
| `config/identity/*.toml` provider 수 | 95 |
| runtime.toml provider `inline` 키 | 0 |

세는 방법:

- 토큰: `config/identity/*.toml` 의 `access_token_env`·`refresh_token_file` 을 저장소 파일 이름과 맞췄다. 이름 있는 account 는 선언한 이름 뒤에 `__<account>` 가 붙은 이름이다.
- 「설정이 없는 Keeper」: `secrets/<keeper>` 는 있는데 Keeper 설정 파일이 없는 경우다. 다섯 모두 2026-09 ~ 10 에 마지막으로 바뀌었다. Keeper 지우기(`purge_keeper_identity_and_secrets`)가 아닌 길로 지워진 것으로 보인다.

### 1.5 가리기의 한계

가리기는 출력에서 저장된 값과 같은 문자열을 찾아 지운다(`lib/keeper/keeper_secret_redaction.ml:47`, `:259-278`).
8바이트보다 짧은 값은 가리지 않는다. 다른 모양으로 바꾼 값도 못 잡는다. 셸 명령 안의 JSON 처럼 한 번 더 따옴표로 감싼 값이 그 예다(`:308-310`).
GitHub Actions 문서도 같은 이유로 구조화된 데이터를 비밀값으로 쓰지 말라고 한다.

## 2. 고칠 것

1. **서버가 내미는 자격 증명이 명령용 값과 같은 자리에 있다.** Docker Keeper 는 그 토큰을 모두 받는다. remote_ssh endpoint 가 그 이름을 허용해도 받는다. 이 설치는 지금 둘 다 아니라서 받는 토큰이 0개다. 다른 설치나 프로필을 바꾼 Keeper 에서는 바로 생긴다.
2. **운영자 값이 평문 파일로 남는다.** 저장소 파일과 `.masc/tmp` 의 env 파일이다. 이 파일은 백업이나 동기화, 실수로 올린 커밋으로 디스크 밖에 나갈 수 있다.
3. **같은 종류가 여러 곳에 여러 규칙으로 있다.** provider 키를 둘 수 있는 곳만 다섯이다. 읽을 때 검사도 곳마다 다르다. 가리기는 §1.1 의 다섯 종류를 모른다.

사용자는 2026-12-20 에 네 가지를 모두 고치라고 골랐다. 흩어진 값 모으기, 저장 방식 바꾸기, Keeper 는 값을 못 보게, 보이게. 저장 방식은 1Password 로 정했다.

## 3. 설계

비밀값을 두는 자리는 모두 같은 규칙을 따른다. 설정 폴더 밖, `secrets/` 의 Keeper 이름 자리 밖, 셸 시작 파일 밖이다.
층 1 의 자격 증명 파일, 층 2 의 1Password 토큰 파일, 층 3 의 설치 저장소가 여기에 든다.
시험으로 Docker 와 microVM 의 어떤 `-v` 원본도 이 자리 아래에 있지 않음을 확인한다.

### 3.1 층 1: 서버가 내미는 자격 증명은 자기 자리에 둔다 (고칠 것 1)

**자리.** Keeper, provider, account 하나마다 `Keeper_identity_tools.identity_dir`(`<base>/.masc/identity`) 아래에 파일 하나를 둔다.

```ocaml
type secret  (* private. 꺼내는 함수 하나만 있다. Llm_provider.Secret.t 와 같은 방식 *)

type credential =
  | Oauth of { access_token : secret
             ; expires_at : Ptime.t option
             ; refresh_token : secret option }
  | Operator_bearer of { token : secret }
```

한 번에 쓰고(임시 파일 뒤 rename, 0600), 읽을 때는 소유자를 검사한다.
지금은 세 값이 따로 쓰여, 갱신 도중에 멈추면 access token 과 만료가 어긋날 수 있다. 한 파일로 쓰면 함께 바뀐다.
파일 형식은 `docs/KEEPER-IDENTITY-MANUAL.md` 와 `.ko.md` 에 적는다. 운영자가 손으로 옮길 때 이 형식을 본다.

**provider 선언.** `access_token_env`·`expires_at_env`·`refresh_token_file` 은 서버가 쓰는 값에 env 이름과 컨테이너 경로를 붙이려고 있던 칸이다. 이 칸을 95개 선언에서 지운다. `github.toml` 은 `gh` 로그인을 쓰면서 이 칸을 쓰지 않고 선언만 하고 있다. 여기서도 지운다.
`places` 는 env 이름 대신 (Keeper, provider, account) 열쇠를 낸다.

**연결 상태.** 「연결됨」은 카탈로그와 자격 증명이 둘 다 있을 때다. 타입으로 나눈다.

```ocaml
type attachment =
  | Attached                (* 카탈로그와 자격 증명이 다 있다 *)
  | Needs_reconnect         (* 카탈로그는 있고 자격 증명이 없다 *)
  | Detached
```

`Needs_reconnect` 이면 대시보드는 「다시 연결」을 보여 준다. `presented_for` 의 실패 이유는 env 이름 대신 다시 연결하라고 말한다.

**쓰고 읽고 지우는 곳.** §1.2 의 표에 있는 곳은 모두 새 모듈 하나를 부른다.

- 쓰기와 갱신, `presented_for`, refresh 읽기, 연결 끊기와 그 영수증이 여기에 든다. 영수증의 `cleared_env` 는 `cleared_credential` 이 된다.
- Linear webhook 의 세 곳은 env 이름 상수 대신 Linear provider 의 열쇠로 읽는다.
- Keeper 지우기(`purge_keeper_identity_and_secrets`)는 그 Keeper 의 자격 증명 폴더도 지운다. 지우지 않으면 같은 이름으로 다시 만든 Keeper 가 옛 자격 증명을 물려받는다.
- 연결 끊기는 `Operator_bearer` 자격 증명을 지우지 않는다. Keeper 지우기는 지운다.
- `Operator_bearer` 는 운영자가 대시보드 연결 화면에 토큰을 넣는다. 이 입력은 Keeper 비밀값 입력(`POST /api/v1/keepers/<k>/secrets`)과 같은 권한을 요구한다. Keeper 비밀값 env 로 넣으라는 안내는 지운다.
  - RFC a-keeper-uses-any-mcp-server-through-masc 의 L1b 는 「값을 Keeper 비밀 env 에 `access_token_env` 이름으로 넣는다」고 정했다(그 RFC `:116-121`). 이 RFC 가 그 자리를 바꾼다. 연결 끊기가 bearer 를 남기는 동작은 그대로 둔다.
- `Operator_bearer` 는 Keeper 마다 따로다. 지금 base 에 둔 bearer 하나를 모든 Keeper 가 쓰던 방식은 없어진다.

쓰이지 않게 되는 것은 지운다. `projected_keeper_env_value`, `Keeper_oauth_account.env_name`·`container_path`(`lib/keeper_identity/keeper_oauth_account.ml:29-36`)가 그 예다.

**명령으로 넘기는 길.** Docker 와 remote_ssh 는 `secrets/` 만 읽는다. microVM 은 Keeper 비밀값을 받지 않는다. 그래서 서버 자격 증명은 넘어가지 않는다. 무엇을 뺄지 셀 필요가 없다. 도구 탐색이 실패한 계정도 같다.

**가리기.** 가리기 출처에 자격 증명 파일의 값을 더한다.

**보이게.** 대시보드 Keeper 비밀값 상태(`keeper_secret_projection.ml:395-418`)에 「서버만 쓰는 자격 증명」 칸을 더한다. provider, account, `attachment` 만 보이고 값은 보이지 않는다.

**고른 길과 버린 길.** 처음에는 토큰을 그 자리에 두고, 명령으로 넘길 때 provider 선언이 이름 붙인 자리를 빼려 했다. 버린 이유는 둘이다.

- 무엇을 뺄지 알려면 그 Keeper 가 가진 account 목록이 필요하다. 지금 목록은 도구 카탈로그에서 읽는다. 도구 탐색이 실패한 계정은 토큰이 있어도 목록에 없다.
- 서버 자격 증명이 env 모양으로 남는다. 다음에 쓰는 사람이 같은 잘못을 다시 한다.

**옮기기(hard cut).** 새 빌드는 새 자리만 읽는다. 옛 자리를 찾아 읽거나 옮기는 코드는 없다.
changelog 의 Upgrade notes 에 운영자가 할 일을 적는다.

1. 배포 전에 `<config_root>/identity-overrides/*.toml` 에서 세 칸을 지운다. 남아 있으면 그 덮어쓰기 파일을 읽지 못한다(`keeper_oauth_provider.ml:483-487`, `keeper_oauth_declarations.ml:158-163`).
2. 커넥터를 다시 연결하거나, 매뉴얼의 형식대로 옛 토큰을 새 자리로 옮긴다. 옮기지 않은 커넥터는 `Needs_reconnect` 로 보인다.
3. Keeper 비밀값 저장소에 남은 옛 토큰 env 와 refresh 파일을 지운다. 지우지 않으면 평범한 명령 env 로 계속 넘어간다.
4. 오래 사는 Keeper 컨테이너를 지운다. 다음 턴이 새 env 로 다시 만든다(§1.3).

**잰 것(2026-12-20).** 토큰을 가진 Keeper 22개의 기록(`<base>/.masc/keepers/<keeper>/` 아래 전부)에서 명령에서 쓰는 모양을 셌다. `$NAME`·`${NAME`, `environ`·`getenv`·`process.env` 로 이름을 읽는 곳, refresh token 컨테이너 경로다. `secrets/` 아래는 읽지 않았고, 일치한 줄은 출력하지 않았다.

- `$NAME` 과 env 읽기: 0번.
- refresh token 경로: Keeper 둘에서 4번. 모두 provider 선언 diff 를 리뷰한 글과 문서 표였다. 명령이 아니다.
- 보지 못한 곳: 컨테이너 볼륨 안의 스크립트. 그 스크립트를 쓰는 명령은 기록에 남으므로 위의 모양에 걸렸을 것이다.

그래서 층 1 이 끊는 명령 사용처는 없다. 쓰는 Keeper 가 나중에 생기면 운영자가 같은 값을 명령용 값으로 따로 넣는다. 한 값이 두 쓰임을 갖지 않는다.

**확인(시험).**

- 기본 account 와 이름 있는 account 둘을 연결한 Keeper 가 있다. 이 Keeper 의 Docker 인자와 remote_ssh 명령 env 에 두 account 의 자격 증명이 없다.
- 도구 탐색이 실패한 계정도 같다.
- `presented_for`, 갱신, Linear webhook 세 곳, 연결 끊기, Keeper 지우기가 새 자리를 쓰고 읽고 지운다.
- 카탈로그만 있고 자격 증명이 없으면 `Needs_reconnect` 다.
- 갱신 도중 멈춰도 access token 과 만료가 어긋나지 않는다.
- 이 층이 고칠 시험: OAuth account, identity 도구, 연결 끊기, 연결 안내, identity resource 시험과, `*_ACCESS_TOKEN` 을 심는 시험들.

### 3.2 층 2: 운영자 값의 출처로 1Password (고칠 것 2)

**출처는 둘이다.**

```ocaml
type source =
  | Local                                  (* 저장소 파일 *)
  | One_password of One_password_ref.t     (* op://vault/item/field *)
```

`One_password_ref.t` 는 `op://` 참조를 파싱해 만든 값이다. 빈 칸이나 다른 scheme 은 만들 수 없다.

**어디에 적나.** Keeper 저장소 범위마다 `refs.toml` 하나를 둔다. env 만 받는다. 파일은 `-v` 로 넘길 호스트 파일이 있어야 해서 이 층에서 받지 않는다.

```toml
[env]
TEST_ACCOUNT_PASSWORD = "op://masc/test-account/password"
```

- 한 범위 안에서 같은 이름이 `env/` 파일과 `refs.toml` 에 함께 있으면 그 이름은 `Error` 다.
- 범위끼리는 지금처럼 Keeper 범위가 base 를 덮는다. 출처는 상관없다.

**언제 읽나.** 정해진 때에만 읽는다.

- 서버가 시작할 때: 모든 참조를 한 번 읽는다.
- 운영자가 대시보드에서 참조를 바꿀 때: 그 참조만 읽는다.
- 운영자가 대시보드에서 「다시 읽기」를 누를 때: 그 범위에서 `Error` 인 참조만 읽는다.

참조 하나에는 읽기가 한 번에 하나만 돈다.
명령을 준비할 때는 읽지 않는다. remote_ssh 는 Execute 마다, Docker 는 읽기마다 명령을 준비한다(`keeper_tool_execute_runtime.ml:577`, `keeper_sandbox_read_backend.ml:422`). 실패한 참조를 그때마다 다시 읽으면 오타 하나가 하루 한도를 태운다.

- 가장 낮은 플랜의 service account 는 계정 전체로 하루 1,000번 요청한다. 문서는 「어떤 `op` 명령은 요청을 여러 번 한다」고만 적는다. `op read` 한 번이 몇 요청인지는 층 2 PR 에서 `op service-account ratelimit` 으로 잰다.
- 1Password 에서 값을 바꾸면 위의 때에 반영된다. Docker Keeper 에는 컨테이너를 다시 만들 때 닿는다(§1.3).

**어떻게 읽나.**

- 서버는 `op read --no-newline <ref>` 를 부른다. `op` 의 경로는 runtime.toml 에 적는다.
- 인증은 `op` 의 env 로 한다. service account 면 `OP_SERVICE_ACCOUNT_TOKEN`, Connect 서버면 `OP_CONNECT_HOST`·`OP_CONNECT_TOKEN` 이다.
  - 이 이름들은 `op` 의 것이다. masc 는 새 환경변수를 만들지 않는다.
  - 이 env 는 `op` 자식 프로세스에만 넘긴다. Keeper 명령과 런타임 자식에는 넘기지 않는다.
- 앱 연동(Touch ID)은 쓰지 않는다. 사람 없이 도는 서버에서는 창이 떠서 멈춘다.

**뿌리 비밀값.** service account 토큰은 그 vault 의 값을 모두 연다.

- 토큰에는 masc 전용 vault 하나만 열어 준다.
- 토큰은 파일에 두고, 그 경로를 runtime.toml 에 적는다. 자리는 §3 첫머리의 규칙을 따른다. `.zshenv` 같은 셸 시작 파일에서 export 하지 않는다. 호스트의 모든 zsh 가 그 파일을 읽기 때문이다.
- 내장 도구 읽기 경계 RFC 의 거절 목록에 그 자리를 더한다.
- 같은 OS 사용자로 돌고 그 자리를 읽을 수 있는 호스트 런타임은 토큰을 읽고 `op read` 를 직접 부를 수 있다. 층 2 는 이 경우를 막지 못한다.

**읽은 값이 가는 곳.**

- 서버 메모리에만 둔다. `.masc` 아래에 쓰지 않는다. 가리기는 이 값도 안다.
- Docker 에는 지금과 같은 env 파일 형식을 쓰되, 디스크 파일 대신 상속한 파이프로 준다(`--env-file /dev/fd/N`).
  - 저수준 spawn 은 이미 자식에게 넘길 fd 목록을 받는다(`lib/process/posix_spawn_process_mgr.ml:258`). `Process_eio` 에 그 길을 연다.
  - Docker 를 띄우는 두 호출처와 세 spawn 이 모두 이 길을 쓴다(`keeper_turn_sandbox_runtime_start.ml:93`, `keeper_turn_sandbox_runtime_run_argv.ml:45-51`, `keeper_sandbox_read_backend.ml:422-458`).
  - env 파일은 지금처럼 `-e` 보다 먼저 읽힌다. 그래서 샌드박스가 정하는 `HOME`·`USER` 같은 값을 비밀값이 덮지 못한다. docker CLI 자신의 env 와도 섞이지 않는다.
  - `-e NAME` 에 값을 docker CLI env 로 주는 길은 버렸다. 비밀값 이름이 `PATH`·`DOCKER_HOST` 처럼 docker CLI 가 읽는 이름과 겹치면 masc 의 docker 설정을 바꾼다. 또 `-e` 가 샌드박스 값을 덮는다.
  - 층 2 PR 은 먼저 호스트의 docker CLI 가 `/dev/fd/N` 을 읽는지 확인한다.
  - 이 변경은 출처와 상관없이 모든 값에 적용한다. `.masc/tmp` 에 env 파일을 쓰는 코드는 지운다.
- Docker 는 컨테이너 설정에 env 를 저장한다. 그 사본은 Docker 가 갖는다.

**실패.** 읽지 못한 참조의 이름을 쓰는 Keeper 는 명령 준비를 거절한다. 거절 이유에 그 이름과 「다시 읽기」를 적는다. `op` 의 메시지는 가려서 담는다. 저장소를 못 읽을 때와 같다(`remote_ssh_secret_env_unreadable`).
base 의 참조가 실패하면 모든 Keeper 가 거절된다. base 는 모든 Keeper 아래에 깔리기 때문이다.

**확인(시험).**

- 가짜 `op` 실행 파일로 시험한다. 시작할 때 참조마다 한 번 불린다. 명령을 열 번 돌려도 더 불리지 않는다.
- 실패한 참조는 명령을 준비해도 다시 불리지 않는다. 「다시 읽기」에서 한 번 불리고, 성공하면 거절이 풀린다.
- 읽은 값이 `.masc` 아래 어떤 파일에도 없다. Docker 인자에는 `/dev/fd/N` 만 있다.
- `op` 자식 env 에는 인증 env 가 있고, Keeper 명령 env 에는 없다.

### 3.3 층 3: 흩어진 운영자 값 모으기 (고칠 것 3)

종류마다 PR 하나로 옮긴다. 각각 hard cut 이고, 출처는 `Local` 이나 `One_password` 다.

| 종류 | 지금 | 뒤 |
|---|---|---|
| 모델 provider 키 | runtime.toml `credentials` 의 `env`·`file`·`inline` | 설치 저장소 기록 이름을 가리킨다. `inline` 은 지운다 |
| 웹 검색·음성 키 | 서버 env 고정 이름 | 설치 저장소 기록 |
| Discord·Telegram 봇 토큰 | 파일 또는 서버 env | 설치 저장소 기록. env 로 읽는 길은 지운다 |
| Slack 앱 토큰 | Keeper 별 TOML | 설치 저장소 기록 |
| OAuth client secret | JSON | 설치 저장소 기록. client id 와 scope 는 JSON 에 남는다 |
| S3·R2 키 | TOML | 설치 저장소 기록 |
| 로그인 client secret | env 또는 파일 | 설치 저장소 기록 |

- 설치 저장소의 자리는 §3 첫머리의 규칙을 따른다. lane webhook 서명 키처럼 `secrets/` 아래 Keeper 이름 자리에 두지 않는다.
  - 자리는 `<base-path>/.masc/install-secrets/` 다(`lib/keeper/install_secret_store.mli`). 층 3 의 첫 종류(Hive 기록 셋)가 정했다.
  - 기록 하나는 파일 `<자리>/<기록 이름>` 이거나, `<자리>/refs.toml` 의 `[records]` 에 적은 1Password 참조다. 둘 다 있으면 읽지 않는다.
  - 파일은 서버 사용자 소유의 일반 파일이고 그 사용자만 읽는다(chmod 600).
- 읽을 때는 `Fs_compat.load_owned_regular_file_with_snapshot` 으로 검사한다. webhook 서명 키가 이미 이 함수로 읽는다(`lib/lane_webhook_binding.ml:44-46`). 서버 사용자 소유의 일반 파일만 읽고, 링크는 따라가지 않는다.
- 새 자리가 비면 그 기능은 「설정 안 됨」으로 답하고 새 자리를 말한다. 옛 자리를 찾지 않는다. 옮기는 일은 Upgrade notes 에 적는다.
- Claude Code 같은 런타임은 자기 provider 키를 env 로 받아야 돈다. 층 3 뒤에도 그 키는 런타임 자식 env 에 있다. 이 RFC 는 이 길을 바꾸지 않는다.

옮기지 않는 것과 이유:

- masc 가 발급한 PAT·서비스 토큰: 해시만 남는다.
- Claude Code·Codex·Antigravity 로그인: 그 CLI 가 자기 형식으로 쓰고 읽는다.
- SSH 신원 키, `gh` 의 `hosts.yml`: ssh 와 gh 가 파일로 읽는다.
- Web Push VAPID 키, lane webhook 서명 키: 서버가 만들고 서버만 읽는다. webhook 키는 이미 소유자를 검사한다.
- 로컬 운영자 키·세션: 저장소를 다루는 대시보드에 들어가는 열쇠다.

**확인.** 종류마다 runtime.toml 과 옛 파일에 그 종류의 값이 남지 않는다. 가리기 출처에 그 종류가 들어간다. 새 자리가 빈 채로 띄우면 「설정 안 됨」이 새 자리를 말한다.

## 4. 지금 만들지 않는 것

**이름으로 브라우저에 넣기.**

- 생각한 방식: `masc_browser_interact` 의 `fill` 이 `text` 대신 비밀값 이름을 받는다.
- 이 방식이 지키는 것은 하나다. 값이 도구 인자, 턴 기록, 대화록에 남지 않는다.
- Keeper 가 값을 못 보게 하지는 못한다.
  - 같은 origin 에서 `workflow` 의 `evaluate`·`fetch` 로 값을 되읽을 수 있다(`lib/browser_lane/browser_native_workflow.ml:299`).
  - 페이지 읽기는 비밀번호 칸이 아닌 입력칸의 값을 돌려준다(`lib/browser_page_script.ml:167`).
  - 스크린샷은 가리지 않는다.
- 지금 masc 브라우저 도구로 저장된 비밀값을 넣어 로그인하는 Keeper 가 없다.
- 그런 Keeper 가 생기면 만든다. 그때는 비밀번호 입력칸에만 넣는다. 브라우저 Add-on 이 넣은 값을 lane 기록에 남기지 않는지도 먼저 확인한다.

**직접 만드는 암호화.** 같은 사용자로 도는 프로세스는 같은 장비에 둔 열쇠를 읽는다. 1Password 도 같은 사용자 권한의 코드 실행은 막지 못한다고 적는다. 층 2 가 masc 저장소에서 값을 없애므로 따로 만들지 않는다.

**바뀐 비밀값을 오래 사는 컨테이너에 반영하기.** 지금도 운영자가 비밀값을 바꾸면 컨테이너를 다시 만들 때까지 옛 값이 남는다(§1.3). 이 RFC 는 이 동작을 바꾸지 않고 Upgrade notes 와 문서에 적는다. 고친다면 컨테이너에 넘긴 이름과 출처의 digest 를 붙이고, 다르면 다시 만드는 방법이 있다.

**그 밖에.**

- 명령마다 1Password 읽기, 서버가 1Password 에 쓰기. OAuth 토큰은 서버가 계속 새로 쓰므로 1Password 에 두지 않는다.
- 비밀값을 쓸 때 사람 승인을 받는 Gate.
- 옛 자리를 읽거나 옮기는 코드.

## 5. 순서

| 층 | 고칠 것 | 확인 |
|---|---|---|
| 2 1Password 출처 | 2 | §3.2 시험. 운영에서 참조 하나로 Keeper 명령이 값을 받고, `.masc` 아래 파일에 그 값이 없다 |
| 1 서버 자격 증명의 자리 | 1 | §3.1 시험. 운영에서 Upgrade notes 를 마친 뒤, 이 RFC 의 기준 커밋에 있던 provider 선언 이름이 Keeper 비밀값 저장소에 0개이고 커넥터 호출은 성공한다 |
| 3 모으기 | 3 | §3.3 확인. 종류마다 PR 하나 |

층 2 를 먼저 한다. 운영자가 지금 넣는 값(테스트 계정 비밀번호 같은 명령용 값)이 평문 파일로 있고, 그 값은 지금 명령에 간다.
층 1 은 이 설치에서 지금 새는 것을 막지 않는다(§1.4). 대신 Docker Keeper 와 다른 설치에서 생기는 길을 저장 모양에서 끊는다. 그래서 둘째로 한다.
층 1 과 층 2 는 서로 독립이다. 층 3 은 층 2 의 `source` 를 쓴다.
다음 층으로 가기 전에, 그 층이 고치는 것과 남은 일의 양을 다시 비교한다.

## 6. 열린 질문

1. 설정이 없는 Keeper 다섯의 `secrets/` 자리를 언제 지우는가. 운영자가 지금 지울 수 있다. 층 1 의 Keeper 지우기 수정은 앞으로 생길 경우만 막는다.
2. 1Password 인증의 기본값. 이 초안은 service account 와 masc 전용 vault 하나를 권한다. Connect 서버는 한도가 모자랄 때 쓴다.
3. 층 3 의 종류 순서. 이 초안은 가리기가 모르는 종류부터 제안한다. Discord·Telegram 토큰, OAuth client secret, S3, 웹 검색·음성 키, 그다음 provider 키다.
4. 층 3 전에 가리기만 먼저 넓힐지. 모르는 다섯 종류의 파일을 가리기 출처에 더하는 PR 하나다. 층 3 이 그 코드를 바꾸게 된다.

## 7. 먼저 해 본 곳

| 곳 | 하는 일 | 이 RFC 가 가져온 것 |
|---|---|---|
| 1Password service account·Connect | 서버는 service account 토큰이나 Connect 서버로 `op` 를 부른다. service account 는 시간·하루 한도가 있다 | 출처를 참조로 적기, 정해진 때에만 읽기 |
| 1Password for Claude | 에이전트는 항목의 메타데이터와 성공·실패만 받는다. 같은 사용자 권한의 코드 실행은 막지 못한다고 적는다 | 암호화를 직접 만들지 않는 이유, 지킬 수 있는 범위를 적기 |
| browser-use `sensitive_data` | 모델에는 이름만 알려 주고 값은 도구가 넣는다. 스크린샷은 가리지 않는다고 적는다 | 이름으로 넣기가 지키는 것과 못 지키는 것 |
| GitHub Actions secrets | 구조화된 데이터를 비밀값으로 쓰지 말라고 한다. 로그 가리기가 제대로 되지 않기 때문이다 | 가리기를 경계로 쓰지 않기 |
| docker CLI `--env-file` | env 파일을 읽은 뒤 `-e` 값으로 덮는다 | 파일 형식은 두고 디스크 대신 파이프로 주기, 우선순위 지키기 |

- https://www.1password.dev/service-accounts/rate-limits
- https://www.1password.dev/secrets-automation
- https://www.1password.dev/cli/reference/commands/read
- https://support.1password.com/1password-claude-security/
- https://docs.browser-use.com/customize/sensitive-data
- https://docs.github.com/en/actions/reference/security/secrets
- https://github.com/docker/cli/blob/master/opts/parse.go
