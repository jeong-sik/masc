# Slack에서 질문하고 입력받기

## 버튼이나 드롭다운으로 답 받기

결정을 물을 때 `masc_ask`에 질문을 한 개 보낸다. MASC가 기록된 선택지로 직접 컨트롤을 만든다.
Slack에 보낸 본문과 선택지는 그 대화를 읽는 사람 모두에게 보인다. 개인 답이나 비밀을 넣지 않는다.
같은 질문을 `keeper_surface_post`로 다시 쓰지 않는다.

```json
{"questions":[{"header":"배포 대상","prompt":"어느 환경에 배포할까요?","mode":"multi","choices":[{"label":"검증"},{"label":"스테이징"}]}]}
```

- 등록된 운영 Keeper의 Slack 주인만 해당 메시지에서 답할 수 있다. 손님에게 도구 승인이나 질문 결정을 맡기지 않는다.
- `single`은 25개까지 버튼, 26~100개는 드롭다운이다. `multi`는 100개까지 드롭다운에서 선택한 뒤 **답 보내기**로 확정한다.
- 라벨은 겹치지 않게 75자 안에 쓴다. 본문이 섹션을 넘거나 라벨이 가려져야 할 때, 질문이 여러 개일 때, 자유 입력이나 개인 Keeper의 질문에는 대시보드를 쓴다.
- `slack_post`가 `waiting_for_approval`이면 승인을 기다린다. `unconfirmed`라면 전송 여부를 확인한다. 게시 결과와 질문의 답은 별개다.
- 링크를 여는 버튼에는 `url`을 넣는다. 직접 쓴 `action_id`는 도구를 실행하지 않는다. 도구 승인과 질문용 식별자는 호스트가 만든다.

[버튼](https://docs.slack.dev/reference/block-kit/block-elements/button-element/) · [선택 메뉴](https://docs.slack.dev/reference/block-kit/block-elements/select-menu-element/) · [여러 항목 선택](https://docs.slack.dev/reference/block-kit/block-elements/multi-select-menu-element/)

## 버튼 위치와 입력

- [일반 작업](https://docs.slack.dev/reference/block-kit/blocks/actions-block/)의 `actions.elements`에는 버튼이나 선택 메뉴 등 상호작용 요소를 25개까지 넣는다. 그림은 `image` 블록이나 `section.accessory`에 둔다.
- [메시지 하단 작업](https://docs.slack.dev/reference/block-kit/blocks/context-actions-block/)의 `context_actions.elements`에는 [피드백](https://docs.slack.dev/reference/block-kit/block-elements/feedback-buttons-element/) `feedback_buttons`와 [아이콘 버튼](https://docs.slack.dev/reference/block-kit/block-elements/icon-button-element/) `icon_button`만 합쳐 5개까지 넣는다. 피드백 양쪽에는 `text`와 `value`가 필요하고, 현재 아이콘은 `trash`만 지원한다. 일반 `button`을 넣지 않는다. 직접 쓴 버튼은 Keeper의 기본 피드백 수집이나 메시지 삭제 기능에 연결되지 않는다.
- [입력](https://docs.slack.dev/reference/block-kit/blocks/input-block/)의 `label`과 선택적인 `hint`에는 2,000자 이하의 `plain_text`를 쓴다. [파일 입력](https://docs.slack.dev/reference/block-kit/block-elements/file-input-element/)은 모달용이다. 대화에서 파일을 받아야 하면 사용자가 메시지에 직접 첨부하도록 안내한다.

[Slack 요소 목록](https://docs.slack.dev/reference/block-kit/block-elements/)에서 `Messages`를 지원하는지 확인하고 [공식 SDK의 블록별 요소](https://github.com/slackapi/node-slack-sdk/blob/main/packages/types/src/block-kit/blocks.ts)에 맞춰 위치를 고른다. 응답을 받아 이어서 일할 때는 `masc_ask`를 쓴다. 직접 작성한 메뉴나 버튼의 `action_id`에 Keeper의 처리기가 자동으로 연결되지는 않는다.

| 요소 | 놓을 수 있는 자리 |
|---|---|
| 날짜, 시각, 체크박스, 라디오 버튼, 선택 메뉴 | `section.accessory`, `actions`, `input` |
| 일반 버튼, [워크플로 버튼](https://docs.slack.dev/reference/block-kit/block-elements/workflow-button-element/), 더보기 메뉴 | `section.accessory`, `actions` |
| [날짜와 시각을 같이 고르는 요소](https://docs.slack.dev/reference/block-kit/block-elements/datetime-picker-element/) | `actions`, `input` |
| [일반 텍스트 입력](https://docs.slack.dev/reference/block-kit/block-elements/plain-text-input-element/) | `input` |

- [정적 메뉴](https://docs.slack.dev/reference/block-kit/block-elements/select-menu-element/)는 `options`와 `option_groups` 중 하나만 쓴다. 메뉴와 각 그룹은 100개까지, 체크박스와 라디오 버튼은 10개까지, [더보기](https://docs.slack.dev/reference/block-kit/block-elements/overflow-menu-element/)는 5개까지다.
- [선택지](https://docs.slack.dev/reference/block-kit/composition-objects/option-object/)의 `text`는 75자, `value`는 150자까지다. 선택 메뉴와 더보기의 문구는 `plain_text`다. 체크박스와 라디오 버튼에는 `mrkdwn`도 가능하다. 선택지에 `url`을 쓸 수 있는 곳은 더보기뿐이다.
- [화면별 지원 목록](https://docs.slack.dev/block-elements.json)에 따라 숫자·이메일·URL·파일 입력은 모달에서만 쓴다. [리치 텍스트 입력](https://docs.slack.dev/reference/block-kit/block-elements/rich-text-input-element/)은 모달과 홈 탭에서만 가능하다. 메시지에 서식을 넣을 때는 `rich_text`를 쓴다.
