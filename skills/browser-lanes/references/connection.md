# 연결과 복구

## 자동 선택과 고정된 작업

`clientId` 없이 `BrowserTabs {}`나 `open_tab`을 부르면 Keeper 이름의 Space로 간다.
그 Space가 열려 있지 않으면 MASC가 먼저 연다. 이때 browserSelection의 reason은 `own_space`다.
browserSelection의 clientId를 이후 호출에 복사한다. clientId를 준 호출은 그 연결로만 간다.
내 Space를 열지 못하면 브라우저 명령은 나가지 않고, 답이 Space 이름과 이유를 말한다. Profile을
정할 수 없다는 답이면 그 이름과 `profile`로 `open_space`를 한 번 부른다. 그 뒤로는 다시 clientId 없이 된다.
browser_binding_required는 tabId가 어느 브라우저의 것인지 빠졌다는 뜻이다.
원래 관측의 clientId를 넣어 고친다. Keeper가 아닌 호출자는 연결이 여럿이면
ambiguous_browsers를 받는다. browsers 목록에서 작업 대상을 확인해 명시한다.
no_available_browser이면 브라우저 연결이 필요하다. 이 오류들은 브라우저 명령을 보내기 전에 반환된다.

선택 거절이나 특정 탭의 실패가 나도 다른 연결과 탭은 쓸 수 있다. 원래 작업은 반환된 live 연결 중
요청 대상과 로그인이 있는 연결에서 탭 목록과 읽기로 계속할 수 있는지 먼저 확인한다.
브라우저 연결은 `BrowserTabs mode=connections`로 본다. `keeper_lane_status`는 Keeper 실행
sandbox를 보여 준다.

## 레인 오류

- live의 연결 부재는 브라우저 프로세스, 브라우저 Add-on, 서버 연결 중 어디서나
  발생할 수 있다. 결과의 `error`가 경우를 나눈다.
  - `ambiguous_browser_clients`: `BrowserTabs mode=connections`의 `clients`에서 하나를 골라 그 clientId로 다시 부른다.
  - `selected_client_disconnected`: 호출에 넣은 clientId의 연결이 끊겼다. `finish_space`로 끝낸 연결도 이렇게 답한다.
    내 이름의 Space였으면 clientId 없이 다시 부르고, 내가 다른 이름으로 연 Space면 그 이름으로
    `open_space`를 부른다. 그 밖에는 남은 연결이 있으면
    그 연결의 탭 목록부터 다시 읽고, 없으면 `no_live_client`와 같이 한다.
  - `no_live_client`: 이 lane에 연결된 브라우저가 없다. `BrowserTabs mode=connections`의 `inventoryIssues`에 보이는
    `ego_space_missing`은 ego에 이제 없는 Space다. 누가 `finish_space`로 끝낸 Space도 이렇게 남는다. 고장이 아니니
    쓸 일이 없으면 그대로 둔다. `ego_end_unconfirmed`는 끝났는지 확인하지 못한 Space다. 다시 쓰려면, 이름으로 연
    Space는 같은 이름으로 `open_space`를 부르고, 운영자가 선언한 Space는 `take_over`(lane=live, clientId 없이)로 다시 연다.
    번호로 선언한 Space가 ego에서 없어졌으면 거절되고, 운영자가 선언을 바꿔야 열린다.
    사용자 소유로 남은 Space는 아래 「사용자 소유로 남은 Space 회수」대로 한다.
    그 밖에는 `open_space`로 내 Space를 열어 본다. 운영자가 붙인 ego 설치가 돌지 않으면 그 호출도 거절되고, 그때는 운영자에게 알린다.
- ego 연결(`ego_task_space`)에서 알아 둘 것:
  - 프레임은 snapshot으로 다룬다. snapshot이 iframe 내용을 ref와 함께 담고, 그 ref나 role·글
    `target`으로 프레임 안을 누르고 채운다.
  - `press_key`는 이름 있는 키와 ASCII 문자만 누르고, 다른 글자는 `type_text`로 친다.
  - `drag_to`는 셀렉터 하나를 다른 셀렉터 위로 SDK의 `dragAndDrop`으로 끈다. 영수증에 `dialog`가
    없으면 입력이 풀린 것으로 본다.
  - 이동·닫기·입력은 그 공간에서 에이전트가 연 페이지에 한다(첫 페이지 `p1` 포함). 라벨이 없는 탭은
    그대로는 거절되고, 관측한 주소를 `expectedUrl`로 넣어 `adopt_tab`으로 맡으면 읽고 조작할 수 있다. 맡으면
    `tabId`가 바뀌니 영수증의 것을 쓴다. 도구는 어느 Keeper가 연 탭인지
    가리지 않으므로, 같이 쓰는 Space에서는 내가 연 탭에서 이동·입력·닫기를 한다.
  - 로그인이 필요한 사이트는 `open_tab`으로 그 주소를 열고 읽는다. 로그인 화면이나 캡차처럼
    사람이 해야 하는 단계가 나오면 아래 로그인 인계를 따른다.
- 특정 탭을 읽을 수 없으면 그 문제를 알린다. 다른 탭에서 읽은 것은 그 탭의 결과로 적는다.

시간 초과 뒤에는 조작이 적용됐는지 불확실하므로 현재 페이지부터 읽는다.

## 로그인·인증 인계

### MASC의 브라우저에 로그인이 없을 때

`browser`가 `masc_browser`인 연결에서 필요한 사이트가 로그인 화면을 보이면, ego lite로 옮기기 전에
`masc_ask`로 운영자에게 그 로그인을 더해 달라고 부탁한다. 질문에는 사이트 주소와 하려는 일, 서버 장비에서 할
순서를 적는다.

1. `masc-browser quit && masc-browser login <주소>`를 한 줄로 실행한다. 그사이 다른 Keeper가 브라우저를 다시 켜서
   `login`이 브라우저가 켜져 있다고 거절하면, 같은 줄을 다시 실행한다.
2. 열린 창에서 로그인하고 그 Chrome을 끝낸다. macOS에서는 창을 닫아도 Chrome이 남으니, 그 창이 앞에 있을 때 Cmd+Q를 누른다.
3. `login` 명령이 끝났는지 본다. 끝나야 MASC의 브라우저가 다시 켜질 수 있다.

`login`이 끝날 때까지 어느 Keeper도 MASC의 브라우저를 쓸 수 없으니, 할 시각은 운영자가 고른다.
브라우저는 다음 명령에 다시 켜진다. 기다리는 동안은 그 로그인과 무관한 일을 한다. 로그인했다는 답이 오면
`BrowserTabs {}`부터 다시 부르고, 그 사이트를 읽어 로그인됐는지 확인한다.

### 캡차처럼 사람이 할 단계를 인계하기

두 브라우저 모두 아래 순서를 따른다. `browser`가 `masc_browser`이면 두 가지가 다르다.

- 로그인은 이 절이 아니라 바로 위 절대로 부탁한다.
- 관리 패널이 없다. `hand_off`가 그 Space에서 보던 페이지의 창을 서버 장비 화면에 띄워 달라고 요청하고, 운영자는 그 창에서
  한다. `masc_ask`에는 Space 이름과 함께 페이지 주소를 적는다. 창을 띄울 화면이 없는 장비에서는 `hand_off`가 거절되니,
  할 일과 그 거절을 `masc_ask`로 알린다.

Ego Space는 같은 브라우저 안의 작업 공간이다. 작업할 때마다 새 창을 열거나
운영자의 현재 화면을 앞으로 가져오지는 않는다. `hand_off`도 창 표시나 로그인
성공의 증명이 아니라 제어권 인계다.

1. 현재 관측의 clientId/tabId와 페이지 주소를 보관한다. BrowserAct
   `hand_off`를 같은 live clientId로 한 번 호출해 공간 전체를 운영자에게 넘긴다.
   성공 결과의 `spaceId`와 `spaceName`은 그 공간의 SDK 정보다.
   인계 전에 agent가 제어 중인 공간의 관리 Page(명시적으로 adopt한 Page 포함)를 활성화하려면
   같은 clientId/tabId와 expectedUrl로 BrowserInteract `activate_tab`을 사용한다.
   Ego의 네이티브 탭 활성화와 최소화된 창 복원을 요청하며, 반환된 active와
   window 상태는 실제 화면 노출이나 OS 포커스의 증명이 아니다. 실패·불확실
   응답 뒤에는 탭 목록을 다시 읽어 상태를 확인한다.
2. `masc_ask`로 해야 할 일과 그 Space 이름·번호를 알리고, 끝나면 알려 달라고
   요청한다. 현재 알고 있는 Task/Goal ID를 함께 보낸다. 예를 들어 질문은
   “Ego의 Space <이름> (#<번호>)에서 Slack 로그인을 마친 뒤 완료를 선택해 주세요.
   화면이 보이지 않으면 그 상태를 알려 주세요”로, 선택지는 “로그인 완료”, “중단”,
   자유 입력을 제공한다. 로그인은 운영자가 Ego에서 직접 하고, Ask는 완료 여부만 받는다.
   Ask의 context에는 원래 브라우저 연결·탭·주소와 재개할 일을 남긴다.
3. ego lite에서는 운영자가 Ego 오른쪽 위 Space 버튼의 관리 패널에서 해당 공간을 선택한다.
   화면이 보이지 않는다는 답이나 질문은 완료 확인이 아니다. 인계 중인 공간의 읽기·입력은
   `take_over` 전까지 거절된다. 기다리는 동안 그 로그인과 무관한 일은 다른 Space를 열어
   이어 간다. Ask는 하나면 되고, 답이 오면 Keeper가 다시 깨어난다.
4. 원래 Ask에 로그인 완료가 답변됐거나 대화에서 운영자가 명확히 계속하라고 하면
   같은 clientId로 `take_over`를 호출한다. 중단 답변이면 Space는 운영자에게 둔다.
   `take_over`는 같은 Space와 native 사용자 인계 경계의 Page를
   `activeTabId`/`egoPage`로 돌려준다. 현재 활성 탭이나 로그인 성공 증거가 아니다.
   `egoPage.label=null`이면 탭 목록에서 그 탭의 주소를 보고, 그 주소를 `expectedUrl`로 넣어 명시적으로
   `adopt_tab`한 뒤 영수증의 새 `tabId`로 읽는다.
   되찾기 자체는 adopt·문서 읽기·입력 불확실성 초기화를 하지 않는다.
   명시적으로 adopt한 뒤에는 원래 출처를 보존한 채 입력·이동·활성화를
   해당 native Page에 요청할 수 있다. 출처가 unknown인 탭은
   `release_tab`으로 운영자에게 돌려준다.
   경계의 Page가 없거나 달라졌으면 BrowserTabs로 탭을 새로 관측해 의도한 Page를 고른다.
   응답이 유실됐으면 `space_status`로 소유를 읽고 정한다.
   로그인 상태는 BrowserTabs와 의도한 관리 Page의 새 관측으로 확인한다.
   원래 페이지가 없거나 연결이 끊겼다면 관측한 상태를 알린다.

`masc_ask`는 질문을 저장하고 반환하며, 기록된 답변은 원래 질문·context·Task/Goal
결속과 함께 Keeper를 다시 깨운다. BrowserAct가 Ask를 자동 생성하거나 답변을
검사하지는 않으므로, Keeper가 두 도구를 위 순서로 사용해야 한다.

근거: [Ego Space 협업](https://www.egolite.app/document/en/docs/space),
설치된 `ego-browser skill`의 “User control and completion”.

## Profile과 Space 구분하기

Profile은 로그인 묶음이고, Space는 한 Profile 안에 있는 탭 묶음이다. 운영자가 부르는 이름은
둘 중 어느 것일 수 있다.

`BrowserTabs mode=connections`는 지금 연결된 Space만 보여 준다. 브라우저 전체는 BrowserAct
`{"action":"list_spaces","clientId":"<ego 연결>"}`로 읽는다. Profile 목록(`profiles`)과, 연결되지 않은
것까지 든 Space 목록(`spaces`)이 온다. Space 행의 `profileId`가 그 Space가 든 Profile이다.
같은 브라우저의 ego 연결이면 어느 것으로 물어도 되고, 운영자가 그 Space를 쥐고 있어도 읽힌다.

이름이 Profile이면 그 Profile의 `id`로 내 Space를 연다(아래 절).

## 이름으로 Space 열기

내 이름의 Space는 clientId 없이 부르면 저절로 열린다. 다른 Profile의 로그인이 필요하거나
여러 일을 동시에 할 때는 Space를 이름으로 하나 더 연다. 여러 Keeper가 같이 쓰는 Space에서는
다른 Keeper가 탭을 닫거나 옮긴다. BrowserAct `{"action":"open_space","name":"<이름>"}`를
lane·clientId·tabId 없이 부르고, 응답의 `clientId`로 이어서 작업한다. 운영자가 쥔 Space라서
거절됐는데 내 일이 그 인계와 무관할 때도 기다리지 않고 이렇게 한다.

- `profile`을 생략해도 MASC가 이미 연결한 이름은 기존 Profile을 유지한다. 새 설치는 운영자가 선언한
  Profile이 하나로 정해질 때 그 Profile을 쓴다. 특정 로그인이 필요하면 Profile ID를 지정한다.
- 응답의 `profile`은 선택된 Profile ID다. `profileSource`는 기존 연결이면 `existing_space`,
  새로 연결할 때 직접 지정했으면 `requested`, 운영자 선언을 따랐으면 `operator_declaration`이다.
  MASC를 재시작한 뒤 ego에 같은 이름의 Space가 남아 있어도 MASC의 연결이 없으면 새로 연결한다.
  Profile을 확인할 수 없으면 두 값은 null이다. 로그인한 계정은 해당 사이트에서 확인한다.
- 다른 Profile의 로그인이 필요하면 `profile`에 그 Profile의 id를 준다(예: `Profile 1`). 표시 이름이 아니다.
  id는 `list_spaces`의 `profiles`에서 읽는다. MASC의 브라우저에는 `Default` 하나뿐이다. 둘 다 연결돼 있으면 다른 Profile은
  `browser`가 `ego_lite`인 연결에서 읽고, 그 id를 주면 Space가 ego lite에 열린다.
  `Default`는 두 브라우저에 다 있어서, 둘 다 연결돼 있으면 새 이름은 MASC의 브라우저에 열린다. 거기에 로그인이 없으면
  먼저 위 「MASC의 브라우저에 로그인이 없을 때」대로 부탁한다. ego lite의 `Default` 로그인으로 해야 하는 일이면
  `BrowserTabs mode=connections`에서 `browser`가 `ego_lite`인 연결을 고른다. 그 `clientId`로 부른
  `list_spaces`에서 `spaceId`와 같은 Space의 `profileId`가 `Default`이면 그 `clientId`로 일한다. 그런 연결이 없으면
  운영자에게 알린다.
  같은 Profile의 Space는 로그인을 같이 쓴다. `spaceIsolatesSiteData`는 false다.
  Space만 바꿔서는 기존 사이트 저장값을 보호할 수 없다.
- Profile을 대신 골라 줄 수 없으면 거절한다. `list_spaces`의 `profiles`에서 골라 다시 부른다.
- 이름 하나가 Space 하나다. MASC가 기존 연결을 돌려주면 `alreadyOpen: true`다.
- 응답의 `browser`는 그 Space가 있는 브라우저다(`ego_lite`, `masc_browser`). 둘 다 연결돼 있으면
  새 이름은 MASC의 브라우저에 열고, 그 설치가 없거나 실패해 있으면 ego lite에 연다. 같은 이름이라도 브라우저가 다르면
  다른 Space라 탭과 로그인이 이어지지 않는다. 앞서 쓰던 탭이 안 보이면 그 페이지를 주소로 다시 연다.
- 이름은 Keeper 사이에 공유된다. 다른 Keeper가 연 이름을 부르면 그 Space의 연결을 받는다. 내가 쓸 수 없는 설치가 맡은 이름은 거절되니 다른 이름을 고른다.
  혼자 쓸 Space는 이름에 자기 Keeper 이름을 넣는다. `finish_space`는 Space 전체를 끝낸다.
  `alreadyOpen: true`로 받은 Space가 내 것이 아니면 내가 연 탭만 `close_tab`으로 닫는다.
- ego lite의 Space 하나에 열 수 있는 페이지 수는 정해져 있다. 다 본 탭은 그때그때 `close_tab`으로 닫는다.
  `open_tab`이 `Page budget reached`로 거절되면 그 답에 한도가 적혀 있다. 열린 페이지 목록은
  중간에 잘릴 수 있고 `tabId`가 없으니, 닫을 탭의 `tabId`는 `BrowserTabs`로 확인한다.
  내가 연 탭은 **같은 `clientId`에서** `open_tab`의 답으로 받은 `tabId`와 맞는 탭이다. MASC가 다시 켜져도 둘 다
  그대로다. 브라우저가 다시 켜졌거나 Space를 새로 만들면 `clientId`가 바뀌고 탭 번호도 처음부터 다시 매겨진다.
  그때 예전 `tabId`로 고르면 남의 탭을 닫을 수 있다. 그럴 때와 `tabId`를 잃었을 때는 내 이름의 Space에서, 주소와
  제목이 내가 연 페이지와 맞는 탭만 내 탭으로 본다. 맞는 탭이 둘 이상이면 닫지 않는다.
  다른 Keeper가 연 탭도 `BrowserTabs`에 `egoPage.openedBy: agent`로 나오고 `close_tab`으로 닫힌다. 누가 열었는지 모르는 탭은 닫지 않는다.
  다 쓴 내 탭을 닫은 뒤 다시 연다. 닫지 않고 다시 부르면 또 거절된다.
  다른 Space에서 일하다 닫을 수 있는 내 탭이 없으면 `clientId` 없이 `open_tab`을 불러 내 이름의 Space에서 이어 간다.
  꽉 찬 것이 내 이름의 Space라면 그렇게 불러도 같은 곳이니, `open_space`로 Space를 하나 더 연다.
  이때 이름은 이미 연 Space와 다르게 짓는다. 같은 이름이면 `alreadyOpen: true`로 꽉 찬 그 Space가 다시 온다.
  어느 쪽이든 응답의 새 `clientId`로 이어 간다.
- Space는 만든 Profile에 남는다. 다른 Profile을 주면 열리지 않는다.
- 운영자가 ego에서 직접 만든 Space의 이름은 쓸 수 없다. 운영자가 MASC에 설정한 작업용 Space의
  기존 연결은 반환될 수 있다. 운영자가 제어 중이라면 별도 업무에는 다른 이름을 고른다.
- 다른 설치가 번호로 맡은 Space의 이름으로도 열리지 않는다. Space 하나는 한 설치만 제어한다.
- 응답은 `take_over`와 같은 시한(60초) 안에 온다. 그 안에 열리지 못하면 실패로 답하고,
  이 호출이 붙인 것은 남지 않는다. 같은 이름으로 다시 부르면 된다.
- 서버를 다시 시작하거나 그 Space의 worker가 끝나면 연결이 사라진다. 같은 이름으로 다시 열면
  그 Space로 이어지고 `clientId`와 관리되는 탭의 `tabId`도 그대로다. 브라우저가 다시 켜졌거나 Space를 새로
  만들었으면 둘 다 바뀌니 응답의 것을 쓴다. 라벨이 없는 탭의 번호는 연결마다 새로 매긴다.
- `finish_space`의 답이 오면 그 연결은 끝난다. 끝났는지 확인하지 못했다는 답이어도 같다.
  그 이름으로 `open_space`를 부르면 다시 열린다. 새 연결의 `clientId`로 이어 간다.
- Page를 남기고(`keep`) 끝냈거나 내가 열지 않은 탭이 남아 있으면 Space가 닫히지 않는다.
  그 Space는 운영자 것이 되고 이름을 계속 쥔다. 그 이름은 열리지 않으니 다른 이름을 고른다.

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
`open_space`로 연 Space를 Page를 남기고 끝냈을 때도 같은 항목이 남는다. 그 이름은 운영자가 그 Space를
닫을 때까지 열리지 않으니 다른 이름으로 연다.

운영자가 그 Space에서 계속하라고 답했으면 BrowserAct `take_over`를 `lane: "live"`로, clientId 없이
불러 되찾는다. 운영자가 `operator_space_id`로 선언한 Space가 이렇게 돌아온다. 이름으로 선언한 Space는
운영자가 가지고 있는 동안 거절되고, 운영자가 닫은 뒤에 다시 부르면 열린다. 답이 없으면 `masc_ask`로
묻고, 그동안은 `open_space`로 내 Space에서 일한다. worker가 `claimTaskSpace`로 소유권을
돌려받고 스스로 다시 연결한다. 영수증은
`reclaimed: true`와 Space 이름을 싣고 탭은 싣지 않는다. 이후 탭 목록부터
다시 읽는다. `claimTaskSpace` 없이 `takeOverTaskSpace`를 쓰면 안전하게
되돌릴 수 없는 실패라 ego 런타임이 프로세스를 끊는다. 여러 Space가 같은
이름을 쓰면 worker가 하나를 고르지 않고 거부하므로, 운영자에게 어느
Space인지 확인한 뒤 그 Space만 정리한다.

답에 `effect: unknown`이 있으면 되찾기를 보냈지만 됐는지 확인하지 못한 것이다. 바로 다시 부르지
않고 `BrowserTabs mode=connections`를 읽는다. 그사이 worker가 ego 목록을 다시 읽는다. 되찾은
Space면 스스로 열어 새 연결이 생기고, 아직 운영자 것이면 `ego_user_owned_space`가 다시 올라온다.
다시 올라온 것을 본 뒤에 `take_over`를 한 번 더 부른다.

연결이 끊긴 다른 원인(브라우저 종료, 브라우저 Add-on 문제)과
이 케이스를 구분하는 근거는 `inventoryIssues`다. 해당 이슈가 없는데
client가 없으면 `no_live_client` 절차를 따른다.
