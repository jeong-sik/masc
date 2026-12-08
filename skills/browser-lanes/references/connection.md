# 연결과 복구

## 자동 선택과 고정된 작업

처음 BrowserTabs에서 lane을 생략하면 서버가 사용 가능한
브라우저를 선택한다. browserSelection의 lane과 clientId를 이후 호출에 복사한다.
browser_binding_required는 tabId가 어느 브라우저의 것인지 빠졌다는 뜻이다.
원래 관측의 lane/clientId를 넣어 고친다. ambiguous_browsers이면 browsers 목록에서
작업 대상을 확인해 명시한다. no_available_browser이면 브라우저 연결이
필요하다. 이 오류들은 브라우저 명령을 보내기 전에 반환된다.

선택 거절이나 특정 탭의 실패를 전체 브라우저·Lane Add-on 장애로 일반화하지
않는다. `keeper_lane_status`는 Keeper 실행 sandbox를 보는 도구이므로 browser
연결 진단에는 쓰지 않는다. 원래 작업은 반환된 live 연결 중 요청 대상과 로그인이
있는 연결에서 탭 목록과 읽기로 계속할 수 있는지 먼저 확인한다.

## 레인 오류

- live의 연결 부재는 브라우저 프로세스, 브라우저 Add-on, 서버 연결 중 어디서나
  발생할 수 있다. “브라우저가 꺼졌다”로 단정하지 않는다. 결과의 `error`가 경우를
  나눈다.
  - `ambiguous_browser_clients`: `clients`에서 하나를 골라 그 clientId로 다시 부른다.
  - `selected_client_disconnected`: 고른 연결(`clientId`)이 끊겼다. 남은 연결이 있으면
    그 연결의 탭 목록부터 다시 읽고, 없으면 `no_live_client`와 같이 한다.
  - `no_live_client`: 이 lane에 연결된 브라우저가 없다. 고칠 수 있는 사람은
    운영자뿐이라 같은 호출을 되풀이해도 답은 같다. 운영자에게 알린다.
  - `live_transport_unsupported`: 고른 연결(`clientId`, `transport`)이 그 일
    (`capability`)을 못 한다. `mode=snapshot`
    (ego 자신의 접근성 트리와 ref)과 click·fill 의 `target`(그 ref, 또는 role·이름이나
    보이는 글로 고른 대상)을 쓸 수 있다. `ego_task_space`
    연결은 읽기(`mode=text`·`elements`·`scene`·`screenshot`), `open_tab`, `close_tab`, `back`·`forward`·`reload`, `accept_dialog`·`dismiss_dialog`,
    `hand_off`·`take_over`, `upload`(`selector` 의 파일 입력, 또는 `opener` 로 뜨는 파일 선택 창),
    `mode=downloads`, `BrowserGoto`,
    그리고 click·`click_at`·`double_click`·hover·`drag_to`·`scroll`·`scroll_at`·fill·
    `select_option`·`follow_link`·`type_text`·`press_key` 를 한다. `drag_to` 는 셀렉터 하나를
    다른 셀렉터 위로 SDK 의 `dragAndDrop` 으로 끌고, 영수증에 `dialog` 가 없으면 입력이
    풀린 것으로 본다.
    프레임은 snapshot 으로
    다룬다: snapshot 이 iframe 내용을 ref 와 함께 담고, 그 ref 나 role·글 `target` 으로
    프레임 안을 누르고 채운다. 터치·`set_viewport`·`activate_tab` 은 하지
    않는다. `press_key` 는
    이름 있는 키와 ASCII 문자만 누르고, 다른 글자는 `type_text` 로 친다. 이동·닫기·
    입력은 그 공간에서 에이전트가 연 페이지만 한다(첫 페이지 `p1` 포함). 그 공간에서
    운영자가 연 탭은 목록에는 나오지만 읽거나 옮기거나 누르면 거절된다. 로그인이
    필요한 사이트는 `open_tab` 으로 그 주소를 열고 읽는다.
    로그인 화면이나 캡차처럼 사람이 해야 하는 단계가 나오면 아래 로그인 인계를 따른다.
    그 일을 하는 다른 연결이 있으면 그 clientId로 탭 목록과 페이지를 다시
    읽은 뒤 거기서 다시 한다. 탭 ID와 관측은 연결마다 따로다. 그런 연결이 없으면
    운영자에게 알린다.
- live 응답은 성공했을 때도 `clientId` 옆에 `transport`를 싣는다. hover나 drag가 필요한
  일이면 시작할 때 이 값을 본다.
- 특정 탭을 읽을 수 없으면 그 문제를 알린다. 요청된 탭 대신 무관한
  다른 탭을 읽어 같은 작업을 완료했다고 하지 않는다.

탭 목록이 `complete=false`이면 일부 탭의 메타데이터를 읽지 못한 것이다.
`unavailableTabs`의 ID와 오류를 남기고 읽을 수 있는 요청 대상 탭에서 계속한다.
요청 대상 자체가 그 목록에 있으면 다른 탭으로 대신 완료하지 않는다. 시간 초과는
업무 규칙의 거절이 아니며, 조작이 적용됐는지 불확실하므로 현재 페이지부터 읽는다.

## 로그인·인증 인계

Ego Space는 같은 브라우저 안의 작업 공간이다. 작업할 때마다 새 창을 열거나
운영자의 현재 화면을 앞으로 가져오지는 않는다. `hand_off`도 창 표시나 로그인
성공의 증명이 아니라 제어권 인계다.

1. 현재 관측의 lane/clientId/tabId와 페이지 주소를 보관한다. BrowserAct
   `hand_off`를 같은 live clientId로 한 번 호출해 공간 전체를 운영자에게 넘긴다.
   성공 결과의 `spaceId`와 `spaceName`은 그 공간의 SDK 정보다.
   인계 전에 agent가 제어 중인 공간의 관리 Page(명시적으로 adopt한 Page 포함)를 활성화하려면
   같은 clientId/tabId와 expectedUrl로 BrowserInteract `activate_tab`을 사용한다.
   Ego의 네이티브 탭 활성화와 최소화된 창 복원을 요청하며, 반환된 active와
   window 상태는 실제 화면 노출이나 OS 포커스의 증명이 아니다. 실패·불확실
   응답을 자동 재실행하지 않는다. 이미 인계한 공간에는 호출하지 않는다.
2. `masc_ask`로 해야 할 일과 그 Space 이름·번호를 알리고, 끝나면 알려 달라고
   요청한다. 현재 알고 있는 Task/Goal ID를 함께 보낸다. 예를 들어 질문은
   “Ego의 Space <이름> (#<번호>)에서 Slack 로그인을 마친 뒤 완료를 선택해 주세요.
   화면이 보이지 않으면 그 상태를 알려 주세요”로, 선택지는 “로그인 완료”, “중단”,
   자유 입력을 제공한다. 비밀번호나 인증 코드를 Ask에 보내 달라고 하지 않는다.
   Ask의 context에는 원래 브라우저 연결·탭·주소와 재개할 일을 남긴다.
3. 운영자는 Ego 오른쪽 위 Space 버튼의 관리 패널에서 해당 공간을 선택한다.
   화면이 보이지 않는다는 답이나 질문은 완료 확인이 아니다. 인계 중인 공간에서
   읽기·입력·창 조작을 계속하지 않는다. 그 인계가 끝나야 하는 일을 다른 Space에서
   우회하지 않는다.
   같은 요청을 반복 생성하지 않고, 기다리는 동안 독립 작업을 진행한다.
4. 원래 Ask에 로그인 완료가 답변됐거나 대화에서 운영자가 명확히 계속하라고 한
   뒤에만 같은 clientId로 `take_over`를 호출한다. 중단 답변이면 되찾지 않는다.
   `take_over`는 같은 Space와 native 사용자 인계 경계의 Page를
   `activeTabId`/`egoPage`로 돌려준다. 현재 활성 탭이나 로그인 성공 증거가 아니다.
   `egoPage.label=null`이면 해당 탭을 명시적으로 `adopt_tab`한 뒤 읽는다.
   되찾기 자체는 adopt·문서 읽기·입력 불확실성 초기화를 하지 않는다.
   명시적으로 adopt한 뒤에는 원래 출처를 보존한 채 입력·이동·활성화를
   해당 native Page에 요청할 수 있다. 출처가 unknown인 탭은 닫지 않고
   `release_tab`으로 운영자에게 돌려준다.
   경계의 Page가 없거나 달라졌으면 현재 활성 탭으로 대체하지 않으며,
   응답 유실 뒤 `take_over`를 자동 재실행하지 않는다.
   BrowserTabs와 의도한 관리 Page의 새 관측으로 실제 로그인 상태를 확인한다.
   완료 답변 자체를 로그인 성공으로 기록하지 않는다. 원래 페이지가 없거나 연결이
   끊겼다면 관측한 상태를 알리고, 다른 공간으로 재개 권한을 옮겨 해석하지 않는다.

## 브라우저에 있는 Profile과 Space 보기

`BrowserTabs {"mode":"connections"}`는 여기에 연결된 Space만 보여 준다. 거기에 없다고
브라우저에 없는 것이 아니다. `BrowserTabs {"mode":"spaces"}`가 ego 브라우저의 Profile과
Space를 연결 여부와 상관없이 모두 보여 준다. 읽기만 하고 아무것도 열지 않는다.

- Profile은 `id`, `name`, `isDefault`다. `open_space`의 `profile`에는 `id`를 준다.
- Space는 `id`, `name`, `profileId`, `ownership`, `clientId`다. `clientId`는 내가 쓸 수 있는 연결 가운데
  그 Space를 맡은 것으로 보인 연결이고, 없으면 null이다.
- `ownership`이 `user`이고 `clientId`가 null인 Space는 운영자 것이다. 그 이름으로 열리지 않는다.
  `mode=connections`가 그 Space를 "되찾을 선언된 Space"로 알려 주면, 운영자가 끝낸 뒤 `take_over`(`lane=live`, `clientId` 없이)로 되찾는다.
  그렇지 않으면, 그 Profile의 로그인으로 일하려고 그 Space의 `profileId`를 `profile`에 주고 내 이름으로 Space를 새로 연다.
- 목록은 다른 명령에 답하고 있지 않은 ego 연결로 읽는다. 모든 연결이 다른 명령에 답하는 중이면 바로 거절된다.
  다시 부르거나, 내 Space를 먼저 열면 그 연결로 읽힌다.
- 브라우저가 한쪽 목록을 주지 못하면 그 목록은 null이고 이유가 `issues`에 있다. 다른 쪽은 그대로 나온다.
  필드가 빠져 온전히 읽지 못한 행은 `unreadableProfiles`·`unreadableSpaces`에 받은 그대로 있다.
- "그 Space가 없다"고 말하기 전에 이 목록을 읽는다.

## 이름으로 Space 열기

내 작업에는 내 Space를 이름으로 열어 거기서 한다. 여러 Keeper가 같이 쓰는 Space에서는
다른 Keeper가 탭을 닫거나 옮긴다. BrowserAct `{"action":"open_space","name":"<이름>"}`를
lane·clientId·tabId 없이 부르고, 응답의 `clientId`로 이어서 작업한다. 운영자가 쥔 Space라서
거절됐는데 내 일이 그 인계와 무관할 때도 기다리지 않고 이렇게 한다.

- `profile`은 생략할 수 있다. 생략하면 운영자가 선언한 ego Space의 Profile에 열리고,
  지금 쓰던 로그인을 그대로 쓴다. 응답의 `profile`이 그 Profile이다.
- 다른 Profile의 로그인이 필요하면 `profile`에 그 Profile의 id를 준다(예: `Default`). 표시 이름이 아니다.
  같은 Profile의 Space는 로그인을 같이 쓴다.
- Profile을 대신 골라 줄 수 없으면 거절하면서 운영자가 선언한 Profile을 알려 준다. 그중에서 골라 다시 부른다.
- 이름 하나가 Space 하나다. 이미 열린 이름이면 그 연결을 `alreadyOpen: true`로 답한다.
- 이름은 Keeper 사이에 공유된다. 다른 Keeper가 연 이름을 부르면 그 Space의 연결을 받는다. 내가 쓸 수 없는 설치가 맡은 이름은 거절되니 다른 이름을 고른다.
  혼자 쓸 Space는 이름에 자기 Keeper 이름을 넣는다. `alreadyOpen: true`로 받은 Space가
  내 것이 아니면 `finish_space`로 닫지 않고, 내가 연 탭만 닫는다.
- Space는 만든 Profile에 남는다. 다른 Profile을 주면 열리지 않는다.
- 운영자가 만든 Space의 이름으로는 열리지 않는다. 다른 이름을 고른다.
- 다른 설치가 번호로 맡은 Space의 이름으로도 열리지 않는다. Space 하나는 한 설치만 제어한다.
- 응답은 `take_over`와 같은 시한(60초) 안에 온다. 그 안에 열리지 못하면 실패로 답하고,
  이 호출이 붙인 것은 남지 않는다. 같은 이름으로 다시 부르면 된다.
- 서버를 다시 시작하거나 그 Space의 worker가 끝나면 연결이 사라진다. 같은 이름으로 다시 열면
  그 Space로 이어진다. `clientId`는 바뀔 수 있으니 응답의 것을 쓴다.
- `finish_space`로 닫힌 Space의 이름은 다시 열 수 있다. 새 연결의 `clientId`로 이어 간다.
- Page를 남기고(`keep`) 끝냈거나 내가 열지 않은 탭이 남아 있으면 Space가 닫히지 않는다.
  그 Space는 운영자 것이 되고 이름을 계속 쥔다. 그 이름은 열리지 않으니 다른 이름을 고른다.

`masc_ask`는 질문을 저장하고 반환하며, 기록된 답변은 원래 질문·context·Task/Goal
결속과 함께 Keeper를 다시 깨운다. BrowserAct가 Ask를 자동 생성하거나 답변을
검사하지는 않으므로, Keeper가 두 도구를 위 순서로 사용해야 한다.

근거: [Ego Space 협업](https://www.egolite.app/document/en/docs/space),
설치된 `ego-browser skill`의 “User control and completion”.

## 사용자 소유로 남은 Space 회수

인계(Take over)와 소유 확정은 다르다. 인계만 하면 Space는
`agentDelegatedToUser` 상태로 운영자에게 위임일 뿐이고, worker는 이 상태를
막지 않고 다시 연결한다. Space 안에서 클릭하거나 새 탭을 열어도, worker가
쥔 채로 서버를 재시작해도 소유는 넘어가지 않는다(2026-11-04 실측). 소유가
사용자로 확정되는 건 task가 끝날 때다. 운영자가 Return to agent나 Stop로
task를 끝내면(또는 `finish` 후) 그때 `ownership: user`가 된다.

task가 끝나 사용자 소유로 남으면 live lane은 그 Space를 열지 않으므로 연결
목록이 비고, `inventoryIssues`에 `ego_user_owned_space`(Space 이름, 관찰
시각)가 올라온다. 이유 없이 비어 있는 게 아니라 거부 중이다.

운영자가 그 Space에서 계속하겠다고 말한 뒤에만 BrowserAct `take_over`를
`lane: "live"`로, clientId 없이 부른다. worker가 `claimTaskSpace`로 소유권을
돌려받고 스스로 다시 연결하므로 worker를 재시작하지 않는다. 영수증은
`reclaimed: true`와 Space 이름을 싣고 탭은 싣지 않는다. 이후 탭 목록부터
다시 읽는다. `claimTaskSpace` 없이 `takeOverTaskSpace`를 쓰면 안전하게
되돌릴 수 없는 실패라 ego 런타임이 프로세스를 끊는다. 여러 Space가 같은
이름을 쓰면 worker가 하나를 고르지 않고 거부하므로, 운영자에게 어느
Space인지 확인한 뒤 그 Space만 정리한다.

연결이 끊긴 다른 원인(브라우저 종료, 브라우저 Add-on 문제)과
이 케이스를 구분하는 근거는 `inventoryIssues`다. 해당 이슈가 없는데
client가 없으면 `no_live_client` 절차를 따른다.

