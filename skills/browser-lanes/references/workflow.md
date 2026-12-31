# 여러 동작을 workflow 하나로 실행하기

Ego Lite 연결에서 이미 정해진 동작을 한 번에 보낼 때 읽는다.

`BrowserInteract`에 `action=workflow`, 관측한 `clientId`·`tabId`, 시작
페이지의 `expectedUrl`, `steps` 배열을 준다. 각 step은 다음 `method`와 해당 필드만 쓴다.

| method | 필드 |
|---|---|
| click, dblclick, hover | selector |
| clickAndWaitForPopup | selector, 선택적 popupOptions(popup을 기다리는 timeout); 뒤 step은 popup에서 실행 |
| dragAndDrop | selector, destination: 관측한 native locator |
| mouse.click | x, y: 관측한 CSS 픽셀 좌표, 선택적 viewport: 그 좌표를 읽은 그림의 viewport |
| mouse.move | x, y: 관측한 CSS 픽셀 좌표 |
| mouse.wheel | x, y: 수평·수직 delta; 같은 호출에서 먼저 관측한 scroll container로 mouse.move/mouse.click. 선택자 클릭은 휠의 자리를 옮기지 않는다 |
| fill | selector, text |
| press | selector, key |
| focus | selector |
| reload | 없음 |
| keyboard.type, keyboard.insertText | text |
| keyboard.paste | text, 선택적 html |
| keyboard.press | key |
| selectOption | selector, selectionJson: string/object/array/null 선택값을 담은 JSON 문자열 |
| goto | url: 절대 HTTP(S) 주소 |
| waitForURL | url: SDK의 문자열/glob, 또는 urlRegex |
| waitForSelector | selector, state: attached/detached/visible/hidden |
| waitForLoadState | 선택적 state: domcontentloaded/load/networkidle; 생략 시 SDK 기본값 |
| evaluate | source, 선택적 argumentJson |
| waitForFunction | source, 선택적 argumentJson |
| fetch | url: HTTP(S) 절대 주소 또는 페이지 상대 주소 |
| download.cancel | downloadId: `mode=downloads`가 돌려준 진행 중 다운로드의 ID |
| url, title, info | 없음; native Page 상태를 step receipt로 반환 |
| snapshot | 선택적 options: scope, root, includeActionMarks, includeStableLocator |
| screenshot | 선택적 region: {x, y, width, height}, 선택적 zoom |
| events | 없음; SDK 프로세스의 해당 Page 이벤트 버퍼를 읽고 비움 |
| waitForQuiet | 선택적 milliseconds: 가장 오래 기다릴 시간. 없으면 5000 |

## 조작하고, 기다리고, 보기

화면을 보며 하는 일은 `[조작, waitForQuiet, screenshot]`을 한 묶음으로 보낸다.
이미 정해진 조작이면 묶음을 여러 번 이어 붙인다.

```json
"steps": [
  {"method": "mouse.click", "x": 246, "y": 148},
  {"method": "waitForQuiet"},
  {"method": "screenshot"},
  {"method": "mouse.click", "x": 383, "y": 148},
  {"method": "waitForQuiet"},
  {"method": "screenshot", "region": {"x": 0, "y": 120, "width": 768, "height": 400}, "zoom": 2}
]
```

`screenshot`은 그 단계의 화면을 찍는다. 그림은 결과 글 뒤에 단계 순서대로 붙고, 그림마다 몇 번째
단계인지와 좌표를 읽는 식이 한 줄로 붙는다. 결과 맨 위 `pictures`에는 그림마다 단계 번호(`index`),
`url`·`title`·`viewport`·`region`, 크기, `attachment_id`가 있다. `clicks`는 이 그림에
표시할 클릭의 단계들이고, 자리는 그 단계의 `landed`에 있다. 클릭은 누른 것이 아직 보이는 바로 앞 그림에
넣고, 그런 그림이 없으면 뒤에 찍은 첫 그림에 넣는다. 문서·크기·스크롤이 클릭할 때와 같은 그림만 쓴다.

- `region`은 화면 왼쪽 위에서 잰 CSS 픽셀이다. 화면 가장자리를 넘는 부분은 잘리고, 결과의
  `region`이 실제로 찍은 부분이다. 통째로 화면 밖이면 그 단계에서 멈춘다.
- `zoom`은 CSS 1픽셀을 그림 몇 픽셀로 찍을지이고 기본은 1이다. 화면 전체를 그대로 찍은 그림에서는
  그림의 픽셀 위치가 곧 `mouse.click`의 x, y다. 작은 글자는 `region`과 `zoom: 2`로 읽는다.
- 큰 그림을 줄여서 보는 모델은 눈으로 읽은 좌표가 실제와 어긋난다. 그때는 `region`을 나누거나
  `zoom`을 1보다 작게 주고, 그림에 붙은 식으로 좌표를 구한다.
- 찍는 동안 페이지가 움직였으면 `placeUnavailable`에 이유가 있다. 그 그림에서는 좌표를 읽지 않는다.
- 이 그림들은 네가 보려고 찍은 것이라 Slack·Discord 답에 붙지 않는다. 사람에게 보여 줄 화면은
  `BrowserRead mode=screenshot`으로 찍는다.
- workflow가 중간에 멈춰도 그때까지 찍은 그림은 `pictures`에 남는다. 실패한 답에는 그림이 바로
  붙지 않으므로 `keeper_image_read`의 `artifact`에 그 `attachment_id`를 주고 연다.

`waitForQuiet`은 페이지가 500밀리초 동안 조용해질 때까지 기다린다. 그동안 내용이 바뀌거나
스크롤되거나 애니메이션이 돌지 않고, 화면을 그리는 요청과 답이 안 온 XHR·fetch가 없어야 조용한 것이다.
SDK 메서드가 아니라 MASC가 만든 단계다.

- `milliseconds`를 500보다 짧게 주면 그 시간만큼만 조용해도 된다.
- `milliseconds`가 지나도 움직이면 멈추지 않고 다음 단계로 간다. 영수증은 `quiet: false`이고
  `still`에 무엇이 움직이고 있었는지 적혀 있다.
- canvas·video와 다른 출처 iframe 안의 움직임은 보지 못한다. 그런 화면은 `screenshot`을 찍어 보고,
  아직 바뀌는 중이면 다음 workflow에서 다시 찍어 비교한다.
- 끝없이 도는 애니메이션은 세지 않는다. 스피너가 사라지기를 기다릴 때는 `waitForSelector`에
  `state: "hidden"`을 준다.
- 서버가 답을 한참 미루는 요청(long polling)이 있는 화면은 늘 끝까지 기다린다. 그런 화면에서는 나타날 요소를
  `waitForSelector`로 기다린다.

`mouse.click`에 그림의 `viewport`를 그대로 주면 누르기 직전에 문서·크기·스크롤이 그때와 같은지
본다. 다르면 아무것도 누르지 않고 `viewportPreflight`로 멈춘다.

`click`·`dblclick`·`mouse.click`의 영수증 옆 `landed`는 무엇이 눌렸는지다. 선택자가 다른 요소를 골랐거나
화면이 밀렸으면 여기서 드러나므로, 뜻한 것이 눌렸는지 `element`를 본다.

| landed.outcome | 뜻 |
|---|---|
| clicked | `element`가 화면의 `x`, `y`에서 클릭을 받았다 |
| pressed | `element`가 그 자리에서 눌렸지만 클릭은 없었다. 오른쪽 버튼은 이렇게 끝날 수 있다 |
| unseen | 페이지가 눌림을 못 봤다. 다른 출처 iframe을 누르면 이렇게 나온다 |
| left | 누른 뒤 페이지가 다른 문서로 넘어갔거나 넘어가는 중이었다 |
| unknown | 페이지에 묻지 못했거나 답을 읽을 수 없었다. `reason`에 이유가 있다 |

`unseen`과 `left`에서도 `mouse.click`은 누른 자리와, 누르기 직전 거기 있던 `element`를 적는다. 선택자 클릭은
무엇을 골랐는지 SDK만 알아서 둘 다 없다. `landed`는 무엇이 눌렸는지만 말한다. 앱이 그 클릭으로
무엇을 했는지는 다음 화면에서 확인한다.

## 메서드별 입력

`selector`는 관측한 native locator를 그대로 쓴다. workflow 메서드 이름은
단일 조작의 `double_click`·`select_option` 대신 SDK의 `dblclick`·`selectOption`이다.
각 step의 선택적 `options`는 해당 메서드의 native SDK 이름과 밀리초를 그대로 쓴다.
예를 들어 fill에는 `options: {clearFirst: false, timeout: 3000}`, waitForFunction에는
`options: {timeout: 5000, polling: 50}`, goto에는 `options: {waitUntil: "commit"}`이다.
selectOption의 `selectionJson` 예시는 `"{\"label\":\"Beta\"}"`이며 `{value?,label?,index?}`,
값 또는 표시 문자열, 그 혼합 배열, null을 표현한다. null과 빈 배열은 선택 해제다.
생략한 옵션은 SDK 기본값을 쓴다. MASC는 별도의 step 개수·누적 실행 시간 제한을 추가하지 않는다.
실행은 기존 호스트 권한과 명시적 취소를 따른다.

`keyboard.type`·`keyboard.press`는 `options.delay`를 받는다. `evaluate`·`keyboard.insertText`·
`keyboard.paste`·`download.cancel`·`url`·`title`·`info`·`screenshot`·`events`·`waitForQuiet`은
options를 받지 않는다.
`label` 옵션은 포인터 동작에만 넣는다.
현재 포커스가 입력 대상을 정하므로
앞에서 관측한 selector로 `focus`를 실행한다. `keyboard.insertText`는 문자열을 직접 넣고,
`keyboard.paste`는 plain text 또는 `{text, html}`을 native 붙여넣기로 전달한 뒤 SDK가
운영자 클립보드를 복원한다. 리치 편집기에는 실제 결과를 읽거나 screenshot으로 확인한다.

`evaluate`·`waitForFunction`의 `source`는 Ego Page 안에서 실행하는 JavaScript 식이다.
`argumentJson`이 있으면 source를 함수로 호출하고 그 JSON 값 하나를 인자로 준다.
예를 들어 `source: "value => window.appReady === value"`, `argumentJson: "true"`를
`waitForFunction`에 주면 앱 상태를 기다린다. Node.js/호스트 코드는 실행하지 않는다.
상태 대기 식도 페이지나 외부 상태를 바꿀 수 있다. 실패하면 같은 탭을 다시 읽어 남은 작업을 정한다.

`fetch`는 브라우저 CORS를 따르며 native structured response가 step의 `receipt`로
돌아온다. HTTP 오류 상태도 반환된 데이터이므로 호출자가 status와 본문을 확인한다.
fetch의 `options`는 timeout, method, 문자열 값의 headers 객체, body, cache, credentials,
integrity, keepalive, mode, redirect, referrer, referrerPolicy를 받는다.
`options.saveAs`에는 디렉터리나 제어 문자가 없는 artifact 파일명(예: `report.pdf`)을
넣는다. Ego가 새 비공개 UUID 경로에 바이너리를 저장하며, receipt에는 호스트 경로 대신
`source="fetch"`, `downloadId`, 요청한 `suggestedFilename`이 돌아온다.
같은 client/tab의 BrowserRead `mode=downloads`에서 해당 ID를 읽고 최종 artifact의
reader를 사용한다. HTTP 오류 응답도 파일 저장은 완료될 수 있으므로 status를 확인한다.
이후 step이나 snapshot이 실패해도 같은 SDK 프로세스가 살아 있다면 완료된 저장을
그 `downloadId`로 회수할 수 있다. Fetch를 반복하면 요청이 한 번 더 나간다. 완료는
`mode=downloads`가 돌려준 상태로 판단한다. SDK 프로세스·worker 교체 후 registry 자동 복구는 구현되지 않았다.
step `snapshot`의 scope는 SDK의 `full_page`, `only_within_viewport`, `subtree`다.
subtree에만 같은 Page에서 관측한 현재 `root` ref를 넣고, subtree이면 root가 필수다.
두 inclusion 옵션의 false도 그대로 전달된다. step snapshot의 원문은 해당 receipt에
남고, 마지막에는 최상위 snapshotScope/maxChars에 따른 snapshot이 추가로 돌아온다.
문서를 아직 받는 중에 찍은 snapshot이면 그 단계의 행에, 마지막 snapshot이면 응답 맨 위에
`documentLoading: true`가 붙는다. 뒤가 더 올 수 있다는 뜻이다.
`info`가 dialog를 반환하면 workflow는 그 단계에서 멈춘다.

`events`는 관측 버퍼를 읽고 비우므로 효과로 기록한다. 응답 유실이나 실패 뒤에 다시
실행해도 이미 비워진 이벤트는 돌아오지 않는다. 버퍼는 SDK 프로세스 안에만 있다.
네트워크 요청은 BrowserRead `mode=network`로 읽는다. 이동하거나 누른 뒤 읽거나 찍기 전에는
`waitForQuiet`, 앱 준비 확인에는 상태 대기 메서드를 쓴다. 입력을 멈추고 몇 초 뒤에 저장하는 화면처럼
페이지가 시간을 재는 일은 그동안 조용해 보인다. `waitForSelector`나 `waitForFunction`으로
「저장됨」 같은 결과를 기다린다. 그 말이 입력하기 전부터 떠 있었으면 옛것을 보고 바로 넘어간다. 그때는
「저장 중」이 나타난 것을 먼저 기다리거나, 바뀐 저장 시각이나 값을 `waitForFunction`으로 확인한다.

`expectedUrl`은 실행을 시작할 때만 검사한다. 이후 이동이 일어나면 native wait로
목적지·요소·로드 상태를 기다린다. 마지막에는 native snapshot이 돌아온다.
최상위 `snapshotScope`는 viewport(기본) 또는 full_page이며, `maxChars`는 기존
BrowserRead 크기 정책을 따른다. 반환된 url·title·snapshot·truncated로 실제 결과를 확인한다.

현재 관측으로 결정 가능한 동작만 묶는다. 중간 결과에 새 판단이 필요하면 거기까지 묶어
`screenshot`으로 끝내고 별도 호출로 나누며, 이후 동작의 ref는 그 결과의 새 snapshot에서 읽는다. 단계 실패 시 뒤 단계는
실행되지 않고 `completed`와 실패 위치가 남는다. `completed`가 이미 된 단계다. 실패 단계에도
효과가 있었을 수 있으므로 같은 탭을 다시 읽고 남은 단계만 이어서 실행한다. 전체를 다시
돌리면 된 단계가 한 번 더 일어난다.
호스트는 스크립트가 보낸 `inputReleased`만으로 입력 상태를 판단하지 않는다.
SDK 영수증은 정의된 필드만 담고 `dialog`가 없는 객체여야 한다. `keyboard.type`은 호스트가 별도로 검증한
native 타이핑 완료 근거를 사용하며, `receipt: null`과 별도 `nativeCompletion`을 돌려준다.
값 없는 반환이나 `Page.info()`만으로는 완료를 인정하지 않는다. 키·버튼이 실제로 해제됐는지,
그 뒤 입력 상태가 바뀌지 않았는지, 앱이 입력을 처리했는지까지는 이 근거로 알 수 없다.
해제가 확인되지 않아도 다음 입력은 받아들여진다.
Ego 연결이 돌려주는 모든 결과 객체와 실패에는 `inputReadiness`가 붙어 지금 입력 상태를 알려 준다. 서버가 스스로 낸 실패(연결 응답을 더 기다리지 않음 등)에는 없다.
`command_settled`는 마지막으로 키·버튼·터치를 누른 명령이 해제 확인을 받았거나, 이 연결에서 아직 그런 명령이 없다는 뜻이다.
`release_uncertain`은 마지막으로 키·버튼·터치를 누른 명령이 해제 확인 없이 끝났다는 뜻이다(대화상자에 끊겼거나 답을 잃음).
그 뒤 타이핑이 끊긴 Page에서는 끊긴 키를 다음에 누를 때 키 반복 표시가 한 번 붙을 수 있고, 입력되는 글자는 그대로다.
누른 명령은 클릭·더블클릭(좌표로 하는 것과 업로드의 `opener`를 누르는 것도), 드래그, `press_key`, `type_text`, `tap_at`, `swipe`, 누르는 단계가 있는 workflow다. 마우스 올리기, 스크롤, `fill`, `select_option`은 이 값을 바꾸지 않는다.
탭 목록이 배열로 오면 이 필드가 없다.
클릭·더블클릭·드래그의 대상을 SDK가 찾지 못하면 명령은 실패하지만
`refusedBeforePress: {"kind": ...}`가 붙고 `inputReadiness`는 그대로다.
눌린 채 남은 키·버튼이 없으니 다음 입력은 받아들여진다. 더블클릭은 거절 전에 첫 번째 클릭을 마쳤을 수 있다.
`permanent`는 지금 쓴 대상으로는 계속 못 찾는다는 뜻이고, `transient`는 페이지가 안정되면 찾을 수도 있다는 뜻이다.
