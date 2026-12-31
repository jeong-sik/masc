### Fixed

- Keeper가 `masc_keeper_delegate_status`·`masc_keeper_delegate_status_many`로
  끝난 위임의 답(`completed_reply`)을 동기 조회할 때도 비동기 위임 완료 알림과
  마찬가지로 위임 대상 Keeper의 세션 글쓴이(`Outside_text_writer.handed`)를
  호출한 Keeper의 세션 기록으로 옮긴 뒤 답을 돌려줍니다. 위임 대상의 기록을
  지운 뒤에 조회하면 그 답을 쓴 대화의 글쓴이도 함께 옮깁니다. 세션 기록을
  갱신하지 못하면 답을 돌려주지 않습니다.

### Changed

- Keeper 브라우저 도구(`masc_browser_goto`, `masc_browser_read`,
  `masc_browser_tabs`, `masc_browser_interact`, `masc_browser_act`의
  `open_tab`·`back`·`forward`·`reload`·`accept_dialog`)가 세션 기록에 최상위
  페이지·탭 주소의 `Web_domain`과 `Addon_output ("browser", tool_name)`을
  남깁니다. 본문 안의 링크 도메인은 적지 않으며, `masc_browser_tabs`의 연결
  목록(`mode = "connections"`)이나 빈 탭 목록은 외부 글쓴이를 더하지
  않습니다. 페이지를 받은 뒤 실패한 읽기(예: `expectedUrl`과 다른 주소)와
  일부만 된 뒤 실패한 조작·이동도 답에 실린 페이지의 글쓴이를 남깁니다.
  여러 단계 조작(`workflow`)은 시작 페이지와 `goto`·`fetch` 단계의 도메인을
  실행 전에 적어, 중간에 멈춰도 남습니다.
- 이미 Patchbay `[[outside_text]]` 규칙에 `web` 또는 `addon_outside`를 켜 둔
  Keeper(예: `outside-text-guard` 템플릿)는 브라우저 읽기·이동 뒤 `ask`에 적은
  외부·쓰기 작업 전에 승인을 묻습니다. 위임 상태 조회는 위임 대상의 글쓴이를
  모두 옮기므로 `linked_person`·`guest`·`stranger`·`bot` 등 규칙에 적은 다른
  글쓴이에도 묻습니다. 브라우저 쪽만 되돌리려면 규칙에서 `web`·`addon_outside`를
  빼고, 모두 되돌리려면 패치를 끄면(`enabled = false`) 됩니다.
