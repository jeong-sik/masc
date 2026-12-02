---
rfc: "accounts-read-a-running-installation"
title: "계정 서버의 구성원은 돌고 있는 단일 사용자 설치에서 운영자가 고른 공유 기록을 읽는다"
status: Draft
created: 2026-11-30
updated: 2026-12-02
author: claude
related: ["a-person-reads-their-own-and-the-shared"]
---

# 계정 서버의 구성원은 돌고 있는 단일 사용자 설치에서 운영자가 고른 공유 기록을 읽는다

- 이슈: #52989 가운데 읽기
- 사실의 근거: main `e6ebebdbed43` 의 코드. 서버는 띄우지 않았다.

## 읽기 전에 — 말의 뜻

| 말 | 뜻 |
|---|---|
| 원본 | Keeper 를 돌리고 있는 단일 사용자 설치와 그 서버 |
| 계정 서버 | 다계정 boot 가 띄우는 서버. 사람 로그인과 초대가 있다 |
| 구성원 | 계정 서버에 로그인한 사람 |
| 고른 것 | 원본 운영자가 설정에 적은 hearth, wiki 쪽, artifact |
| Reader | 이 RFC 가 더하는 원본의 자격. 어떤 권한도 없고 shared 경로만 부른다 |
| shared 경로 | 원본의 `/api/v1/shared/…`. 항상 고른 것만 준다 |

## 0. 요약

- 지금은 원본의 공유 기록을 밖의 사람에게 보일 길이 없다. 원본을 다계정으로 켜면 Keeper 와 TUI, MCP 가 멈춘다. 계정 서버는 자기 base path 만 읽는다.
- 원본은 그대로 둔다. 기존 경로는 바꾸지 않는다. 원본에 읽기 전용 shared 경로를 새로 둔다.
- shared 경로는 부르는 자격과 상관없이 고른 것만, 정한 칸만 싣는다. `Reader` 자격만 부를 수 있다.
- 계정 서버는 같은 호스트의 shared 경로를 불러 구성원에게 보인다. 누가 부를 수 있는지는 계정 서버가 판정한다.
- 고르기 전에는 아무것도 보이지 않는다. 쓰기는 없다.

```mermaid
flowchart LR
  M[구성원 브라우저] -->|사람 세션| A[계정 서버]
  A -->|loopback · Reader · GET /api/v1/shared| S[원본 서버]
  S -->|고른 것만| D[(원본 base path)]
  K[Keeper · TUI · MCP] --> S
```

## 1. 지금

- 한 boot 는 두 서버 중 하나를 띄운다. 다계정으로 판정한 base path 는 계정 서버만 띄운다(`lib/server/server_accounts.mli`). 계정 서버는 원본의 Keeper 를 띄우지 않고, 끈 다계정은 이 빌드에서 다시 켜지 못한다(`docs/guides/account-server-setup.md`).
- 계정 서버는 자기 base path 의 Board, wiki, 발행 artifact, 첨부를 읽는다(`lib/server/server_account_dashboard_bridge.ml`). Board 쓰기를 받지 않아서, 새로 만든 계정 설치의 Board 는 비어 있다.
- 계정 서버의 tier 는 둘로 나뉜다. `/api/v1/dashboard/board` 와 wiki 는 `Workspace_read` 라 service 자격도 읽는다. 글 상세, sub-board, artifact, 첨부는 `Member_read` 라 사람만 읽는다.
- 원본의 읽기 경로는 좁은 권한이 없다. Board 는 strict 면 `CanReadState`, wiki 와 첨부는 `CanReadState`, artifact 목록은 `CanAdmin` 이다. 비공개 artifact 도 `CanAdmin` 이다. `CanReadState` 는 설정, 대화, trajectory 까지 읽기 경로 전부를 연다.
- 원본의 읽기 응답에는 설치 전체의 정보가 실린다. Board 글에는 `meta`, `origin`, `thread_id`, `audience` 가 있고(`lib/board/board_content_json.ml`), 반응에는 반응한 사람 id 가, sub-board 에는 주인과 구성원이 있다. wiki 목록에는 전체 lint 와 읽지 못한 파일 이름이, 쪽에는 전체에서 모은 backlinks 가 있다(`lib/server/server_dashboard_http_wiki.ml`).
- Board 의 `Direct` 읽기 규칙은 `Board_access.can_read` 한 곳이다. `Anonymous` 읽는 이는 `Direct` 를 읽지 못한다(`lib/board/board_access.ml`).
- 좁은 외부 자격의 선례가 있다. `Player` 는 `CanPlayMachine` 하나만 가진다(`lib/types/types_auth.mli`).

## 2. 목표와 하지 않는 것

목표

- 구성원은 고른 hearth 의 글과 댓글, 고른 wiki 쪽, 고른 artifact, 그 글·댓글·쪽이 가리키는 첨부를 읽는다.
- 원본의 Keeper, TUI, MCP, 기존 경로와 권한은 그대로다.
- 고르기 전에는 빈 화면이다.

하지 않는 것

- 밖에서 쓰기(글, 댓글, 투표, 반응, wiki 편집).
- Keeper 보기와 부르기, task, goal, 대화, 기억.
- `Direct` 글. 고른 hearth 에 있어도 보이지 않는다.
- 원본을 다계정으로 켜기. 원본 서버를 공개 주소에 더 열기.
- 원본과 계정 서버를 다른 호스트에 두기.
- 계정 서버를 원본과 격리하기. 둘은 같은 OS 사용자로 돈다(§5).

## 3. 설계

### 3.1 `Reader` 자격

- `agent_role` 에 `Reader` 를, 권한에 `CanReadShared` 를 더한다. `Reader` 는 `CanReadShared` 하나만 가진다. `Worker`, `Player` 는 가지지 않고, `Admin` 은 모든 권한을 가지니 이것도 가진다. `Reader` 의 나머지 권한은 하나씩 거짓으로 적는다.
- 그래서 `CanReadShared` 가 아닌 권한을 요구하는 기존 경로는 모두 `Reader` 를 거절한다. `/mcp` 도 그렇다.
- shared 경로는 기존 `Token_permission CanReadShared` 로 등록한다. 새 경로 종류를 만들지 않는다. 이 종류는 auth 가 켜져 있고 token 이 필수일 때만, 자격에 묶인 bearer 로 연다(`Server_auth.authorize_token_bound_permission_request`). 자격 없음과 auth 를 끈 설치는 strict 여부와 상관없이 거절한다. 그래서 이 경로는 원본이 이미 auth 가 켜진 설치에서만 열린다. `require_token` 이 켜진 원본은 token 없는 요청을 `Token_required` 로 거절한다.
- 응답은 부르는 자격으로 달라지지 않는다. `Admin` token 을 넣어도 고른 것만 나간다.
- 발급은 새 명령이 한다. 이름은 `shared-reader` 로 고정하고, 만료 없는 token 을 권한 0600 인 token file 에 쓴다. 같은 이름의 다른 역할 자격이 있으면 거절한다. 다시 부르면 token 을 바꾼다.
- 반대쪽도 막는다. `shared-reader` 의 token file 에는 `Reader` 의 token 만 쓴다. 계정 서버는 이 file 을 요청마다 읽는다. 다른 역할의 token 이 들어가면 계정 서버가 그 역할을 원본에서 쓰게 된다. `masc login --agent shared-reader` 와 `mcp-config` 는 auth 설정을 바꾸기 전에 거절한다. token file 을 쓰는 다른 길(Keeper 자격, 시작 Admin 자격, rotation)도 publish 함수가 거절한다. 이름은 file 이름으로 견줘서 `Shared-Reader` 도 같다. `shared-reader` 를 revoke 한 뒤의 안내는 `masc token shared-reader` 를 권한다.
- `masc login` 은 쓰지 않는다. 기본 역할이 `Admin`, 기본 이름이 `local-admin` 이라 운영자 자격을 덮어쓰고, 기본 만료가 24시간이다(`bin/main_eio.ml`, `lib/types/types_auth.ml`).

### 3.2 shared 경로

모두 GET 이고 §3.1 의 경로 종류다.

| 원본 경로 | 주는 것 |
|---|---|
| `/api/v1/shared/board/posts` | 고른 hearth 의 글 목록 |
| `/api/v1/shared/board/posts/<id>` | 글과 댓글 |
| `/api/v1/shared/board/hearths` | 고른 hearth 와 글 수 |
| `/api/v1/shared/board/sub-boards`, `/<id>` | slug 가 고른 hearth 인 sub-board |
| `/api/v1/shared/wiki`, `/search`, `/<slug>` | 고른 쪽 |
| `/api/v1/shared/artifacts`, `/<id>` | 고른 artifact |
| `/api/v1/shared/attachments/<id>` | 고른 글·댓글·wiki 쪽이 가리키는 Durable 첨부 |

고르지 않은 id 와 slug 는 404 다. 첨부의 `/meta` 와 Ephemeral 첨부는 없다.

글 목록은 `exclude_system`, `exclude_automation`, `signal_only`를 받는다. 공유할 글을 고르고 요청한 필터를 적용한 뒤 페이지를 자른다. `signal_only`일 때 `filtered_out_count`는 공유 범위 안에서 시스템 글과 비신호 글을 제외한 건수다. `exclude_automation`도 요청하면 제외한 자동화 글을 함께 센다.

글 상세는 글과 댓글을 한 번에, 같은 잠금 안에서 읽는다. 둘은 같은 순간의 기록이다. 고르지 않은 글은 댓글을 모으기 전에 404 라서 댓글 원본이 온전한지와 상관없고, 고른 글의 댓글 원본이 온전하지 않으면 503 이다. 글 원본이 온전하지 않으면 형식이 맞는 id 는 모두 503 이다. 메모리에 읽힌 고른 글도 그렇다. 형식이 틀린 id 는 원본을 묻기 전에 404 다. 같은 상태에서 글 목록은 읽힌 글을 보여 주고 첨부 route 는 읽힌 글이 가리키는 첨부를 주므로 세 route 의 답이 어긋난다. 상세만 503 인 것은 한 번의 관찰이 원본이 온전한지를 먼저 묻기 때문이고, 운영자의 글 상세(`get_post_and_comments`)도 같다. sub-board 는 글 수를 세지 않은 채 읽고, slug 가 고른 hearth 인 것이 있을 때만 고른 글을 한 번 세어 붙인다. 고르지 않은 sub-board 의 요청은 글을 세지 않고 404 다.

첨부는 저장한 bytes 를 그대로 준다. byte `Range` 는 받고, query 로 크기·형식·poster 를 바꾸지 않는다. 밖의 구성원이 원본에서 이미지·영상 변환을 돌리지 않게 하려는 것이다. 고른 hearth 도 wiki 쪽도 없으면 아무것도 읽지 않고 404 다. 있으면 원본은 그 id 를 가리키는 고른 기록을 먼저 찾는다. Board 를 먼저 보고, 없으면 고른 wiki 쪽을 읽는다. Board 에서는 고른 글의 첨부 id 와, 그 글의 댓글(글별 색인)의 첨부 id 만 본다. 고르지 않은 글과 그 글의 댓글은 첨부 id 를 읽지 않는다. 첨부의 metadata 는 가리키는 기록을 찾은 뒤에야 읽는다. 저장소에 있는 id 와 없는 id 가 같은 답과 같은 비용이 되게 하려는 것이다. 저장소를 먼저 읽으면 Board 나 wiki 원본이 온전하지 않을 때 저장소에 있는 id 는 503, 없는 id 는 404 가 되어 어떤 파일이 있는지 상태 코드로 알 수 있다. 대신 저장소에 없는 id 도 Board 를 한 번 훑는다. 모든 글을 보고 고른 글마다 그 글의 댓글을 따라가므로 이 검색은 워커에서 돌고, 요청을 받는 도메인을 막지 않는다. 고른 wiki 쪽이 있으면 Board 에서 못 찾은 요청마다 그 쪽도 읽는다. 모든 글과 모든 댓글을 훑던 옛 검색을 설치본(v0.83.25, v0.83.26)에서 합성 Board(합성 글 12,615건·댓글 59,522건에 시험용 글·댓글이 하나씩 더 있어 Board 파일의 행 수는 12,616건·59,523건)에 요청 100개씩 잰 서버 CPU 는, 가리키는 기록이 없는 첨부의 404 가 wiki 없이 8.5~9.3 ms(세 번), wiki 33쪽(쪽당 약 29 KB)을 고르면 36.9 ms 와 40.6 ms(두 번)다. 36.9 ms 의 run 은 하네스가 응답의 맨 위 `pages` 를 읽던 때라 목록 확인이 `pages 0` 을 찍었다. 응답은 쪽을 `data` 아래에 싣는다. 하네스는 그 run 직후에 고쳤고 40.6 ms 의 run 은 33쪽을 찍었다. 36.9 ms 의 run 도 디스크의 쪽 파일(sha256 같음)과 `[share]` 표가 40.6 ms 의 run 과 같고, CPU 가 wiki 없는 run 보다 약 28 ms 높다. 저장소에 없는 id 는 전에 1.3~1.8 ms 였다. 같은 Board 에서 어떤 글에도 없는 `q` 검색은 94 ms 와 131 ms(서로 다른 두 run)로 이미 더 비싸다. 지금 검색은 고른 글의 댓글만 따라간다. 같은 Board 에서 고른 hearth 세 개의 글은 6,762건이고 그 댓글은 59,523건 중 32,820건이다(Board 파일을 직접 센 값). 댓글마다 해시 조회가 하나 들어서 비용이 줄었는지는 재지 않았다. 고른 기록의 첨부 id 를 파생 색인으로 들고 있으면 이 비용이 줄지만, 색인이 낡으면 고르지 않은 것을 주게 되므로 이 RFC 에 넣지 않았다.

가리키는 기록을 찾지 못했는데 읽지 못한 것이 있으면 404 가 아니라 503 이다. Board 의 글이나 댓글 원본이 온전히 읽히지 않았거나, 고른 wiki 쪽 하나나 wiki 목록을 읽지 못한 때다. 읽지 못한 것이 그 첨부를 가리킬 수 있어서다. 온전하지 않은 원본이라도 읽힌 행이 가리키면 준다.

### 3.3 거르기와 싣는 칸

- 응답 encoder 는 `Shared_post`, `Shared_page`, `Shared_artifact`, `Shared_attachment` 만 받는다. 이 타입은 고른 것과 원본 값을 받는 함수만 만든다. 거르지 않은 값은 응답에 실을 수 없다.
- 글의 판정은 visibility 를 하나씩 적는다. `Public`, `Unlisted`, `Internal` 은 hearth 가 목록에 있으면 받고, `Direct` 는 받지 않는다. 목록은 `Anonymous` 읽는 이로도 읽어 `Direct` 를 두 번 막는다.
- 첨부는 받은 글·댓글의 `attachment_ids` 와 받은 wiki 쪽의 `media_refs` 에 있는 id 만 받는다. 본문을 글자로 뒤지지 않는다.
- 글·댓글의 `attachments` 는 그 기록의 `attachment_ids` 순서대로, 저장소에서 읽은 `Durable` 첨부의 metadata 다. dashboard 는 `attachment_ids` 만으로는 첨부를 그리지 않아 이 항목이 필요하다. `url` 은 dashboard 안의 상대 경로 `/api/v1/attachments/<id>` 다. `Ephemeral` 첨부는 bytes 경로가 주지 않으므로 항목이 없다. 저장소에 없거나 metadata 를 읽지 못한 id 도 항목이 없고 log 에 남는다. 이런 id 는 `attachment_ids` 에만 남는다.
- 목록, 검색, 개수는 받은 것만으로 계산한다. 설치 전체를 센 값을 거르지 않고 싣는 칸은 없다.

| 종류 | 싣는 칸 | 싣지 않는 것 |
|---|---|---|
| 글 | id, title, body, author, hearth, post_kind, is_signal, created_at, updated_at, votes_up, votes_down, comment_count, pinned, closed 의 누가·언제, 반응 emoji 와 수, attachment_ids, attachments | meta, origin, thread_id, audience, classification_reason, closed 의 successor 와 summary, 반응한 사람 |
| 댓글 | id, post_id, parent_id, author, body, created_at, 투표 수, attachment_ids, attachments | meta, origin |
| 글·댓글의 attachments 항목 | id, url, mime_type, kind, bytes, width, height, filename(basename) | origin, created_by, created_at_unix, retention |
| sub-board | id, slug, name, description, post_count | owner, members, access |
| wiki 쪽 | slug, sha256, body_markdown, frontmatter 의 title·revision·tags, media_refs | backlinks, 링크 목록, lint |
| wiki 목록·검색 | 고른 쪽의 slug·title·summary·revision·tags 와 그 쪽들의 tag 수. 검색 결과는 score·match_tier·snippets 를 더한다 | 읽지 못한 파일, lint, 전체 개수, source·author·created·updated, backlink 수 |
| artifact | 지금 revision 의 id, url, revision, title, summary, format, author, created_at, 본문의 sha256·bytes·mime. 문서는 content 를 더한다 | 지난 revision, task_id·goal_id(null), 공유 상태, media_refs, 본문 preview, diagnostics, 원본의 host |

- 화면이 꼭 요구하는 칸은 빈 목록이나 null 로 채운다(`dashboard/src/api/published-artifacts.ts` 의 `diagnostics`, `revisions`, `task_id`).
- artifact 의 `url` 은 dashboard 안의 상대 경로다. 문서의 `?revision` 은 지금 revision 번호만 받고, 지난 번호는 404 다.
- 목록은 고른 id 의 metadata 만 읽는다. metadata 를 읽지 못하는 고른 artifact 는 목록에서 빼고 log 에 남기며, 문서로 물으면 503 이다. 본문만 읽지 못하는 것은 목록에 남고 문서만 503 이다. 고른 id 의 artifact 가 없으면 log 에 남기고, 목록에서 빠지며 문서는 404 다. 고른 것이 없으면 저장소를 읽지 않는다.

### 3.4 무엇을 고르나

원본 `runtime.toml` 에 적는다.

```toml
[share]
board_hearths = []   # sub-board 의 slug 도 hearth 다
wiki_pages = []      # slug
artifacts = []       # artifact id
```

- 표가 없거나 목록이 비면 shared 경로는 빈 결과를 준다.
- `wiki_pages` 의 항목은 wiki 쪽 이름 규칙(소문자·숫자·안쪽 `-`, `index`·`log` 제외)에 맞아야 한다. 맞지 않으면 설정 오류다. 오타가 조용히 덜 나누지 않게 한다. `search` 는 shared 검색 경로가 쓰는 path 라서 고를 수 없다.
- artifact 의 외부 공유 설정과는 따로다. 링크를 아는 사람에게 연 것이 구성원 목록이 되지 않는다.
- 설정은 첫 shared 요청 때 읽고 그 프로세스가 기억한다. 바꾸면 재시작한다. 급히 닫으려면 `shared-reader` 자격을 revoke 한다. `token_file` 은 요청마다 읽는다. boot 때만 읽는 것이 아니라서, rotation 뒤 계정 서버는 재시작 없이 새 자격을 쓴다.

### 3.5 계정 서버가 원본을 읽는다

계정 서버의 `<base>/.masc/auth/config.json` 에 원본을 적는다.

```json
"shared_source": { "url": "http://127.0.0.1:8935", "token_file": "<path>" }
```

- `url` 은 loopback(`localhost`, `127.0.0.0/8`, `::1`)의 `http` origin 만 받는다. host 와 1~65535 의 port 를 적고 user, path, query, fragment 는 없다. `token_file` 은 절대 경로다. 어기면 boot 를 거절한다. boot 는 token 을 읽지 않고 원본에 연결하지도 않으므로 원본이 꺼져 있어도 계정 서버는 뜬다.
- 이 칸이 있으면 아래 경로는 원본의 shared 경로에서 읽는다. 계정 서버 자기의 Board, wiki, artifact, 첨부는 보이지 않는다.
  - `/api/v1/dashboard/board`, `/api/v1/board/<id>`, `/api/v1/board/hearths`, `/api/v1/board/sub-boards`(`/<id>`)
  - `/api/v1/wiki`, `/api/v1/wiki/search`, `/api/v1/wiki/<slug>`
  - `/api/v1/published-artifacts`(`/<id>`), `/api/v1/attachments/<id>`
  - `/api/v1/media/<sha256>`(`shared_source` 가 있을 때만 등록한다. wiki 쪽과 artifact 문서가 이 경로로 첨부를 가리킨다)
- wiki `PUT`, wiki log, wiki lint 는 404 `not_shared` 다.
- 이 경로는 모두 `Member_read` 로 판정한다. 지금 service 도 읽는 `/api/v1/dashboard/board` 와 wiki 도 사람의 세션과 읽기 PAT 만 부른다.
- 원본 path 는 parse 한 id 와 slug 로 새로 만든다. 받은 path 를 그대로 잇지 않는다. query 는 목록에 hearth, sort_by, limit, offset, q, exclude_system, exclude_automation, signal_only 를, 글 상세에 comment_offset 과 comment_limit 을 넘기고 그 밖의 것은 넘기지 않는다. 이름은 원본의 기존 Board 경로와 같다.
- wiki 목록에는 tag 를, wiki 검색에는 q 와 limit 을 넘긴다. 검색어는 q 이고, q 가 없으면 계정 서버의 자기 검색처럼 query 를 읽어 q 로 넘긴다. 검색어가 비면 원본에 묻지 않고 400 `invalid_param` 이다. slug 는 wiki 쪽 이름 규칙에 맞고 `search` 가 아닐 때만 원본에 묻고, 그 밖에는 404 `not_found` 다.
- artifact 문서에는 revision 만 넘긴다. 양의 정수가 아닌 revision 은 원본에 묻지 않고 계정 서버의 자기 artifact 읽기와 같은 400 `invalid_artifact_request` 다. artifact id 모양이 아닌 id 는 원본에 묻지 않고 404 `not_found` 다.
- 첨부와 media 는 path 의 digest 로 만든 `/api/v1/shared/attachments/att_<sha256>` 와 parse 한 `Range` 하나만 넘긴다. media path 는 `att_<sha256>` 도 받는다. 옛 media 저장소의 token 과 id 모양이 아닌 것은 404 `not_found` 다.
- 원본은 저장한 bytes 만 준다. 그래서 `/meta`, `poster`, `format` 은 원본에 묻지 않고 404 `not_shared` 다. 원본 첨부 경로가 거절하는 query 는 그 경로와 같은 400 `invalid_query` 이고, 읽지 못하는 `Range` 는 원본에 묻지 않고 416 이며 `Content-Range` 는 없다. `max_px` 와 `download` 는 답을 바꾸지 않는다. dashboard 는 받은 bytes 를 자기가 정한 이름으로 저장한다.
- 구성원의 cookie 와 token 은 원본에 보내지 않는다. 응답의 보안 header 는 계정 서버의 것을 쓴다. 첨부 bytes 응답에서 원본에게서 옮기는 header 는 `Content-Type`, `Content-Disposition`, `Content-Range` 뿐이고, 계정 서버는 `private, no-store` 로 CORS header 없이 준다.
- 원본이 redirect 로 답해도 따라가지 않는다. bearer 는 설정한 origin 에만 간다.
- 글, sub-board, wiki, artifact, 첨부처럼 하나를 묻는 경로에 원본이 404 로 답하면 404 `not_found` 다. 목록의 404 는 원본에 그 경로가 없다는 뜻이라(원본이 아직 옛 빌드다) `502 shared_source_unavailable` 이다.
- 원본의 401·403 과, 보낼 token 을 읽지 못한 경우는 `502 shared_source_unauthorized` 다. 401 이나 403 으로 답하면 dashboard 가 구성원의 session 이 끝난 것으로 읽는다.
- 그 밖의 2xx 가 아닌 답, JSON 이 아닌 답, 연결 실패는 `502 shared_source_unavailable` 이다. 원본의 오류 body 는 넘기지 않는다. 자기 base path 로 되돌아가 읽지 않는다.
- 원본의 JSON 답은 32 MiB 까지 읽고, 넘으면 `502 shared_source_unavailable` 이다. artifact 문서는 본문(최대 32 MiB, `Tool_blob_store.max_served_bytes`)을 JSON 문자열 하나로 싣고, 문자열은 escape 만큼 길어진다. 그래서 문서만 본문 상한의 6배(제어 문자 하나가 `\u001f` 여섯 바이트)에 32 MiB 를 더한 크기까지 읽는다. 첨부 bytes 는 `Attachment_store` 의 업로드 상한 두 개 가운데 큰 값까지 읽는다. 계정 서버는 자기 설정을 읽으므로, 원본의 상한을 늘렸으면 계정 서버도 같게 둔다.

### 3.6 화면

- 계정 dashboard 는 지금의 Knowledge 화면을 쓴다.
- 원본을 읽는 중이면 `/auth/session` 의 `reads_shared_source` 가 `true` 다. 원본의 `url` 과 `token_file` 은 알리지 않는다. 화면은 이 칸이 없으면 session 을 읽지 못한 것으로 본다.
- 원본을 읽는 중이면 Knowledge 화면에 "다른 설치를 읽기 전용으로 보는 중입니다."를 적고, wiki 의 편집, log, lint, 출처 필터, 정렬을 감춘다. 계정 서버 자기의 기록을 보이는 memory 탭은 하위 탭과 command palette 에서 뺀다. 주소로 열면 보여 주지 않는다는 안내만 적고 memory 를 묻지 않는다.
- 원본이 싣지 않는 칸(wiki 의 출처, 작성자, 날짜, backlink 수, 연결 문서)은 그리지 않는다. `0` 이나 "없음"으로 채우지 않는다.
- 원본은 wiki 의 link 목록을 보내지 않는다(3.3). 본문의 `<slug>.md` 링크가 공유 목록의 쪽을 가리키면 화면 안에서 연다. 그 밖의 링크는 지금처럼 새 창으로 연다.
- 계정 dashboard 의 Board 는 원래 읽기 전용이고 artifact 화면에는 쓰는 control 이 없어서, 두 화면은 바꾸지 않는다.

### 3.7 고른 것을 미리 본다

3.4 의 검사는 형식만 본다. hearth 이름을 잘못 적으면 오류 없이 아무것도 공유하지 않는다. 표를 쓴 운영자가 무엇이 보일지 알 길도 없다.

원본이 `GET /api/v1/share/preview` 로 답하고, `masc share show` 가 그 답을 찍는다.

- 이 경로는 `CanAdmin` 이 필요하다. `Reader` 는 403 이다.
- Board 는 원본 프로세스 안에서 센다. 명령이 Board 파일을 직접 읽으면 두 프로세스가 같은 파일을 해석하게 된다(4). Board 의 모든 글에 고름 검사를 한 번 하고 고른 hearth 의 글은 모두 읽으므로, 비용은 고른 글 수가 아니라 Board 전체 글 수를 따라간다. 세는 일은 워커가 하고 요청에는 행만 돌아온다. 운영자가 부를 때만 돌아서 결과를 저장하지 않는다.
- 고른 것이 없는 종류는 읽지 않는다. 표가 비면 Board, wiki, artifact 모두 읽지 않는다.
- 원본은 `runtime.toml` 을 지금 읽는다. 기억해 둔 표(3.4)가 아니다. 그래서 표를 고친 뒤 재시작하기 전에 볼 수 있다.
- `restart_needed` 는 원본이 기억한 표와 지금 파일이 다른 이름을 고르면 `true` 다. 이름을 적은 순서는 보지 않는다. 원본이 아직 표를 읽지 않았으면 `false` 다. 다음 shared 요청이 파일을 읽는다. 두 표가 모두 읽히지 않으면 `false` 다. 어느 쪽이든 shared 경로는 503 이다.
- 응답에는 이름과 수만 싣는다. 글의 제목·본문·작성자와 wiki 쪽·artifact 의 내용은 싣지 않는다.
- 표를 읽지 못하면 `table` 이 오류 문장을 싣고 나머지 목록은 비어 있다. `restart_needed` 가 `true` 이면 원본은 읽히는 표를 들고 있다. 이 파일로 재시작하면 그때부터 모든 shared 경로가 503 이다. `false` 이면 원본이 이미 읽지 못한 표를 들고 있거나 아직 표를 읽지 않았다. 그래서 shared 경로는 이미 503 이거나 다음 요청에 503 이 된다. `[share]` 를 두 번 쓰거나 같은 키를 두 번 쓴 파일도 표를 읽지 못하는 경우다.
- 원본이 sub-board 를 읽지 못하면 응답은 503 이다. 그 값 없이 `sub_board` 를 `false` 로 채우지 않는다.
- 새 파일을 만들지 않는다(8).

| 칸 | 뜻 |
|---|---|
| `board_hearths[]` | 고른 hearth 마다 보이는 글 수를 `public`, `unlisted`, `internal` 로 나눈 값. 보이지 않는 `direct` 글 수. 보이는 글의 `comments`(글이 센 댓글 수의 합), `post_attachments`(보이는 글에 달린 서로 다른 첨부 id 수), `oldest` 와 `newest` 의 `created_at`. 같은 slug 의 sub-board 가 있는지(`sub_board`) |
| `wiki_pages[]` | 고른 이름마다 `found`, `missing`, `unreadable`. shared wiki 경로가 읽는 기준과 같다. 목록에 없는 쪽(파일 없음, 심볼릭 링크, 크기 초과)은 `missing`, 있는데 읽지 못하면 `unreadable` 이다 |
| `artifacts[]` | 고른 id 마다 `found`, `missing`, `unreadable`. shared 목록과 같이 지금 revision 의 metadata 만 읽는다. 본문은 읽지 않아서 `found` 인 artifact 도 문서로 물으면 503 일 수 있다(3.3) |

글도 없고 같은 slug 의 sub-board 도 없는 hearth, `missing` 이나 `unreadable` 인 쪽과 artifact, 읽지 못한 표가 있으면 `masc share show` 는 종료 코드 1 이다. `restart_needed` 는 종료 코드를 바꾸지 않는다. 원본이 없거나 묻지 못해도 1 이다.

## 4. 고르지 않은 길

| 길 | 고르지 않은 까닭 |
|---|---|
| 원본의 기존 읽기 경로 권한을 낮춘다 | 거르기가 token 의 역할에 달린다. token file 에 Admin token 을 넣으면 전부 나간다. 기존 응답에 meta, lint, 전체 이름이 실린다 |
| 원본을 다계정으로 켠다 | 계정 서버는 Keeper 와 단일 사용자 경로를 띄우지 않는다. 끄면 다시 켜지 못한다 |
| 원본에 초대 링크를 만든다(`Player` 방식) | GitHub·Google 로그인과 구성원 관리를 원본에 다시 만들어야 하고, 원본 서버를 공개 주소에 열어야 한다 |
| 계정 서버가 원본의 파일을 직접 읽는다 | 원본의 Board writer 가 하나라는 전제가 깨진다. 두 프로세스가 같은 파일을 해석한다 |
| 원본에서 계정 서버로 복사한다 | 두 번째 원천이 생긴다. 원본에서 지운 글이 남는다 |
| `Direct` 를 뺀 전부를 보인다 | 대부분의 글은 설치 안에서만 읽는다는 전제로 쓰였다. 한 번 보인 글은 거둘 수 없다 |
| 모든 경로에 범위를 타입으로 적는다(`a-person-reads-their-own-and-the-shared` L0~L3) | 더 큰 길이다. 이 RFC 는 읽기만 먼저 연다 |

## 5. 남는 위험

- 계정 서버와 원본은 같은 OS 사용자로 돈다. 계정 서버 프로세스가 뚫리면 원본의 파일을 직접 읽는다. `Reader` 는 정상 경로의 범위를 좁힐 뿐 격리 경계가 아니다.
- `token_file` 이 `Admin` token 을 담은 다른 file 을 가리켜도 응답은 같다. 다만 계정 서버가 쓸데없이 큰 자격을 쥔다. 발급 명령은 `Reader` 로만 만들고, 그 token file 에는 `Reader` 의 token 만 쓴다(3.1).
- 고른 글이 고르지 않은 것을 옮겨 적었거나 이름을 적었으면 그 글자는 보인다.
- 글 작성자로 Keeper 이름이 보인다.
- artifact 안에서만 가리키는 첨부는 열리지 않는다. 그 그림은 비어 보인다.
- Board 는 글과 댓글의 `attachment_ids` 를 검증하지 않는다. 고른 hearth 에 글이나 댓글을 쓰는 이는 digest 를 아는 Durable 첨부를 달아 보이게 할 수 있다. 고른 wiki 쪽을 고칠 수 있는 이도 digest 를 적은 `![[media:<sha256>]]` 로 같은 일을 할 수 있다.
- wiki 쪽의 media 가운데 첨부 저장소에 없는 것(옛 media 저장소)은 열리지 않는다.
- 원본이 꺼지면 구성원 화면의 공유 기록이 보이지 않는다.
- `shared_source` 가 있으면 지금 service 자격도 읽는 `/api/v1/dashboard/board`·wiki 가 `Member_read` 로 올라간다. service 는 403 이므로 기존에 service 자격으로 이 경로를 읽던 소비자는 끊긴다. 의도된 변화다.

## 6. 증명

| 주장 | 시험 |
|---|---|
| `Worker`, `Player`, 자격 없음, auth 를 끈 설치는 shared 경로에서 거절된다 | 각 자격으로 부른다 |
| `Admin` 과 `Reader` 는 같은 응답을 받는다 | 같은 요청을 두 자격으로 보내 견준다 |
| `shared-reader` 의 token file 에는 `Reader` 의 token 만 쓴다 | `Reader` 발급 앞뒤로 다른 역할의 login 과 token file 쓰기를 한다. 거절한 login 은 auth 를 켜지 않는다 |
| `CanReadShared` 가 아닌 권한을 요구하는 기존 경로는 모두 `Reader` 를 거절한다 | 등록 경로를 모두 돈다 |
| 고르지 않은 hearth, sub-board, wiki, artifact 의 내용이 응답에 없다 | 고른 것과 안 고른 것을 함께 둔 fixture 에서 shared 응답 전체를 본다. 고른 본문이 직접 적은 이름은 빼고 센다 |
| 정한 칸 밖의 값이 없다 | 응답의 칸 이름이 §3.3 표와 같다 |
| attachments 항목은 그 기록의 Durable 첨부만이다 | Durable·Ephemeral·없는 id 를 함께 단 글·댓글을 읽는다 |
| `Direct` 는 고른 hearth 에서도 안 보인다 | 같은 fixture |
| 가리키지 않는 첨부, `/meta`, Ephemeral 은 404 다 | 같은 fixture |
| 찾지 못했는데 읽지 못한 것이 있으면 503 이고, 고른 것이 없으면 첨부를 읽지 않는다. 저장소에 있는 id 와 없는 id 의 답이 같다 | Board 원본과 고른 쪽을 각각 깨뜨리고 저장소에 없는 id 를 묻는다. 깨진 metadata 는 고른 기록이 가리킬 때만 503 이다 |
| `[share]` 가 없으면 빈 결과다 | 같은 fixture |
| revoke 한 자격은 다음 요청부터 401 이다 | 서버를 띄운 채 revoke 한다 |
| 원본의 기존 응답은 그대로다 | 기존 경로를 바꾸지 않는다. diff 가 증명이다 |
| 계정 서버는 parse 한 path 와 정한 query 만 보낸다 | 원본 역할의 시험 서버가 받은 요청을 본다 |
| 첨부 bytes 는 원본의 type·disposition 과 계정 서버의 보안 header 로 나가고, 원본이 주지 않는 것은 묻지 않는다 | 원본 역할의 시험 서버와 실제 원본에 묻는다 |
| 계정 서버의 `/auth/session` 은 원본을 읽는지 알린다 | 원본을 주고 뺀 계정 route 에서 session 을 읽는다 |
| 원본 글 목록의 두 제외는 page 를 자르기 전에 적용한다 | system·automation 글을 더하고 `limit` 과 함께 읽는다 |
| 원본이 꺼지면 502 이고 자기 기록을 읽지 않는다. 원본의 401·403 은 `shared_source_unauthorized` 이다 | 두 서버 시험 |
| rotation 뒤 계정 서버가 재시작 없이 새 자격을 읽어 복구된다 | token 을 바꾼 뒤 계정 서버를 재시작하지 않고 부른다 |
| service 자격은 넘기는 경로에서 403 이다 | 두 서버 시험 |
| loopback 이 아닌 `url` 은 boot 거절이다 | boot 시험 |
| 원본을 읽는 중인 화면은 읽기 전용이고, 원본이 싣지 않는 칸을 그리지 않고, 목록의 쪽을 가리키는 본문 링크를 화면 안에서 연다 | 원본 응답 모양을 흉내 낸 `wiki-tab.test.ts` 가 계정 admin 으로 본다. 탐색에서 memory 를 빼는 것은 `router.test.ts`, `reads_shared_source` 해석은 `auth.test.ts` 가 본다 |
| 화면이 고른 것만 보인다 | 임시 설치 둘을 띄워 browser 로 확인 |
| 미리보기의 보이는 글 수는 shared 목록의 글 수와 같고, `direct` 는 따로 센다 | 같은 fixture 에서 두 응답을 견준다 |
| 이름이 가리키는 것이 없으면 미리보기가 알린다 | 없는 hearth, wiki 쪽, artifact id 를 고른다 |
| 미리보기는 이름과 수만 싣는다 | 응답 전체에서 글의 제목과 본문의 표지를 찾는다 |
| 표를 고친 뒤 `restart_needed` 가 `true` 다 | 표를 기억시킨 뒤 파일을 바꾸고 묻는다 |
| 명령은 서버가 보낸 JSON 을 그대로 읽는다 | encoder 와 decoder 를 왕복한다 |
| `Reader` 는 미리보기를 읽지 못한다 | 등록 경로를 모두 도는 시험 |

## 7. 층

| 층 | 하는 일 | 끝나면 보이는 것 |
|---|---|---|
| 1 | 원본: `Reader`, 발급 명령, shared 경로 종류, `[share]`, 거르는 타입, Board·wiki·artifact·첨부 응답, 시험 | `Reader` 자격이 고른 것만 읽는다 |
| 2 | 계정 서버: `shared_source`, 넘기기, 쓰기 닫기, 시험 | 구성원 API 가 원본의 고른 것을 준다 |
| 3 | dashboard: 감추기와 안내 | 구성원 화면 |
| 4 | 설치 가이드 | 운영자 절차 |
| 5 | 미리보기: `/api/v1/share/preview`, `masc share show` | 표를 쓴 뒤 재시작 전에 무엇이 보일지 본다 |

## 8. 되돌리기

- 계정 서버에서 `shared_source` 를 지우고 다시 띄우면 지금과 같다.
- 원본에서 `shared-reader` 자격을 revoke 하고 `[share]` 를 지운다. 되돌린 뒤 다시 열려면 발급 명령으로 다시 만든 자격을 `shared-reader` 이름으로 쓴다.
- 원본의 기록은 바뀌지 않는다. 읽기만 하고 새 파일을 만들지 않는다.

## 9. 이력

- 2026-11-30: 처음 쓴다. 운영자 결정 둘을 반영했다. 원본은 단일 사용자로 두고 밖의 계정은 계정 서버로 들어온다. 보이는 것은 운영자가 고른 것만이다.
- 2026-11-30: 반박 검토를 반영했다. 기존 경로의 권한을 낮추는 대신, 항상 거르는 shared 경로를 새로 두고 싣는 칸을 정했다. 첨부는 가리키는 것만 열고 artifact 는 `[share]` 에서 고른다. 계정 서버는 path 를 새로 만들고 오류 body 를 넘기지 않는다. `Reader` 가 격리라는 주장을 지웠다.
- 2026-12-01: 쿼리 이름을 원본의 기존 Board 경로가 쓰는 이름에 맞췄다(`sort` 는 `sort_by`, 글 상세의 댓글 쪽은 `comment_offset`·`comment_limit`). 계정 서버가 이름을 바꾸지 않고 그대로 넘기려는 것이다.
- 2026-12-01: 계정 서버의 판정을 구현하며 3.5 를 고쳤다. `url` 은 loopback 의 `http` origin, `token_file` 은 절대 경로다. 원본의 401·403 과 읽지 못한 token 은 `502 shared_source_unauthorized`, 목록의 404 는 `502`, 닫은 경로는 404 `not_shared` 다.
- 2026-12-01: `url` 은 port 를 1~65535 로 적어야 한다. `Uri` 는 범위를 넘는 port 를 그대로 받고, 읽지 못하는 port 는 없는 것으로 읽는다. glibc 의 `getaddrinfo` 는 아래 16 bit 만 남겨 다른 port 로 잇는다. redirect 를 따라가지 않는다고 적었다.
- 2026-12-01: wiki 목록·검색의 칸을 적고, `wiki_pages` 항목이 쪽 이름 규칙에 맞아야 한다고 했다. 원본 wiki 경로는 고른 쪽의 파일만 읽고, 검색 순서와 점수도 그 쪽들만으로 계산한다.
- 2026-12-01: artifact 칸을 적었다. `url` 은 dashboard 안의 상대 경로이고, 문서의 `?revision` 은 지금 revision 만 받는다. 원본 artifact 경로의 목록은 고른 id 의 metadata 만 읽는다.
- 2026-12-01: 계정 서버의 wiki relay 를 구현하며 3.5 에 wiki 질문의 query 이름과 검색어·slug 판정을 적었다.
- 2026-12-01: 원본 첨부 route 의 답을 정리했다. 가리키는 기록을 다 찾아보지 못했으면 404 대신 503 이고, 고른 hearth 와 wiki 쪽이 없으면 첨부를 읽지 않는다. wiki 쪽을 고칠 수 있는 이의 digest 위험을 5 에 더했다.
- 2026-12-01: 계정 서버의 artifact relay 를 구현하며 3.5 에 revision 과 id 판정, 원본 답의 크기 상한을 적었다.
- 2026-12-01: shared 글·댓글에 `attachments` 항목을 더했다. dashboard 는 `attachment_ids` 만으로는 첨부를 그리지 않는다.
- 2026-12-01: 계정 서버의 첨부·media relay 를 구현하며 3.5 에 보내는 값, 묻지 않고 답하는 경우, 옮기는 header 와 bytes 상한을 적었다.
- 2026-12-01: dashboard 가 Board 에 보내는 `exclude_system`·`exclude_automation` 을 원본 글 목록도 읽고 계정 서버가 넘긴다. 계정 서버의 `/auth/session` 은 `reads_shared_source` 로 원본을 읽는지 알린다. 화면이 이 값으로 읽기 전용 상태를 고른다.
- 2026-12-01: dashboard 층을 구현하며 3.6 의 감추는 목록에 출처 필터와 정렬을 더했다. 원본이 싣지 않는 칸은 그리지 않고, 목록의 쪽을 가리키는 `<slug>.md` 링크는 화면 안에서 연다.
- 2026-12-01: 임시 설치에서 확인하다 `masc login --agent shared-reader` 가 같은 token file 에 `Admin` token 을 쓰는 것을 찾았다. revoke 안내 문구가 이 명령을 권했다. 이 file 에는 `Reader` token 만 쓰게 하고 안내 문구를 고쳤다(3.1).
- 2026-12-02: 설정을 읽는 때를 코드에 맞췄다. boot 가 아니라 첫 shared 요청 때 읽고 프로세스가 기억한다(3.4). 세 모델 검토에서 "이름이 아무것도 가리키지 않아도 조용하다"가 나와, 표를 쓴 뒤 재시작 전에 무엇이 보일지 보는 미리보기를 더했다(3.7, 층 5). 미리보기의 Board 수는 원본 프로세스가 센다.
- 2026-12-03: 첨부 route 가 저장소보다 가리키는 기록을 먼저 찾고, 그 Board 검색은 워커에서 돈다(3.2). 세 모델 검토가 저장소를 먼저 읽는 순서를 저장소에 있는 파일을 알려 주는 상태 코드로 짚었다. 글 상세는 글과 댓글을 한 번에 읽고, sub-board 는 글 수를 한 번만 센다.
