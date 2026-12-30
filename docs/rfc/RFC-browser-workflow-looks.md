---
rfc: "browser-workflow-looks"
title: "A browser workflow shows the screen between its steps"
status: Draft
created: 2026-12-30
updated: 2026-12-30
author: vincent + claude
related: []
---

# RFC — 브라우저 workflow 가 단계 사이의 화면을 보여 준다

## 1. 문제

Keeper 는 `BrowserInteract action=workflow` 로 클릭·입력·이동·대기를 한 호출에 순서대로 보낸다.
그런데 그 사이의 화면은 볼 수 없다. 그래서 네 가지가 막힌다.

1. **화면을 보려면 호출을 끊는다.** 메뉴를 열고 보고, 누르고 보는 일마다 `BrowserRead mode=screenshot` 을 따로 부른다.
   그때마다 모델이 한 번 더 돌고, 그 사이에 페이지가 바뀐다.
2. **언제 다 떴는지 모른다.** 다음 상태를 모르면 `waitForTimeout` 에 초를 어림해서 적는다. 짧으면 덜 뜬 화면을 보고, 길면 그만큼 논다.
3. **클릭은 무엇을 눌렀는지 말하지 않는다.** 화면이 밀려 엉뚱한 곳을 눌러도, 선택자가 다른 버튼을 골라도 답은 성공이다.
   같은 도구의 `click_at` 은 본 화면이 그대로인지 확인하는데 workflow 의 좌표 클릭만 그 확인이 없다.
4. **멈추면 본 것이 사라진다.** 아무것도 누르기 전에 멈추면 답은 오류 문장뿐이다. 앞 단계가 읽은 것도 같이 버린다.

다른 제품의 묶음 실행(Claude in Chrome `browser_batch`, Anthropic `computer_batch`, OpenAI `computer_call.actions[]`)은
조작 사이의 화면을 한 답에 순서대로 싣는다. 우리는 1을 따라잡고 2·3·4 는 더 낫게 만든다.

## 2. 확인한 사실

| 항목 | 값 | 출처 |
|---|---|---|
| ego `page.screenshot` | PNG 파일로 쓴다. `clip` 은 문서 좌표다. `clip` 이 없으면 보이는 화면을 `1 / devicePixelRatio` 배로 찍어 그림 1px 이 CSS 1px 이다 | ego-lite `package/ego-browser/src/driver/observe.ts` 커밋 `98d33c9d` |
| ego `page.mouse.click` | CSS 픽셀을 받는다. 무엇이 맞았는지 답하지 않는다 | 설치본 0.6.6.28 의 `help` |
| ego `page.click` | 선택자가 고른 요소가 누를 자리에 있는지 확인하고, 가려져 있으면 누르지 않는다. 무엇을 골랐는지는 답하지 않는다 | ego-lite `package/ego-browser/src/driver/page-actions.ts` 커밋 `98d33c9d` |
| ego `page.fill` | 편집기가 글을 받지 않으면 스스로 한 번 누르고 다시 넣는다. 눌렀다는 말은 없다 | 같은 파일 |
| ego `page.evaluate` | 새 문서로 넘어가는 중이면 답을 붙들고, 자기 시한이 지나면 그 이동을 멈춘다 | ego-lite `package/ego-browser/src/page-model.ts` 커밋 `98d33c9d` |
| 진행 중인 요청 | `mascDrainPage` 가 `Network.*` 사건으로 요청마다 시작·응답·끝을 이미 적는다. 문서가 바뀌면 옛 문서 요청의 끝은 안 올 수 있다 | `assets/browser/ego-page-events.js`, ego-lite `browser-runtime.ts` 같은 커밋 |
| MCP 답 한도 | 답 한 줄이 `[resources] max_reply_bytes` 를 넘으면 호출 하나가 아니라 연결이 닫힌다 | `packages/agent_core/lib/protocol/mcp.ml` |
| 실패한 도구 결과 | 글만 간다. 그림 블록을 실을 자리가 없다 | `Tool_result.Failed`, Claude Code 문서의 `isError` 설명 |
| 끝난 턴의 그림 | 번호 글로 바뀐다. 같은 바이트의 그림은 두 번째부터 "앞과 같다"는 글이 된다 | `Keeper_model_input_image_handle` |
| Claude 그림 한도 | 한 변 8,000px. 한 요청에 20장을 넘으면 한 변 3,000px 로 줄이라고 한다. 모델 한도보다 크면 줄여서 보고, 모델이 답하는 좌표는 줄인 그림의 좌표다 | platform.claude.com `build-with-claude/vision`, `vision-coordinates` (2026-12-30) |
| Claude Code | 그림이 든 MCP 답은 `MAX_MCP_OUTPUT_TOKENS`(기본 25,000)를 따른다. 넘으면 어떻게 되는지는 적혀 있지 않다 | code.claude.com `docs/en/mcp` (2026-12-30) |

## 3. 결정

새 도구를 만들지 않는다. `BrowserInteract action=workflow` 의 `steps` 에 단계를 더한다.

### 3.1 `screenshot`

`{"method":"screenshot"}` 은 그 순간 보이는 화면을 찍는다. 선택 칸은 둘이다.

- `region` `{x, y, width, height}`: 화면의 CSS 픽셀. `mouse.click` 과 같은 좌표다. 화면 가장자리를 넘는 부분은 자르고,
  실제로 찍은 부분을 결과에 적는다. 통째로 화면 밖이면 그 단계에서 멈춘다.
- `zoom`: 그림 픽셀 ÷ CSS 픽셀. 기본 1. 작은 글자는 `region` 과 함께 키우고, 흐름만 볼 때는 1보다 작게 줄인다.

찍기 앞뒤로 `BrowserRead` 스크린샷과 같은 화면 상태(주소, `documentId`, 크기, 스크롤)를 읽는다.
둘이 같으면 그 `viewport` 를 결과에 적는다. 다르면 그림은 남기고, 좌표를 읽을 수 없는 이유(`placeUnavailable`)를 적는다.
찍는 도중에 움직인 화면도 무슨 일이 있었는지 보는 데는 쓸모가 있어서다.

전체 페이지는 `BrowserRead` 에 있으므로 넣지 않는다.

### 3.2 `waitForQuiet`

`{"method":"waitForQuiet","milliseconds":N}` 은 화면이 조용해질 때까지, 길어도 N 밀리초를 기다린다.
0.5초 동안 아래가 모두 멈춰 있으면 조용한 것이다. ego 의 `networkidle` 도 같은 0.5초다.

- 문서와 같은 출처 iframe 이 다 읽혔다.
- 문서, 열린 shadow root, 같은 출처 iframe 안에서 DOM 과 스크롤이 그대로다.
- 끝이 있는 애니메이션이 없다. 끝없이 도는 애니메이션은 세지 않는다.
- 스타일·스크립트·그림·글꼴 요청이 끝났다.
- XHR·fetch 는 응답 머리가 왔다. 본문은 기다리지 않는다. `text/event-stream` 처럼 끝나지 않는 응답이 있어서다.
- 문서도 응답 머리까지만 본다. 그 뒤는 문서가 스스로 말하고, 다른 사이트 iframe 의 끝은 이 페이지에 알려지지 않는다.

문서가 바뀌면 옛 문서의 요청은 세지 않는다. 끝났다는 사건이 안 올 수 있다.
새 문서로 넘어가는 중에는 페이지에 묻지 않고 요청 기록만 본다. 물으면 SDK 가 그 이동을 멈출 수 있다.

시간이 다 돼도 실패가 아니다. `quiet: false` 와 그때 움직이던 것(`still`)을 적고 다음 단계로 간다.
`waitForTimeout` 은 그대로 둔다. 정한 시간만큼 기다려야 하는 일이 따로 있다.

### 3.3 클릭이 말하는 것

- `mouse.click` 의 선택 칸 `viewport`: 스크린샷이 준 값을 그대로 넣는다. 누르기 직전에 `click_at` 과 같은 값(문서, 크기, 스크롤)을 견주고, 다르면 누르지 않고 멈춘다.
- 증거 `landed`: `click`·`dblclick`·`mouse.click` 에서 페이지가 실제로 받은 `pointerdown`·`click` 의 대상과 자리(`x`, `y`)를 영수증 옆에 적는다.
  결과는 다섯 가지다. 눌렸다(`clicked`), 눌렸지만 클릭은 없었다(`pressed`), 페이지가 못 봤다(`unseen`),
  문서를 떠났거나 떠나는 중이다(`left`), 물을 수 없었다(`unknown`).
  `unseen` 과 `left` 에서도 좌표 클릭은 누른 자리와, 누르기 직전 거기 있던 요소를 적는다. 선택자가 고른 것은 SDK 만 알아서 둘 다 적지 못한다.
  증거를 못 읽어도 단계는 실패가 아니다. 클릭은 이미 끝났다. 그 단계만 `unknown` 과 이유로 적고 나머지 단계와 그림은 그대로 둔다.
- 요소는 역할과 보이는 글로 적는다. 입력칸에 친 값은 적지 않는다.

### 3.4 그림이 가는 길

```
ego 가 파일로 쓴다 → worker 가 읽고 지운다 → MCP ImageContent → 서버가 Keeper 첨부로 저장 → 모델의 그림 블록
```

- 파일 이름은 worker 가 미리 정한다. 폴더는 지금 스크린샷이 쓰는 worker 전용 폴더다.
- 결과 JSON 에는 base64 가 들어가지 않는다. 결과 맨 위 `pictures` 에 단계 순서대로 사실(단계 번호, 주소, `viewport`, `region`, 크기, 첨부 번호)만 남긴다.
- 그림 칸의 `clicks` 는 이 그림에 표시할 클릭의 단계들이다. 자리는 그 단계의 `landed` 에 있다.
  클릭은 그 자리가 보이는 앞 그림 가운데 가장 가까운 것에 넣는다. 누른 것이 아직 거기 있기 때문이다. 앞에 없으면 뒤의 가장 가까운 그림에 넣는다.
  클릭한 순간과 찍은 순간의 `viewport` 가 다르면 넣지 않는다. 같은 좌표라도 다른 곳이기 때문이다.
- 모델이 보는 순서는 결과 JSON, 그다음 그림마다 이름표 한 줄과 그림이다. 이름표는 몇 번째 단계인지, 그림 좌표를
  `mouse.click` 좌표로 바꾸는 식, 첨부 번호를 말한다.
- 그림은 Keeper 가 보려고 찍은 것이다. 호출이 만든 파일(`made_attachments`)로 적지 않으므로 Slack·Discord 답에 올라가지 않는다.
  사람에게 보여 줄 화면은 지금처럼 `BrowserRead mode=screenshot` 으로 찍는다.
- 그림이 답에 못 실리는 경우(Vision 바이트 한도, 답 한도)에도 단계는 실패가 아니다. 그 그림 칸에 이유(`unavailable`)를 적는다.
- `browser-ego` 의 `max_reply_bytes` 는 26MiB 로 올린다. 저장소는 Keeper 가 본 그림을 최근 20MiB 까지 남기므로, 답 하나의 그림이 그 안에 든다.
  worker 는 이 한도를 받아 넘칠 그림을 스스로 뺀다.

### 3.5 멈췄을 때

- 끝난 단계가 하나라도 있으면 어디서 멈추든 영수증을 돌려준다. 아무 효과 전에 멈췄으면 지금처럼 `not_started` 라고 함께 적는다.
- 멈추기 전 그림은 첨부로 저장하고, 실패한 답의 `pictures` 에 단계 번호와 첨부 번호를 적는다. 모델은 `keeper_image_read` 로 연다.
- 실패한 답은 영수증을 한 번만 싣는다. 지금은 같은 영수증이 글과 값으로 두세 번 되풀이된다.
- 멈춘 자리를 저절로 찍지는 않는다. 화면이 안 그려지는 상태에서 찍으면 ego 가 15초를 기다린다.

### 3.6 대시보드

도구 카드가 단계와 그림을 순서대로 보여 준다. 클릭한 자리는 `clicks` 에 적힌 그림 위에 단계 번호와 함께 표시한다.
결과 JSON 의 `pictures`(단계 번호 → 첨부)로 짝짓는다. 이 그림들은 호출이 만든 파일이 아니라서 답의 첨부 목록에는 없다.

### 3.7 하지 않는 것

- 단계 수, 그림 수, 누적 시간에 한도를 두지 않는다.
- 포인터를 따라가 그리지 않는다. `fill` 이 스스로 누르는 일이 있어서 포인터가 지금 어디 있는지는 말할 수 없다. 페이지가 받은 클릭만 표시한다.
- `clickAndWaitForPopup` 에는 `landed` 를 붙이지 않는다. 새 창이 뜬 것이 그 클릭의 증거다.
- 맥 앱 조작은 이 설계에 없다. 운영자가 화면 기록과 손쉬운 사용 권한을 줘야 하는 별도 Add-on 이다.

## 4. 장점과 단점

- 장점: 보고 누르는 일이 한 호출로 끝난다. 덜 뜬 화면과 헛누른 클릭이 답에 드러난다.
- 단점: 한 답이 커진다. 1536×921 그림 한 장은 고해상도 모델에서 1,815토큰이다. `zoom` 과 `region` 으로 줄인다.
- 단점: 중간 그림을 보고 판단을 바꿀 수는 없다. 다음에 무엇을 할지 모르는 자리에서는 지금처럼 호출을 나눈다.

## 5. 순서

1. `screenshot` 단계와 그림이 가는 길, 멈췄을 때의 영수증
2. `waitForQuiet`
3. 좌표 클릭의 `viewport` 와 클릭의 `landed`
4. 대시보드 카드

네 묶음이 모두 들어가면 이 문서를 지운다.
