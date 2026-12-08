# Slack Web에서 채널과 메시지 읽기

Slack Web에서 채널을 찾거나 메시지를 수집할 때 browser-lanes 본문과 함께 읽는다.
연결·참조·조작 계약은 browser-lanes 본문을 따른다. 채널 검색과 메시지 검색 중 요청에 맞는 쪽을
고르고, 관측한 수집 범위를 유지한다.

## 사이트 지침과 도구를 필요할 때 합친다

현재 BrowserRead 스키마에 `regions`와 `scope`가 있으면 먼저 의미 영역을 읽고,
실제 메시지 영역의 documentId/nodeId로 `mode=scene`의 scope를 지정한다.
채널 목록과 메시지 영역은 각 영역의 scope로 따로 읽는다. 영역은
목록의 고정 순번이나 추정된 DOM id가 아니라 반환된 이름·역할·내용으로 고른다.

채널 링크 클릭 응답의 tabId는 원래 탭이다. 새 탭 여부와 목적지 탭을 BrowserTabs로
확인하고 그 탭을 읽는다. 클릭 반환은 조작 접수다. URL이 바뀌어도 메시지는 이전
채널일 수 있다. 채널 제목과 실제 메시지 내용이 요청한 채널인지 확인한 뒤 메시지
영역을 선택한다. 전환 중인 화면은 미확인으로 남기고 관측만 갱신한다. 클릭은 이미
적용됐을 수 있다.
목적지 URL 검사가 거절되면 같은 탭을 expectedUrl 없이 읽어 현재 URL과 내용을
확인한다. 원래 URL에 남아 있는 이동 대기와 다른 URL로 바뀐 리다이렉트를 구분한다.
로그인·다른 workspace 화면은 미확인 목적지로 남긴다. 관측한
workspace·채널 제목·메시지가 요청 대상임을 확인한 뒤 현재 URL로 읽기를 고정한다.
리다이렉트된 화면의 expectedUrl은 이전 destinationUrl이 아니라 현재 URL이다.
링크 이동은 이미 적용됐으므로 읽기만 다시 한다.

스크린샷을 보고 메시지 목록을 더 읽을 때는 지원되는 `scroll_at`으로 목록 안의
점을 지정한다. 메시지 목록은 `window`와 따로 스크롤되는 pane이다. `scroll`은
`window`를 움직인다.
스크롤 뒤 갱신된 화면과 영역을 읽고, 가상 목록에서 사라진 노드는 새로 관측한다.

## 다음 행동에 필요한 화면만 읽는다

이미 관측한 clientId/tabId와 workspace를 이어 쓴다. 연결이 유효하고 목적지가
확인돼 있으면 그 탭을 바로 읽는다.

채널로 이동하려면 현재 화면의 채널 링크나 채널 선택기를 찾는다. 목적 채널이
텍스트에 보이는 것만으로 클릭 참조가 확보된 것은 아니다. 지원되는 scene에서
대상의 documentId/nodeId를 얻거나 elements의 반환 selector를 그대로 쓴다.
현재 관측에 목적 채널 링크가 없다면 채널 선택기의 입력과 결과 목록을 읽는다.
입력 후 나타난 실제 후보를 선택하고 채널 제목·URL로 도착을 확인한다.
`#채널명` selector는 채널 이름이 아니라 같은 값의 DOM id를 찾는다.
expectedUrl은 현재 관측의 URL이다.

`Channel or user name` 같은 채널 선택 입력과 메시지 검색 입력은 목적이 다르다.
채널 선택기에는 채널 이름을, 메시지 검색에는 검색식을 넣는다. 입력의 이름은 사이트
언어에 따라 달라지므로 현재 관측에 나온 이름으로 찾는다.

기간·키워드가 있는 메시지 수집은 메시지 검색에서 `in:<channel>`과 요청에 맞는
`after:`, `before:`, `on:` 조건을 사용한다. 기간 조건은 사용자가 요청한 기간
그대로 넣는다.
검색 입력, 결과 선택, 채널 메시지 작성란을 구분하고 현재 스키마가 제공하는
입력·제출 수단만 사용한다. fill은 값만 바꾼다. Enter·제출은 별개의 동작이다.

## 읽은 범위를 유지한다

검색 결과나 채널의 메시지 영역에서 작성자·시각·본문·관측된 링크를 수집한다.
필요한 스레드만 열고 새 관측에서 본문과 답글을 구분한다. 같은 메시지 링크가
있으면 그것으로 중복을 구분하고, 링크가 없으면 시각·작성자·본문을 함께 비교한다.

Slack의 화면에는 일부 메시지만 렌더링될 수 있다. BrowserRead의
`truncated=false`는 그때 렌더링된 화면의 응답이 잘리지 않았다는 뜻이다.
결과의 다음 페이지·스크롤·스레드와 요청 범위를 대조하고 아직 읽지 않은 범위를
남긴다. 요약을 공유하는 작업은 별도의 수신 대상과 전송 권한을 따른다.
별도 Slack API 수집 버퍼는 브라우저 화면과 다른 출처다. 같은 서비스
이름이어도 workspace·인증·수집 범위가 같다는 증거가 아니다. Browser Lane으로
요청받은 수집은 그 출처를 유지하고, 막힌 동작과 아직 못 읽은 범위를 보고한다.

검색 문법: [Slack 공식 검색 안내](https://slack.com/help/articles/202528808-Search-in-Slack).

## Inactive channel tabs

A changed Slack URL or title can precede rendered channel content. If BrowserTabs
reports the selected tab as inactive and the body remains pending or belongs to the
previous channel, follow the explicit tab activation guidance in browser-lanes
(`references/observed-regions-link-follow-and-tab-activation.md` from the Skill root): use
`BrowserInteract action=activate_tab` on the observed clientId/tabId/expectedUrl,
then read and verify the actual channel body. Activation is an explicit step
for that one tab, and its receipt confirms tab selection only.
