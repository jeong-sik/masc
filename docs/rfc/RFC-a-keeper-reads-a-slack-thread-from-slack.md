---
rfc: "a-keeper-reads-a-slack-thread-from-slack"
title: "A Keeper Reads a Slack Thread from Slack"
status: Draft
created: 2026-12-15
updated: 2026-12-18
author: vincent
related: ["a-keeper-answers-its-slack-guests", "a-keeper-has-its-own-slack-app", "a-slack-app-is-one-keepers-agent"]
---

# RFC a-keeper-reads-a-slack-thread-from-slack: Keeper 가 Slack 스레드를 Slack 에서 읽어요

## 0. 요약

Keeper 를 스레드 중간에 부르면 앱이 들어오기 전의 글처럼 로컬 대화 기록에 없는 내용을 알기 어려워요. 지금 Slack 에서는 전달받은 이벤트만 기록해요. Discord 는 Keeper 가 읽기를 요청하면 Discord API 에서 바로 가져와요.

이 RFC 는 Slack 에 같은 읽기를 더해요.

- `keeper_surface_read` 에 Slack 용 `thread` 모드를 더해요. Keeper 가 부르면 `conversations.replies` 로 그 스레드의 글을 한 쪽 읽어요.
- Slack 에서 한 쪽씩 읽고, 스레드를 따로 복제해 두지 않아요. 도구 결과에는 기존 보관과 큰 응답의 나눠 읽기 규칙이 적용돼요.
- 턴마다 스레드 글을 자동으로 넣지 않아요. 읽을지는 Keeper 가 골라요.
- 토큰은 지금 쓰는 앱의 봇 토큰이에요. `Vin` 처럼 `channels:history`·`im:history` 가 있는 앱은 scope 를 더하지 않아요. user 토큰은 쓰지 않아요.

## 1. 일어난 일

| 확인한 것 | 값 | 근거 |
|---|---|---|
| masc 에서 `conversations.replies` 를 부르는 곳 | 0 | `rg "conversations\.replies" lib` |
| `keeper_surface_read` 기본 모드 `local` 이 읽는 곳 | Keeper 자신의 대화 기록(`Keeper_chat_store.load_history_page_result`) | `lib/keeper/keeper_tool_in_process_runtime.ml` 1188행 부근 |
| Discord 용 읽기 모드 | 7개(`channel`, `messages`, `members`, `member`, `emojis`, `roles`, `channels`). Keeper 가 부를 때 Discord API 를 불러요 | 같은 파일 578행 `surface_read_mode` |
| Slack 용 읽기 모드 | `local` 하나 | 같은 파일 578행 |
| Discord 스레드 | 부모 채널이 연결돼 있고, 게이트웨이가 그 스레드를 등록했거나 대화 정보가 부모를 알려 주면 스레드 채널도 읽어요 | 같은 파일 `discord_bound_channel_of` 와 그 위 주석 |
| 새 스레드 답글이 턴이 되는 조건 | `trigger_policy` 기본값 `mention_or_thread`: 멘션, Keeper 가 들어간 스레드의 답글 | `docs/guides/slack-keeper-app.ko.md` 「어떤 글이 턴이 되나」 |
| 손님 대화에서 스레드 글을 읽어 넣는 일 | 하지 않는 일로 정해 둠(사용자 결정) | `RFC-a-keeper-answers-its-slack-guests` §4 |
| `Slack_lane`(`conversations.history` 를 모으는 메모리 버퍼)에 쓰는 곳 / 읽는 곳 | 1 / 0 | `rg "Slack_lane" lib`: 쓰기는 `server_slack_poll_lane.ml` 의 `Lane.push` 뿐이에요. 파일 머리 주석은 TUI 탭과 Keeper 읽기 도구가 읽는다고 적지만 부르는 곳을 못 찾았어요 |
| `Slack_lane` 의 글에 스레드 정보(`thread_ts`)가 있는가 | 없음 | 읽어 온 `Rest.message` 에는 `thread_ts` 가 있지만 `lane_message` 로 옮길 때 빠져요 |

Keeper 가 부르기 전의 스레드 글을 모르는 이유는 둘이에요.

- 멘션이 없는 글도 앱이 이벤트를 받으면 대화에 남을 수 있어요(`server_slack_in_process_gateway.ml:418-432`). 앱이 참여하기 전이라 이벤트가 오지 않았거나 로컬 기록에서 빠진 글은 이 방법으로 읽을 수 없어요.
- Slack 에서 다시 가져오는 읽기가 없어요.

아직 재지 않은 것: 실제 Keeper 가 스레드 중간에서 불렸을 때 앞 글을 보는지. 이 RFC 의 §5 시험으로 재요.

## 2. 제안

### 2.1 도구

`keeper_surface_read` 의 `mode` 에 `thread` 를 더하고 `thread_ts` 를 받아요. `surface` 는 `slack` 이어야 해요.

| 인자 | 뜻 |
|---|---|
| `surface` | `slack` |
| `mode` | `thread` |
| `channel_id` | 읽을 채널이나 DM 의 ID(`C…`, `G…`, `D…`). 전용 Slack 앱을 가진 Keeper 는 꼭 줘야 해요 |
| `thread_ts` | 스레드를 가리키는 글의 `ts`. 보통 뿌리 글의 시각을 써요. 필수예요. 숫자 두 덩어리를 점으로 이은 꼴이 아니면 거절해요 |
| `limit` | 한 번에 읽을 글 수. `keeper_surface_read` 의 기존 `limit` 이에요(기본 20, 1~100 밖의 값은 가까운 값으로 맞춰요) |
| `cursor` | 이어 읽을 때 앞 응답의 `next_cursor`. 빈 문자열은 거절해요 |

돌려주는 값은 채널, `thread_ts`, 글 목록(`ts`, `user_id` 또는 `bot_id`, `subtype`, `thread_ts`, `text`), 글 수, `has_more`, `next_cursor` 예요. 글은 Slack 이 반환한 순서로 보여 줘요. 도구 결과의 `has_more` 는 이 커서로 다음 쪽을 읽을 수 있다는 뜻이에요.

### 2.2 Slack 호출

`Slack_rest_client` 에 `conversations_replies` 를 더해요. 요청을 만드는 함수와 응답을 읽는 함수를 나누고 호출마다 한 쪽만 가져와요. scope 가 모자라면 `Slack_api` 오류로 보여요.

- [Slack 의 커서 방식](https://docs.slack.dev/apis/web-api/pagination/)에 따라 `response_metadata.next_cursor` 가 있으면 같은 채널·스레드에서 그 값을 그대로 넘겨요. 커서가 있으면 글 수가 적거나 시간 범위의 `has_more` 가 거짓이어도 다음 쪽을 읽어요.
- 커서가 비어 있고 더 읽을 글이 없으면 `has_more=false`, `next_cursor=null` 을 돌려줘요. Slack 이 `has_more=true` 라고 했는데 쓸 수 있는 커서가 없으면 더 읽을 수 없는 응답으로 보고 오류를 돌려줘요.
- 기존 `conversations.history` 의 시간 범위와 커서 판정은 그대로 둬요.

토큰은 `Slack_apps.bot_token_for ~keeper_name` 이에요. 반응 도구가 이미 이 길로 가요.

### 2.3 허용 범위

반응 도구가 쓰는 채널 선택(`slack_reaction_channel`)을 그대로 써요. 전용 Slack 앱을 가진 Keeper 는 앱이 속한 채널·DM 의 ID 를 직접 주고, 멤버십은 Slack 이 검사해요. 공용 앱을 쓰는 Keeper 는 연결된 채널만 읽어요. 이 턴이 온 DM 은 읽지 못해요. 디스패처가 읽기 도구에는 턴의 대화 채널(`continuation_channel`)을 넘기지 않기 때문이에요. 반응·게시 도구는 넘겨요. 봇이 멤버가 아닌 채널은 Slack 이 `not_in_channel` 로 거절하고, 그 오류 문구를 그대로 보여 줘요.

Slack 의 오류 코드를 보고 갈리는 분기는 없어요. 오류의 종류(네트워크, 429, Slack 의 거절, 모양이 틀린 응답)만 도구 오류 코드로 옮겨요.

이 모드는 Keeper 턴이 부르는 도구에만 열어요. 손님 walk(손님 말에 답하는 일회용 실행)에는 열지 않아요. 스레드 글에는 주인과 다른 손님의 말이 섞여 있어서, 읽은 글이 한 손님의 대화 맥락에 들어가면 그 손님이 쓰지 않은 말이 그 손님의 대화가 돼요. 손님 walk 에 줄 도구를 고르는 쪽(`RFC-a-patch-cable-runs-a-named-keeper-walk`, 아직 병합 전)은 이 도구를 「줄 수 없는 읽기 도구」로 분류해야 해요.

### 2.4 채널의 최근 글

스레드만 읽을 수 있으면 「그 채널에서 오늘 무슨 얘기가 있었나」에 답하지 못해요. 2026-12-17 운영 로그에서 Keeper 가 `surface=slack` 으로 채널 글을 읽으려다 「Discord live read modes require surface='discord'」로 거절됐어요. 그 뒤 브라우저로 Slack 웹을 여는 다른 Keeper 에게 일을 넘겼어요. Discord 는 같은 읽기를 `messages` 모드로 이미 해요.

- `mode=messages` 를 `surface` 로 나눠요. `emojis` 와 같아요. `surface=slack` 이면 Slack 의 채널이나 DM 을, `surface=discord` 면 지금처럼 Discord 채널을 읽어요. 둘이 아니면 「mode='messages' requires surface='slack' or surface='discord'」로 거절해요.
- Slack 쪽은 `conversations.history` 를 Keeper 가 부를 때 한 쪽 읽어요. 인자와 결과는 §2.1 의 스레드 읽기와 같고 `thread_ts` 만 없어요. 글은 Slack 이 주는 대로 최신 글이 먼저예요. 파일과 반응도 스레드 글처럼 실어요. 글마다 `writer`(글쓴이가 이 턴의 주인공과 어떤 사이인지)도 스레드와 같은 판정으로 실어요. 같은 Slack 글이 읽는 모드에 따라 처지 표시가 있다 없다 하지 않게 하려는 거예요. 판정에 쓰는 자리(`place`)는 읽는 채널이에요.
- 이어 읽기는 스레드처럼 커서로만 해요. `Slack_rest_client.channel_messages` 가 같은 메서드를 커서 규칙으로 읽어요. 폴 레인이 쓰는 `conversations_history` 의 시간 범위 판정은 그대로 둬요.
- Slack 은 채널 기록에 스레드 답글을 넣지 않아요. 채널로도 보낸 답글만 예외예요. `thread_ts` 가 자기 `ts` 와 같은 글이 스레드를 연 글이고, Keeper 는 그 `ts` 로 `mode=thread` 를 불러 답글을 읽어요.
- 채널 선택, 토큰, 쓴 사람의 워크스페이스 채우기, 오류 코드는 §2.2·§2.3 과 같아요. 손님 walk 에 열지 않는 까닭도 같아요.

### 2.5 층

1. 이 RFC.
2. `Slack_rest_client.conversations_replies` 와 요청·응답 시험.
3. `thread` 모드, 도구 정의(`config/tools/keeper_surface_read.toml`)의 `mode` 설명과 `thread_ts` 인자, 시험.

## 3. 하지 않는 것

- 턴마다 스레드 글을 자동으로 넣는 일. 손님 RFC 의 결정을 따라 Keeper 가 골라요.
- `Slack_lane` 에 스레드 글을 모으는 일. 그 버퍼는 읽는 곳이 없고 최근 글만 보여 주는 뷰예요.
- 스레드 전용 저장소나 주기적으로 갱신하는 캐시를 만드는 일. 기존 도구 결과가 클 때는 저장소에 보관하고 참조로 나눠 읽을 수 있어요(`lib/tool_projection/tool_projection.ml:147-166,185-193`).
- 손님 walk 에 `thread` 모드를 주는 일. 이유는 §2.3 에 적었어요. 손님 대화 키(`keeper_slack_guest_conversation.ml` 의 `key`)는 지금 `engine_name`, `team_id`, `channel_id`, `thread` 로만 나뉘고 손님별 구분이 없어요. 손님별로 나누는 일은 손님 답변 쪽에서 따로 다루고 있어서 이 RFC 는 건드리지 않아요.
- user 토큰과 새 scope.
- Discord 변경. 스레드 채널은 이미 `messages` 모드의 연결 검사를 통과할 수 있어요. 실제 스레드로 읽어 본 적은 없어요.

## 4. 위험과 한계

- 읽은 글은 남이 쓴 글이에요. 이 RFC 가 더하는 장치는 없고, 위험한 도구는 지금처럼 승인 흐름을 거쳐요.
- [Slack 의 호출 한도](https://docs.slack.dev/reference/methods/conversations.replies/)는 설치 조건에 따라 달라요. 조직 내부 앱과 Marketplace 승인 앱은 Tier 3 를 유지해요. 2025년 5월 29일 이후에 생성됐거나 새로 설치된 외부 배포 앱 중 Marketplace 승인이 없는 경우에는 분당 1회, 한 번에 최대 15건으로 제한될 수 있어요. 실제 배포 유형을 확인해야 해요. 429 는 `rate_limited` 로 보여요.
- [Slack 의 `ts` 인자](https://docs.slack.dev/reference/methods/conversations.replies/)는 뿌리 글과 답글의 시각을 모두 받아요. 답글이 없는 일반 글을 지정하면 한 건만 반환해요. 도구는 `ts` 가 뿌리인지 따로 검사하지 않아요.
- 공용 앱 Keeper 가 자기 DM 스레드를 읽는 길은 이 RFC 에 없어요. 열려면 디스패처가 읽기 도구에 `continuation_channel` 을 넘겨야 하고, `handle_surface_read_with_outcome` 의 시그니처가 바뀌어요. 전용 Slack 앱을 가진 Keeper 는 `channel_id` 를 늘 직접 주므로 영향이 없어요.
- Slack 이 200 응답의 `ok:false` 로 돌려주는 서버 쪽 오류(`fatal_error`, `internal_error`)도 `precondition_failed` 로 보여요. 갈라 보이려면 오류 문자열이 아니라 REST 클라이언트가 형으로 나눠야 하고, 이 RFC 는 하지 않아요.
- HTTP 오류의 응답 본문은 길이 제한 없이 도구 결과에 실려요. Discord 읽기 경로도 같아요.

## 5. 확인 방법

- 요청 만들기: `channel`, `ts`, `limit`, `cursor` 가 폼에 실려요.
- 응답 읽기에서는 `ok:false` 의 거절과 잘못된 응답을 구분해요. 시간 범위 표시가 거짓이어도 커서가 있으면 다음 쪽으로 이어지는지, 참인데 커서가 없으면 누락을 알리는지 확인해요.
- 모드: `mode=thread` 는 `surface=slack` 에서만 받고, `thread_ts` 가 없거나 형식이 틀리거나 `cursor` 가 빈 문자열이면 거절해요. 이 거절은 채널 선택과 토큰 읽기와 Slack 호출보다 앞이라 네트워크 없는 시험으로 확인해요.
- 오류 코드: 네트워크·HTTP·429·Slack 의 거절·읽을 수 없는 응답이 각각 어떤 도구 오류 코드가 되는지는 표로 시험해요.
- 실제 스레드 조회를 확인할 때는 앱을 초대하기 전에 테스트 스레드에 식별 문구가 서로 다른 글 두 개를 남겨요. 앱을 초대한 후 두 문구가 Keeper 의 로컬 기록에 없음을 확인하고, 내용을 인용하지 않은 채 스레드에서 Keeper 를 불러 앞 글의 요약을 요청해요.
- 같은 채널·스레드에 대한 `mode=thread` 호출과 두 글의 시각, 답변에 반영된 내용을 대조해요. 첫 쪽에 두 글이 모두 없다면 앞 응답의 커서로 다음 쪽을 읽은 기록도 확인해요. 로컬 기록에 문구가 이미 있거나 실제 호출을 확인하지 못하면 성공으로 세지 않아요.

## 6. 구현에서 정한 것

- `thread_ts` 를 생략하면 거절해요. 턴이 온 스레드를 기본값으로 쓰지 않아요.
- `limit` 은 `keeper_surface_read` 의 기존 규칙을 따라요.
- 스레드 뿌리 글도 Slack 응답에 있으면 그대로 결과에 들어가요.
