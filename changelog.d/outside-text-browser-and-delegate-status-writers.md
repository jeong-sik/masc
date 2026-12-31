### Fixed

- Keeper가 `masc_keeper_delegate_status`·`masc_keeper_delegate_status_many`로
  끝난 위임의 답(`completed_reply`)을 동기 조회할 때도 비동기 위임 완료 알림과
  마찬가지로 위임 대상 Keeper의 세션 글쓴이(`Outside_text_writer.handed`)를
  호출한 Keeper의 세션 기록으로 옮긴 뒤 답을 돌려줍니다. 세션 기록을 갱신하지
  못하면 답을 돌려주지 않습니다.

### Changed

- Keeper 브라우저 도구(`masc_browser_goto`, `masc_browser_read`,
  `masc_browser_tabs`, `masc_browser_interact`, `masc_browser_act`의
  `open_tab`·`back`·`forward`·`reload`·`accept_dialog`)가 세션 기록에 최상위
  페이지·탭 주소의 `Web_domain`과 `Addon_output ("browser", tool_name)`을
  남깁니다. 본문 안의 링크 도메인은 적지 않으며, `masc_browser_tabs`의 연결
  목록(`mode = "connections"`)이나 빈 탭 목록, 실행 전 실패는 외부 글쓴이를
  더하지 않습니다.
- 이미 Patchbay `[[outside_text]]` 규칙에 `web` 또는 `addon_outside`를 켜 둔
  Keeper(예: `outside-text-guard` 템플릿)는 브라우저 읽기·이동이나 위임 상태
  동기 조회 뒤 `ask`에 적은 외부·쓰기 작업 전에 승인을 묻습니다. 기존처럼
  묻지 않게 되돌리려면 해당 Patchbay 규칙에서 `web`·`addon_outside`를 빼거나
  패치를 끄면(`enabled = false`) 됩니다.
