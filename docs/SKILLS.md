# Skills — SKILL.md 로 능력을 선언한다

masc 의 스킬은 파일 하나로 선언되는 능력이다. `runtime.toml`의 `[[skills.sources]]`가
가리키는 `<source>/<name>/SKILL.md` 한 장이 스킬 하나다. 기본 source는 프로젝트와 사용자
각각의 `.masc/skills`, `.agents/skills`다. Keeper 턴과 GraphQL `Query.skills`는 같은 발행
스냅샷을 새로 고쳐 읽으므로 source 우선순위·shadow·거부 결과가 서로 갈리지 않는다.

관련 이슈: `#30156` skills-declared-not-discovered (task 라우팅). 파서는
`packages/agent_core/lib/skill_document.ml` (frontmatter 계약) + `lib/keeper/keeper_skill_catalog.ml` (카탈로그)다.

### Memory에서 Skill을 만드는 경로의 현재 상태

Librarian이 남기는 `validated_approach`·`lesson`과 `absorbs`는 Memory OS의 Fact를
바꾼다. SKILL.md를 발행하지 않는다. 현재 Skill은 선언된 source의
파일을 읽어 발행하며, Dashboard의 생성·저장은 `CanAdmin` 편집기 API를 쓴다
(`Server_skill_editor`, `Server_routes_http_routes_skills`). Keeper는
`keeper_skill_publish`로 새 Skill을 직접 발행한다(아래).

Keeper는 새 `SKILL.md`를 `keeper_artifact_transfer`로 export한 뒤, 반환된
`artifact` sha256과 제안하는 package 디렉터리 이름 `package_id`를
`keeper_skill_validate`에 전달할 수 있다. 기존 문서 parser와
편집기의 크기 제한으로 원문 bytes를 읽기 전용 검증한다. 결과의 artifact와
package 이름은 검증한 입력을 가리키며, 발행된 Skill Reference가 아니다.
정적 검증은 실행 성공이나 안전성을 증명하지 않고 source·snapshot도 변경하지
않는다.

Keeper는 `keeper_skill_publish`로 새 package를 직접 발행한다.
`package_id`, `SKILL.md` 전체인 `source_text`, 비어 있지 않은 `evidence` 목록을 받는다.
쓰는 곳은 `project-agents` source 하나로 정해져 있고 Keeper가 고르지 못한다.
편집기 `create`와 같은 parser로 검증하고, `project-agents`에 이미 있는 package는
`package_already_exists`로 거절하며 덮어쓰지 않는다. 쓴 뒤 catalog snapshot을 다시
발행하므로 다음 턴이 돌려받은 Skill Reference로 찾는다. 단 meta 에 `skills` 목록을
선언한 Keeper 는 그 목록에 이름이 있을 때만 본다(`Keeper_skill_catalog.project_turn ~names`).
catalog 순서에서 앞선 package(보통 먼저 선언된 source 의 것)가 같은 이름을 선언하면
그 Skill 이 이기고 새 package 는 가려진다(shadow). 이때 결과는 `created_but_shadowed`
이고 `winner` 가 이긴 package 를 가리킨다. Keeper 턴은 이름으로 Skill 목록을 만들어서
`winner` 를 본다. 새 package 는 파일과 catalog 에 남지만 턴에는 들어가지 않는다.
쓰기 완료 또는 결과 불명일 때 감사 원장에 Keeper 이름, 정확한 참조 또는 시도한
package, `evidence`를 담은 `skill_write` 행을 시도한다.
도구 결과의 `audit_status`가 `audit_call_returned`이면 감사 호출이 반환한 것이고,
`unconfirmed`이면 예외가 나서 행이 쓰였는지 알 수 없다. 전자는 행의 내구성을
보장하지 않는다. 두 값 모두 Skill 쓰기와 감사 기록의 원자성을 뜻하지 않으며,
예외·취소·프로세스 중단 뒤 감사 행이 없을 수 있다. 감사 상태와 별도로 반환된
발행 상태와 정확한 참조를 확인한다. `evidence`의 참 여부는 판정하지 않는다.
삭제는 운영자의 편집기 DELETE 경로로 한다.

기존 package의 본문은 `keeper_skill_update`로 고친다. `package_id`, frontmatter의 `name`,
읽은 `expected_content_revision`, `SKILL.md` 전체인 `source_text`, `evidence`를 받는다.
`project-agents`만 고칠 수 있다. revision이 그 사이 바뀌었으면 쓰기 전에
`stale_content_revision`으로 거절하고, 현재 원문(`current_source_text`)과 그 revision을 함께
돌려준다. 본문이 같으면 `unchanged`로 답한다. 전체 원문은 `keeper_skill`에
`file="SKILL.md"`를 주어 읽는다. 이전 원문은 아래의 보관 규칙에 따라 남는다.
감사 행의 `previous_revision`과 Board 영수증이 그 판을 가리킨다. 쓰기 결과를 알 수
없을 때(`write_outcome_unknown`)도 같은 파일을 `previous_body_path`로 돌려주고 Board
영수증을 남긴다. 그때는 파일이 옛 본문일 수도, 새 본문일 수도 있어 그 사본이 옛 본문의
유일한 기록일 수 있다. 파일이 게시된 카탈로그 밖에서 바뀌었거나 앞선 쓰기가 게시되지
않았으면 `stale_content_revision` 거절에 현재 원문이 없고, `keeper_skill`로 다시 읽어도
파일과 맞는 revision이 나오지 않는다. 이때는 같은 요청을 되풀이하지 말고 운영자에게
다시 게시해 달라고 알린다. 한 번에 읽은 본문과 revision만 짝지어 보낸다.

실행 기록에서 후보를 찾고 검증해 발행하는
[Tool Librarian 제안](https://github.com/jeong-sik/masc/pull/36925)은 구현된 자동
생산 경로가 아니다. 발행된 Skill의 사용 기록은 그 Skill이 자동으로
생성됐거나 작업을 성공시켰다는 증거와 구분한다.

## 1. 파일 규칙

```markdown
---
name: release-checklist
description: Walk the release checklist before shipping.
---

# Release checklist

1. Read the diff.
2. Check CI.
```

- Agent Skills 표준상 `name`과 `description`은 필수이고 `name`은 디렉토리 이름과
  같아야 한다. 이름 누락·불일치·문법 오류, 필드 길이 초과, 알 수 없는 top-level field,
  잘못된 metadata 값은 그 Skill 하나를 거부한다. 클라이언트 확장은 공식 `metadata`
  string map 아래에 둔다.
- `[[skills.marketplaces]]`로 가져온 읽기 전용 플러그인은 유효한 `name`을 호출명으로
  쓰고 원래 폴더를 `package_id`로 유지한다. 출처·폴더·원본 바이트를 기준으로 버전과 경로를
  확인한다. 호출 이름이 폴더명과 달라도 원문과 부속 파일은 원래 폴더에서만 읽는다.
  추가로 허용하는 최상위 필드는 YAML 불리언 `disable-model-invocation: false`와
  공백뿐인 항목이 없는 문자열 목록 `references`다. 두 필드는 확인 후 버린다.
  `true`, 문자열 `"false"`, 중복 키, 그 밖의 비표준 필드는 거부한다.
  `references`의 항목으로 파일을 열거나 도구를 허용하지 않는다.
- Agent Skills의 실험적 선택 필드 `allowed-tools`는 문법만 검증하고 즉시 버린다.
  MASC에서는 사전 승인이나 도구 제한이 아니며 AST, registry, prompt, Gate, Keeper
  effective surface, immutable snapshot entry 어디에도 값이 남지 않는다. 실행 권한의
  권위는 MASC 승인 정책이다. 이식 가능한 원본 `SKILL.md`와 편집기 source round-trip은
  원문을 그대로 보여 주지만 정책 상태로 해석하지 않는다.
- frontmatter가 잘못된 스킬은 snapshot에서 거부된다. Task가 해소할 수 없는 exact
  reference를 지명하면 admission이 typed 오류를 반환한다.
- 본문은 frozen snapshot bytes로 보존된다. Keeper는 `keeper_skill`에 정확한 호출 이름을 넘겨 본문을 받는다. `source_id`·`package_id`·`content_revision`을 함께 쓰면
  그 값이 정확히 맞는 Skill만 읽고, 하나라도 다르면 거절한다.

## 2. Skill 로 둘 것과 Tool 로 둘 것

| 필요한 것 | 둘 곳 |
|---|---|
| 없는 능력 / 스키마·권한·typed 오류 계약 / 외부 호출 | Tool |
| 갈림길 판단·함정·절차 | Instruction skill |
| 런타임이 턴의 첫 요청에 이미 넣는 정보 (예: 현재 시각은 `[Temporal]` 로 들어간다. 도구 결과 뒤 요청에는 다시 넣지 않는다) | 두지 않는다 |
| 도구·하네스 결함을 피해 가는 절차 | 스킬로 만들지 않고 결함을 고친다 |

- 결함을 피해 가는 절차를 스킬로 적으면 그 결함이 일하는 방법으로 굳고, 다음 작성자가
  그대로 따라 쓴다. 도구를 고치면 절차가 필요 없어진다.

작성 절차 전체는 빌트인 `skill-authoring` 스킬에 있다.

## 3. Keeper별 Skill 표면과 지시 스킬

각 Keeper의 검색 결과에서 활성 상태로 표시할 스킬은 프로필의 `[keeper.skills]`가 정한다.
선택에서 빠진 스킬이 검색 결과에 나오면 `outside_skill_surface`로 표시되고 `invocation_name`은 비어 있다.

```toml
[keeper.skills]
names = ["release-checklist", "memory-probe"]
```

| 설정 파일 | Keeper에게 보이는 Skill | 대시보드 「스킬」 |
|---|---|---|
| `names`가 없음 | 발행된 모든 Skill | 「목록으로 제한」을 끈다 |
| `names = []` | 없음 | 「목록으로 제한」을 켜고 비워 둔다 |
| `names = ["a", "b"]` | 적은 것만 | 「목록으로 제한」을 켜고 이름을 적는다 |

**없는 것과 빈 목록은 뜻이 반대다.** 모두 보이게 하려면 목록을 비우지 말고 `names`를 지운다.

- 이름은 canonical Skill 이름과 정확히 같아야 한다. 부분 문자열, 대소문자 보정, 별칭은 없다.
- 설정에만 있고 발행된 turn catalog에는 없는 이름은 effective surface의
  `unavailable_skill_names`에 typed reason과 함께 남는다. 함께 지정한 알려진 이름은 계속
  동작한다.
- 턴에 실제로 보이는 Skill이 하나 이상이면 목록 밖 Skill도 정확한 이름으로
  `keeper_skill`에서 읽을 수 있다. 보이는 Skill이 없으면 `keeper_skill` 도구가 제공되지 않는다.
- revision이 맞으면 `keeper_skill_update`로 Skill을 고칠 수 있다. 이전 본문은
  `.masc/skill-history/`에 남고 감사 행과 Board receipt가 남는다(askb42e678847909109).

`masc_keeper_up`의 `skills.names`도 같은 Keeper TOML 필드를 편집한다. `skills={}`는
선언을 지워서 all로 되돌리고 빈 배열은 none을 유지한다.

### 지시 스킬 (instruction)

서버는 발행할 때 선택된 문서를 검증하고 턴이 시작될 때 카탈로그를 고정한다.
읽을 수 있는 스킬이 있으면 `keeper_skill` 도구가 제공된다.
모델은 본문이 필요할 때 이 도구를 호출하고, 부속 파일이 필요하면 `file`로 경로를 지정한다.
별도의 파일시스템 `Read` 도구는 필요 없다.

### 발견 → 읽기

이름을 모르면 `keeper_capability_search`에서 이름이나 설명을 검색한다.
검색은 이번 턴에 고정된 카탈로그에서 수행한다. 본문을 열거나 스킬을 실행하지 않는다.

1. 검색 결과에서 `invocation_name`이 `keeper_skill`이고 `candidate.capability.availability`가
   `active`인 항목을 고른다.
2. `candidate.capability.reference.identity`를 `keeper_skill`의 `identity`에 넘긴다.
   특정 판본을 지정할 때는 같은 참조의 `content_revision`도 함께 보낸다.
3. 이름을 이미 알고 있다면 바로 `{"identity":{"name":"release-checklist"}}`로 읽는다.

`runtime.toml`의 `[skills]` 아래에 `available-list`를 설정할 수 있다.
`[[skills.sources]]`나 `[[skills.marketplaces]]`보다 위에 둔다.

| 값 | Keeper가 대화에서 받는 스킬 목록 |
|---|---|
| `"deferred"` 또는 키 생략 | 목록이 없다. 검색으로 찾는다. 검색 도구가 허용되지 않으면 선택된 이름을 받는다. |
| `"names"` | 선택된 이름 |
| `"names-and-descriptions"` | 선택된 이름과 설명 |

목록은 `keeper_skill` 도구 설명이 아니라 문맥 블록(`available_skills`)으로 간다.

- Claude Code나 Codex처럼 대화를 이어 쓰는 클라이언트에는 목록이 바뀌었을 때 전체를 한 번
  보낸다. 같은 목록을 이미 받은 대화에는 다시 보내지 않는다. 대화가 압축되면 다시 보낸다.
- 요청을 매번 새로 짜는 Agent Core에는 System에 싣는다.
- 폴더를 읽지 못했거나 그 안의 스킬 문서가 거절되면 목록 끝에 그 폴더의 `id`를 적는다. 설치한
  플러그인처럼 절대 경로로 정한 폴더는 사라졌을 때도 적는다. 작업 공간이나 홈 아래의 폴더는 없어도
  적지 않는다. `names`로 고른 스킬이 모두 있으면 아무 폴더도 적지 않는다.
- `[skills]` 설정을 읽지 못하면 「스킬이 없다」가 아니라 확인하지 못했다고 알린다.
- 본문만 고치면 목록은 바뀌지 않는다.

이 설정은 표시 방식만 바꾼다. `names = []`인 Keeper는 여전히 읽기 도구를 받지 않는다.
기존 파일에 `available-list = "names"`가 명시돼 있으면 그 설정을 유지한다.
검색할 때만 이름을 받으려면 `"deferred"`로 바꾸거나 키를 지운다.
설정을 대시보드에서 저장하거나 `POST /api/v1/skills/refresh`를 호출하면 다음 턴부터 적용된다.

기본 검색은 띄어 쓴 단어 가운데 하나라도 있는 도구와 스킬을 찾는다.
`{"query":"jira issue"}`는 이름이나 설명에 `jira`만 있는 스킬도 찾는다. 이름이 검색어와
정확히 일치하면 먼저 표시한다. 나머지는 SQLite BM25가 정렬하며, 입력 전체가 그대로
이어져 있으면 점수가 더해진다. 하이픈이나 밑줄로
이은 이름은 한 단어로 다룬다. `{"query":"verify-before-claiming-done"}`처럼 그대로
넘긴다. 따옴표나 `OR`도 검색할 텍스트로 취급한다.

답에는 가까운 순서로 5개가 실린다. 더 보려면 `limit`을 100까지 올린다.
`match_count`는 찾은 전체 개수, `returned_count`는 답에 실린 개수다.

대안·접두어·컬럼 조건 같은 FTS5 검색식은 `syntax`를 명시한다. 예를 들어
`{"query":"browser AND screenshot","syntax":"fts5"}`는 두 단어가 모두 있는 것만 찾는다.
명시한 검색식이 잘못되면 오류로 반환하며 literal 검색으로 자동 재시도하지 않는다.
의미 검색이나 자동 번역은 하지 않으므로 결과가 없으면 작업에 맞는 다른 단어를 시도한다.

검색 결과의 `reference.identity` 를 `keeper_skill` 의 `identity` 인자로
넘겨 본문을 읽는다(Task/Goal 검증 에이전트도 `keeper_skill` 로 `evidence-review` 같은 지시
스킬을 읽는다). revision 을 고정할 때는 `reference.content_revision` 을 선택 인자
`content_revision` 으로 넘긴다. `reference` 라는 인자는 없다.

## 4. 오류는 그 스킬만 격리한다

출처별 문서 규칙을 어기거나 출처·패키지·이름이 모두 같은 항목은 해당 문서만
거부한다. 올바른 형제 스킬은 계속 사용할 수 있다. `SKILL.md`가 없는 디렉터리는 건너뛴다.

같은 호출 이름을 여러 패키지가 선언하면 스냅샷에서 앞선 항목을 기본으로 쓴다.
대시보드의 스킬 목록은 `Query.skills.shadows`의 `winner`를 기준으로 기본 항목과
가려진 항목을 구분한다. 이름·폴더·출처를 검색해도 우선순위는 바뀌지 않는다.
가져온 스킬은 원문 전체를 읽기 전용으로 열어 검증할 수 있다.

## 5. 관측

- GraphQL `Query.skills` — 발행 스냅샷의 유효한 Skill과 빠진 Skill을 돌려준다.
- `rejections`는 빠진 Skill마다 종류(`kind`)를 준다. 문서가 규칙에 맞지 않으면 무엇이
  틀렸는지 문장(`diagnostics`)도 준다. 대시보드의 스킬 화면과 TUI의 Skills 화면은
  유효한 Skill이 하나도 없어도 이것을 보여 준다.

## 6. 런타임 흐름과 편집 경로

1. **스냅샷 발행** 시 `Skill_catalog_snapshot`은 일반 출처에서 `Agent_core.Skill_document.decode`로
   문서 규칙과 디렉터리 이름 일치를 검증한다. 등록된 읽기 전용 마켓플레이스 출처에서만
   `decode_imported`로 위의 가져오기 규칙을 적용한다. 검증에 실패한 항목은 거부 사유를 남긴다.
2. **카탈로그 투영 (`Keeper_skill_catalog`)**: `Keeper_skill_catalog.of_snapshot`이
   발행 스냅샷에서 이름으로 읽히는 Skill 목록을 만든다. 입력은 스냅샷 하나뿐이라 같은
   스냅샷이면 늘 같은 목록이다. `Skill_catalog_snapshot_service`의 단일 스냅샷을 세
   소비자가 공유한다.
   - **턴 도구 표면 (`keeper_run_tools_setup`)**: 턴 시작 시 스냅샷과
     `Keeper_turn_tool_authority.capture`의 도구 descriptor를 고정하고, `Keeper_capability_surface`가 `[keeper.skills].names`를
     적용해 `keeper_skill` 도구(`lib/keeper/keeper_instruction_skill.ml`)를 노출한다.
   - **프롬프트 (`keeper_unified_prompt`)**: 지명된 스킬 안내를 조합한다.
   - **대시보드 (`lib/skill_catalog_view.ml`, GraphQL `Query.skills`)**: shadow 항목과
     typed rejection 진단, 활성화 도구·바이트 비용을 투영한다.
3. **실행 및 기록**: 모델이 `keeper_skill`을 호출하면 고정 스냅샷의 본문(또는 선택
   `file` 리소스)을 돌려주고, `masc_keeper_skill_reads_total` 지표와 `tool_calls`
   스토어(`lib/keeper_tool_call_log.ml`)에 기록한다.
4. **Skill Studio 편집 (CAS)**. 대시보드와 터미널은 읽은 판을 지정해서 저장한다.
   `/api/v1/skills/editor/` 아래의 `read`로 원문을 읽고 `save`로 바꾼다.
   `preview`는 미리보기, `create`는 새 Skill을 만들 때 쓴다.
   서버는 관리자 권한과 쓰기 권한을 확인한다.
   발행한 판과 디스크의 원문이 요청한 판과 일치해야 한다.
   새 글의 형식을 확인하고 이전 원문을 보관한 뒤 파일을 바꾸고 다시 발행한다.
   편집이 겹치면 `revision_conflict`로 거절한다. 쓰기 후 재발행만 실패하면
   `saved_but_unpublished`로 분리한다. `DELETE /api/v1/skills/editor`로 삭제한 패키지는
   소스 루트 아래 `.masc-skill-delete-recovery/`에 격리 보관한다. `/create`, `/save`,
   `DELETE`는 감사 원장에 행을 남기려 했으면 그 결과를 답의 `audit_status`로 알린다.
   값의 뜻은 `keeper_skill_publish` 결과와 같다.

터미널의 Skills 화면은 같은 원문을 다시 저장하면 목록을 갱신하지 않는다.
파일만 바뀌고 발행은 실패하면 경고를 띄운다.
이전에 읽은 원문에는 최신 판을 다시 확인하라는 표시가 붙는다.
마지막으로 스킬을 덮어썼다면 해당 판의 상세 화면에 보관 경로가 나온다.
다른 소스나 판에 그 경로를 표시하지 않는다.
새 스킬을 만들거나 삭제할 때와 계정을 바꿀 때 화면에서 지운다.
보관한 파일은 아래 폴더에 남는다.

교체 응답에 이전 판이 없거나 요청한 작업과 다른 결과가 오면 편집창에 글을 남긴다.
교체 결과가 불확실해도 보관이 확인되면 편집창에 경로가 나온다.
실제 파일과 보관본을 비교한 뒤 다시 저장한다. 서버와 터미널을 함께 갱신한다.

### 이전 원문을 다시 읽는 방법

사람과 Keeper가 저장할 때 같은 규칙을 쓴다.
원문이 바뀌면 저장 응답에 이전 판 번호(`previous_content_revision`)가 남는다.
`previous_body_root`를 보고 아래 폴더에서 `previous_body_path`를 연다.

| 설정의 `anchor` | `previous_body_root` | 시작할 폴더 | `previous_body_path` |
| --- | --- | --- | --- |
| `base-path` | `workspace` | 작업 공간 | `.masc/skill-history/<이전 판 번호>.md` |
| `user-home` 또는 `absolute` | `source` | 해당 Skill 소스의 루트 | `.masc-skill-history/<이전 판 번호>.md` |

예를 들어 `user-home`의 `path`가 `.agents/skills`면 그 폴더 안에서 찾는다.
별도 소스의 원문은 작업 공간에 복사하지 않는다.
원문을 되돌리려면 최신 판을 열어 차이를 확인한다.
보관한 원문을 편집기에 붙여 넣고 미리보기로 확인한 뒤 저장한다.
이때 교체한 판도 남는다. 옛 원문에는 삭제한 내용도 들어 있으니 접근 권한에 유의한다.

그대로 저장하면 `unchanged`로 끝나고 사본을 만들지 않는다.
`previous_body_not_saved`가 나오면 원문을 바꾸지 않았다.
응답의 `reason`을 보고 다음을 확인한다.

| 이유 | 확인할 곳 |
| --- | --- |
| `root_unavailable` | 작업 공간 또는 소스 루트가 서버 계정 소유인지, 다른 계정이 쓸 수 있는지 확인한다. |
| `directory_unavailable` | 보관 폴더가 링크나 파일로 막혀 있는지, 서버가 폴더를 만들 수 있는지 확인한다. |
| `archive_unreadable` | 보관본이 링크가 없는 일반 파일인지, 서버가 소유하고 읽을 수 있는지 확인한다. |
| `archive_not_private` | 소유자 외에 보관본에 접근할 수 있는 계정이 있는지 확인한다. |
| `archive_mismatch` | 판 번호가 가리키는 내용과 보관본이 다르다. 두 파일을 그대로 두고 차이를 확인한다. |
| `storage_failed` | 보관본을 디스크에 기록했는지 확인할 수 없다. 남은 용량과 저장 장치 오류를 확인한다. |

보관한 뒤에 저장이 끝나지 못하면 보관본이 남는다.
서버는 보관한 다음 `SKILL.md`와 소스를 한 번 더 확인하고, 처음과 다르면 거절한다.

| 응답 | `SKILL.md` | 보관본 |
| --- | --- | --- |
| `revision_conflict` | 외부에서 바꾼 글 그대로다. | 바뀌기 전 글이 남는다. |
| `source_file_missing` | 외부에서 지우거나 옮긴 그대로다. | 지워지기 전 글이 남는다. |
| `source_read_failed`, `source_path_rejected`, `source_too_large`, `source_read_only`, `source_not_ready`, `reference_not_current` | 서버가 바꾸지 않았다. 파일이나 소스 설정, 목록이 그 사이 바뀌었다. | 처음에 읽은 글이 남는다. |
| `previous_body_not_saved`의 `storage_failed` | 서버가 바꾸지 않았다. | 남을 수도 있고 없을 수도 있다. 같은 원문에서 다시 저장하면 다시 기록한다. |
| `write_failed` | 새 글로 바뀌었는지 불확실하다. | 이전 판 경로를 받았다면 남아 있다. |

`write_failed`를 뺀 응답에는 보관 경로가 없다. 저장하려고 연 판의 번호로 위 폴더에서 `<이전 판 번호>.md`를 찾는다.
보관하기 전에 거절됐다면 같은 응답이라도 새 보관본은 없다.

서버는 이 보관본을 지우지 않는다. 바뀌기 전 글의 유일한 사본일 수 있다.
파일 이름이 글의 내용으로만 정해져 다른 Skill이나 이전 저장도 같은 파일을 쓸 수 있다.

`saved_but_unpublished`면 파일은 바뀌었다. 목록을 다시 발행하고 확인한다.
`write_failed`와 함께 이전 판 경로를 받았다면 교체 결과가 불확실하다.
다시 저장하기 전에 디스크의 `SKILL.md`와 보관본을 비교한다.
MASC 외부에서 파일을 직접 바꾸는 편집기는 서버의 쓰기 잠금을 쓰지 않는다.
