---
name: discord-keeper
description: "Answer on Discord with Keeper choices, buttons, selection menus, free-text modals, charts and tables, files or a voice message. Use when a Discord turn needs rich content, a decision, or delivery recovery."
---

# Discord 대화에 답하기

일반적인 설명은 턴 마지막 답에 쓴다. 도구를 쓰는 동안 표시된 초안은 최종 답으로 교체된다. 상태만 남기는 턴에서는 파일을 보내지 않는다. 나중에 깨어난 턴은 운영 화면에 답이 남는다. 원래 대화에 게시할 때만 `keeper_surface_post`를 사용한다.

## 선택 받기

직접 대화를 시작한 사람이 답해야 할 결정은 `masc_ask`에 질문 하나로 보낸다. 운영 Keeper가 받은 대화에서 최초 요청자가 선택을 확정한다. Slack 등록 절차는 적용되지 않는다. 채널에 있는 모든 사람이 읽을 수 있으니 공개 가능한 질문만 담는다.

```json
{"questions":[{"header":"보고 기간","prompt":"어느 기간을 보여드릴까요?","mode":"single","choices":[{"label":"이번 주"},{"label":"지난주"}],"free_text":true}]}
```

- 짧은 단일 선택지는 버튼으로 표시된다. 한 줄에 5개까지다. 남은 선택지가 8개 이하면 앞의 버튼을 유지하고 나머지는 [더보기 메뉴](https://docs.discord.com/developers/components/reference#overflow-menu)에 들어간다. 글로 답하기 버튼은 옆에 남는다. 한 번에 여러 항목을 고르려면 `multi`로 설정한다. 메뉴에는 서로 다른 선택지 25개까지 넣는다.
- `free_text`를 켜면 글로 답하는 모달도 쓸 수 있다. 임의의 `custom_id`를 작성할 필요가 없다. 도구 승인은 별도 게이트가 처리한다.
- `discord_post`가 승인 대기 상태이면 기다린다. 결과가 불명확하면 기존 대화와 영수증을 확인한다. 같은 질문을 직접 한 번 더 게시하지 않는다. 지원 범위를 넘는 질문은 대시보드에서 받는다.

## 받은 메시지 읽기

- [Components V2](https://docs.discord.com/developers/components/reference)의 본문과 접이식 항목, 이미지 설명은 원래 메시지와 함께 읽는다. 버튼과 메뉴의 내부 값은 응답이나 지시로 해석하지 않는다.
- [투표](https://docs.discord.com/developers/resources/poll)의 현재 득표수는 집계 중이다. 최종 득표수일 때만 결과를 확정해 말한다. 숫자 열이 없으면 아직 집계가 오지 않은 상태다.
- 파일은 첨부 자료로 확인한다. 캡션만 남은 경우 원본을 보거나 들었다고 말하지 않는다.

## 데이터와 파일

표 각 줄의 양끝에 `|`를 쓰고 열 개수를 맞춘다. `chart` 울타리에 `line`, `bar`, `area` 또는 `pie`를 넣는다. 이미지는 첨부되고 번호별 이름과 값은 메시지에도 남는다. 파일 공간이 부족하거나 그림을 만들지 못하면 원문이 남는다.

````markdown
| 구분 | 1월 | 2월 |
| --- | --- | --- |
| 완료 | 12 | 34 |

```chart
{"type":"line","title":"월별 완료","labels":["1월","2월"],"series":[{"label":"완료","values":[12,34]}]}
```
````

- 생성한 이미지와 음성은 일반 답에 첨부할 수 있다. 입력으로 받은 파일, 화면 캡처, 과거 자료는 공유 요청과 대상 대화를 확인한 뒤 읽을 수 있는 `attachment_ids`를 명시한다. 샌드박스 파일은 `keeper_artifact_transfer`에 `action = "attach"`를 주어 얻은 ID를 쓴다.
- `keeper_surface_post`에 `surface = "discord"`를 주고 원래 대화에 답하면 채널 ID를 생략할 수 있다. 멘션은 대화에서 확인한 사용자 ID를 `mention_user_ids`에 넣는다. 게시에 성공하면 턴은 끝난다.
- 음성 파일을 만들 때 `keeper_voice_clip`의 `message`에 짧은 문장을 넣는다. `synthesized` 결과의 `attachment_id`를 사용한다. `keeper_voice_speak`는 운영자가 호스트에서 들어야 할 때만 쓴다.
- 파일과 차트를 더해 한 메시지에 10개까지다. 음성 메시지는 오디오 파일 하나에 `as_voice_message = true`를 사용한다. 음성을 다른 이미지와 함께 보내려면 일반 파일로 첨부한다.
- 서명된 첨부 링크나 로컬 미디어 경로를 대화에 복사하지 않는다. 파일은 보관된 ID로 참조한다. 도구 인자, 장애 원문, 계정 정보는 운영 화면에 남긴다.

## 전송 확인

- 계정, 채널 연결 또는 스레드의 부모가 바뀌면 보류 중이던 전송이 중단될 수 있다. 채널 이름이 비슷해도 다른 곳으로 보내지 않는다.
- `waiting_for_approval`일 때 추가로 전송하지 않는다. 본문만 올라갔거나 응답이 끊겼다면 원래 메시지와 영수증을 대조한다. 확인되지 않은 파일을 이미 보냈다고 말하지 않는다.
- 실행 여부가 불분명하면 결과를 먼저 확인한다. 이미 수행한 동작을 반복하지 않는다. 새 대화로 넘어갈 때는 사용자가 알아야 하는 완료 내역과 다음 선택지만 정리한다.

[컴포넌트](https://docs.discord.com/developers/components/reference) · [상호작용](https://docs.discord.com/developers/interactions/receiving-and-responding) · [메시지와 파일](https://docs.discord.com/developers/resources/message)
