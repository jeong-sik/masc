---
rfc: "rack-patch-edits-one-binding-entry-on-the-server"
title: "A Rack Patch Edits One Binding Entry on the Server"
status: Active
created: 2026-12-06
updated: 2026-12-06
author: vincent
related: ["lane-declaration-operator-authority", "#57275"]
---

# RFC rack-patch-edits-one-binding-entry-on-the-server: 랙의 패치는 서버가 선언 글의 binding 항목 하나를 고쳐 준다

## 0. 요약

랙에서 모듈 B 를 모듈 A 의 출력에 이으려면 B 선언의 `[[binding.sources]]` 에 항목 하나를 넣어야 한다.
지금 선언을 쓰는 길은 글 전체를 보내는 저장 하나다(#57275). Dashboard 에는 TOML 문법이 없다.

이 RFC 는 서버에 둘을 더하자고 한다.

- **고친 글을 돌려주는 길 하나.** 선언 글과 「항목 하나를 넣어라, 바꿔라, 빼라」는 요청을 받아, 그 항목만 고친 글을 돌려준다. 파일을 읽지도 쓰지도 않는다.
- **선언 문서에 loader 가 읽은 `run_id` 와 `binding`.** 화면이 파일에 적힌 묶음과 입력을 TOML 을 읽지 않고 안다.

저장은 지금 있는 저장 길로 한다. 권한 확인, 검증, revision 확인, 소유 기록은 한 줄도 바뀌지 않는다.
편집은 서버에 이미 있는 줄 편집기로 한다. 주석과 다른 줄은 그대로 남는다.

## 1. 지금 동작

코드는 origin/main `14f9320fc0d` 에서 읽었다.

### 1.1 저장

1. 선언 저장은 `POST /api/v1/lane-addons/declaration` 하나다(`lib/server/server_routes_http_routes_lane_addons.ml:809`, `CanAdmin`).
   본문은 `{mode, file_name, source_text, expected_source_revision}` 이다. `mode = "save"` 는 revision 이 있어야 하고, revision 은 글 전체의 SHA-256 이다(`lib/lane_addon/lane_addon_declaration.ml:47-57`).
2. 답은 `document`, `write.state`, `write.durability`, `write.detail`, `application` 이다(`lane_addon_declaration.ml:25-31`).
   `document` 에는 파일 이름과 경로, 글, 두 revision, 검증 문장만 있다(`:18-22`). Keeper 도구 `masc_lane_declaration_read` 와 `masc_lane_declaration_save` 도 같은 문서를 답한다(`lib/tool_misc.ml:254`, `:255-279`).
3. `Lane_addon_declaration.write`(`:150-184`)가 하는 일은 셋이다. revision 이 다르면 409, loader 가 후보 글을 거절하면 400, 통과하면 파일을 원자적으로 바꾼다.
4. 권한은 그 바깥 `Lane_addon_runtime.save_declaration`(`lib/lane_addon/lane_addon_runtime.ml:3951-4050`)에 있다.
   - 설정 mutex 를 잡는다(`:3957`).
   - 지금 문서를 호출자가 고칠 수 있는지 본다.
   - Keeper·무인증 호출이면 후보 글의 기록 grant, binding 읽기 범위, 선언 권한을 본다(`:3980-4015`). 운영자 호출은 이 검사를 건너뛴다(`:3981`).
   - 쓰기 앞뒤로 문서 소유 기록을 준비하고 확정하거나 거둔다(`:4018-4047`).
   - 쓴 문서를 다시 확인하고 reconcile 을 깨운다(`:4048-4049`).

### 1.2 연결 규칙

1. binding 의 입력 종류는 `Lane_addon_sources.source` 여섯 가지다(`lib/lane_addon/lane_addon_sources.mli:8`).
   `lane_output` 은 `installation_id`, 선택 값 `output_id`, 필수 값 `selection = "latest_completed"` 를 갖고, 그 밖의 필드는 거절된다(`lib/lane_addon/lane_addon_sources.ml:94-106`).
2. loader 는 `binding` 이 표가 아니면 선언을 거절한다(`lib/lane_addon/lane_addon_config.ml:242`). `binding.sources` 가 배열이 아니어도 거절하고, 키가 없는 것도 거절이다(`lane_addon_sources.ml:138-145`). 한 binding 안의 `source_id` 는 서로 달라야 한다(`:249`).
3. 패키지에 `binding_schema` 가 없으면 loader 는 binding 모양을 더 보지 않는다(`lane_addon_config.ml:251-252`). 저장소 `addons/` 의 패키지 manifest 18개 가운데 5개에 schema 가 없다.
4. 운영자 저장은 연결을 보지 않는다. 연결은 reconcile 이 정한다. binding 을 고치면 선언의 revision 이 바뀐다.
   - 그 revision 의 기록이 없으면 reconcile 은 선언의 읽기 범위를 생산자 선언에서 구한다(`lane_addon_runtime.ml:5030-5057`). 그 id 의 읽히는 선언이 없으면 「upstream installation is unavailable」(`:4766`)이, 선언끼리 돌면 「Lane output connection cycle」(`:4760`)이 선언의 이슈가 된다. 두 경우 모두 적용 중이던 옛 worker 는 그대로 남는다(`:5082`).
   - 넣었다 빼서 예전 revision 으로 돌아가고 그 revision 의 기록이 남아 있으면, 읽기 범위는 그 기록에서 온다. 이때는 생산자 선언이 없어도 이슈가 없다. worker 는 붙고 그 입력의 coverage 만 빈다.
   - 생산자가 다른 묶음에 있거나 멈추는 중일 때도 worker 는 붙고 그 입력의 coverage 만 빈다(`:758-759`).

### 1.3 줄 편집기

서버에는 주석을 보존하는 TOML 줄 편집기가 있다(`lib/toml_line_editor/toml_line_editor.mli`).

1. `upsert_table_array_entry`(`:183`)는 `[[path]]` 항목 가운데 id 가 같은 것의 적힌 필드만 고치고, 없으면 마지막 항목 뒤에 붙인다. `remove_table_array_entry`(`:218`)는 그 항목의 머리줄과 몸만 지운다.
2. 같은 id 가 둘이면 둘 다 고치고 둘 다 지운다(`:213`, `:235`).
3. 거절하는 경우는 좁다. `[path]` 머리줄이 있거나 `[parent]` 머리줄 아래에 그 키가 있을 때뿐이다(`lib/toml_line_editor/toml_line_editor.ml:1441-1453`). 맨 위 dotted 키(`binding.sources = []`)와 inline 표(`binding = { … }`)에서는 `Ok` 를 내고, 그 결과는 읽히지 않는 글이다.
4. 읽히는 틀린 글도 낸다. 마지막 항목의 하위 표(`[binding.sources.extra]`)가 다른 표 뒤에 떨어져 있는 글에 항목을 붙이면, 그 하위 표는 새 항목의 것으로 읽힌다(§2).
5. 표 배열 항목 함수를 쓰는 운영 코드는 `lib/voice_setup/voice_setup.ml:119,137` 뿐이다. 거기서는 빈 inline 배열을 만나면 바꾸지 않고 거절한다. 빈 배열을 표 배열로 바꾸는 선례는 없다.
6. 결과를 parse 로 확인하는 선례는 있다. `edit_nested_scalar` 는 원래 문서에 요청만 적용한 기대 문서를 만들고, 고친 글을 읽은 문서가 그것과 같을 때만 답한다(`toml_line_editor.ml:1096-1114`).

### 1.4 Dashboard

1. 켜고 끄기는 `withEnabled`(`dashboard/src/workspaces/runtime/addon-declaration.ts:144`)가 선언 글의 맨 위 `enabled` 한 줄을 정규식으로 찾아 바꾼다.
   이 한 줄을 위해 표 머리줄 판정, 열린 배열 따라가기, 여러 줄 문자열 거절, BOM 처리가 그 파일에 들어 있다.
2. 랙은 모듈의 묶음과 연결을 worker 기록에서만 읽는다(`dashboard/src/workspaces/runtime/addon-rack.ts:207`, `:310-311`). 선언 목록 항목에는 `run_id` 도 binding 도 없다.
   지금 desired revision 의 worker 기록이 없는 모듈은 묶음에서 빠지고(`:376-386`, `:401`) 「연결 모름」이 된다(`dashboard/src/workspaces/runtime/addon-rack-view.ts:175`). 입력 연결이 틀려서 worker 가 뜨지 못한 선언이 여기에 든다.

## 2. 실측

2026-12-06 에 운영 설치 하나를 읽기만 해서 셌다.

| 값 | 측정 |
|---|---:|
| 선언 파일 | 13 |
| `[binding]` 아래 `sources = []` 로 적은 선언 | 9 |
| `[[binding.sources]]` 표 배열로 적은 선언 | 4 (`lane_output` 2, `snapshot_file` 2) |
| 값이 든 inline 배열, dotted 키, inline 표로 적은 선언 | 0 |
| `[[binding.records]]` 가 든 선언 | 1 (항목 4개, 문자열 배열 필드 있음) |
| 주석이 가장 많은 선언의 주석 줄 | 24 |
| CRLF, BOM, 끝 개행 없는 선언 | 0 |

저장소 예제(`docs/examples/lane-addons/` 바로 아래) 15개 가운데 4개가 `sources = []`, 11개가 표 배열이다.

같은 날 운영 Dashboard 에서 선언 하나로 저장과 켜고 끄기를 왕복했다.

- 주석 한 줄을 붙여 저장하면 서버가 답한 source revision 이 파일의 SHA-256 과 같았다.
- 주석만 바뀐 저장은 desired revision 을 바꾸지 않았다.
- 원래 글로 다시 저장한 파일은 처음과 바이트까지 같았다.

§3 의 편집을 시제품으로 돌려 봤다. 저장소의 줄 편집기 소스를 그대로 링크했고, parse 는 loader 와 같은 `Otoml.Parser.from_string_result` 다. 시제품과 출력은 PR 본문에 둔다.

| 입력 | 결과 |
|---|---|
| 운영 선언 13개에 `lane_output` 항목 넣기 | 13개 모두 됨. 여섯 줄이 늘고, `sources = []` 줄을 뺀 다른 줄은 같은 순서로 그대로 |
| 그 13개에서 방금 넣은 항목 빼기 | 13개 모두 됨. 읽은 문서는 13개 모두 원래와 같음 |
| 넣고 뺀 글이 원래와 바이트까지 같은가 | 표 배열로 적었던 4개만 같음. `sources = []` 였던 9개는 빈 배열의 자리와 모양이 달라짐 |
| §3.2 의 네 조건에 어긋나는 모양 11가지 | 모두 「못 고침」으로 거절 |
| 네 조건은 지나지만 줄 편집기가 틀린 글을 내는 모양 3가지 | 고친 뒤의 비교가 모두 거절. 그중 하나는 줄 편집기만 쓰면 읽히는 글이 나오고 하위 표의 주인이 바뀜 |
| 다른 종류의 항목 바꾸기(`snapshot_file` → `lane_output`) | 됨. 옛 `path` 줄이 사라짐 |
| 같은 값으로 바꾸기 | 글이 바이트 그대로 |

독립 리뷰가 같은 편집 함수에 반례 글 159개를 넣고, 결과를 loader 의 parser 와 TOML 1.0 엄격 파서(Python `tomllib`)로 각각 읽었다.
「됨」인데 요청이 채워지지 않은 사례, 다른 표의 값을 바꾼 사례, 옳은 글에서 틀린 글을 만든 사례는 모두 0건이었다.

## 3. 제안

### 3.1 고친 글을 돌려주는 길

`POST /api/v1/lane-addons/declaration/edit` 을 더한다. 권한은 선언 읽기·저장과 같은 `CanAdmin` 이다.
이 길은 글을 받아 글을 낸다. 파일을 읽지 않고, 쓰지 않고, 설정 mutex 를 잡지 않는다.

넣기:

```json
{
  "source_text": "<선언 글 전체>",
  "change": {
    "kind": "add_source",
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

바꾸기는 `"kind": "replace_source"` 에 같은 모양이다. 빼기:

```json
{
  "source_text": "<선언 글 전체>",
  "change": { "kind": "remove_source", "source_id": "first-output" }
}
```

답은 `{"source_text": "<고친 글>"}` 이다. 거절은 넷이다.

| 상태 | `code` | 언제 |
|---|---|---|
| 400 | `invalid_request` | 모르는 `kind`. 본문과 `change` 의 모르는 키, 중복 키. `fields` 안의 `source_id`. 문자열·정수·실수·불리언이 아닌 필드 값 |
| 404 | `no_such_source` | 글에 없는 `source_id` 를 바꾸거나 빼라는 요청 |
| 409 | `source_exists` | 글에 이미 있는 `source_id` 를 넣으라는 요청 |
| 422 | `uneditable_form` | 글이 §3.2 의 조건에 어긋나거나, 고친 뒤의 비교에서 걸림. 문장이 어느 쪽인지 말한다 |

- `change` 는 닫힌 variant 다. 넣기와 바꾸기를 나눠서, 있는 입력을 실수로 덮는 요청이 표현되지 않게 한다.
- 글의 모양 판정(422)이 409 와 404 보다 먼저다. 못 고치는 글에는 그 id 가 있든 없든 422 로 답한다.
- `fields` 의 키와 `source_id` 의 값은 이 길이 고르지 않는다. 무엇이 옳은지는 저장할 때 loader 가 정한다.
- 오류 타입은 이 길의 것이다. 선언 저장의 오류 코드 다섯은 그대로다.
- 편집은 저장의 loader 일처럼 system thread 로 넘겨 돈다(`lane_addon_runtime.ml:332`). 글 크기는 같은 글을 받는 저장 길의 본문 한도를 그대로 쓴다. 새 한도를 두지 않는다.

### 3.2 고치는 글과 거절하는 글

네 조건을 모두 채운 글만 고친다. 하나라도 어긋나면 `uneditable_form` 이고, 화면은 선언 글 편집기를 연다.

1. loader 의 parser 로 읽히고, 열린 채 끝나는 값이 없다.
2. 첫 머리줄 앞에, 키 경로의 첫 조각이 `binding` 인 키가 없다. dotted 키와 inline 표가 여기서 걸린다.
3. `binding` 이 없거나 표다. `binding.sources` 는 없거나, 빈 배열이거나, 모든 항목이 `[[binding.sources]]` 머리줄로 적혀 있다. 값이 든 inline 배열과 `[binding.sources]` 표가 여기서 걸린다.
4. 항목마다 한 줄 문자열 `source_id` 가 있고 서로 다르다.

판정 기준은 loader 의 parser 다. 받은 글이 TOML 1.0 으로 옳은지는 따로 보지 않는다. 이 판정은 편집기가 내는 오류에 기대지 않는다(§1.3 의 3).

**고친 뒤에 한 번 더 본다.** 원래 문서에 요청만 적용한 기대 문서를 만들고, 고친 글을 같은 parser 로 읽은 문서 전체가 그것과 같아야 한다. 다르면 `uneditable_form` 이고 글을 내지 않는다. `edit_nested_scalar` 와 같은 방식이다(§1.3 의 6).

- 「같다」는 이렇게 정한다. 표의 키 순서는 보지 않는다. 배열과 표 배열, 표와 inline 표는 같은 종류로 본다. 값은 종류와 값으로 견주고, 날짜와 시각도 값으로 견준다.
- 네 조건을 지나고 이 비교에서만 걸리는 모양이 있다. 줄 편집기가 항목의 하위 표를 모르기 때문이다(§1.3 의 4).
  - 마지막 항목의 하위 표가 다른 표 뒤에 떨어져 있는 글에 넣기, 그 글에서 마지막 항목 빼기.
  - 하위 표, 중첩된 표 배열, dotted 키 필드가 있는 항목 바꾸기.
  - 하위 표와 이름이 같은 필드를 넣는 요청.
- 하위 표와 상관없이 걸리는 모양도 하나 있다. 제어 문자 바로 뒤에 16진 글자 넷이 오는 문자열 값이다. 편집기가 적은 escape 를 loader 의 parser 가 더 길게 읽는다.

받은 글을 바이트 그대로 돌려주는 경우는 하나다. 바꾸라는 항목이 이미 같은 값일 때다.

### 3.3 넣기, 바꾸기, 빼기의 뜻

- **넣기**는 마지막 항목 뒤에 새 항목을 붙인다. 항목이 하나도 없으면 빈 `sources` 키를 지우고 파일 끝에 붙인다.
- **바꾸기는 항목 교체다.** 답으로 나온 글에서 그 id 의 항목은 `source_id` 와 요청의 `fields` 만 갖는다. 요청에 없는 옛 필드 줄은 지운다. 선을 다른 생산자로 옮기는 일은 바꾸기 한 번이다.
- **빼기**는 그 항목의 머리줄과 몸을 지운다. 마지막 항목이 빠지면 `[binding]` 에 빈 `sources` 배열을 쓴다. 키가 사라지면 loader 가 선언을 거절하기 때문이다(§1.2 의 2).

글에 남는 흔적은 이렇다(§2 의 시제품).

- 건드리지 않은 줄은 같은 순서로 그대로 남는다.
- `sources = []` 줄은 그 줄 끝의 주석과 같이 지워진다. 그 위의 주석 줄은 남는다.
- 넣고 빼면 뜻은 원래와 같다. 글은 `sources = []` 로 적었던 선언에서 달라진다. 빈 배열이 두 줄로, `[binding]` 표의 마지막 값 아래에 적힌다. `[binding]` 머리줄이 없던 글에는 파일 끝에 머리줄이 새로 붙는다.
- 값을 바꾼 줄의 끝 주석은 남는다. 옮긴 선에 옛 설명이 붙어 있을 수 있다. 지운 필드 줄의 끝 주석은 같이 사라진다.
- 뺀 항목의 머리줄 위 주석은 남는다.
- 새 항목과 앞 항목 사이에 빈 줄이 없을 수 있다.
- 끝 개행이 없던 글에는 끝 개행이 붙는다. CRLF 글에는 새 줄이 LF 로 들어가고, 그 글은 읽힌다.

### 3.4 선언 문서에 loader 가 읽은 묶음과 binding

선언 문서(`document`)에 `run_id` 와 `binding` 을 더한다. loader 가 그 글에서 읽은 값이다.
loader 가 선언을 거절하면 둘 다 `null` 이다. `desired_revision` 이 `null` 인 때와 같다.

- `GET /api/v1/lane-addons/declaration` 의 답, 저장 영수증, Keeper 도구 둘(§1.1 의 2)이 같은 문서를 쓴다. 넷 다 필드 둘이 는다. 동작은 바뀌지 않는다.
- `binding` 은 worker 기록의 것과 같은 모양이라 화면은 같은 해석 코드를 쓴다.
- 이 문서를 받는 호출자는 이미 글 전체를 받는다. 새로 드러나는 것이 없다.

### 3.5 랙이 하는 일

1. 고른 모듈의 묶음과 파일 입력은 선언 문서에서 읽는다. worker 기록이 없는 모듈도 그래서 이을 수 있다(§1.4 의 2).
   문서의 `binding` 이 `null` 이면 잇기와 빼기를 내놓지 않고 선언 글 편집기를 연다.
2. 후보는 그 묶음(`run_id`)에서 worker 가 도는 모듈의 출력 포트다. 서버가 이미 주는 `outputs` 를 쓴다.
3. 새 선의 `source_id` 는 랙이 `<생산자 id>-<출력 이름>` 으로 채워 두고 사람이 고칠 수 있다. 이미 있는 id 면 서버가 409 로 거절한다. 선을 옮길 때는 있는 id 로 바꾸기를 보낸다.
4. 선을 이으면 세 요청을 차례로 보낸다. 선언 문서 읽기, 고친 글 받기, 기존 저장(`mode = "save"`, 방금 읽은 revision).
5. 저장이 409 면 사유를 보이고 문서를 다시 읽는다. 스스로 다시 보내지 않는다.
6. 그 모듈의 선언 글에 저장하지 않은 편집이 열려 있으면 잇기와 빼기를 막는다. 켜고 끄기가 이미 그렇게 한다(`dashboard/src/workspaces/runtime/addon-declaration-card.ts:173`).
7. 모듈 상세는 파일의 입력(문서의 `binding`)과 worker 의 입력(worker 기록)을 둘 다 읽는다. 맞추는 기준은 항목 전체다. `source_id` 만 같고 값이 다르면 다른 입력이다.
   - 둘 다에 있는 입력은 지금처럼 선으로 그린다.
   - 파일에만 있는 입력은 「서버 반영 대기」로 보인다. 선언에 이슈가 있으면 그 문장과 같이 보인다. 여기서 뺄 수 있다.
   - worker 에만 있는 입력은 「파일에서 빠짐 · 서버 반영 대기」로 보인다. 빼기를 내놓지 않는다. 파일에 없는 항목이라 서버가 404 로 답한다.
   - reconcile 이 연결을 거절하면 옛 worker 가 남는다(§1.2 의 4). 방금 넣은 입력은 둘째 줄에서 보이고 빠진다.
8. 서버가 거절하면 그 문장을 그대로 보인다. Dashboard 에 두 번째 검증기를 두지 않는다.
   - `binding_schema` 가 없는 패키지는 무엇이든 받는다(§1.2 의 3). 랙은 막지 않는다.
   - `sources` 에 `minItems: 1` 을 건 패키지는 마지막 입력을 빼면 저장이 400 이다. `source_id` 를 정해 둔 패키지는 다른 id 를 넣으면 저장이 400 이다.

### 3.6 고른 이유와 다른 길

| 길 | 장점 | 단점 |
|---|---|---|
| **서버가 고친 글을 돌려주고 저장은 기존 길(이 RFC)** | TOML 문법을 아는 곳이 서버 편집기 하나다. 저장의 권한·잠금·소유 기록이 바뀌지 않는다. 글을 받아 글을 내는 함수라 fixture 로 시험한다 | 요청이 셋이다. 그 사이 파일이 바뀌면 409 를 받고 다시 한다 |
| 서버가 한 요청으로 고치고 씀 | 요청이 하나다 | 저장의 권한 로직(§1.1 의 4)을 다시 지나야 한다. 설정 mutex 는 다시 잡을 수 없어 `save_declaration` 을 그 안에서 부르지 못하고, 쓰기 요청 타입은 `private` 다. 저장 함수의 몸을 쪼개야 한다 |
| Dashboard 가 글을 고쳐 기존 저장으로 보냄 | 서버 변경이 없다 | 브라우저에 표 배열 문법을 다시 구현한다. `enabled` 한 줄에도 장치 넷이 필요했다(§1.4 의 1). 항목을 지우려면 항목의 끝과 주석의 주인을 판정해야 한다 |
| binding 전체를 JSON 으로 받아 서버가 다시 씀 | 요청이 단순하다 | binding 표의 주석과 순서가 사라진다(§2) |
| 선언 글 편집기만 씀 | 할 일이 없다 | 랙에서 잇는 조작이 없다. #57275 의 닫는 조건을 못 채운다 |

### 3.7 바꾸지 않는 것

- 선언 저장 길의 동작. 권한, 잠금, 소유 기록, 오류 코드가 그대로다. 답의 문서에 필드 둘이 는다(§3.4).
- 연결 규칙과 worker 가 다시 뜨는 규칙. 둘 다 reconcile 의 것이다.
- 운영자 표시(`operator_authority = true`) 규칙과 Keeper 의 선언 도구가 하는 일.
- Keeper 구독. 다른 파일(`lane-subscriptions.toml`)이다.

## 4. 확인 방법

- 편집 함수는 fixture 로 시험한다. §2 의 표가 fixture 목록이다.
  - 고치는 모양: `sources = []`, 여러 줄 빈 배열, 주석이 달린 표 배열, `[binding]` 머리줄이 없는 글, 뒤에 `[[binding.records]]` 와 다른 표가 오는 글, 마지막 항목 빼기, 다른 종류의 항목 바꾸기, 같은 값으로 바꾸기.
  - 네 조건으로 거절하는 모양: 조건마다 하나 이상.
  - 고친 뒤의 비교로만 거절하는 모양: §3.2 의 넷. 이 fixture 는 줄 편집기만 쓰면 읽히는 틀린 글이 나온다는 것도 같이 본다. 비교를 지우면 이 시험이 실패해야 한다.
  - 고친 글마다 셋을 본다. 읽은 문서가 기대 문서와 같다. 건드리지 않은 줄이 같은 순서로 그대로다. 넣고 뺀 글을 읽은 문서가 원래와 같다.
- 선언 문서의 `run_id` 와 `binding`. loader 가 받는 글은 loader 가 읽은 값과 같고, 거절하는 글은 둘 다 `null` 이다.
- HTTP 시험. 400·404·409·422 가 표대로 나온다. 이 길을 부른 뒤 선언 파일의 revision 이 그대로다.
- 화면. Dashboard 화면 시험을 두고, 이 길이 든 빌드가 운영에 오른 뒤 같은 origin 에서 선언 둘로 잇기와 빼기를 왕복한다. 개발 origin 의 POST 는 서버가 403 으로 막는다.
- #57275 는 새 선언 쓰기(4층)까지 있어야 닫힌다. 이 RFC 는 닫는 조건의 「다른 모듈의 출력에 잇기」를 연다.

## 5. 이 RFC 밖

- 기록 읽기. 같은 길에 `binding.records` 항목의 넣기·바꾸기·빼기를 더한다. 그 항목에는 문자열 배열 필드가 있어서 편집기의 값 타입(`toml_line_editor.mli:130`)에 문자열 배열을 먼저 더해야 한다. 운영자 표시가 있어야 붙는 규칙은 그대로다.
- 켜고 끄기를 이 길로 옮기는 일. `set_enabled` 를 더하고 서버의 `edit_root_bool`(`:117`)을 쓰면 Dashboard 의 TOML 처리 코드(§1.4 의 1)를 지울 수 있다.
- 빈 배열을 한 줄로 쓰는 편집기 함수. 있으면 넣고 뺀 글이 `sources = []` 선언에서도 원래에 더 가까워진다.
- 선언 목록에 묶음과 binding 을 실어, worker 기록이 없는 모듈도 랙 전체 그림의 묶음 안에 그리는 일. 목록은 읽기 권한만으로 열리므로 읽기 범위 판단이 따로 필요하다.
- Keeper 가 MCP 도구로 같은 편집을 하는 일.
- 출력이 Keeper 를 깨우는 패치. #57275 의 「따로 다룰 것」에 있다.

## 6. 정할 것

1. 화면의 첫 범위. 랙의 첫 조작은 `lane_output` 잇기·옮기기·빼기로 두는 쪽을 권한다. 편집 길 자체는 필드가 스칼라뿐인 입력 종류를 모두 받는다.
2. CRLF 글. 새 줄이 LF 로 섞여도 받아 주는 쪽을 권한다. 읽히는 글이고, 운영 선언과 예제에 CRLF 가 없다(§2).
