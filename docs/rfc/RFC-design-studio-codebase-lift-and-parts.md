---
rfc: "design-studio-codebase-lift-and-parts"
title: "양방향 코드베이스 임포트(design_import/lift) 픽셀 동치 증명과 크로스 디자인 버전 파츠 상속(parts_from)"
status: Draft
created: 2026-12-27
updated: 2026-12-28
author: yousleepwhen
related: ["keepers-draw-designs-and-people-choose-them", "design-studio-parallel-bakeoff-and-critics", "design-studio-interactive-flow-prototypes"]
---

# 양방향 코드베이스 임포트(`design_import`/`lift`) 픽셀 동치 증명과 크로스 디자인 버전 파츠 상속(`parts_from`)

- **배경**: [RFC-keepers-draw-designs-and-people-choose-them.md](RFC-keepers-draw-designs-and-people-choose-them.md)의 D8(이미 있는 것에서 시작하기)과 10장 6단계(릴리스와 가져오기), 5장(릴리스 하나로 디자인 이어서 고치기)을 끝까지 채운다.
- **바뀌는 동작**: Keeper가 기존 HTML 페이지, CSS, DTCG 토큰, Tailwind v4 테마, `DESIGN.md`, 릴리스 tar를 `design_import`로 가져와 첫 시안을 만든다. 페이지를 가져올 때는 원본과 치환본을 헤드리스 Chromium에서 둘 다 그려 타일 픽셀 동치를 잰다. 다른 디자인의 릴리스에 든 부품을 `parts_from: "<design>@<version>"`으로 잠가 상속한다.
- **앞선 결정과의 관계**: 앞선 RFC D8이 못 박은 Figma 파일 제외 원칙(AUP §2(e))을 그대로 지킨다. 판정은 Rocq 추출 코드가 맡고 엔진은 측정만 한다는 D6 경계도 유지한다.
- **코드 기준**: `main` `65f3b979d5d` (`65f3b979d5d13f87c3be8f946aff51c527355e0c`).

## 0. 요약

Design Studio는 내보내기(`design_release`와 `carry.ts`)까지 끝냈다. 하지만 반대로 기존 코드베이스에서 스튜디오로 들어오는 길과, 릴리스한 부품을 다른 디자인에서 다시 쓰는 길은 비어 있다.

| 층 | 지금 상태 (`65f3b979d5d`) | 이 RFC가 더하는 것 | 하지 않는 것 |
|---|---|---|---|
| **엔진** (`tools/design`) | `answers.ts:131`이 `lift`를 `bad_question`으로 거절한다 | `src/lift/` 파서 여섯 갈래, 토큰·수식 추출, `prints` 타일 픽셀 동치 측정, `Loss` 원장 생성 | Figma 파일 읽기, 네트워크로 외부 CSS·그림·글꼴 가져오기, 임의 스크립트 실행 |
| **작업자** (`lib/design_studio_worker`) | `lane.toml:22`에 도구 6개만 있다. `wears`만 있고 부품 상속이 없다 | `design_import` 도구 계약, 릴리스 tar 복원, `parts_from` 해석·잠금·감사, `Loss` 보고 | HTML·CSS 직접 파싱, 가변 시안 번호(`design/4`)로부터 크로스 디자인 부품 상속 |
| **증명** (`proofs/`) | `DesignLinesLaws`와 `DesignRecordsLaws`만 있다 | 부품 상속 순환·가림·호환 법칙(`DesignPartsLaws`) | 브라우저 픽셀 비교 자체의 형식 증명 |

## 1. 지금 무엇이 문제인가

기존 코드베이스에서 작업을 시작하거나 여러 디자인이 부품을 나눌 때 네 가지 구멍이 막고 있다.

| 문제 | 확인한 코드 좌표 (`65f3b979d5d`) | 실제 동작 |
|---|---|---|
| 엔진 `lift`가 빈 스텁이다 | `tools/design/src/serve/answers.ts:131` | `protocol.ts:179-186`, `questions.ts:114`, `line.ts:39`에는 `lift` 배선이 있지만 호출하면 `bad_question`으로 거절한다 |
| Skill 문서와 실제 도구가 어긋난다 | `addons/design-studio/skills/design-studio/SKILL.md:29-35`, `addons/design-studio/lane.toml:22`, `lib/design_studio_worker/design_studio_tools.mli:62-68` | Skill은 `design_import` 호출과 `from` 값 다섯 가지를 안내한다. 하지만 `lane.toml:22`는 6개 도구만 내보내고, `design_studio_tools.mli`·`design_studio_exports.ml:219-243`·`design_studio_state.ml:21-27`·`design_studio_protocol.mli`에는 `design_import`와 `lift`가 없다 |
| 릴리스 tar를 다시 가져오는 길이 없다 | `lib/design_studio_worker/design_studio_carried.ml:59-67`, `tools/design/src/carry/carry.ts:60-125` | `Carried.read`는 ustar tar와 `release.json`을 읽는다. 그러나 릴리스 tar를 새 디자인이나 `design-2.sqlite3` 전환 뒤의 시안으로 되살리는 경로가 없다 |
| 토대는 재사용되지만 부품은 복붙뿐이다 | `lib/design_studio_worker/design_studio_tools.mli:9-11`, `lib/design_studio_worker/design_studio_words.ml:7-13`, `lib/design_studio_worker/design_studio_drafts.ml:14-25` | 토대는 `wears`(`design_studio_make.ml:137-139`, `design_studio_kit.ml:149-154`)로 다른 디자인의 릴리스를 입는다. 반면 `Words.t.parts`는 인라인 목록뿐이고 `Drafts.t`에는 부품 출처 필드가 없다 |

부품을 복사해 붙이면 출처가 끊긴다. 원본 부품의 판이 올라가도 누가 그 부품을 쓰는지 `design_read`로 찾을 수 없다. `design_import`가 빠지면 외부에서 만든 HTML이나 토큰을 Keeper가 손으로 다시 쳐야 하므로 오타와 누락이 숨어든다.

## 2. 결정과 아키텍처

### A1. `lift` 입력 여섯 갈래와 프로토콜 확장

`tools/design/src/protocol.ts:179-186`의 `Lift` 요청 형식을 확장한다. 프로토콜 판 번호는 `2` 그대로 둔다. `lift`는 판 `2`에 이미 있는 질문이고, 엔진이 거절만 하고 있었다.

| `from` 값 | 받는 입력 | 만들어 내는 산출물 |
|---|---|---|
| `page` | 단일 HTML 문서(인라인 `<style>` 포함) | `foundation`, `var(--name)`으로 치환한 `sheet`, 추출된 `parts`(선택), `parity`, `lost` |
| `css` | CSS 파일(`:root` custom properties, `@media (prefers-color-scheme: dark)`, 규칙) | `foundation`, `lost` |
| `tokens` | DTCG 2025.10 JSON (`tokens.json`, 선택적으로 `tokens.dark.json` 합본 또는 `$extensions["masc.design-studio"]`) | `foundation`, `lost` |
| `tailwind` | Tailwind v4 `@theme` CSS (`carry/tailwind.ts:97-101` 형식 및 일반 `@theme`). 스튜디오 `tailwind.css` 왕복 시 `foundation.css` 짝 입력 지원 | `foundation`, `lost` |
| `design.md` | `DESIGN.md` 마크다운 (`carry/guide.ts:26-48` 형식 및 일반 토큰 절) | `foundation`, `lost` |
| `release_tar` | Design Studio ustar tar (`carry/tar.ts:34-41`, `release.json` 포함). 구판 tar와 신판 `source/` 포함 tar 모두 지원 | `foundation`, `sheet`, `parts`, `pictures`, `lang`, `frames`, `parity`, `lost` |

`picture`에서는 시안을 만들지 않는다. `SKILL.md`가 적었듯 그림 한 장으로는 부품 구현과 토큰 관계를 복원할 수 없기 때문이다. `picture`를 보내면 바탕, 글자, 강조로 쓸 만한 색을 보이는 자리와 함께 답하고, 아무것도 저장하지 않는다.

### A2. 토큰과 수식 추출 규칙

추출기는 `tools/design/src/foundation.ts:94-99`의 `Foundation`과 `tools/design/src/expression.ts:16-21`의 `Expression`을 목표로 삼는다.

1. **스튜디오 원형 왕복과 구판 tar 복원**:
   - **신판 `release_tar` 무손실 왕복**: 신판 `carry()`는 기존 산출물 옆에 `source/draft.json`(`lang`, `frames`, `parts_from`, `pictures` 원본 이름 표)과 정화 전 원문 `source/sheet.html`, `source/parts/<name>.html`을 함께 싣고 `release.json` 해시 목록에 넣는다. `source/`가 있는 tar는 손실 없이 그대로 복원한다.
   - **구판(Legacy) `release_tar` 복원**: 현재 `tools/design/src/carry/carry.ts:97,107-114,123`은 `sheet.html`과 `parts/*.html`을 이미 `sheetFile()`·`stillText()`로 정화·변환해 담고, `release.json`에는 `name`·`version`·`story`·`files`·`lost`만 적는다(`lang`·`frames` 미포함). 구판 tar를 읽을 때는 다음 규칙을 따른다.
     - `release.json`의 모든 파일 길이와 SHA-256을 `design_studio_carried.ml:48-67` 방식으로 먼저 대조한다.
     - `lang`: 호출자가 `design_import`에 `lang`을 넘기면 그 값을 쓴다. 생략하면 `sheet.html`·`page.html`·`specimen.html`의 `<html lang="...">` 속성에서 읽는다. 둘 다 없거나 `Words.is_lang`을 통과하지 못하면 임의 기본값을 넣지 않고 `unreadable`로 거절한다.
     - `frames`: 호출자가 `frames`를 넘기면 그 값을 쓴다. 생략하면 `drawings/*.webp` 파일명(`carry.ts:113`의 `inPath(frame)`)에서 유효한 프레임 이름으로 역매핑한다. `drawings/`가 비어 있거나 역매핑에 실패하면 `unreadable`로 거절하고 `frames` 인자 명시를 요구한다.
     - `Loss` 이월: `release.json`의 기존 `lost` 항목을 새 `lift`의 `Loss` 원장에 그대로 옮긴다. `sheet.html`에서 `sheetFile()`이 인라인 확장한 비-커스텀엘리먼트 부품과 `pictures/` 역치환도 `in: "release_tar", outcome: "approximated"`로 남긴다.
   - `tokens`에 `tools/design/src/carry/tokens.ts:17,80-95`가 기록한 `$extensions["masc.design-studio"]`가 있으면 `screens.narrowest`/`widest`, `names`(점 표기 복원), `made`(관계 수식), `dark`, `unit`, `own`(제 크기로 그리는 글꼴)을 그대로 되살린다.
   - `css`에 `tools/design/src/carry/styles.ts:31`이 남긴 `/* because ... */` 주석이 있으면 까닭을 복원한다.
   - **`tailwind` 단독 입력과 짝 입력 분리**: `tools/design/src/carry/tailwind.ts:78-101`이 내보내는 `tailwind.css`는 값이 모두 `var(--...)` 참조(`tailwind.ts:86`)이며 Tailwind 클래스가 없는 토큰은 빠진다(`tailwind.ts:80-82`). 따라서 단독 `tailwind.css`로는 전체 토대와 수식을 복원할 수 없다.
     - **단독 `tailwind.css`**: `@theme` 안에 리터럴 값(`#hex`, `oklch(...)`, `px`, `ms`, 글꼴명)이 직접 적힌 외부 Tailwind v4 테마만 정의로 올린다. 값이 `var(--...)`뿐인 줄은 값을 지어내지 않고 미해결 참조마다 `Loss`에 `in: "tailwind.css", outcome: "dropped"`로 적는다. 누락된 비-Tailwind 토큰·관계 수식·다크 값·`keep` 약속도 복원 불가 항목으로 명시한다.
     - **짝 입력 `(foundation.css + tailwind.css)`**: `design_import`에 `companion_text` 또는 `companion_file`로 `foundation.css`를 함께 넘기면, `foundation.css`에서 실값·관계 수식·다크 값·`because` 주석을 복원하고 `tailwind.css`의 `@theme` 매핑을 대조한다(`foundation.css`에 없는 `keep` 약속은 `Loss`에 `dropped`로 남긴다).
2. **외부 코드베이스 추출**:
   - `css`와 `page`의 `<style>` 블록은 기존 `tools/design/src/syntax.ts` 파서로 선언을 읽는다.
   - 색(`#hex`, `rgb()`, `hsl()`, `oklch()`), 글꼴(`font-family`), 크기·여백·모서리(`px`, `em`, `ms`, `%`, `deg`), 그림자(`box-shadow`)를 값 종류별로 `FACETS`(`colour`, `type`, `scale`, `space`, `shape`, `motion`)에 배치한다.
   - 글꼴 목록은 `own("Pretendard", sans-serif)`처럼 `own( )`으로 감싼다. 엔진은 이름으로 가져온 글꼴의 글자 높이를 같게 맞춰 그리지만, 제품은 글꼴을 만든 그대로 쓴다. 감싼 글꼴은 맞추지 않으므로 제품의 16px 글이 시안에서도 같은 크기로 나온다. 스튜디오에서 나갔던 목록은 적힌 그대로 둔다.
   - `clamp(a, b, c)`가 `foundation.ts`의 선형 유동 범위(`a..c`)와 일치하면 범위식으로 복원한다. 일치하지 않으면 넓은 화면 값으로 근사하고 `Loss`에 `approximated`로 적는다.
   - `calc(var(--a) * k)`나 `color-mix(in oklch, var(--a) p%, var(--b))`가 `expression.ts:24`의 `CALLS`(`mix`, `alpha`, `over`, `clear`, `shadow`)와 사칙연산으로 표현되면 수식으로 올린다.
3. **까닭을 지어내지 않는다**:
   - D8과 `SKILL.md:85`를 따른다. 입력에 `$description`, `because` 주석, `DESIGN.md`의 `, because ...` 절이 없으면 `because`를 비워 둔다. 모델이나 휴리스틱이 이유를 꾸며 넣지 않는다.

### A3. Chromium 원본 대 치환본 `prints` 타일 픽셀 동치 증명과 `lost` 원장

`from = "page"` 또는 페이지가 포함된 `release_tar`를 가져올 때, 엔진은 치환이 화면을 바꾸지 않았음을 실제 렌더링으로 증명한다.

```
원본 HTML ─▶ still() 정화 ─▶ Chromium 렌더링 ─▶ 원본 Prints (32×32px FNV-1a 타일 해시)
                                                        │
                                                        ▼ 타일별 해시 대조
추출 결과 ─▶ compose() 조합 ─▶ Chromium 렌더링 ─▶ 치환 Prints (32×32px FNV-1a 타일 해시)
```

1. **같은 조건 렌더링**: 원본과 치환본 모두 같은 `Browser` 인스턴스, 같은 `engineId`, 같은 프레임 목록(기본 `390`, `1440`. 입력 CSS에 `prefers-color-scheme: dark`가 있으면 `390 dark`, `1440 dark` 추가)에서 그린다. 원본도 반드시 `tools/design/src/still.ts:63-125`를 거쳐 스크립트와 외부 네트워크 주소를 먼저 제거한다.
2. **프레임 집합·치수·타일 수 선검사 후 해시 대조**:
   - 타일 해시를 비교하기 전에 먼저 세 가지를 대조한다.
     - 요청한 프레임 집합(`expected_frames`)이 원본과 치환본 양쪽에 모두 존재하는지 본다. 어느 프레임이라도 빠지면(양쪽 다 빠진 경우도 포함) 일치가 아니라 `status: "incomplete"`(`matched: false`)로 끝낸다.
     - 프레임마다 `width`와 `height`가 1px도 다르지 않고 정확히 같은지 대조한다. 높이가 1px만 달라도 타일 수가 같을 수 있으므로 치수 차이가 있으면 `status: "mismatched"`(`matched: false`)로 기록한다.
     - 각 프레임의 `Prints.columns`와 타일 배열 길이가 일치하는지 확인한 뒤 `tools/design/src/eyes/prints.ts:9,20-32`의 `TILE = 32` FNV-1a 32비트 타일 해시 `prints()`를 `sameAt()`(`prints.ts:37-43`)과 같은 격자 인덱스로 전체 비교한다.
3. **불일치 자동 회귀와 `frozen` 강제 기록**:
   - 모든 선검사를 통과하고 타일이 100% 일치하면 `parity = { status: "matched", matched: true, expected_frames, checked_frames, missing_frames: [], dimension_diffs: [], diff_tiles: 0, total_tiles: N }`을 돌려준다.
   - 불일치 타일이 생기면 `remember.ts:41`의 `Placed` 좌표로 겹치는 DOM 요소와 치환된 CSS 선언을 찾는다.
   - 해당 선언을 원본 리터럴로 되돌린 뒤 한 번 더 그려 확인한다(최대 1회 재검증). 되돌린 뒤 화면이 픽셀까지 일치하더라도 치환을 포기한 선언은 **반드시** `Loss` 원장(`tools/design/src/loss.ts:13-21`)에 `{ in: "sheet", what: "<selector> <prop>", outcome: "frozen", say: "..." }`로 남긴다. 시각 일치가 `frozen` 기록을 지우지 않는다.
   - 되돌린 뒤에도 치수나 타일이 다르면(예: `ground.css` 기본값 차이, HTML 파서 재배치) 조용히 덮지 않고 `status: "mismatched"`, `matched: false`, 치수 차이, 불일치 타일 수, 프레임별 불일치 영역 좌표를 그대로 보고한다.
4. **손실 원장(`lost`) 의무**:
   - 지원하지 않는 CSS(`@container`, `oklch` 밖 `color-mix`, 동적 `calc(100svh - ...)`), `still.ts`가 지운 `<script>`·`on*`·외부 URL, DTCG 미지원 타입은 모두 `Loss`(`approximated | dropped | frozen`)로 반환한다.
   - 작업자는 기존 `lib/design_studio_worker/design_studio_loss.ml:13-26`의 `Loss.shape`와 `Loss.lines`로 손실 목록을 그대로 읽고 Keeper 응답에 적는다.

### A4. `design_import` MCP 도구 계약

`design_import`는 새 시안을 저장하므로 `keeps = true`(`May_change`)다. `addons/design-studio/lane.toml:22-23`의 `export`에 넣고 `read_tools`에는 넣지 않는다.

- **입력 스키마 (`lib/design_studio_worker/design_studio_exports.ml`)**:

| 필드 | 필수 | 타입과 규칙 |
|---|---|---|
| `design` | 필수 | `Exports.of_a_design` (`design_studio_address.ml:37-49`) |
| `from` | 필수 | `"page" \| "css" \| "tokens" \| "tailwind" \| "design.md" \| "picture" \| "release_tar"` |
| `text` | 셋 중 하나 | UTF-8 원문 (`picture`와 `release_tar`에는 불가) |
| `artifact` | 셋 중 하나 | masc가 보관하는 파일의 SHA-256이나 첨부 ID. masc가 부른 Keeper의 권한을 확인하고 내용을 함께 보낸다. 그림은 32 MiB, 나머지는 1 MiB까지 |
| `file` | 셋 중 하나 | 공유 폴더 상대 경로. `Design_studio_shared.handed_over`(`design_studio_shared.ml:27-52`)로 읽는다 |
| `companion_text` / `companion_file` | 선택 (`tailwind` 짝 입력) | `from = "tailwind"`에서 `var(--...)` 참조를 풀기 위해 함께 넘기는 `foundation.css` 원문 또는 공유 폴더 경로 |
| `brief` | 새 디자인일 때 필수. `picture`에는 불필요 | 의뢰 원문. 기존 디자인이면 `Make.brief_stays` 규칙 적용 |
| `frames` | 선택 | 생략 시 `Make.usual_frames`(`["390", "1440"]`) 또는 디자인 기본 프레임 |
| `lang` | 선택 | 생략 시 `release_tar`의 `lang` 또는 `Make.usual_lang`(`"ko"`) |
| `note` | 선택 | 최대 200바이트 (`design_studio_exports.ml:36`) |
| `see` | 선택 | 바로 그림으로 볼 프레임 목록. 안 적으면 페이지는 가장 넓은 것, 나머지는 첫째 것 |

- **멱등성과 번호 부여**:
  - `design_studio_make.ml:28-31`의 `Make.call`과 같은 방식으로 호출 해시를 만든다. `file` 경로가 아니라 **읽은 파일 바이트의 SHA-256**을 해시에 넣는다. 같은 경로에 다른 파일이 올라와도 충돌하지 않는다.
  - `Drafts.keep`(`design_studio_drafts.ml:89-101`)과 `Design_records_laws.number`(`proofs/design_records/DesignRecordsLaws.v:32-36`)를 그대로 탄다. 같은 호출을 다시 보내면 `Already n`을 돌려준다.
- **권한과 저장**:
  - 기존 디자인에 가져올 때는 `Designs.door`로 입장 권한을 확인한다(`design_studio_make.ml:94-101`).
  - 엔진 `lift` 응답을 받은 뒤 `Words.put` -> `Drafts.keep` 순서로 저장하고, `Receipt.answer` 형식에 픽셀 동치 요약과 `Loss.lines`를 붙여 12,000바이트 한도(`design_studio_reply.ml:3`) 안에서 답한다.
- **프로토콜 질문 분류 (`design_studio_wire.mli:7-11`)**:
  - `lift`는 `from`이 무엇이든 `Protocol.Drawing`으로 묻는다. 글로 된 입력도 어느 선언이 이기는지와 값이 얼마인지를 Chromium에 묻는다. 그래서 단위, 함수, `@layer`, 색 공간을 다시 구현하지 않는다.
  - 브라우저가 없는 서버에서는 가져오기를 거절한다. 스튜디오가 내보낸 `DESIGN.md`는 브라우저 없이도 읽을 수 있지만 길을 따로 내지 않는다. 브라우저가 없으면 들인 시안도 그리지 못한다.

### A5. 크로스 디자인 버전 파츠 상속(`parts_from`)

#### 문법과 데이터 모델

`design_draw`와 `design_edit`에 선택 필드 `parts_from`을 더한다.

```json
{
  "design": "bakery-checkout",
  "foundation": "slow-bread@1.0.0",
  "parts_from": ["slow-bread@1.0.0", "payment-kit@2.1.0"],
  "page": "<main><bread-card title=\"깜빠뉴\"></bread-card><pay-bar></pay-bar></main>"
}
```

- **릴리스 주소만 허용한다**: 각 원소는 `Design_studio_address.draft_of_text`(`design_studio_address.ml:90-95`)에서 `Address.Version`으로 풀리는 `<design>@<major>.<minor>.<patch>`만 받는다. `slow-bread/4` 같은 시안 번호는 거절한다.
- **이유**:
  1. 릴리스는 불변이고 모든 Keeper에게 열려 있다(`design_studio_kit.ml:132-137` `Kit.seen`, RFC D7). 비공개 디자인의 `readers` 권한을 우회하지 않는다.
  2. 원본 디자인의 DB가 새 파일(`design-2.sqlite3`)로 넘어가도 릴리스 tar는 `kept`에 남는다(RFC §5).
- **스냅샷 고정과 출처 기록**:
  - `design_draw` 시점에 작업자가 각 `<design>@<version>` 릴리스에서 부품 목록(`Words.part list`)과 부품이 참조하는 그림(`assetsIn`으로 추출, `compose.ts:90`)을 읽어 병합한 뒤, 결과 `Words.t`에 고정해 저장한다.
  - **자산 키 충돌 방지**: 상속된 그림은 버전까지 포함한 `<source-design>/<version>/<asset-name>`(예: `slow-bread/1.0.0/loaf.webp`) 네임스페이스로 재작성한다. 이 형식은 `@`를 쓰지 않으므로 기존 `Words.is_picture`(`design_studio_words.ml:35-37`)와 `compose.ts:88`의 `ASSET` 정규식을 그대로 통과한다.
  - `design-2.sqlite3` 전환(RFC §5) 시 `drafts` 표에 `parts_from TEXT NOT NULL DEFAULT '[]'` 열을 둔다. `design-1.sqlite3`를 유지하는 과도기 첫 PR에서는 `Words.t`의 선택 필드 `parts_from : string list`와 보조 인덱스 표 `draft_parts_from(design, n, source)` 중 하나를 택한다. RFC §5 원칙("옛 표를 읽는 코드는 두지 않는다")에 따라 `design-2.sqlite3` 전환은 `release_tar` 임포트가 준비된 PR과 함께 묶는다.

#### 상속 법칙 (Rocq `DesignPartsLaws` 후보)

1. **불변성과 단일 버전 법칙(Immutability & Single-Version per Design)**:
   - 모든 `parts_from` 대상은 `Address.Version`이며, 참조 시점의 릴리스 tar 내용으로 고정된다.
   - 하나의 `parts_from` 목록에 같은 `<design>`의 서로 다른 두 버전(예: `["A@1.0.0", "A@2.0.0"]`)을 함께 넣으면, 부품 이름이 겹치지 않더라도 **저장 전에 거절**한다. 순서가 뒤집혀도(`["A@2.0.0", "A@1.0.0"]`) 같은 사유로 거절한다. 한 디자인의 부품·자산 체계는 한 버전으로만 일관되게 상속한다.
2. **비순환성(Acyclicity)**:
   - 릴리스 간 의존 그래프: 이미 발행된 릴리스만 참조하므로 릴리스 그래프는 시점상 DAG다. 릴리스 재임포트 시에도 자기 자신의 릴리스 주소를 참조하지 못하게 막는다.
   - 부품 태그 간 확장 순환: 상속된 부품과 로컬 부품을 합친 뒤 커스텀 태그 호출 그래프에 순환이 있으면 저장 시점에 거절한다. 현재 `tools/design/src/expand.ts:164`는 그릴 때만 `circular`를 보고한다. 이를 작업자 단계의 결정적 거부로 끌어올린다.
3. **충돌과 가림(Shadowing Law)**:
   - 서로 다른 두 `parts_from` 릴리스(`A@1.0.0`, `B@2.0.0`)가 같은 이름의 부품(예: `price-tag`)을 내놓으면, 조용히 덮어쓰지 않고 **저장 전에 거절**한다. 호출자가 로컬 `parts`에 `price-tag`를 명시하거나 한쪽을 빼도록 안내한다.
   - 로컬 `parts`에 같은 이름의 부품이 있으면 로컬 부품이 `parts_from`을 가린다(override). 가린 부품 목록은 `Receipt`와 `design_read` 보고서에 `shadowed parts: price-tag (over slow-bread@1.0.0)`으로 명시한다.
4. **호환성(Compatibility Law)**:
   - SemVer 보장: `proofs/design_records/DesignRecordsLaws.v:719`의 `unless_it_is_major_nothing_breaks` 정리대로 `A@1.0.0`에서 `A@1.2.0`으로 같은 major 안에서 올릴 때는 기존 부품 이름과 토대 이름이 사라지지 않는다.
   - 토큰 계약: 상속된 부품의 CSS가 쓰는 `var(--token)`은 기존 `tools/design/src/names.ts:17-20`의 `unnamed()`로 소비 측 토대와 대조한다. 소비 측 토대에 빠진 토큰은 `Drawn.notes`/`lacking`에 바로 드러난다.
   - 업그레이드 전파: 토대의 `wearing`(`design_studio_drafts.ml:138`, `design_studio_kit.ml:158-163`)처럼 `design_read of:"kit@1.0.0"`이 이 릴리스의 부품을 상속한 시안 목록을 보여 준다. 자동 재그리기는 하지 않고(RFC §10) Keeper가 `design_edit`로 새 판을 올린다.

## 3. 보안과 샌드박스 불변식

`design_import`는 외부에서 가져온 신뢰할 수 없는 HTML·CSS·JSON·tar를 다룬다. 기존 브라우저 격리 원칙(RFC §4)을 한 줄도 완화하지 않는다.

| 위협 | 방어선 | 확인한 기존 코드 |
|---|---|---|
| 외부 네트워크 유출 | `still()`이 `<link>`, `@import`, `url()`, `src`, `srcset`, `<base>` 외부 주소를 제거한다. Chromium은 `--host-resolver-rules=MAP * ~NOTFOUND`, `--proxy-server=http://127.0.0.1:9`, `Fetch.failRequest`로 이중 차단한다 | `tools/design/src/still.ts:63-125`, `tools/design/src/eyes/browser.ts:49`, `tools/design/src/eyes/look.ts:170` |
| 임의 스크립트 실행 | `still()`이 `<script>`, `<noscript>`, `<template>`, `on*`, `javascript:`, SVG `<animate>`를 제거한다. Chromium은 `Emulation.setScriptExecutionDisabled(true)`와 CSP `script-src 'none'`을 건다 | `tools/design/src/still.ts:20,112`, `tools/design/src/eyes/browser.ts:191`, `tools/design/src/eyes/look.ts:127`, `tools/design/src/compose.ts:62` |
| 심볼릭 링크·경로 탈출 | 공유 폴더 파일은 `Design_studio_shared.handed_over`가 `Fs_compat.load_single_link_regular_file_beneath`로 읽어 심볼릭 링크(`EINVAL`/`ELOOP`)와 `..` 경로를 거부한다. tar 항목은 `ustar` 일반 파일(`"0"`)과 `^[\w-][\w.-]*(\/[\w-][\w.-]*)*$`만 허용한다 | `lib/design_studio_worker/design_studio_shared.ml:8-52`, `lib/design_studio_worker/design_studio_carried.ml:21-41`, `tools/design/src/carry/tar.ts:13` |
| 거대 입력·압축 폭탄 | 글로 된 입력은 `text`든 `file`이든 최대 1 MiB(엔진이 페이지를 한 줄로 돌려주고, 작업자는 한 줄을 4 MiB까지 읽는다), `release_tar` 최대 32 MiB(`addons/design-studio/lane.toml:42-43` 호스트 파일 한도와 일치), tar 파일 수 최대 256개, DOM 확장 `MOST_NODES = 200_000`·`MOST_LETTERS = 20_000_000`, Chromium 감시 `work: 60s`·`megabytes: 3_000`·`seconds: 300s`를 넘기면 즉시 `too_heavy`로 끊는다 | `tools/design/src/expand.ts:43`, `tools/design/src/serve/limits.ts:20`, `addons/design-studio/lane.toml:42-43` |
| 글꼴 오프라인 원칙 | `lift` 단계에서는 네트워크를 열지 않는다. 추출된 글꼴이 로컬에 없으면 `lost`와 `unfetched`에 남기고, 사용자가 원하면 이후 `FetchFonts`(`data/fonts.json` 과 `data/open-fonts.json` 에 있는 이름) 경로만 탄다 | `tools/design/src/protocol.ts:103`, `lib/design_studio_worker/design_studio_drawings.ml:111-114` |

## 4. 호출처 조사 (Call-site Census)

기준 커밋: `65f3b979d5d13f87c3be8f946aff51c527355e0c`. `design_*` 도구는 `config/tools/*.toml`이 아니라 Lane Add-on 매니페스트(`addons/design-studio/lane.toml`)로 등록된다(`config/tools/*design*` 0건 확인).

### 컴파일러가 강제하는 OCaml 변경 지점 (Exhaustive Match / Interface)

| 파일 | 변경 내용 | 강제 이유 |
|---|---|---|
| `lib/design_studio_worker/design_studio_tools.mli`, `.ml` | `import_from`, `import`, `asked`에 `Import` 추가, `draw`·`edit`에 `parts_from` 추가, `import_name` 추가 | `asked` 합타입 정의부 |
| `lib/design_studio_worker/design_studio_state.ml:21-27` | `for_a_keeper`의 `Tools.asked` 패턴 매치에 `Import` 분기 추가 | OCaml 비망라 매치 경고/오류 |
| `lib/design_studio_worker/design_studio_exports.ml:60-243` | `import` 인자 형상, `draw`/`edit`의 `parts_from` 필드, `all` 목록 추가 | `Exports.all`이 도구 스키마와 효과 목록(`design_studio_state.ml:49`)을 만든다 |
| `lib/design_studio_worker/design_studio_lift.mli`, `.ml` | 새 파일. `lift` 질문·응답 코덱. `design_studio_protocol`의 `version`은 그대로다 | 엔진 프로토콜 타입 안전성 |
| `lib/design_studio_worker/design_studio_words.mli`, `.ml` | `parts_from` 필드 및 JSON 코덱(선택) | `Words.t` 레코드 소비처 전체 |
| `lib/design_studio_worker/design_studio_drafts.mli`, `.ml` | `parts_from` 저장·조회 (`wearing` 대응 함수) | `Drafts.t` 레코드 소비처 전체 |
| `lib/design_studio_worker/design_studio_make.ml` | `draw`·`edit`에서 `parts_from` 릴리스 해석·충돌 검사·자산 네임스페이스 병합 | `Tools.draw`·`Tools.edit` 소비처 |
| `lib/design_studio_worker/design_studio_pieces.ml` | `parts_from` 변경을 릴리스 `A_part` 조각에 반영 | `Design_records_laws.kind` SemVer 판정 |

### 컴파일러가 잡지 않는 문자열·설정·문서 지점

- `addons/design-studio/lane.toml:22`: `world.tools.export`에 `"design_import"` 추가. 빠뜨리면 호스트가 도구 내보내기를 거부한다(`lib/lane_addon/lane_addon_worker_protocol.ml:180`).
- `addons/design-studio/skills/design-studio/SKILL.md:29-35`: `from` 목록에 `release_tar` 추가, `parts_from` 사용법 반영.
- `addons/design-studio/guide.md`, `addons/design-studio/README.md`: 새 도구와 `parts_from` 안내 추가.
- `test/test_design_studio_calls.ml`, `test/test_design_studio_pack.ml`, `test/test_design_studio_releases.ml`: `design_import` 왕복 시험과 `parts_from` 충돌·호환 시험 추가.

### TypeScript 엔진 지점 (`tools/design/`)

- `tools/design/src/protocol.ts:179-186,293`: `Lift.from`에 `release_tar`, `Answers['lift']`에 `parts`, `pictures`, `parity` 추가.
- `tools/design/src/serve/questions.ts:114`: `lift` 입력 스키마 갱신.
- `tools/design/src/serve/answers.ts:131`: 스텁을 `lift` 구현 호출로 교체.
- 신규 모듈 `tools/design/src/lift/`: `index.ts`, `css.ts`, `tokens.ts`, `tailwind.ts`, `guide.ts`, `page.ts`, `release-tar.ts`, `parity.ts`.
- `tools/design/test/`: 각 형식별 왕복 시험과 `page` 픽셀 동치 회귀 시험.

## 5. 범위 밖 (Out of Scope)

- **Figma 파일(`.fig`) 또는 Figma REST API 직접 임포트**: AUP §2(e) 제약으로 제외한다.
- **스크린샷·이미지(`picture`)에서 DOM/CSS 자동 역공학**: 픽셀만으로 부품 경계와 토큰 관계를 결정적으로 복원할 수 없다.
- **React/Vue/Svelte JSX·TSX 정적 AST 임포트**: 빌드 단계(Tailwind 플러그인, CSS-in-JS 런타임)가 필요한 프로젝트는 HTML로 렌더한 결과나 `tokens.json`/`tailwind.css`를 입력으로 받는다.
- **실시간 양방향 저장소 동기화(파일 워처)**: 가져오기는 명시적 `design_import` 호출, 내보내기는 명시적 `design_release` 호출로만 일어난다.
- **부품 업그레이드 자동 일괄 재그리기**: 토대 `wears`와 마찬가지로 `design_read`가 영향받는 시안을 알려 주고 Keeper가 직접 올린다.

## 6. 가장 작은 첫 PR (Smallest First PR)

한 PR에 모든 형식과 DB 스키마 변경을 몰아넣지 않는다. 가장 위험이 낮고 즉시 검증 가능한 조각으로 자른다.

### PR 1: 텍스트 포맷 `lift`(`tokens`·`css`·`tailwind`·`design.md`) + `design_import` 배선

- **포함 파일**:
  - `tools/design/src/lift/` (`tokens.ts`, `css.ts`, `tailwind.ts`, `guide.ts`, `index.ts`)
  - `tools/design/src/protocol.ts`, `tools/design/src/serve/questions.ts`, `tools/design/src/serve/answers.ts`
  - `tools/design/test/lift.test.ts` (기존 `carry()` 출력물 왕복 테스트)
  - `addons/design-studio/lane.toml` (`design_import` export 추가)
  - `lib/design_studio_worker/design_studio_tools.{mli,ml}`, `design_studio_exports.ml`, `design_studio_protocol.{mli,ml}`, `design_studio_state.ml`, `design_studio_import.{mli,ml}`
  - `test/test_design_studio_import.ml`
- **완료 기준**:
  1. `carry()`가 내보낸 `tokens.json`·`foundation.css`·`DESIGN.md`와 짝 입력 `(foundation.css + tailwind.css)`을 `design_import`로 다시 넣었을 때 `Foundation` 정의와 표현식이 손실 원장과 함께 복원된다. 단독 `tailwind.css` 입력 시 미해결 `var(...)` 참조와 누락 토큰이 `Loss(dropped)`로 남는다.
  2. 복원된 시안에서 토큰 1개(예: `text.size` 또는 `ink`)를 `design_edit`으로 수정해 다시 내보냈을 때, 종속 값(`title.size`, `ink.soft`)은 따라 바뀌고 무관한 토큰은 그대로이며 원본 시안(D1)은 변하지 않음을 회귀 시험으로 확인한다.
  3. `dune runtest`와 `pnpm --dir tools/design test`가 통과한다.
- **다음 PR로 미루는 이유**:
  - **PR 2 (`page` 리프트 + `prints` 픽셀 동치 증명)**: Chromium 렌더링 두 번과 타일 불일치 자동 회귀 로직이 들어가므로 별도 픽셀 회귀 픽스처와 함께 검증한다. 누락 프레임(`incomplete`) 거부, 1px 높이 차이 검출, 리터럴 복원 뒤 시각 일치 시에도 `Loss(frozen)`가 유지됨을 시험에 포함한다.
  - **PR 3 (`release_tar` 복원 + `design-2.sqlite3` 전환 + `parts_from`)**: RFC §5에 따라 DB 파일 버전을 올릴 때 릴리스 재구성 경로를 같이 내야 하므로 `release_tar` 임포트와 `parts_from` 스키마를 한 묶음으로 다룬다. 완료 기준에 (a) 구판 `carry()` tar를 완전히 빈 새 DB에 적재해 `lang`·`frames`·기존 `Loss` 이월을 확인하는 DB 전환 시험과, (b) `parts_from` 순서 반전 시험(`["A@1.0.0", "A@2.0.0"]`·`["A@2.0.0", "A@1.0.0"]` 동일 거절, `["A@1.0.0", "B@2.0.0"]`·`["B@2.0.0", "A@1.0.0"]` 양쪽에서 같은 이름 자산 `logo.png`가 `A/1.0.0/logo.png`·`B/2.0.0/logo.png`로 분리 보존돼 DB 재오픈 뒤에도 손상 없는지 확인)을 포함한다.

## 7. 위험과 아직 모르는 것

| 위험 | 지금 아는 것 | 대응 |
|---|---|---|
| 외부 HTML의 CSS 셀렉터 특이도(specificity) 때문에 `ground.css`가 원본 색·글꼴을 덮어쓸 수 있다 | `carry/styles.ts:16`은 `:root:where(...)`로 낮은 특이도를 쓰지만, `page.html` 조합 시 `compose.ts:125`가 `foundation`과 `ground` 스타일을 넣는다 | `page` 임포트 픽셀 동치 시험에서 불일치가 나면 `ground` 충돌 여부를 별도 `Loss` 항목으로 분리한다 |
| `release_tar` 안에 옛 엔진 판의 `parts/`가 들어 있을 수 있다 | `Carried.read`는 파일 길이만 확인하고(`design_studio_carried.ml:55-57`) SHA-256 검증은 아직 하지 않는다 | `release_tar` 임포트 구현 시 `release.json`의 모든 `sha256`을 대조하도록 `Carried.read`를 강화한다 |
| `parts_from`이 여러 디자인에 걸치면 그림 자산 크기가 커질 수 있다 | `lane.toml:42-43`의 `max_reply_bytes`는 48 MiB(`50331648`)이다 | `parts_from`으로 끌려오는 그림에도 `design_draw`와 같은 파일 크기 상한을 적용한다 |
