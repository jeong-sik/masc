# 여러 동작을 workflow 하나로 실행하기

Ego Lite 연결에서 이미 정해진 동작을 한 번에 보낼 때 읽는다.

`BrowserInteract`에 `action=workflow`, 관측한 `clientId`·`tabId`, 시작
페이지의 `expectedUrl`, `steps` 배열을 준다. 각 step은 다음 `method`와 해당 필드만 쓴다.

| method | 필드 |
|---|---|
| click, dblclick, hover | selector |
| clickAndWaitForPopup | selector, 선택적 popupOptions(popup을 기다리는 timeout); 뒤 step은 popup에서 실행 |
| dragAndDrop | selector, destination: 관측한 native locator |
| mouse.click, mouse.move | x, y: 관측한 CSS 픽셀 좌표 |
| mouse.wheel | x, y: 수평·수직 delta; 같은 호출에서 먼저 관측한 scroll container로 move/click |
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
| events | 없음; SDK 프로세스의 해당 Page 이벤트 버퍼를 읽고 비움 |
| waitForTimeout | milliseconds: 0 이상 유한한 밀리초 |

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
`keyboard.paste`·`download.cancel`·`url`·`title`·`info`·`events`·`waitForTimeout`은 options를 받지 않는다.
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
`info`가 dialog를 반환하면 workflow는 그 단계에서 멈춘다.

`events`는 관측 버퍼를 읽고 비우므로 효과로 기록한다. 응답 유실이나 실패 뒤에 다시
실행해도 이미 비워진 이벤트는 돌아오지 않는다. 버퍼는 SDK 프로세스 안에만 있다.
네트워크 요청은 BrowserRead `mode=network`로 읽는다. `waitForTimeout`은 명시적
고정 대기이며 화면 준비를 증명하지 않는다. 앱 준비 확인에는 상태 대기 메서드를 쓴다.

`expectedUrl`은 실행을 시작할 때만 검사한다. 이후 이동이 일어나면 native wait로
목적지·요소·로드 상태를 기다린다. 마지막에는 native snapshot이 돌아온다.
최상위 `snapshotScope`는 viewport(기본) 또는 full_page이며, `maxChars`는 기존
BrowserRead 크기 정책을 따른다. 반환된 url·title·snapshot·truncated로 실제 결과를 확인한다.

현재 관측으로 결정 가능한 동작만 묶는다. 중간 결과에 새 판단이 필요하면 별도 호출로
나누고, 이후 동작의 ref는 그 결과의 새 snapshot에서 읽는다. 단계 실패 시 뒤 단계는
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
