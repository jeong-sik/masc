# 관측한 영역·링크 이동·탭 활성화

필요할 때만 browser-lanes와 함께 읽는다. 현재 도구 목록과 스키마가 우선한다.

## 관측한 영역

후보 선택이나 예상하지 못한 화면에서는 관측하고 판단한다. 성공은 요청한 대상·범위·결과로 판정하고
단계별 실패와 출처를 남긴다. 중간 실패 뒤에는 이미 적용된 단계와 결과가 불명확한
단계를 재관측해 남은 작업을 결정한다. 적용된 조작을 다시 하면 같은 동작이 한 번 더 일어난다.

현재 스키마가 지원하면 BrowserRead의 `regions`로 의미 영역 목록을 읽고,
반환된 documentId/nodeId를 `scope`로 전달해 `scene`을 읽는다. scope를 무시한
응답은 도구가 오류로 돌려준다. 같은 영역을
새로 읽을 때도 scope를 유지하고, reload/detach 거절은 새 관측으로 해소한다.

## 링크 이동

BrowserInteract 클릭 응답은 조작 접수와 원래 탭 정체를 나타낸다. 목적지 로딩 완료와
SPA 채널 내용 전환은 후속 관측으로 확인한다. 링크가 새 탭을 열 수 있으므로 BrowserTabs와
페이지 관측에서 목적지를 식별한 후 그 탭의 영역을 읽는다. URL만 바뀌어도 메시지는
이전 채널일 수 있다. 요청 채널의 제목·영역·본문을 확인하고, 전환 중이거나 목적지가
아직 관측되지 않으면 미확인으로 남겨 다음 관측에서 판단한다. 이미 적용된
클릭을 다시 누르면 같은 동작이 한 번 더 일어난다.

관측된 같은 탭 HTTP(S) 링크를 따라갈 때는 `BrowserInteract action=follow_link`로
이동한 뒤 `BrowserRead`로 목적지를 읽는다. 보이는 본문은 `mode=scene`, 영역을 먼저
골라야 하는 화면은 `mode=regions`로 읽는다. 본문이 요청한 내용을 충족하면 그
읽기로 끝낸다. `follow_link`는 실제 href를 검증하고
직접 이동하므로 클릭 핸들러를 실행하지 않는다. 새 창 대상·다운로드는 이동 전에
거절된다. 응답의 `destinationUrl`은 가려는 URL이지 로딩 증거가 아니다. 후속 본문
또는 영역 읽기는 `destinationUrl`을 `expectedUrl`로, 응답의 `navigationSource`를
그대로 넘겨 확인한다.
전환 오류이면 같은 clientId/tabId를 expectedUrl 없이 읽어 실제 URL과 내용을
확인한다. 원래 urlBefore이면 아직 이동 중일 수 있다. 다른 URL이면 리다이렉트·
정규화·로그인 화면일 수 있다. 사이트 참조로 workspace·
채널·제목·본문을 검증한 뒤 실제 관측 URL을 새 expectedUrl로 지정한다. 미확인
목적지는 미확인으로 남긴다. 재시도는 읽기로 한다. 이동을 다시 하면 같은 이동이 한 번 더 일어난다.
URL이 일치해도 사이트 내용의 준비는 채널 제목과 본문으로 검증한다.

For same-URL follows, preserve the returned `navigationSource` together with
`expectedUrl` on the destination read and on read-only retries. The destination read must observe a new
document ID before accepting a reload. With this guard, a read that still sees the
old document is refused; different-URL SPA navigation may retain its document identity.

Keep navigationSource when omitting expectedUrl to inspect a possible redirect;
a source-URL observation from the original document is still pending.

## Explicit live tab activation

When an observed live tab is inactive and its body still shows pending or previous
content after a channel transition, `BrowserInteract action=activate_tab` can select
that exact tab. Preserve the observed clientId, tabId and expectedUrl. This is an
explicit action, not an automatic step in every read. It does not
change the URL or reload.

An active=true receipt confirms tab selection only. Read the same tab again and
verify the requested channel body and scope before collecting context. If activation
fails after dispatch, inspect the tab state before retrying. A prior link click or
follow may already have taken effect; replaying it runs it a second time.
