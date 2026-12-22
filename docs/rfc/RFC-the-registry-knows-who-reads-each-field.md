---
rfc: "the-registry-knows-who-reads-each-field"
title: "The Registry Knows Who Reads Each Field"
status: Draft
created: 2026-12-21
updated: 2026-12-21
author: vincent
related:
  - "a-client-asks-by-name-and-the-shape-is-written-once"
  - "a-secret-goes-only-where-its-reader-is"
---

# RFC the-registry-knows-who-reads-each-field: 어느 필드를 누가 읽는지 레지스트리가 안다

## 0. 요약

masc 는 `/graphql` 하나로 Dashboard 와 TUI 에 읽기와 쓰기를 준다.
스키마에서 필드를 지울 때, 그 필드를 읽는 곳은 저장소를 `rg` 로 세어 찾는다.
운영에서 실제로 누가 읽는지는 아무 데도 남지 않는다.
masc 는 옛 필드를 남기지 않고 지운다(헌법 `legacy_residue`). 그래서 지우는 근거가 더 중요하다.

이 RFC 는 GraphQL Hive(Cloud, Hobby) target 하나에 네 가지를 잇는다.

1. **서버가 자기 스키마를 올린다.** 준비를 마친 서버가 자기가 내는 SDL 을 publish 한다. 레지스트리의 최신 버전이 곧 지금 도는 서버의 스키마다.
2. **PR 이 스키마를 견준다.** `schema.graphql` 을 바꾼 PR 에서 `hive schema:check` 가 돈다. 1 의 최신 버전, 3 의 사용량, 4 의 app deployment 와 견준다.
3. **서버가 사용량을 보낸다.** 실행한 operation 과 그 operation 이 닿은 필드 좌표를 메모리에 모아 usage API 로 보낸다. 좌표는 서버가 이미 가진 스키마 색인(`Graphql_schema_meta`)으로 센다.
4. **Dashboard 는 문서 대신 id 를 보낸다.** Relay 가 persisted document 를 만든다. 서버가 자기가 내는 Dashboard 묶음의 문서를 Hive app deployment 로 올린다. 그래서 2 가 운영 Dashboard 가 실제로 보내는 문서와 견준다.

Hive 비밀값은 넷이다(토큰 셋, CDN 접근 키). 각 값은 그 값을 읽는 쪽에만 둔다(비밀값 RFC).
이 RFC 는 부모 RFC §6 의 8번(persisted query)을 닫는다.

## 1. 지금 (`5e43cab0f0c`, 2026-12-21)

| 본 것 | 값 | 출처 |
|---|---|---|
| 스키마 | 객체 타입 953, `Query` 루트 필드 126, `Mutation` 필드 17, `Node` 구현 8 | `schema.graphql` |
| 저장소 SDL 과 서버 SDL | 바이트로 같다. 시험이 지킨다 | `test/test_graphql_api.ml:108-112`, `Graphql_api.sdl` |
| 실행 지점 | `Graphql_api.handle_query_http`. 라우트 두 곳(GET·HEAD, POST)에서만 부른다. `~query` 문자열만 받고 요청 헤더는 받지 않는다 | `lib/graphql_api.ml:20171`, `lib/server/server_routes_http_pages.ml:1174,1215,1231-1235` |
| `query` 가 없는 요청 | GET 은 Accept 가 JSON 이면 400, 아니면 Playground 화면이다. POST 는 400 이다. GET 은 mutation 을 받지 않는다 | `server_routes_http_pages.ml:1126-1142,1186`, `graphql_api.ml:20316-20318` |
| 스키마 색인 | introspection 응답으로 만든 `Graphql_schema_meta.t`. 문서 검증(GraphQL October 2021 §5)과 변수 강제가 이것을 쓴다 | `lib/graphql_schema_meta.mli` |
| 문서 출력 | `Graphql_parser.pp_document` 가 있다 | `graphql_parser` 0.14 |
| GraphQL 요청 기록 | 없다. 요청 수, operation 이름, 걸린 시간을 남기는 곳이 없다 | `graphql_api.ml`, `server_routes_http_pages.ml` |
| GraphQL 을 부르는 클라이언트 | Dashboard(Relay 21), TUI(ATD 로 만든 query 75개, `lib/masc_tui/protocol/**/*_graphql_query.ml`) | 호출 코드 |
| Dashboard 문서 | 149개(query 133, mutation 16). 전문 길이 중앙값 541자, 가장 긴 셋은 8,787·6,338·4,512자 | `dashboard/src/**/__generated__/*.graphql.ts` 의 `text` 를 풀어 셈 |
| Dashboard 전송 | query 는 공백을 줄여 `GET /graphql?query=…` 로 보내고, 주소가 7,500자를 넘으면 POST 로 바꾼다. 가장 긴 query 의 GET 주소가 6,246자라서 지금 POST 로 가는 query 는 없다. mutation 은 POST 다 | `dashboard/src/core/relay-environment.ts:45,62-145,292-295` |
| 생성물의 전문을 읽는 곳 | Dashboard 파일 10개(시험 9개), OCaml 시험 둘. OCaml 시험 하나는 Dashboard 문서 전부를 서버 검증기에 넣는다. 보낸 전문을 확인하는 Dashboard 시험도 있다(`connector-catalog.test.ts`, `storage-s3-connect.test.ts` 등) | `params.text` 를 `rg` 로 셈, `test/test_graphql_query_limits.ml:360-400`, `test/observer_notice_computed.ml:312-323` |
| Dashboard 묶음 | 서버 옆에 깔린 묶음은 `.build-identity.json` 에 source identity(`<commit>/clean` 이나 `<commit>/modified:<digest>`)를 적는다. 그 값은 `null` 일 수 있다. JS 코드는 3b 부터 빌드가 넣은 상수 `__MASC_SOURCE_IDENTITY__` 로 identity 를 안다(§3.4). 설치는 다른 source 의 묶음을 남길 수 있다. unbound 실행은 자산을 요청마다 디스크에서 읽는다 | `dashboard/vite.config.ts:164-176`, `scripts/install-local-build.sh:55-62`, `lib/web_dashboard.ml:222-232` |
| 개발 Dashboard | `pnpm dev` 는 `/graphql` 을 이 장비의 운영 서버로 보낸다. 빌드 표시 파일은 dev 에서 만들지 않는다 | `dashboard/package.json:11`, `dashboard/vite.config.ts:254-260` |
| 설치와 재시작 | 체크아웃 설치(`install-local-build.sh`)는 서버를 재시작하지 않는다. 릴리스 설치(`install.sh`)는 미리 빌드한 묶음을 받고 Node·pnpm 을 쓰지 않는다 | `scripts/install-local-build.sh:44-47`, `scripts/install.sh:1161-1162`(묶음은 python helper 로 푼다. 파일에 node·pnpm·npm·npx 가 0건) |
| persisted document | 4a 부터 있다. Relay 가 `dashboard/src/__generated__/persisted-documents.json` 에 문서마다 SHA-256 과 전문을 적는다(§3.5) | `dashboard/package.json` 의 `relay` |
| Hive | 저장소에 설정·의존성·토큰이 없다. OCaml SDK 는 없다. 참조 구현은 JS 클라이언트 `@graphql-hive/core` 다 | 저장소 `rg`, npm |
| 밖으로 나가는 HTTP | `Masc_http_client.request`. OCaml Domain 마다 piaf 연결 풀을 쓴다 | `lib/masc_http_client/masc_http_client.mli` |
| 서버가 쓰는 운영자 비밀값 | 1Password 참조는 Keeper 비밀값 범위에만 있다. 서버 몫 운영자 값을 모으는 설치 저장소(비밀값 RFC 층 3)는 아직 없다 | `lib/keeper/keeper_secret_ref.mli`, `lib/config/env_config_secret_refs.mli` |
| PR 검사 | `pr-type-check.yml` 의 `dashboard` job 이 `dashboard/` 나 `schema.graphql` 을 바꾼 PR 에서 `relay:check` 등을 돌린다. `pull_request` 이벤트라 같은 저장소 가지의 PR 은 저장소 secret 을 읽는다. fork PR 은 못 읽는다 | `.github/workflows/pr-type-check.yml:36-64,455` |

Hive 쪽에서 본 것(2026-12-21, 가격 페이지·usage reports API 문서·Hive 콘솔):

- Hobby 는 무료다. 월 100만 operation, 사용량 보관 7일이다. 한도를 넘은 보고에는 usage API 가 429 로 답한다. Pro 는 월 20달러에 100만 operation 을 넘는 100만 건마다 10달러이고, 보관은 90일이다.
- 토큰은 조직의 Access Token 이다. 권한을 골라 만들고, 쓸 수 있는 프로젝트·target 을 좁힌다. 콘솔은 이 토큰을 「Hive CLI, Hive Public GraphQL API, Usage Reporting」에 쓴다고 적는다. CDN 접근 키는 target 설정에서 따로 만든다.
- target 설정에 조건부 깨는 변경(Conditional Breaking Changes)이 있다. 「지난 N일 동안 몇 % 나 몇 건을 넘는 operation 이 쓰면 깨는 변경」으로 본다. 허용할 클라이언트와 app deployment, 사용량을 볼 target 을 고른다.

## 2. 고장

1. **필드를 지울 근거가 저장소 검색뿐이다.** Dashboard 문서는 `relay:check` 가 잡는다. 하지만 검색에 안 보이는 클라이언트가 있다. 열린 채 남은 옛 Dashboard 탭, 옛 TUI 바이너리, 저장소 밖 클라이언트다. 이들이 읽는 필드는 알 수 없다.
2. **스키마 변경이 무엇을 깨는지 병합 전에 모른다.** `relay:check` 는 이 PR 의 Dashboard 문서만 본다. 운영에서 돌고 있는 문서와는 견주지 않는다.
3. **운영 스키마의 이력이 없다.** 어느 서버가 어느 스키마를 언제부터 냈는지는 설치 기록과 git 을 맞춰 봐야 안다.

## 3. 설계

### 3.1 target 하나와 비밀값 넷

Hive 에는 조직, 프로젝트, target 이 있다. 이 설치 하나가 target 하나다. 프로젝트 종류는 단일 스키마(Single)다.

target 은 운영자의 `runtime.toml` 에 적는다. 저장소에는 적지 않는다.

```toml
[graphql_hive]
target = "<target UUID>"
# 아래 값은 모두 예시다. 주소는 Hive Cloud 의 값이다. 운영자가 정한다
registry_url = "https://app.graphql-hive.com/graphql"
publish_retry_seconds = 300
publish_timeout_seconds = 55
usage_url = "https://app.graphql-hive.com/usage"
usage_interval_seconds = 60
usage_buffer_records = 50000
usage_buffer_bytes = 67108864
usage_client_max_bytes = 256
usage_timeout_seconds = 10
cdn_url = "https://cdn.graphql-hive.com/artifacts/v1"
cdn_timeout_seconds = 5
cdn_found_entries = 256
cdn_missing_entries = 1024
```

`[graphql_hive]` 의 키는 기능마다 따로다. 기본값을 두지 않는다. 주소와 timeout 도 운영자 값이라 코드에 두지 않고 여기에 둔다.

| 키 | 층 | 뜻 |
|---|---|---|
| `target` | 전부 | Hive target 의 UUID. CDN 주소에 그대로 들어가서 `<조직>/<프로젝트>/<target>` 꼴은 받지 않는다. 0단계에서 Hive 화면의 target 설정에서 읽는다 |
| `registry_url` | 1, 4 의 올리기 | Hive registry 주소. Hive CLI 의 기본 주소와 같다. publish 와 app deployment 를 여기로 보낸다 |
| `publish_retry_seconds` | 1, 4 의 올리기 | 다시 올리기와 `hive_registry` 기록 snapshot 확인 주기. 4층 올리기도 같은 fiber 가 같은 주기로 한다 |
| `publish_timeout_seconds` | 1, 4 의 올리기 | 요청 하나의 timeout. 공식 CLI 는 55초를 쓴다(Hive gateway 가 60초에 끊는다) |
| `usage_url` | 3 | usage API 주소. target 을 뒤에 붙인다. 3b 가 이 키를 읽기에 더하고 검사한다. 그 전에는 3층 키가 다 있어도 3층이 켜지지 않는다 |
| `usage_interval_seconds` | 3 | 보내기 주기 |
| `usage_buffer_records` | 3 | 버퍼 크기(기록 수) |
| `usage_buffer_bytes` | 3 | 버퍼가 붙잡는 글의 상한(바이트). 요청은 제 문서·operation 이름·값이 있는 변수 이름·클라이언트 이름과 버전의 길이로, 정리한 기록은 제 operation 과 맵 항목의 크기로 센다. 기록 여럿이 나눠 가진 맵 항목도 기록마다 센다 |
| `usage_client_max_bytes` | 3 | 기록이 받는 클라이언트 이름과 버전 각각의 최대 길이(바이트). masc 의 클라이언트가 이름을 남기려면 source identity 의 최대 길이 138바이트 이상이어야 한다. SHA-256 저장소의 `<커밋 64자>/modified:<digest 64자>` 꼴이고, 코드의 `Source_identity.longest_body_length`(`lib/build_commit/source_identity.ml:21-23`)가 그 값이다 |
| `usage_timeout_seconds` | 3 | 보내기 timeout |
| `cdn_url` | 4 의 CDN 찾기 | CDN 주소. target 을 뒤에 붙인다. 4b 가 이 키를 읽기에 더하고 검사한다. 그 전에는 CDN 찾기가 켜지지 않는다 |
| `cdn_timeout_seconds` | 4 의 CDN 찾기 | CDN 에서 문서를 받는 timeout |
| `cdn_found_entries` | 4 의 CDN 찾기 | 찾은 문서를 기억하는 개수 상한 |
| `cdn_missing_entries` | 4 의 CDN 찾기 | 「없음」을 기억하는 개수 상한 |

- `[graphql_hive]` 는 서버를 시작할 때 한 번 읽는다. 바꾸면 서버를 재시작한다.
- `[graphql_hive]` 는 있는데 `target` 이 없거나 UUID 꼴이 아니면 Hive 연결 전부가 꺼지고, Hive 상태에 `target` 오류가 보인다.
- 기능의 키가 하나라도 없거나 양의 정수가 아니면(주소 키는 host 가 있는 https 주소가 아니면. http 는 이 장비의 loopback 주소만 받는다. 토큰이 헤더에 실리기 때문이다) 그 기능만 꺼지고, Hive 상태에 설정 오류와 키 이름이 보인다(헌법 `strict_parse_no_default`).
- 기능 사이에는 의존이 하나 있다. 4층 올리기는 1층 publish 를 확인한 뒤에 돈다. 그래서 1층이 꺼지거나 멈추면 4층 올리기도 기다리고, Hive 상태에 그 까닭을 1층 상태로 보인다.
- 묶음 안에서 문서를 찾는 일(§3.5 찾기 2단계)은 Hive 설정과 상관없이 돈다. Hive 가 꺼져도 운영 Dashboard 는 id 로 문서를 보낸다.

비밀값은 `runtime.toml` 에 적지 않는다.

| 값 | Hive 권한(target 하나로 좁힘) | 읽는 쪽 | 자리 |
|---|---|---|---|
| 사용량 토큰 | Report usage data | masc 서버 | 설치 저장소 기록 `hive_usage` |
| 레지스트리 토큰 | Publish schema, Create·Publish·Retire app deployment | masc 서버 | 설치 저장소 기록 `hive_registry` |
| CDN 접근 키 | target 의 CDN 읽기 | masc 서버 | 설치 저장소 기록 `hive_cdn` |
| 검사 토큰 | Check schema | GitHub Actions | 저장소 secret `HIVE_CHECK_TOKEN`. target 도 secret `HIVE_CHECK_TARGET` 에 둔다. 값은 CLI `--target` 에 그대로 들어간다. CLI 는 `<조직>/<프로젝트>/<target>` 꼴과 UUID 를 다 받는다(Hive CLI 문서, 오류 120) |

- **설치 저장소.** 비밀값 RFC 층 3 이 만들 자리다. 층 3 은 「정확한 자리는 층 3 의 첫 PR 이 정한다」고 적는다. Hive 값은 지금 어디에도 없는 새 값이라 옮길 것이 없다. 그래서 이 RFC 의 1a 단계가 층 3 의 첫 PR 이 된다. 비밀값 RFC 3.3 의 종류 표에는 Hive 가 없고, 그 RFC 의 열린 질문 3번은 Discord·Telegram 토큰부터 옮기자고 제안한다. 이 RFC 는 그 순서를 바꾼다. 옮길 값이 없는 Hive 로 자리와 기록 꼴을 먼저 세우고, Discord·Telegram 은 그 자리로 옮긴다. 1a 가 정한 자리는 `<base-path>/.masc/install-secrets/` 이고, 기록마다 소유자만 읽는 파일 하나나 `refs.toml` `[records]` 의 1Password 참조 하나다.
  - 자리 규칙: 설정 폴더 밖, `secrets/` 의 Keeper 이름 자리 밖, 셸 시작 파일 밖, Docker·microVM 의 어떤 `-v` 원본 밖.
  - 읽기: `Fs_compat.load_owned_regular_file_with_snapshot`.
  - 출처 둘: `Local`, `One_password`.
  - 가리기: 출력 가리기 출처에 서버가 읽는 Hive 값 셋이 든다.
- **비어 있으면.** 그 기능은 「Hive 설정 안 됨」으로 답하고 기록 이름을 말한다. 환경 변수로 읽는 길은 만들지 않는다(헌법 `env_var_sprawl`).
- **서버가 레지스트리 토큰을 든다.** 그 토큰이 새면 남이 이 target 에 스키마나 문서를 올릴 수 있다. 서버가 publish 해야 하는 까닭은 §3.2 에 있다. 새면 생기는 일은 §6 의 3번에 있다.
- **검사 토큰.** 공개 저장소의 PR workflow 가 읽는다. 같은 저장소에 가지를 올릴 수 있는 사람은 그 값을 볼 수 있다. 그래서 검사 권한만 준다. target 을 variable 이 아니라 secret 에 두는 것은 공개 로그에 가려 찍히게 하려는 것이다.

### 3.2 1층: 서버가 자기 스키마를 올린다

- **누가, 언제.** 서버다. 준비(ready)를 마친 뒤 fiber 하나가 올린다. 운영자는 12-21 에 「설치 때 publish」를 골랐다. 이 RFC 는 그것을 서버 publish 로 바꾼다. 까닭은 둘이다.
  - 체크아웃 설치는 서버를 재시작하지 않는다. 설치나 별도 명령이 올리면, 재시작 전까지 레지스트리가 운영보다 앞선다. 그 명령이 읽는 SDL 은 새로 깐 바이너리의 것이지 도는 서버의 것이 아니다.
  - 릴리스 설치에는 Node 가 없다. 공식 CLI 를 쓸 수 없다.
- **무엇을.** `Graphql_api.sdl ()` 이다. 지금 도는 프로세스가 내는 바로 그 스키마다. publish 에 붙이는 커밋 값은 바이너리에 찍힌 커밋이다. 커밋이 찍히지 않은 바이너리는 1층이 꺼지고, Hive 상태에 그 까닭이 보인다.
- **같으면 건너뛴다.** 마지막으로 올린 target 과 SDL digest 의 짝을 `<base-path>/.masc` 아래 기록에 남긴다. 짝이 같으면 부르지 않고, 이미 올린 것으로 본다. target 을 바꾸면 짝이 달라서 다시 올린다.
- **깨는 변경.** 이 서버는 이미 그 스키마로 돈다. 그래서 깨는 변경이 있어도 받아들이게 올린다. input 의 `experimental_acceptBreakingChanges` 는 CLI 0.70.2 에서 deprecated 다. 대신하는 필드는 없다. 「새로 만든 프로젝트에는 기본으로 켜져 있다」고 적혀 있다(`gql/graphql.d.ts:149-152`). 0단계가 새로 만드는 프로젝트에는 이 필드가 없어도 된다. 그 전에 만든 프로젝트를 위해 보낸다. CLI 도 아직 보낸다.
- **실패.** 실패의 종류와 시각, 멈춘 응답은 메모리에만 둔다. 디스크에는 쓰지 않는다. 재시작하면 어차피 다시 올린다. 서버는 계속 돈다. 병합된 이 RFC 는 「기록에 남기고 Dashboard 의 Hive 상태에 보인다」였다. 1b 가 그것을 메모리로 바꾼다.
  - 네트워크 오류, timeout, 5xx 는 `publish_retry_seconds` 주기로 다시 올린다.
  - 429 는 응답의 `Retry-After` 초가 양수면 그때까지 기다린다. 없거나 0·음수·날짜 꼴이면 다음 주기까지 기다린다.
  - 응답 본문은 256 KiB 까지 받는다. 429·5xx 는 본문 크기와 상관없이 위처럼 다시 올린다. 그 밖의 응답이 이 크기를 넘으면 멈춘다. 같은 요청은 같은 답을 받는다.
  - 401·403 은 토큰 문제, 400·404 는 target 이나 API 꼴 문제다. 목록에 없는 응답도 같다. 멈추고 그 응답을 메모리의 상태에 둔다. 주기마다 `hive_registry` 기록의 snapshot 을 보고, 바뀌었으면 다시 올린다. 바뀐 기록을 읽을 수 없으면(예: 권한 0644) 그 까닭이 멈춘 까닭을 대신하고, 다음에 읽히는 기록으로 다시 올린다. target 을 고치면 재시작한다. 1Password 출처는 1Password 쪽 값만 바뀌면 기록이 그대로라서(비밀값 RFC 의 「정해진 때에만 읽는다」) 재시작해야 다시 읽는다.
  - 200 이어도 결과가 오류일 수 있다(GraphQL 응답의 `errors`, mutation 의 오류 결과). 결과는 닫힌 variant 로 읽고, 성공이 아니면 위처럼 멈춘다. 모르는 결과도 멈춤이다. target 과 SDL digest 의 짝은 성공 결과를 받았을 때만 쓴다.
  - 성공 결과의 `valid` 가 거짓이어도 Hive 는 그 버전을 저장했다. 짝을 쓰고, Hive 상태에 「Hive 가 유효하지 않다고 봤다」를 보인다. 같은 SDL 은 같은 답을 받으니 다시 올리지 않는다.
- **상태.** 보이는 것은 멈춘 까닭, 다시 올리기와 그 까닭, 토큰 기다림, 「Hive 가 유효하지 않다고 봤다」, 찍힌 커밋 없음이다. 운영자는 GraphQL `Query.graphqlHiveStatus` 로 읽는다(권한 `CanAdmin`, `runtimeAccounts` 와 같은 칸). 설정 상태(`NOT_READ`·`ABSENT`·`REFUSED`·`CONFIGURED`), target, 설정 오류 줄, 1층 상태 union(`GraphqlHivePublishOff`·`Waiting`·`Skipped`·`Published`·`Retrying`·`Stopped`·`Ended`)이고, 까닭은 닫힌 enum 이다. `Ended` 는 publish fiber 가 예외로 끝난 것이다. 시각과 예외 글이 보이고, 재시작해야 다시 올린다. 토큰은 들지 않는다. Dashboard 는 런타임 → Quotas → 한도 탭의 계정 아래 「GraphQL Hive」 카드의 「스키마 등록」 칸에 같은 값을 보여 준다. 까닭은 한국어 낱말로, HTTP 상태와 서버가 자른 문구는 그대로 보인다. Admin 이 아닌 세션은 요청을 보내지 않는다. 서버 로그에도 상태가 바뀔 때마다 한 줄 남는다. Hive 가 준 문구는 로그에 하나에 240바이트까지, GraphQL 오류는 열 개까지 적는다.
- **어떻게.** Hive registry(`registry_url`)의 `schemaPublish` mutation 이다. 주소는 Hive CLI 0.70.2 의 기본값(`dist/helpers/config.js:28`) `https://app.graphql-hive.com/graphql` 이다. Hive 문서의 「GraphQL API」 주소 `https://api.graphql-hive.com/graphql` 은 프로젝트·토큰·멤버를 다루는 다른 API 라서 이 mutation 이 없다(2026-12-22 에 두 주소에 물어 확인). 요청은 `POST` JSON 과 `Authorization: Bearer <hive_registry>` 다. input 은 `target: {byId}`, `author`, `commit`, `schema: {sdl}`, `supportsRetry`, `experimental_acceptBreakingChanges` 다. 결과 union 은 일곱이다: `SchemaPublishSuccess`, `SchemaPublishError`, `SchemaPublishMissingServiceError`, `SchemaPublishMissingUrlError`, `SchemaPublishRetry`, `GitHubSchemaPublishSuccess`, `GitHubSchemaPublishError`. `SchemaPublishRetry` 는 레지스트리의 publish 잠금이 바쁘다는 뜻이라 다시 올린다. 성공이 아닌 나머지는 멈춘다. 레지스트리는 틀린 토큰을 401 이 아니라 200 의 `errors` 로도 답한다. app deployment 도 같은 API 의 mutation 이다(`CreateAppDeployment`, `AddDocumentsToAppDeployment`, `ActivateAppDeployment`, `RetireAppDeployment`). 그래서 서버가 Hive CLI 를 부를 일이 없다.

### 3.3 2층: PR 이 스키마를 견준다

- `pr-type-check.yml` 에 job `graphql-schema-check` 를 더한다. `changes` job 의 결정 스크립트(`scripts/ci/pr_source_changes.py`)가 `schema.graphql` 이 바뀌었는지 답한다. native stack 은 다른 job 처럼 맨 위에서 한 번 돈다.
- 이 job 은 PR 마다 도는 검사를 하나 늘린다. 헌법 `build_and_ci` 는 운영자의 명시 요청이 있을 때만 늘리라고 적는다. 2026-12-21 에 운영자가 요청했다. 이 사실을 헌법의 그 문단에 적는다.
- **필수 검사가 아니다.** masc 는 옛 필드를 지운다. 그래서 깨는 변경은 막을 이유가 아니라 확인할 근거다. job 은 「최근 사용량으로 보아 이 변경이 어느 operation 과 어느 클라이언트를 깨는가」를 로그에 남긴다.
- **누가 읽나.** 그 PR 의 독립 리뷰어가 읽고 판정에 적는다. 의도한 hard cut 이면 Hive 화면에서 그 검사를 승인한다. 승인이 같은 PR 의 다음 검사로 이어지려면 CLI 에 `--contextId` 가 있어야 한다(Hive CLI 문서, 2026-12-21 원문). `--github` 를 쓰면 생략해도 된다. 2층 job 은 `--contextId pr-<PR 번호>` 를 준다.
- **기준.** 비교 대상은 지금 도는 서버가 올린 스키마다. 병합됐지만 아직 깔리지 않은 다른 PR 의 변경은 이 PR 의 결과에 섞여 나온다. 리뷰어는 그 부분을 이 PR 의 것으로 읽지 않는다.
- **사용량의 한계.** 깨는 변경 판정은 target 의 조건부 깨는 변경 설정을 따른다(0단계에서 정한다). 사용량을 볼 target 은 운영 target 이고, 기간은 보관 기간(Hobby 7일, Pro 90일) 안이다.
  - 3층이 들어간 뒤 보관 기간이 지나기 전에는 창이 다 차지 않는다.
  - 사용량이 없는 필드는 그 창에서 아무도 안 읽은 것으로 판정된다. 서버가 버리거나 잃은 사용량(§3.4)은 이 판정에 빠진다.
  - job 은 GitHub runner 에서 돌아 운영 서버에 닿지 못한다. 그래서 job 은 Hive 가 아는 것(검사 결과와 그 기간)만 적는다.
  - 리뷰어는 Dashboard 의 Hive 상태에서 모으기 시작 시각, 보낸 수, 「버퍼 참」·「Hive 거절」·「결과 모름」 수, 마지막 성공, 아직 Hive 에 없는 가장 오래된 기록의 시각, 멈춘 까닭을 읽어 그 PR 의 판정에 함께 적는다.
  - 그 시각 뒤 기록은 아직 Hive 에 없을 수 있다. 시작 시각 앞, 곧 재시작 전에 잃은 양은 알 수 없다. 판정에 둘 다 적는다.
- **fork PR.** 검사 토큰을 읽지 못한다. job 조건(PR 의 head 저장소가 이 저장소인가)이 거짓이라 job 결과가 `skipped` 로 보인다.

### 3.4 3층: 서버가 사용량을 보낸다

**세는 것.**

- 셈: `handle_query_http` 가 응답 본문을 정한 요청. 응답 캐시에서 답한 요청, 변수 강제에 실패한 요청(`ok = false`), HEAD 요청이 다 든다.
- 빼는 것: 파싱이나 문서 검증에서 거절한 요청. 문서가 스키마와 맞지 않아 좌표를 셀 수 없다.

**한 operation 의 기록.** 참조 구현(`@graphql-hive/core` 0.24.0)과 같은 값을 만든다.

| Hive 필드 | 값 |
|---|---|
| `operation` | 정규화한 문서 |
| `operationName` | 요청의 operation 이름, 없으면 문서의 이름 |
| `fields` | 이 operation 이 닿은 스키마 좌표 |
| `operationMapKey` | 정규화한 문서, operation 이름, 정렬한 좌표를 줄바꿈으로 이어 SHA-1 한 16진수다(`Graphql_hive_usage_report`). 참조 구현은 문서 AST 의 JSON 을 SHA-1 하고, 기본값(`processVariables` 꺼짐)에서는 변수를 넣지 않는다(`esm/client/usage.js:95`, `:407-408`, `esm/client/utils.js:68-69`). 그래서 참조 구현이 보내는 `!` 좌표는 그 문서의 첫 요청에서 온다. masc 는 아래 캐시 키대로 변수 집합마다 다시 센다. 한 문서가 맵 항목을 여럿 가질 수 있어서, 키를 항목 내용에서 만든다. 보고 안에서 operation 은 이 키로 맵 항목을 가리킨다 |
| `timestamp` | 응답 본문을 정한 시각(밀리초) |
| `execution.duration` | 파싱부터 응답 본문을 정할 때까지(나노초) |
| `execution.ok`, `errorsTotal` | 응답 `errors` 가 없는지, 그 개수. Hive 는 `errorsTotal` 을 65535 까지 받아서, 넘으면 65535 로 보낸다 |
| `metadata.client` | 헤더 `x-graphql-client-name` 또는 `graphql-client-name`, 버전도 같은 꼴. 이름과 버전이 다 있을 때만 넣는다(참조 구현 `usage.js:437-445`, Hive JSON Schema 가 둘 다 요구). 둘 중 하나라도 `usage_client_max_bytes` 보다 길거나, UTF-8 이 아니거나, 제어 문자(0x00~0x1F, 0x7F)가 있으면 둘 다 넣지 않는다. 헤더는 요청마다 오는 남의 글이라서, 버퍼에 붙잡히는 크기를 운영자 값으로 묶는다 |
| `persistedDocumentHash` | 4층 뒤. 요청의 document id(§3.5 의 `masc-dashboard~<묶음 해시>~<문서 해시>`) |

`handle_query_http` 는 지금 헤더와 document id 를 모른다. 라우트가 그 둘을 인자로 넘긴다.

**좌표.** `lib/graphql_hive_usage/` 의 `Graphql_hive_coordinates.collect` 가 센다. 서버에 기대지 않는 라이브러리다. 스키마는 `Graphql_schema_meta.coordinate_schema` 로 한 번 받는다. 참조 구현의 규칙은 다음과 같다.

- 필드는 `Parent.field` 다. 출력 타입이 enum 이면 그 enum 의 값이 모두 든다.
- 인자는 `Parent.field.arg` 다. null 이 아닌 값이 왔으면 `Parent.field.arg!` 가 하나 더 든다.
- input object 의 필드, literal 로 쓴 enum 값이 든다. 변수로 받은 입력 타입은 타입 전체가 든다.
- 입력 자리에 쓴 `null` 도 그 타입 전체를 넣는다. 변수의 기본값은 문서에 쓴 값처럼 센다.
- directive 인자는 들지 않는다.
- 문서의 정의를 다 센다. 실행할 operation 만 세지 않는다.

`!` 는 변수 값에 달렸다. 그래서 캐시 키는 문서, operation 이름, null 이 아닌 값을 받은 변수 이름의 집합이다. 같은 키를 다시 받으면 맵을 한 번 찾는다. 캐시는 문서 검증 캐시와 같은 상한을 둔다(개수 128, 문서 32,768바이트, `graphql_api.ml:71-72`). 상한을 넘는 문서는 캐시하지 않고 매번 센다.

**정규화.** 정수·실수 literal 은 `0`, 문자열은 `""` 로 숨긴다. alias 를 지운다. 인자·선택·정의·변수 정의를 정렬한다. directive 는 fragment spread·inline fragment·fragment 정의에서만 정렬한다. 필드와 operation 의 directive 는 순서를 둔다. literal 은 사용자 글일 수 있다(`wikiSearch(query: "…")`). 변수 값은 보내지 않는다. 출력은 `Graphql_hive_normalize.document` 가 graphql-js `print` 뒤 `stripIgnoredCharacters` 와 같은 글로 쓴다.

**참조 구현과 대조한다.** 좌표와 정규화는 손으로 옮긴 규칙이라 틀리기 쉽다.

- 시험 입력은 Dashboard 의 Relay 문서 149개와 일부러 만든 문서 27개다. 일부러 만든 문서에는 fragment, union·interface 위의 inline fragment, alias, 변수, input object, enum, 리스트, `node(id:)` 가 든다.
- 변수가 있는 문서는 변수 값과 짝으로 둔다. 같은 문서를 null 값, null 이 아닌 값, 값 없음으로 각각 넣어 `!` 좌표를 시험한다.
- 고정한 `@graphql-hive/core` 판(0.24.0, graphql 16.15.0)으로 이 입력의 좌표 집합과 정규화한 문서를 만들어 fixture 로 둔다. fixture 는 그때의 스키마를 introspection 으로 같이 담는다. 그래서 `schema.graphql` 이나 Relay 문서가 바뀌어도 시험은 그대로다.
- OCaml 시험은 둘이 같은지 본다(`test/test_graphql_hive_usage.ml`). 기대값을 다시 만드는 스크립트는 `scripts/graphql-hive-usage-reference/` 에 둔다. 시험은 Node 를 부르지 않는다.

**모으기와 보내기.** 사용량은 제품 상태가 아니라 읽기의 관측이고, 2층 판정의 참고 신호다. 그래서 메모리에만 모은다. 디스크에 쌓지 않고, 관측 때문에 GraphQL 응답을 기다리게 하지 않는다.

- 전달 실패는 기록을 소비하지 않는다(헌법 `failure_keeps_evidence`). 실패한 묶음은 버퍼에 남는다.
- Hive 가 200 으로 받지 않은 기록을 버리는 경우는 둘뿐이다. 메모리 상한에 닿았을 때(헌법 `budget_gate` 가 금지에서 뺀 자원 경계)와 프로세스가 끝날 때다.
- 프로세스가 죽으면 버퍼에 있던 기록과 수를 잃는다.

세부 규칙:

- **켜기.** `target` 과 3층 키 여섯이 다 있고 맞으며, `hive_usage` 기록이 있을 때만 모은다. 없으면 버퍼를 만들지 않는다.
- **설정.** `usage_url`, `usage_interval_seconds`, `usage_buffer_records`, `usage_buffer_bytes`, `usage_client_max_bytes`, `usage_timeout_seconds` 다(§3.1 의 규칙). 버퍼는 기록 수와 글 바이트 둘 다로 묶는다. 파싱한 문서는 글의 여러 배를 차지하므로 버퍼에 넣지 않는다. 정리한 기록은 좌표가 붙어 원문보다 크므로 제 크기로 다시 센다. 맵 항목은 같은 모양의 기록이 나눠 갖지만 기록마다 세므로, 센 값은 실제보다 클 수 있고 작지는 않다. 그래서 요청 본문 한도(`[transport] max_body_bytes`)에 닿는 문서가 이어 와도 버퍼가 드는 글은 바이트 상한을 넘지 않는다. 넘치면 가장 오래된 기록부터 버리고 「버퍼 참」에 센다. 버퍼 크기는 운영자가 정한다. 첫 값은 어림이고, 3b 가 잰 하루 operation 수로 다시 정한다.
- **모으기.** 응답을 정한 뒤 요청이 이미 가진 것(문서 글, operation 이름, 값이 있는 변수 이름, 클라이언트 이름과 버전, 시각, 걸린 시간, 오류 수)만 버퍼에 넣는다. 글을 다시 파싱해 좌표를 세고 정규화하고 키를 만드는 일은 보내기 fiber 가 주기마다 한다. 그래서 응답은 사용량 계산을 기다리지 않는다. 문서 글은 다음 주기까지 버퍼에 남는다. 버퍼가 차면 가장 오래된 기록을 버리고 「버퍼 참」 수에 센다. 오래된 기록부터 버려서, 보내기가 오래 멈춰도 다시 보낼 때는 최근 기록이 남아 있다. Hive 는 `timestamp` 가 요금제의 보존 기간 안이어야 받는다(문서에 기간은 없다). 오래 멈춘 뒤 보낸 기록은 200 의 `rejected` 로 셀 수 있고, 따로 장치를 두지 않는다.
- **보내기.** 보내기 fiber 가 주기마다 버퍼에서 오래된 기록부터 꺼내 묶음을 만들고, 그 묶음을 들고 보낸다. 묶음은 Hive 의 한도(15 MB)보다 작게 자른다.
  - 200 이면 그 묶음을 버린다. 본문은 `{ id, operations: { accepted, rejected } }` 다(Hive usage 문서, 2026-12-21). 닫힌 record 로 읽어 `accepted` 는 보낸 수에, `rejected` 는 「Hive 거절」 수에 세고 계속 보낸다. 문서는 거절 까닭을 적지 않는다.
    - 본문이 이 꼴이 아니거나 `accepted + rejected` 가 묶음의 기록 수와 다르면 묶음은 버리되(Hive 는 받았다) 그 기록 수를 「결과 모름」에 센다. 응답은 「마지막 실패」에 두고 「마지막 성공」은 바꾸지 않는다. 그리고 멈춘다.
    - 이 멈춤은 재시작해야만 풀린다. 비밀값을 바꿔도 본문 꼴은 그대로라서다. 고칠 곳은 코드다.
  - 네트워크 오류, timeout, 5xx 는 묶음을 버퍼 앞에 되돌리고 다음 주기에 다시 보낸다. 되돌리다 넘치면 가장 오래된 기록부터 버리고 「버퍼 참」 수에 센다. timeout 뒤 다시 보내면 같은 기록이 Hive 에 두 번 갈 수 있다.
  - 429 는 월 한도를 넘었다는 뜻이다. 묶음을 되돌리고 다음 주기까지 보내지 않는다. 문서는 기다릴 때를 알려 주는 칸을 적지 않는다(2026-12-21).
  - 보내기는 묶음을 15 MB 보다 작게 잘라서 413 에 기대지 않는다. 문서는 한도를 넘은 요청의 응답 코드를 적지 않는다(`the-guild.dev/graphql/hive/docs/api-reference/usage-reports`, 2026-12-21). 그래도 413 이 오면 묶음을 반으로 나눠 앞쪽부터 보낸다. 한쪽이 실패하거나 멈추면 아직 안 보낸 반쪽도 순서대로 버퍼 앞에 되돌린다.
  - 401·403·404·400, 기록 하나만 남은 413, 그리고 위에 없는 응답은 멈춘다. 문서의 응답 표에는 200·400·401·429·500 만 있다. 403·404 는 표에 없는 응답이다. 묶음을 되돌리고, 응답을 상태에 둔다. 응답 글로 원인을 가르지 않는다(헌법 `string_matching`).
    - 주기마다 `hive_usage` 기록의 snapshot 을 보고, 바뀌었으면 다시 보낸다. target 을 고치면 재시작한다. 1Password 출처는 §3.2 처럼 재시작해야 다시 읽는다.
    - 문서의 401 은 `X-Usage-API-Version` 이 틀렸다는 뜻이다. 문서는 토큰 오류의 응답 코드를 적지 않는다. 서버는 상태 코드로만 멈추고, 까닭은 상태의 응답으로 사람이 본다.
    - 멈춘 동안 버퍼가 차면 위처럼 센다.
    - 묶음 내용이 원인이면 고칠 곳은 코드다. 상태에 남은 응답이 그 근거가 된다.
- **정상 종료.** 종료 2단계(정리)에서 다른 정리와 나란히 보내기 fiber 가 마지막으로 한 번 보낸다. 보내던 묶음이 있으면 그 답을 먼저 받는다. 멈춘 상태나 429 기다림이면 보내지 않는다. 종료는 이 답을 `[shutdown] cleanup_timeout_sec` 까지만 기다린다. 답이 다른 정리보다 늦으면 그만큼, 많아야 이 시간까지 종료가 늦어진다. 연결 풀은 누가 먼저 쓰든 서버 switch 에 속하고 그 switch 와 함께 끝난다. 그래서 switch 가 취소된 뒤에는 보낼 수 없다. 그때 답을 못 받은 묶음은 버퍼에 되돌린다. fiber 는 어떻게 끝나든 못 보낸 기록 수를 로그 한 줄로 남긴다. 그 줄에 마지막으로 정해진 전송 상태도 적는다. 마지막 전송이 답을 받기 전에 끊기면 그 전의 상태가 남는다. 마지막 전송 뒤에 온 요청의 기록도 이 수에 든다.
- **상태.** Dashboard 의 GraphQL 로 읽는다. 모으기 시작 시각, 보낸 수, 「버퍼 참」 수, 「Hive 거절」 수, 「결과 모름」 수, 아직 Hive 에 없는 가장 오래된 기록의 시각(보내는 중인 묶음 포함, 없으면 「없음」), 마지막 성공, 마지막 실패와 그 응답, 멈춘 까닭이다. 수는 재시작하면 0 부터 센다. 시작 시각을 같이 보여서, 리뷰어가 그 앞은 모른다는 것을 안다.
  - 1c 의 `Query.graphqlHiveStatus` 에 `usage` union 을 더한다. 권한 칸도 1c 와 같다. 꺼짐(`GraphqlHiveUsageOff`: 설정 `SETTINGS`, 엔진 준비 전 `NOT_STARTED`), 시작 때 `hive_usage` 기록을 못 읽음(`GraphqlHiveUsageTokenUnread`, 까닭 글), 모으는 중(`GraphqlHiveUsageRunning`), 보내기 fiber 가 예외로 끝남(`GraphqlHiveUsageEnded`, 시각과 예외 글) 넷이다. 끝나면 요청은 더 모으지 않고, 재시작해야 다시 보낸다. 두 층의 fiber 는 같은 도우미 안에서 돌아서, 예외로 끝나면 상태가 마지막 모드에 머물지 않고 끝남으로 바뀐다. 서버 종료의 취소는 끝남으로 바꾸지 않는다.
  - 모으는 중에는 위 값과 지금 들고 있는 기록 수, 보내기 상태(닫힌 enum `GraphqlHiveUsageMode`)가 보인다. 토큰 기다림이면 그 까닭도 보인다.
  - 기록의 시각은 버퍼에 들어온 때다. 버퍼는 들어온 차례로 내보낸다. 그래서 보내는 중인 묶음, 되돌린 기록, 만든 기록, 만드는 중인 항목, 새 항목 순으로 처음 있는 것이 가장 오래됐다.
  - 마지막 실패는 시각, 닫힌 enum 까닭, HTTP 상태, 서버가 자른 응답 글이다. 다시 보내기·429·멈춤 상태에서는 그 상태를 만든 응답이다. 멈춘 동안에는 보내지 않아서다. 그래서 멈춘 까닭은 마지막 실패로 읽는다.
- 주소는 `https://app.graphql-hive.com/usage/<target UUID>`, 헤더는 `X-Usage-API-Version: 2` 와 `X-Request-Id` 다. 2026-12-21 에 Hive usage 문서(Usage Report JSON Schema / Specification)에서 읽었다. 3b 가 2026-12-22 에 다시 읽었다(`the-guild.dev/graphql/hive/docs/api-reference/usage-reports`). 맵 항목의 `fields` 는 하나 이상이어야 하고, `metadata.client` 는 `name` 과 `version` 이 둘 다 있어야 한다. 좌표가 없는 기록은 만들지 않는다. 문서 검증을 지난 operation 은 필드를 하나 이상 고른다.

**Dashboard 와 TUI.** 요청 헤더 `x-graphql-client-name` 과 `x-graphql-client-version` 으로 이름과 버전을 보낸다. 이름은 Dashboard 가 `masc-dashboard`, TUI 가 `masc-tui` 다. 버전은 source identity 다. Dashboard 의 JS 코드는 스스로 identity 를 알 수 없어서, 3b 가 빌드를 시작할 때 읽은 identity 를 넣는다. `vite build` 가 설정을 읽을 때 identity 를 한 번 읽어 상수 `__MASC_SOURCE_IDENTITY__` 로 정의하고, 같은 값을 빌드 표시 파일과 비교한다. `vite serve` 와 시험에서는 상수가 `null` 이다. 빌드 중에 source 가 바뀌면 빌드 표시 파일은 `null` 을 적지만 JS 값은 그대로 남는다(`dashboard/vite.config.ts:163-176`). 그래서 이 값은 헤더에만 쓴다. 문서 id 의 버전 칸과 묶음 안 문서 찾기에는 쓰지 않는다(§3.5). 값이 없으면 버전 헤더를 보내지 않고, 서버는 그 요청의 기록에 client 를 넣지 않는다. TUI 는 바이너리에 박힌 source identity(`Source_identity.current`)를 쓴다.

### 3.5 4층: Dashboard 는 문서 대신 id 를 보낸다

**왜.** 2층이 「깨는 변경」을 판정할 때, 활성 app deployment 의 문서도 비교 대상이다. Dashboard 문서를 올려 두면 2층이 운영 Dashboard 가 실제로 보낼 문서와 견준다. 사용량도 문서와 그 문서를 보낸 묶음에 이어진다. GET 주소 길이는 지금 문제가 아니다(§1). 가장 긴 query 가 한도의 83% 다.

**만들기.**

- Relay compiler 의 `persistConfig`(로컬 파일 방식)로 문서마다 해시와 문서를 짝지은 파일을 만든다. 알고리즘은 SHA-256 이다. 생성물에는 해시와 전문이 함께 든다. 설정은 `persistConfig: { file, algorithm: "SHA256", include_query_text: true }` 이다. 생성물의 id 는 전문 UTF-8 바이트의 SHA-256 hex 다.
- 해시 파일은 `dashboard/src/__generated__/persisted-documents.json` 이다. 다른 생성물(지금 193개)처럼 커밋한다. 빌드가 이 파일을 묶음(dist)에 넣고, 릴리스 묶음도 이 파일을 싣는다.
- relay-compiler 는 바뀐 생성물의 문서만 파일에 더하고, 낡은 항목은 지우지 않는다. relay-compiler 의 `--validate` 는 이 파일을 읽지 않는다. 그래서 `pnpm relay` 는 컴파일 뒤 이 파일을 생성물로 새로 쓴다. `relay:check` 는 커밋된 파일이 그 결과와 같은지 본다. 둘 다 `dashboard/scripts/persisted-documents.mjs` 가 하고, 생성물의 id 가 전문의 SHA-256 인지도 확인한다.
- Dashboard 시험(vitest)은 `vitest.config.ts` 의 define 으로 묶음 해시가 `null` 이라 전문 길을 탄다(3b 의 `__MASC_SOURCE_IDENTITY__` 와 같다). id 길은 `graphql-document.test.ts` 와 `relay-document-id.test.ts` 가 시험한다.

**보내기.** Dashboard network 가 `documentId` 를 보낸다. 값은 `masc-dashboard~<묶음 해시>~<해시>` 다.

- **묶음 해시.** 묶음에 실린 해시 파일 바이트의 SHA-256 을 소문자 hex 64자로 적은 값이다. 빌드가 해시 파일을 묶음에 넣을 때 계산해 JS 에 넣는다. 서버는 옆에 깔린 같은 파일에서 같은 규칙으로 계산한다. 같은 문서 묶음이면 같은 값이라서, 같은 버전에 다른 문서가 오르는 일이 없다.
- **Hive 꼴.** Hive usage 보고의 `persistedDocumentHash` 는 `^[a-zA-Z0-9_-]{1,64}~[a-zA-Z0-9._-]{1,64}~([A-Za-z]|[0-9]|_){1,128}$` 다(usage-reports 문서의 JSON schema, 2026-12-21 원문). 앱 이름, 묶음 해시(hex 64자), 문서 해시(SHA-256 hex 64자)가 모두 들어간다. app deployment 의 버전도 이 값이라서, 올리기·CDN 주소·usage 가 한 값을 쓴다. Hive 의 persisted document 읽기도 id 를 `~` 로 세 칸에 나누고(`@graphql-hive/core` 0.24.0 `cjs/client/persisted-documents.js:13-49`), CDN 주소는 `~` 를 `/` 로 바꾼 `apps/<앱 이름>/<버전>/<해시>` 다(같은 파일 :146). Hive CLI 의 `app:create` 는 앱 이름과 버전을 `--name`, `--version` 으로 받는다(`@graphql-hive/cli` 0.70.2).
- **source identity 를 쓰지 않는 까닭.** `<commit>/clean`·`<commit>/modified:<digest>` 는 `/` 와 `:` 가 들고, modified 꼴은 64자를 넘는다. 그래서 가운데 칸에 들어가지 않는다. query 는 GET, mutation 은 POST 다.

- `pnpm dev` 의 network 는 id 대신 전문을 보낸다. dev 는 이 장비의 운영 서버로 요청을 보내는데, 운영 서버는 dev 의 새 문서를 모르기 때문이다.

**받기.** 라우트가 문서를 찾은 뒤 지금처럼 검증·실행한다.

- GET 은 `documentId` 가 있으면 Playground 로 가지 않는다. POST 는 `query` 대신 `documentId` 를 받는다. 둘 다 있으면 400 이다.
- 찾은 문서도 전문 query 와 같은 검증·권한·실행을 지난다. id 는 문서를 찾는 열쇠일 뿐 권한이 아니다.

**찾기.** 세 단계다.

1. 앱 이름이 `masc-dashboard` 가 아니면 「모르는 문서」 오류다.
2. 버전과 상관없이, 서버 옆에 깔린 묶음의 해시 파일에서 해시로 찾는다. 해시는 문서의 SHA-256 이라서, 찾으면 그 문서가 맞다. 묶음을 디스크에서 읽는 실행(unbound)은 해시 파일도 자산과 같은 때에 다시 읽는다.
   - 서버는 묶음마다 해시 파일을 한 번 읽고 항목마다 SHA-256 을 확인한다. 하나라도 틀리면 파일 전체를 거절한다. 시작 로그 한 줄이 남고, id 요청은 `DOCUMENTS_UNAVAILABLE` 오류(400)를 받는다. 없는 id 는 `UNKNOWN_DOCUMENT` 오류(400)다. 둘 다 실행하지 않는다.
3. 없으면 Hive CDN 에서 그 버전의 문서를 받는다. 설치 전에 열어 둔 탭이 보낸 것이다. `target` 과 CDN 찾기 키 셋이 다 있고 맞으며, `hive_cdn` 기록이 있을 때만 이 길을 쓴다. 버전 칸이 소문자 hex 64자가 아닌 id 는 이 길을 쓰지 않는다.
   - 버전은 CDN 주소의 한 칸이 된다. hex 라서 그대로 넣는다.
   - 받은 문서의 SHA-256 이 id 의 해시와 같을 때만 쓴다.
   - 404 는 「없음」이다. 다른 실패(네트워크, timeout, 401, 403, 5xx)는 「잠시 찾지 못함」 오류(400)로 답하고 기억하지 않는다. 실행하지 않았고, 탭은 400 뒤에만 전문을 보내기 때문이다. 마지막 CDN 실패와 그 응답은 Hive 상태에 보인다. `hive_cdn` 은 서버 시작 때 읽어서, 키를 바꾸면 재시작한다.
   - 찾은 문서와 「없음」을 메모리에 두되, 둘 다 개수 상한이 있다. 「없음」을 기억해서, 같은 id 로는 CDN 을 다시 부르지 않는다.
   - 같은 id 를 동시에 여럿 받으면 CDN 은 한 번만 부르고, 나머지는 그 결과를 기다린다.
   - timeout 과 두 상한은 `cdn_timeout_seconds`, `cdn_found_entries`, `cdn_missing_entries` 다(§3.1).

**서버가 id 를 모를 때.** 탭과 서버가 서로 다른 묶음일 수 있다. 설치 전에 열어 둔 탭이 그렇다. 주소에 경로가 붙은 작업 공간(`/ws/alpha`)은 아예 다른 서버다. Dashboard 는 400 을 받으면 같은 요청을 전문으로 한 번 더 보낸다(`dashboard/src/core/graphql-document.ts`). 그래서 그런 탭도 4a 전처럼 돈다.

- 두 번 보내도 mutation 은 한 번만 실행된다. Dashboard 는 답을 `application/json` 으로 받는다. 이때 서버는 실행하지 않은 요청에만 400 으로 답한다(`server_routes_http_pages.mli` 의 `handle_graphql`). 다른 실패 뒤에는 다시 보내지 않는다.
- 두 번 가는 요청은 적다. 「찾기」 2 는 버전을 보지 않아서, 내용이 그대로인 문서는 옛 탭의 id 로도 찾는다. 문서 약 150개 가운데 v0.86.0·v0.87.0·v0.88.0 에서 바뀌거나 없어진 문서는 6·5·11개다.
- 해시 파일이 없는 서버에는 모든 요청이 두 번 간다. 4a 전 버전으로 도는 작업 공간과, 해시 파일을 거절해 `DOCUMENTS_UNAVAILABLE` 로 답하는 서버가 그렇다. 답은 맞고, 그 서버를 올리거나 다시 설치하면 끝난다. 거절을 탭이 기억하게 하지는 않는다.
- 탭을 저절로 새로 열지 않는다. 쓰던 채팅 초안과 첨부는 탭의 메모리에만 있어서 새로 열면 사라진다(`dashboard/src/workspaces/keepers/keeper-chat-draft.ts`).

**올리기.** 1층이 이 서버의 SDL 을 올렸거나 이미 올린 것을 확인한 뒤(§3.2 의 「같으면 건너뛴다」), 1층의 fiber 가 옆에 깔린 묶음의 해시 파일을 app deployment 로 만들고 활성으로 올린다. 올리기는 1층 fiber 안이라 `Graphql_hive_fiber.run` 을 함께 쓴다. 올리기가 예외로 끝나면 1층 상태가 `Ended` 가 되고 SDL 올리기도 멈춘다(§3.2). 실패하면 1층과 같은 응답 규칙과 `publish_retry_seconds` 주기로 다시 한다. 앱 이름은 `masc-dashboard`, 버전은 그 해시 파일의 묶음 해시(§3.5 「보내기」)다. 활성까지 성공한 target 과 버전의 짝은 기록에 남기고, 짝이 기록에 있으면 건너뛴다. target 을 바꾸면 짝이 달라서 새 target 에 다시 올린다. 만들었지만 활성이 실패한 버전은 기록에 없어서 다음 주기에 다시 한다. 이미 만든 deployment 를 다시 만들 때 Hive 가 무엇을 답하는지는 4b 가 확인하고, 그 답도 닫힌 variant 로 읽는다. 해시 파일이 없는 묶음은 올리지 않는다.

**전문 query.** TUI, Playground, curl, `pnpm dev`, 서버가 id 를 모르는 탭은 전문을 보낸다. id 만 받도록 닫을지는 6장 3번이다.

## 4. 대안

- **Hive Gateway 를 masc 앞에 둔다(proxy 모드).** 사용량 보고와 persisted document 를 공식 코드로 얻는다. OCaml 코드가 거의 없다. 대신 운영자가 Node 프로세스 하나를 더 깔고 살려 둬야 한다. 릴리스 설치에는 Node 가 없다. Dashboard 요청마다 한 단계를 더 지난다. 로그인 쿠키, 응답 캐시, ETag, 압축을 gateway 가 그대로 넘기는지 따로 확인해야 한다.
- **설치 스크립트나 CLI 가 publish 한다.** 공식 CLI 를 쓰고 서버에 레지스트리 토큰이 없다. 대신 체크아웃 설치만 할 수 있고, 재시작 전까지 레지스트리가 운영보다 앞선다(§3.2).
- **사용량을 디스크에 쌓아 잃지 않는다.** 재시작과 긴 Hive 장애를 넘어 기록이 남는다. 대신 쓰기 실패, 크기 상한, 비정상 종료 감지, 보낸 위치(커서), 보관 기간이 지난 기록을 모두 다뤄야 하고, 그 순서가 크래시마다 맞아야 한다. 그 파일은 Keeper 상태와 같은 디스크를 쓴다. 2층 판정은 참고 신호라서 그만한 값이 없다.
- **스키마만 올리고 사용량은 보내지 않는다.** 서버 코드가 적다. 대신 2층의 판정이 「깨는 변경이 있다」에서 멈춘다. masc 는 hard cut 이 잦아서, 사용량 없는 판정은 매번 깨는 변경이라고만 말한다.
- **브라우저가 사용량을 보낸다.** 서버 코드가 적다. 대신 TUI 가 빠지고, 사용량 토큰이 브라우저에 실린다.
- **Hive 를 이 장비에 띄운다(self-host).** 사용량이 밖으로 나가지 않는다. 대신 Postgres, ClickHouse, Redis, Redpanda, MinIO 와 Hive 서비스 일곱을 늘 띄워야 한다. 운영자가 2026-12-21 에 Cloud 를 골랐다.
- **Apollo GraphOS.** 같은 일을 한다. Hive 는 MIT 라이선스라서 나중에 self-host 로 옮길 수 있다.

## 5. 단계와 확인

| 단계 | 하는 일 | 먼저 | 확인 |
|---|---|---|---|
| 0 | 운영자가 Hive Cloud 에 조직·프로젝트(Single)·target 을 만들고 target UUID 를 적어 두고 비밀값 넷을 만든다. target 의 조건부 깨는 변경을 정한다(운영 target 의 사용량, 보관 기간 안의 날 수). 저장소 secret `HIVE_CHECK_TOKEN`·`HIVE_CHECK_TARGET` 을 넣는다 | | 값마다 권한과 target 범위를 Hive 화면에서 확인한다 |
| 1a | 설치 저장소 기록(비밀값 RFC 층 3 의 첫 종류)과 `[graphql_hive]` 읽기 | 0 | 기록이 비면 「Hive 설정 안 됨」과 기록 이름이 나온다. `target` 이 없거나 UUID 꼴이 아니면 전부, 기능 키가 없거나 0·음수·문자열이면 그 기능만 꺼지고 키 이름이 나온다. 자리가 Docker·microVM `-v` 원본 밖이다. 가리기 출처에 서버가 읽는 Hive 값 셋이 든다 |
| 1b | 공개 API 확인, 서버의 publish 와 다시 올리기. 상태는 로그로만 | 1a | 운영 재시작 뒤 Hive 최신 버전의 SDL 이 그 서버의 `Graphql_api.sdl ()` 과 같다. 401 뒤 기록을 바꾸면 다시 올린다. 200 안의 오류 결과에서 멈추고 짝 기록을 쓰지 않는 시험. 5xx 를 다시 올리고, 목록 밖 응답에서 멈추는 시험 |
| 1c | Hive 상태 읽기: 운영자용 GraphQL 읽기와 Dashboard 표시 | 1b | 운영자만 읽는다. 설정 오류와 키 이름, 1층의 멈춘 까닭·다시 올리기·토큰 기다림·「Hive 가 유효하지 않다고 봤다」·찍힌 커밋 없음이 보인다. 운영자가 아닌 호출은 거절된다 |
| 2 | `graphql-schema-check` job 과 헌법 문단 | 0, 1b | 필드 하나를 지운 시험 가지에서 job 이 돌고, Hive 가 그 삭제를 변경 목록에 적는다. 사용량으로 깨는 변경을 판정하는지는 3b 뒤에 Dashboard 가 읽는 필드로 다시 확인한다 |
| 3a | `Graphql_hive_coordinates.collect`, `Graphql_hive_normalize.document`, 참조 구현 대조 시험 | | 대조 fixture 전부에서 좌표 집합과 정규화한 문서가 같다 |
| 3b | 켜기 조건과 설정 읽기, 메모리 버퍼와 보내기, 상태 읽기, 라우트의 헤더 넘기기, Dashboard JS 에 source identity 넣기, Dashboard·TUI 헤더 | 1a, 3a | 운영 Hive 화면에 operation 이 클라이언트별로 보인다. 버퍼가 차면 가장 오래된 기록을 버리고 세며 응답이 기다리지 않는 시험. 보내는 중인 묶음이 버퍼 참으로 두 번 세이지 않는 시험. 5xx·429 뒤 같은 기록을 다시 보내는 시험. 400·401 에서 멈추고 기록을 바꾸면 다시 보내는 시험. 413 나누기와 기록 하나 413·목록 밖 응답의 멈춤 시험. 413 반쪽 하나가 실패하면 남은 반쪽까지 순서대로 되돌리는 시험. 멈춤·429 기다림이 아니면 정상 종료 때 한 번 보내는 시험. 실제 연결 풀로, 서버 switch 가 끝나기 전에 마지막 묶음이 나가고 남은 수가 전해지는 시험. 답이 없는 Hive 가 종료를 붙잡지 않는 시험. 3층 키 하나가 없거나 0 이면 3층만 꺼지는 시험. Hive 설정이 없는 설치에 버퍼가 없는 시험. 일주일 동안 하루 operation 수와 「버퍼 참」 수를 적는다. 200 본문의 `rejected` 를 「Hive 거절」에 세고 계속 보내는 시험. 꼴이 다르거나 합이 맞지 않는 200 본문을 「결과 모름」에 세고 멈추며, 그 묶음을 다시 보내지 않고, `hive_usage` 기록을 바꿔도 멈춤이 풀리지 않는 시험 |
| 4a | `persistConfig`, 해시 파일을 묶음에 싣기, 묶음 해시를 JS 에 넣기, Dashboard `documentId`, dev 전문 길, 라우트의 id 받기, 묶음 해시 파일 찾기, 서버가 id 를 모르면 전문으로 한 번 더 보내기 | 3a, 3b | `relay:check` 가 커밋된 해시 파일이 생성물과 같은지 본다. 빌드가 JS 에 넣은 묶음 해시와 서버가 해시 파일에서 계산한 값이 같은 시험. Dashboard 가 보내는 id 가 Hive 의 `persistedDocumentHash` 꼴에 맞는 시험. 아는 id 실행 시험, 모르는 id 오류 시험, `query` 와 `documentId` 를 함께 보내면 400. 400 뒤에는 전문을 보내고 다른 실패 뒤에는 보내지 않는 시험, 실행되고 실패한 mutation 이 200 으로 답하는 시험. `pnpm dev` 로 새 문서를 실행한다. Hive 설정이 없어도 묶음 안 문서 찾기가 도는 시험 |
| 4b | 서버의 app deployment 올리기, CDN 찾기(해시 대조·상한·「없음」 캐시·동시 요청 한 번), 사용량의 `persistedDocumentHash` | 1b, 3b, 4a | Hive 화면에 app deployment 와 그 문서의 사용량이 보인다. 해시가 다른 CDN 문서를 거절하는 시험. CDN 실패를 「없음」으로 기억하지 않는 시험. CDN 찾기 키가 없으면 CDN 찾기만 꺼지고 묶음 안 문서 찾기는 도는 시험. 1층이 꺼지거나 멈추면 올리기가 그 까닭으로 기다리는 시험. 올리기의 5xx 재시도와 401 멈춤 시험. 활성이 5xx 로 실패한 버전을 다음 주기에 다시 올리고, 401 이나 모르는 결과면 §3.2 처럼 멈추고, target 을 바꾸면 같은 버전도 새 target 에 올리는 시험 |

1a 와 3a 는 서로 기다리지 않는다. 4a 는 3a 와 3b 뒤다. 4a 는 3b 가 라우트에서 넘기기 시작한 인자에 document id 를 더한다. 4a 의 `documentId` 버전 칸은 4a 가 만드는 해시 파일의 묶음 해시다. 3b 가 JS 에 넣는 source identity 는 헤더에만 쓰여서, 4b 가 3b·4a 를 다시 열 일이 없다. 2 는 1b 가 기준 버전을 올린 뒤에 확인할 수 있다.

## 6. 열린 질문

1. **월 100만 operation 을 넘을까.** 재지 않았다. GraphQL 요청 수를 남기는 곳이 없다(§1). 3b 가 첫 주의 수를 Hive 화면에서 잰다. 넘으면 표본 비율을 `[graphql_hive]` 에 더하거나 Pro 로 간다. 표본을 쓰면 「안 읽힌다」의 근거가 더 약해진다.
2. **옛 app deployment 는 언제 은퇴시킬까.** 활성 deployment 가 쌓이면 2층 검사가 점점 많은 문서와 견준다. 지금 묶음과 바로 앞 묶음만 활성으로 두는 안이 있다. 4b 에서 사용량을 보고 정한다.
3. **전문 query 를 계속 받을까.** id 만 받으면, 실행할 수 있는 문서가 서버 옆 묶음의 문서와 이 target 의 app deployment 문서로 좁아진다. 다만 레지스트리 토큰을 가진 쪽은 app deployment 로 아무 문서나 올릴 수 있다. 그래서 토큰이 새면 그 길도 열린다. 닫으면 TUI 도 persisted document 를 만들어야 하고, `pnpm dev` 와 서버가 id 를 모르는 탭의 전문 길(§3.5)도 막힌다. TUI 의 GraphQL 이전(부모 RFC §6 의 6번)과 같이 정한다.
4. **2층을 필수 검사로 할까.** 지금은 아니다(§3.3).
5. **Hive GitHub 앱을 붙일까.** 붙이면 검사 결과가 PR 의 check 로 달린다. 안 붙이면 job 로그로 본다.
6. **CDN 찾기(§3.5 「찾기」 3)를 만들까.** 서버가 id 를 모르면 탭이 전문을 보낸다. 그래서 CDN 찾기가 없어도 옛 탭은 돈다. CDN 찾기가 더하는 것은 옛 탭의 사용량이 옛 app deployment 에 이어지는 것이다. 그 대신 CDN 접근 키와 설정 키, 캐시와 상한, 동시 요청 묶기가 필요하다. 4b 를 시작하기 전에 운영자가 정한다.

## 출처

2026-12-21 확인.

- 이 저장소 `5e43cab0f0c`: `schema.graphql`, `lib/graphql_api.ml`(`handle_query_http`, `handle_request_http`, `schema_meta`, `sdl`, 문서 검증 캐시 상한 71-72), `lib/graphql_schema_meta.mli`, `lib/server/server_routes_http_pages.ml`(`handle_get_graphql`, `handle_post_graphql`, `handle_graphql`), `lib/web_dashboard.ml`, `dashboard/src/core/relay-environment.ts`, `dashboard/package.json`, `dashboard/vite.config.ts`, `scripts/install-local-build.sh`, `scripts/install.sh`, `lib/masc_http_client/masc_http_client.mli`, `lib/keeper/keeper_secret_ref.mli`, `lib/config/env_config_secret_refs.mli`, `.github/workflows/pr-type-check.yml`, `test/test_graphql_api.ml`, `test/test_graphql_query_limits.ml`, `test/observer_notice_computed.ml`, `docs/constitution.xml`(`failure_keeps_evidence`, `budget_gate`, `string_matching`, `strict_parse_no_default`, `build_and_ci`, `env_var_sprawl`, `legacy_residue`)
- `@graphql-hive/core` 0.24.0 의 `client/collect-schema-coordinates.js`, `normalize/operation.js`(`normalizeOperation`, `preprocessOperation`), `client/usage.js`(`createCollector`), `client/utils.js`(클라이언트 헤더)
- graphql-js 16.15.0 의 `print`, `stripIgnoredCharacters`, `TypeInfo`
- `@graphql-hive/cli` 0.70.2 의 `dist/commands/schema/publish.js`(mutation, input, 결과 처리), `dist/gql/graphql.d.ts`(`SchemaPublishInput`, `TargetReferenceInput`), `dist/helpers/graphql-request.js`(헤더, 레지스트리 오류 읽기), `dist/commands/app/*.js`(app deployment mutation)
- Hive 문서: Hive Console GraphQL API(`…/docs/api-reference/graphql-api`), usage reports API(`the-guild.dev/graphql/hive/docs/api-reference/usage-reports`), CLI(`…/docs/api-reference/cli`), app deployments(`…/docs/schema-registry/app-deployments`), self-hosting(`…/docs/self-hosting/get-started`), 가격(`the-guild.dev/graphql/hive/pricing`)
- Hive 콘솔: 조직 Access Token 만들기 화면의 권한 목록, target 설정의 Breaking Changes·Registry Tokens·CDN Tokens 화면
- `graphql_parser` 0.14 의 `graphql_parser.mli`(`pp_document`)
