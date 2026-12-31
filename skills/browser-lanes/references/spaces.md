# Profile과 Space

로그인 인계, 끊긴 연결, 사용자 소유로 남은 Space는 [연결과 복구](connection.md)에 있다.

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
  먼저 [연결과 복구](connection.md)의 「MASC의 브라우저에 로그인이 없을 때」대로 부탁한다. ego lite의 `Default` 로그인으로 해야 하는 일이면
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
