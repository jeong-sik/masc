---
rfc: "every-name-in-the-masc-folder-comes-from-one-type"
title: ".masc 바로 아래 이름은 한 타입에서 나오고, 분류를 빠뜨리면 빌드가 멈춘다"
status: Draft
created: 2026-12-30
updated: 2026-12-30
author: claude
related: ["storage-cleanup-steps-come-from-one-list-and-leave-a-result"]
---

# RFC: `.masc` 바로 아래 이름은 한 타입에서 나오고, 분류를 빠뜨리면 빌드가 멈춘다

- Status: Draft. 좌표와 개수는 `origin/main` `a088ea7f3f8` 기준이다.
- 운영자 요청(2026-12-30): `.masc` 에 새로 생긴 폴더가 정리 목록에 빠져 있다. 이름만 더 적지 말고 빠뜨릴 수 없게 고친다.

## 1. 문제

도구 결과와 첨부 파일을 지우기 전에 서버는 `<base-path>/.masc` 바로 아래 이름을 모두 목록과 맞춰 본다. 목록은 `lib/server/server_tool_blob_scope.ml` 의 `workspace` 다. 모르는 이름이 하나라도 있으면 아무것도 지우지 않는다. 모르는 저장소가 결과를 가리키고 있을 수 있어서다. 이 판단은 맞다. 서버는 아직 하루에 한 번 세기만 한다. 서버가 실제로 지우는 일은 `RFC-the-server-deletes-tool-results-nothing-uses.md` 가 정한다.

문제는 목록이 빠져도 아무도 알려 주지 않는 것이다.

- 저장소를 만드는 쪽은 `Filename.concat (Common.masc_dir_from_base_path ~base_path) "이름"` 이라고만 쓰면 된다. 목록과 이어진 곳이 없다.
- `lib/tool_blob_store/tool_blob_maintenance.mli` 는 새 저장소를 같은 변경에서 목록에 넣으라고 적어 두었다. 지키는지는 사람이 본다.
- 빠진 것은 운영 폴더에 그 이름이 생긴 뒤에야 드러난다. 그때부터 정리는 조용히 아무것도 지우지 않는다.

코드가 만드는데 목록에 없던 이름은 아홉 개다.

| 이름 | 만드는 곳 | 도구 결과를 가리키는가 |
|---|---|---|
| `mcp-tasks` | `Mcp_task_store` | 그럴 수 있다. 끝난 요청의 답을 받은 그대로 저장한다 |
| `panel` | `Panel_evidence_store` | 도구 결과는 아니다. 결과 주소를 담는 타입이 없다. 질문에 옮겨 적힌 글이 첨부를 가리킬 수 있어 첨부만 지킨다 |
| `discord-operator-replies` | `Server_discord_operator_reply` | 아니다. 보낸 답의 해시와 상태다 |
| `media-readings` | `Keeper_media_reading` | 아니다. 이름에 원본의 sha256 이 있지만 원본을 붙잡지 않는다. 원본이 사라지면 같이 치운다 |
| `skill-history` | `Workspace_skill_update` | 아니다. 고치기 전 Skill 본문이다 |
| `graphql-hive` | `Graphql_hive_publisher` | 아니다. 마지막으로 올린 스키마의 해시다 |
| `workspace-pool.disabled` | `Managed_workspace_paths` | 아니다. 끔 표시다 |
| `runtime_params.json` | `Server_retired_settings_file` 이 읽는다 | 아니다. 빈 파일이면 서버가 켜진다 |
| `exports` | TUI 의 내보내기 | 아니다. 사람이 꺼낸 사본이다 |

같은 정리 기능을 고친 PR 은 이틀 사이에 세 개다(#64711, #64741, #65023). 이름을 더 적는 것으로는 다음 저장소가 또 빠진다.

소스를 글자로 찾아서는 빠진 이름을 다 알 수 없다. `Filename.concat` 에 `.masc` 경로가 바로 오는 모양만 찾았을 때는 `discord-operator-replies` 가 나오지 않았다. 이 모듈은 경로를 `~root` 인자로 받는다.

## 2. 결정

### 2.1 이름은 닫힌 타입 하나에서 나온다

`.masc` 바로 아래에 코드가 만드는 이름을 합타입 하나로 둔다. `Dated_jsonl.Store.Root` 가 날짜별 기록에 쓰는 방식과 같다.

```ocaml
(* lib/masc_entry/masc_entry.mli *)
type t =
  | Mcp_tasks
  | Media_readings
  | Panel
  | ...
[@@deriving enumerate]

val name : t -> string
```

- 의존이 없는 작은 라이브러리로 둔다. `Common` 도 이름을 갖고 있어서 `masc_core` 보다 아래에 있어야 한다.
- 저장소 모듈의 `dirname`, `filename` 은 `Masc_entry.name Mcp_tasks` 가 된다. 이름 문자열은 `Masc_entry` 에만 있다.

### 2.2 분류는 모든 경우를 적은 `match` 다

```ocaml
let classify entry =
  let name = Masc_entry.name entry in
  match (entry : Masc_entry.t) with
  | Mcp_tasks -> tree name
  | Media_readings -> no_reference name
  | ...
```

`_ ->` 를 쓰지 않는다. 새 이름을 타입에 넣고 분류를 빠뜨리면 컴파일이 실패한다.

### 2.3 폴더 경로를 문자열로 이어 붙이지 못하게 한다

2.1 과 2.2 만으로는 `Filename.concat masc_dir "새 이름"` 이 여전히 컴파일된다. `Common.masc_dir_from_base_path` 가 `string` 을 돌려주기 때문이다. 마지막 단계에서 이 함수가 추상 타입을 돌려주게 하고, 아래 이름은 `Masc_entry.t` 로만 잇게 한다. 이 단계가 끝나야 빠뜨릴 수 없다고 말할 수 있다.

### 2.4 코드가 만들지 않는 이름은 분류하지 않는다

사람이 넣어 둔 백업과 다른 프로그램의 폴더가 `.masc` 바로 아래에 있을 수 있다. 정리는 지금처럼 이름을 알려 주고 멈춘다.

- 백업은 `.masc` 밖에 둔다. 백업에는 `.masc` 의 기록이 그대로 들어 있어 도구 결과를 가리킬 수 있다. 코드가 안전하다고 대신 말하지 않는다.
- Lane Add-on 의 상태는 `lane-addons` 아래 정해진 자리에 둔다. 그 자리는 이미 분류돼 있다.
- 운영자가 무시할 이름을 적는 설정은 만들지 않는다. 옮기면 되는 일에 상태를 더하지 않는다.

### 2.5 자유 글을 담는 저장소는 글에서 주소를 찾지 않는다

`In_scope Tree` 로 읽는 기록에서 결과 표시처럼 시작하는 글이 중간에 잘려 있으면 검사 전체가 실패하고 아무것도 지우지 않는다. 모델이나 도구가 쓴 글이 그런 모양이면 사람이 치울 때까지 정리가 멈춘다.

- 주소를 담는 칸이 없는 저장소는 읽지 않는다. `panel` 이 그렇다.
- 주소를 담는 칸이 정해진 저장소는 그 칸만 읽는다. 검증 요청 기록(`Request_records`)이 이미 그렇게 한다.
- `mcp-tasks` 의 답은 도구마다 모양이 다르다. 1단계에서는 `Tree` 로 읽는다. 답에서 주소를 담는 칸을 정하는 일은 3단계와 함께 한다.

## 3. 단계

| 단계 | 바뀌는 것 | 끝난 것을 아는 방법 |
|---|---|---|
| 1 | 빠진 아홉 개를 목록에 넣는다 | 끝난 MCP 요청이 있는 폴더에서 묵은 결과는 지울 수 있게 되고, 요청의 답이 가리키는 결과는 남는다 |
| 2 | `Masc_entry` 를 만들고 이름 129개와 그것을 쓰는 파일 98개를 옮긴다. 분류를 `match` 로 바꾼다 | 이름 하나를 타입에 넣고 분류를 빼면 CI 의 타입 검사가 실패한다 |
| 3 | `masc_dir_from_base_path` 가 추상 타입을 돌려준다(117개 파일, 179곳) | 문자열로 잇는 코드가 컴파일되지 않는다 |

2단계와 3단계는 파일을 많이 건드려서 따로 올린다. 3단계가 끝나기 전에는 경로를 문자열로 이은 새 이름이 또 빠질 수 있다.

## 4. 고르지 않은 것

- **소스에서 문자열을 찾는 검사.** 경로를 만드는 모양이 여럿이라 놓친다(1절의 `~root`). 타입이 할 일을 문자열 비교로 흉내 낸다.
- **모르는 폴더를 통째로 읽어 결과 주소를 찾기.** 날짜별 저장소 안의 낯선 파일에는 이미 이렇게 한다(`stored_digests_in`). 폴더에는 쓰지 않는다. SQLite 는 긴 값을 여러 페이지에 나눠 담을 수 있고, 압축 파일에서는 주소가 보이지 않는다. 못 본 주소가 있으면 쓰는 결과를 지운다.
- **모르는 이름을 무시하고 지우기.** 같은 까닭이다.
