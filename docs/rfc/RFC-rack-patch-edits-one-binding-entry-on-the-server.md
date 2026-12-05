---
rfc: "rack-patch-edits-one-binding-entry-on-the-server"
title: "A Rack Patch Edits One Binding Entry on the Server"
status: Draft
created: 2026-12-06
updated: 2026-12-06
author: vincent
related: ["lane-declaration-operator-authority", "#57275"]
---

# RFC rack-patch-edits-one-binding-entry-on-the-server: 랙의 패치는 서버가 binding 항목 하나를 고쳐서 잇는다

## 0. 요약

랙에서 모듈 B 를 모듈 A 의 출력에 이으려면 B 선언의 `[[binding.sources]]` 에 항목 하나를 넣어야 한다.
지금 선언을 쓰는 길은 글 전체를 보내는 저장 하나다(#57275). Dashboard 에는 TOML 문법이 없다.

이 RFC 는 서버에 「binding 항목 하나를 넣거나 빼는」 길 하나를 더하자고 한다.

- 서버가 지금 선언 글을 읽고, 이미 있는 줄 편집기로 항목 하나만 고친다. 주석과 다른 줄은 바이트 그대로 남는다.
- 고친 글은 기존 저장과 같은 권한 확인, 같은 검증, 같은 revision 확인을 지나 쓰인다.
- 새 검증 규칙은 없다. 올바른 선언이 무엇인지는 지금처럼 선언 loader 가 정한다.

첫 구현은 `lane_output` 을 잇고 빼는 것까지다. 기록 읽기(`binding.records`)는 같은 길의 다음 조각이다(§5).

## 1. 지금 동작

코드는 origin/main `14f9320fc0d` 에서 읽었다.

1. 선언 저장은 `POST /api/v1/lane-addons/declaration` 하나다(`lib/server/server_routes_http_routes_lane_addons.ml:809`, `CanAdmin`).
   본문은 `{file_name, source_text, expected_source_revision}` 이고, revision 은 글 전체의 SHA-256 이다.
2. 저장은 `Lane_addon_runtime.save_declaration`(`lib/lane_addon/lane_addon_runtime.ml:3951`)이 설정 mutex 안에서 한다.
   지금 문서를 읽고, 호출자가 그 파일을 고칠 수 있는지 보고, `Lane_addon_declaration.write`(`lib/lane_addon/lane_addon_declaration.ml:150-184`)로 넘긴다.
3. `write` 는 revision 이 다르면 409 `revision_conflict` 와 지금 문서를 돌려준다. loader 가 후보 글에서 문제를 찾으면 400 `invalid_declaration` 이고 아무것도 쓰지 않는다.
4. binding 의 입력 종류는 `Lane_addon_sources.source` 여섯 가지다(`lib/lane_addon/lane_addon_sources.mli:8`). `lane_output` 은 `installation_id` 와 선택 값 `output_id` 를 갖는다.
5. 연결이 실제로 이어지는지는 저장이 아니라 reconcile 이 정한다. 생산자가 없으면 「upstream installation is unavailable」(`lane_addon_runtime.ml:4766`), 돌아서 자기에게 닿으면 「Lane output connection cycle」(`:4760`)을 선언의 이슈로 남긴다.
6. 서버에는 주석을 보존하는 TOML 줄 편집기가 있다(`lib/toml_line_editor/toml_line_editor.mli`).
   - `upsert_table_array_entry`(`:183`)는 `[[path]]` 항목 가운데 id 가 같은 것의 필드만 고치고, 없으면 마지막 항목 뒤에 붙인다.
   - `remove_table_array_entry`(`:218`)는 그 항목의 머리줄과 몸만 지운다. 머리줄 위 주석은 남긴다.
   - 같은 경로가 inline 키나 보통 표로 이미 있으면 `entry_error`(`:159`)로 거절하고 아무것도 바꾸지 않는다.
   - runtime.toml 의 lane 편집(`lib/runtime/runtime_lane_edit.ml`)이 이 편집기를 쓴다.
7. Dashboard 는 선언 글을 스스로 고친다. 켜고 끄기는 `withEnabled`(`dashboard/src/workspaces/runtime/addon-declaration.ts:144`)가 맨 위 `enabled` 한 줄을 정규식으로 찾아 바꾼다.
   이 한 줄을 위해 표 머리줄 판정, 열린 배열 따라가기, 여러 줄 문자열 거절, BOM 처리가 그 파일에 들어 있다. 서버 편집기의 `edit_root_bool`(`:117`)이 같은 일을 문법으로 한다.
8. 랙은 연결을 worker 의 `binding` JSON 에서 읽어 선으로 그린다(`dashboard/src/workspaces/runtime/addon-rack.ts:207`). 고치는 조작은 없다.
9. loader 는 `binding.sources` 가 배열이 아니면 선언을 거절한다(`lib/lane_addon/lane_addon_sources.ml:138-145`). 키가 없는 것도 거절이다.

## 2. 실측

2026-12-06 에 운영 설치 하나를 읽기만 해서 셌다.

| 값 | 측정 |
|---|---:|
| 선언 파일 | 13 |
| `[binding]` 아래 `sources = []` 로 적은 선언 | 9 |
| `[[binding.sources]]` 표 배열로 적은 선언 | 4 (`lane_output` 2, `snapshot_file` 2) |
| 값이 든 inline 배열(`sources = [{…}]`)로 적은 선언 | 0 |
| `[[binding.records]]` 가 든 선언 | 1 (항목 4개, 문자열 배열 필드 있음) |
| 주석이 가장 많은 선언의 주석 줄 | 24 |

저장소 예제(`docs/examples/lane-addons/`) 16개 가운데 4개가 `sources = []`, 11개가 표 배열이다.

같은 날 운영 Dashboard 에서 선언 하나로 저장과 켜고 끄기를 왕복했다.

- 주석 한 줄을 붙여 저장하면 서버가 답한 source revision 이 파일의 SHA-256 과 같았다.
- 주석만 바뀐 저장은 desired revision 을 바꾸지 않았다. worker 입력이 같으면 worker 는 다시 뜨지 않는다.
- 원래 글로 다시 저장한 파일은 처음과 바이트까지 같았다.

읽을 수 있는 것은 둘이다. 빈 `sources = []` 는 흔해서 편집 길이 다뤄야 한다. 운영 선언에는 운영자 주석이 많아서 표를 통째로 다시 쓰는 방식은 그것을 지운다.

## 3. 제안

### 3.1 길 하나

`POST /api/v1/lane-addons/declaration/binding` 을 더한다. 권한은 선언 저장과 같은 `CanAdmin` 이다.

잇기:

```json
{
  "file_name": "consumer.toml",
  "expected_source_revision": "<64 hex>",
  "change": {
    "kind": "put_source",
    "source_id": "first-output",
    "fields": {
      "kind": "lane_output",
      "installation_id": "producer",
      "output_id": "hello",
      "selection": "latest_completed"
    }
  }
}
```

빼기:

```json
{
  "file_name": "consumer.toml",
  "expected_source_revision": "<64 hex>",
  "change": { "kind": "remove_source", "source_id": "first-output" }
}
```

- `change` 는 닫힌 variant 다. 모르는 `kind` 와 모르는 최상위 필드는 400 `invalid_request` 다.
- `fields` 의 값은 문자열, 정수, 실수, 불리언, `null` 만 받는다. `null` 은 그 필드를 항목에서 지운다(`output_id` 를 지우면 출력 전체를 읽는다). 배열과 객체는 400 `invalid_request` 다.
- 답은 선언 저장과 같은 영수증이다(`document`, `state`, `durability`). 화면은 그 문서로 카드를 다시 그린다.

### 3.2 서버가 하는 일

설정 mutex 안에서 차례로 한다.

1. 지금 문서를 읽고, 저장과 같은 함수로 호출자가 그 파일을 고칠 수 있는지 본다.
2. `expected_source_revision` 이 지금 revision 과 다르면 409 `revision_conflict` 와 지금 문서를 돌려준다.
3. 글을 고친다.
   - `[binding]` 아래 `sources` 가 빈 inline 배열이면 그 줄을 지우고 표 배열로 쓴다.
   - `put_source` 는 `upsert_table_array_entry ~path:"binding.sources" ~id_key:"source_id"` 다.
   - `remove_source` 는 `table_array_entry_ids` 에 그 id 가 없으면 404 다. 있으면 `remove_table_array_entry` 다. 마지막 항목이 빠지면 `[binding]` 에 `sources = []` 를 쓴다. 키가 사라지면 loader 가 선언을 거절하기 때문이다(§1.9).
   - 편집기가 거절하면(값이 든 inline 배열, 같은 경로의 보통 표, 닫히지 않은 값) `uneditable_form` 으로 답하고 아무것도 쓰지 않는다. 화면은 이때 선언 글 편집기를 연다.
4. 고친 글과 원래 글을 각각 loader 로 읽어 `binding.sources` 를 견준다. 요청한 항목 하나만 달라야 한다. 다르면 500 이고 아무것도 쓰지 않는다. 편집기 결함이 선언을 조용히 바꾸는 일을 여기서 막는다.
5. 고친 글을 기존 `Lane_addon_declaration.write` 에 `Save expected` 로 넘긴다. loader 검증, 중복 id, 운영자 표시 줄 규칙, 원자적 교체, durability 영수증이 저장과 같다.

오류 코드는 저장의 다섯에 `uneditable_form` 하나를 더한다. HTTP 상태는 422 를 제안한다.

### 3.3 랙이 하는 일

- 후보는 같은 묶음(`run_id`)에서 worker 가 돌고 있는 모듈의 출력 포트다. 서버가 이미 주는 `outputs` 를 쓴다.
- 선을 이으면 이 길을 부르고, 답으로 온 문서로 카드와 랙을 다시 읽는다.
- 서버가 거절하면 그 문장을 그대로 보인다. 패키지의 `binding_schema` 가 입력을 받지 않는 모듈은 loader 가 거절한다. Dashboard 에 두 번째 검증기를 두지 않는다.

### 3.4 고른 이유와 다른 길

| 길 | 장점 | 단점 |
|---|---|---|
| **서버가 항목 하나를 고침(이 RFC)** | TOML 문법을 아는 곳이 서버 편집기 하나다. 주석과 순서가 남는다. 검증은 기존 저장 그대로다 | HTTP 길과 오류 코드가 하나씩 는다. 빈 inline 배열을 표 배열로 바꾸는 처리를 더해야 한다 |
| Dashboard 가 글을 고쳐 기존 저장으로 보냄 | 서버 변경이 없다 | 브라우저에 표 배열 문법을 다시 구현한다. `enabled` 한 줄에도 머리줄 판정·열린 배열·BOM 처리가 필요했다(§1.7). 항목을 지우려면 항목의 끝과 주석의 주인을 판정해야 한다 |
| binding 전체를 JSON 으로 받아 서버가 다시 씀 | 요청이 단순하다 | binding 표의 주석과 순서가 사라진다(§2) |
| 선언 글 편집기만 씀 | 할 일이 없다 | 랙에서 잇는 조작이 없다. #57275 의 닫는 조건을 못 채운다 |

### 3.5 바꾸지 않는 것

- 연결 규칙은 reconcile 의 것이다. 이 길은 없는 생산자나 다른 묶음의 생산자를 거절하지 않는다. 저장도 거절하지 않는다. 그런 선언은 지금처럼 이슈가 달린다.
- worker 가 다시 뜨는 규칙. desired revision 이 바뀌면 다시 뜬다.
- 운영자 표시(`operator_authority = true`) 규칙과 Keeper 의 선언 저장 도구(`masc_lane_declaration_save`).
- 선언 저장 길. 글 전체를 고치는 일은 계속 그 길로 한다.

## 4. 확인 방법

- 편집은 글을 받아 글을 내는 순수 함수로 두고 fixture 로 시험한다.
  - `sources = []`, 주석이 달린 표 배열, `[binding]` 머리줄이 없는 파일, 마지막 항목 빼기.
  - 같은 id 가 두 번 든 파일, CRLF 와 BOM, 값이 든 inline 배열(거절), 닫히지 않은 값(거절).
  - fixture 마다 둘을 본다. loader 로 읽은 `binding.sources` 가 요청한 항목 하나만 다르다. 건드리지 않은 줄이 바이트 그대로다.
- HTTP 시험. revision 이 다르면 409 와 지금 문서, 없는 id 를 빼면 404, 배열 값 필드는 400 이다. 운영자 표시 파일에 대한 Keeper·무인증 호출은 저장과 같은 답을 받는다.
- 화면. Dashboard 화면 시험을 두고, 이 길이 든 빌드가 운영에 오른 뒤 같은 origin 에서 선언 둘로 잇기와 빼기를 왕복한다. 개발 origin 의 POST 는 서버가 403 으로 막는다.
- #57275 는 새 선언 쓰기(4층)까지 있어야 닫힌다. 이 RFC 는 닫는 조건의 「다른 모듈의 출력에 잇기」를 연다.

## 5. 이 RFC 밖

- 기록 읽기. 같은 길에 `put_record` 와 `remove_record` 를 더한다. `binding.records` 항목에는 문자열 배열 필드가 있어서 편집기의 값 타입(`:130`)에 문자열 배열을 먼저 더해야 한다. 운영자 표시가 있어야 붙는 규칙은 그대로다.
- 켜고 끄기를 이 길로 옮기는 일. 옮기면 Dashboard 의 TOML 처리 코드(§1.7)를 지울 수 있다.
- 쓰지 않고 고친 글만 받아 보는 미리보기.
- Keeper 가 MCP 도구로 같은 편집을 하는 일.
- 출력이 Keeper 를 깨우는 패치. #57275 의 「따로 다룰 것」에 있다.

## 6. 정할 것

1. 첫 구현 범위. `lane_output` 잇기와 빼기만 하고 기록 읽기는 다음 조각으로 미루는 쪽을 권한다. 기록은 편집기의 값 타입부터 넓혀야 한다.
2. 미리보기. 첫 구현에는 넣지 않는 쪽을 권한다. 랙은 이미 「이으면 생기는 일」을 보여 주고, 저장은 revision 으로 되돌릴 수 있다.
