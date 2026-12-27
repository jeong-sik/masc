---
rfc: "a-keeper-shows-its-state-on-the-slack-home-tab"
title: "Keeper 의 상태(대기·작업 중·오프라인)를 Slack 앱 홈 탭에 보인다"
status: Draft
created: 2026-12-17
updated: 2026-12-24
author: claude
related: ["a-keeper-uses-slack-to-the-full", "a-keeper-answers-slack-with-rich-blocks-and-files", "a-keeper-has-its-own-slack-app"]
---

# RFC: Keeper 의 상태를 Slack 앱 홈 탭에 보인다

## 1. 문제

Slack 에서 Keeper 에게 말을 걸어도 지금 받을 수 있는 상태인지 알 수 없다.
서버가 꺼져 있어도 점은 초록이다. Keeper 가 일하는 중인지 쉬는 중인지도 보이지 않는다.
사용자 요청(2026-12-17): 「Online / Offline 알리는 게 좋겠음. 마지막 상태, 서버 꺼지면 off, 부팅 중인지, 스탠바이인지, busy 인지」.

이 RFC 가 정하는 것은 Keeper **한 개 단위** 상태다. 메시지 한 개 단위 상태는 §3.2 E1(반응)이 이미 다룬다(`a-keeper-uses-slack-to-the-full`).
두 RFC 는 같은 operation 상태를 쓰지 않는다. 이 RFC 는 E1 의 operation 상태를 읽지 않는다.

## 2. 지금 있는 것 (2026-12-17, main `368e632b05a`)

| 항목 | 사실 | 근거 |
|---|---|---|
| Keeper 한 개의 상태 | `Not_registered` · `Between_turns` · `In_turn {age_s}`, 큐는 `queued_count`·`oldest_queued_age_s` | `lib/keeper/keeper_delegate_targets.ml:6-20` |
| 서버 부팅 단계 | 12단계 닫힌 합. 마지막은 `Starting_keeper_loops` | `lib/startup_progress.ml:1-14` |
| Slack 게이트웨이 시작 | 부팅 단계를 모두 지나(`activate_owner_state`) 서버를 준비 완료로 표시한(`Server_startup_state.mark_state_ready`) **뒤** 보조 시작(`run_auxiliary_startup`)에서 연결한다 | `server_runtime_bootstrap.ml:2066-2077`, `:1971` |
| Keeper 를 누가 켜나 | `Manual` 은 운영자가 켜기 전까지 꺼져 있고 사람 메시지를 `keeper_not_started` 로 거절한다. `On_demand`·`Autonomous` 는 서버가 부팅 때 켠다 | `lib/keeper/keeper_activation_mode.mli:1-14` |
| 홈 탭 이벤트 | `app_home_opened` 를 받지만 턴을 시작하지 않고 `None` 으로 지나간다 | `server_slack_in_process_gateway.ml:1067-1071` |
| Slack 에 상태를 그리는 코드 | `views.publish`·`users.setPresence` 는 `lib/` 에 0건이다 | `rg` 로 확인 |
| 이름이 비슷한 것 | GraphQL `BOOTING` 은 기억 기록기(memory writer) 상태다. Keeper 상태가 아니다 | `graphql_ops_core.ml:143-151` |
| 매니페스트 | Vin 은 `always_online: true` 라 점이 항상 초록이다 | 적용한 매니페스트 |

## 3. Slack 이 허용하는 것

| 질문 | 답 | 출처 |
|---|---|---|
| 홈 탭 게시에 scope 가 필요한가 | 봇 토큰은 필요 없다. 홈 탭을 켜는 데 scope 하나가 있으면 된다. 지금 11개로 충분하다 | [views.publish](https://docs.slack.dev/reference/methods/views.publish/), [App Home](https://docs.slack.dev/surfaces/app-home/) |
| 한 번에 모두에게 그리는가 | 아니다. `user_id` 하나에 `view` 하나다. `blocks` 는 100개 이하다 | 위와 같음 |
| 점이 연결 상태를 따르는가 | 문서에 없다. `always_online: false` 면 앱이 직접 정한다고만 한다 | [FAQ](https://docs.slack.dev/faq/), [Legacy bot users](https://docs.slack.dev/legacy/legacy-bot-users/) |
| `users.setPresence` 가 봇에 되는가 | 문서에 「호출한 사용자의 수동 presence」라고만 있다. 봇 토큰 가능 여부는 확인하지 못했다 | [users.setPresence](https://docs.slack.dev/reference/methods/users.setPresence) |

(확인 시각 2026-12-17, 신뢰도 Medium. 점 색은 문서가 아니라 실측으로 정한다. §6 P0.)

## 4. 설계

### 4.1 보이는 상태

닫힌 합 하나다. 새 상태 저장소를 만들지 않는다. 서버가 종료 중인지(`Shutdown.is_shutting_down_global`)와 §2 의 관측(`Keeper_delegate_targets.observe`)에서 계산해 보이기만 하는 투영(projection)이다.

| 보이는 상태 | 계산 | 홈 탭 문구 | `alert` 의 `level` |
|---|---|---|---|
| 오프라인 | 서버가 종료 중 | 오프라인 | `default` |
| 확인 필요 | `Unavailable {reason}` | 상태를 확인하지 못했어요 | `warning` |
| 꺼져 있음 | `Not_registered` | 꺼져 있어요 · 운영자가 켜야 해요 | `default` |
| 작업 중 | `In_turn {age_s}` | 작업 중 · M분째 (밀린 요청 N건) | `success` |
| 대기 | `Between_turns` | 대기 중 (밀린 요청 N건) | `success` |

- **종료 중인지를 관측보다 먼저 본다.** 종료 때는 Keeper 를 멈추는 일과 게시가 나란히 돈다(§4.2). 그때 관측은 `Unavailable`(`Inventory_stopping`)이나 `Not_registered` 가 될 수 있다. 순서가 반대면 내려가는 서버를 「확인하지 못했어요」나 「운영자가 켜야 해요」로 그린다.
- **읽지 못한 상태를 다른 상태로 바꾸지 않는다.** 관측이 `Unavailable` 이면 「확인 필요」다. `reason` 은 홈 탭에 싣지 않고 로그에 남긴다.
- **모든 화면의 끝에 갱신 시각을 날짜와 같이 적는다.** 토큰 폐기, 홈 탭 꺼짐, 비정상 종료 뒤에는 「대기 중」「작업 중」 화면이 며칠 남을 수 있다.
  - `context` 블록 하나다: 「마지막 확인 2026-12-17 17:30」.
  - Slack 날짜 문법 `<!date^초^{date_num} {time}|대체 글>` 로 쓴다. 읽는 사람 기기의 시간대로 바뀌어 보인다([문서](https://docs.slack.dev/messaging/formatting-message-text)). 대체 글에는 시간대를 적는다.
  - 「오늘」「3분 전」으로 바뀌는 토큰(`{date_pretty}`, `{ago}`)은 쓰지 않는다. 언제 그린 화면인지를 그대로 보인다.

- **「부팅 중」은 Slack 에 그리지 않는다.** 게이트웨이는 부팅 단계가 끝난 뒤에 연결된다(§2). 부팅하는 동안은 앱이 연결돼 있지 않아 홈 탭을 갱신할 수 없고 Slack 에서는 오프라인이다. 서버 부팅 단계는 대시보드(`Startup_progress`)가 이미 보인다.
- `On_demand` Keeper 는 메시지가 와서 깨어나는 것이 아니다. 서버가 부팅 때 켜 두고, 메시지가 오면 턴만 연다. 턴을 준비하는 동안은 operation 이 `Queued` 라 메시지 단위인 E1 의 👀 가 보인다.
- 「꺼져 있음」은 `Manual` Keeper 를 운영자가 아직 켜지 않았거나 멈춘 경우다. 이때 보낸 메시지는 거절되므로, 홈 탭이 그 사실을 미리 알린다.
- **밀린 요청은 건수를 그대로 보인다**(사용자 결정, 2026-12-17). 60명이 보는 화면이라 다른 사람의 요청이 몇 건인지는 드러난다. 요청 내용과 보낸 사람은 드러나지 않고 `queued_count` 숫자만 나간다.
- 「마지막 상태」는 마지막으로 그린 홈 탭 화면이다. 서버가 죽으면 그 화면이 남고, 갱신 날짜와 시각이 적혀 있어 낡았음이 보인다.

### 4.2 언제 그리나

1. **`app_home_opened` (`tab = "home"`)**: 사용자가 홈 탭을 열면 그 순간의 상태로 그린다. 서버가 살아 있는 동안 항상 맞다.
`messages` 같은 다른 탭을 열 때는 `views.publish` 를 부르지 않는다.

2. **정상 종료**: 서버가 내려가기 전에 그 프로세스에서 홈 탭을 연 적 있는 사람들에게 「오프라인」 화면을 한 번 그린다.

3. **게시 실패**: 권한 없음, Slack 한도, 토큰 폐기, 홈 탭 꺼짐, 네트워크 오류는 로그만 남기고 마지막으로 성공한 화면은 바꾸지 않는다. 다음 `app_home_opened` 때 해당 사용자에게 다시 그린다. 성공한 적이 없거나 Slack 쪽에 아무 화면도 없으면 그 상태를 그대로 둔다.
4. **종료 순서와 마감**: 오프라인 게시는 종료 2단계(HOOKS)에서 Keeper 정지와 **나란히** 도는 셋째 갈래다. 둘째 갈래인 Lane Add-on 분리(`Shutdown_hooks.run_lane_addon_shutdown`)가 이미 같은 모양이다(`bin/main_eio.ml`).
   - **마감은 `cleanup_timeout_s` 를 같이 쓴다**(기본 3초). 새 값을 만들지 않는다. 종료 때 게시에 쓰는 시간은 모든 앱과 사용자를 합쳐 이 값을 넘지 않는다.
   - **전체 시간은 지금과 같다.** 알림 0.2초 + Keeper 정지 + 정리 최대 3초 + Board 저장 최대 2초다. 게시는 2단계가 시작할 때부터 나란히 돌아서 이 합을 늘리지 않는다. switch 취소에 남는 시간은 감시 시한(`force_timeout_s`, 10초)까지 4.8초이고, Keeper 정지에 걸린 시간만큼 줄어든다. 정지가 4.8초를 넘으면 정리를 줄여 Board 저장의 2초를 남긴다.
   - **Keeper 정지를 기다리지 않는다.** 정지는 `Cancel.protect` 안이라 3초를 넘길 수 있다. 등록 hook(`Shutdown.register`)으로 두면 정지 뒤에 돌아 한 건도 게시하지 못할 수 있다.
   - **단계는 게시를 마감까지만 기다린다.** 게시 fiber 는 서버 switch 에 띄우고, 2단계는 그 완료를 `cleanup_timeout_s` 까지만 기다린다. 마감이 지나면 게시를 취소하고 Board 저장으로 넘어간다. 새 연결의 DNS 조회(`getaddrinfo`)는 Eio 가 별도 스레드에서 돌려 취소하지 못하기 때문이다. 같은 fiber 에서 기다리면 멈춘 조회 하나가 Board 저장을 막는다.
   - **남는 한계**: 멈춘 DNS 조회는 마지막 switch 취소를 붙잡고, 감시 시한이 exit 124 로 끝낼 수 있다. 그때도 Board 저장은 이미 끝나 있다.
   - **게시는 앱마다 하나씩 한다.** 앱끼리는 나란히 한다. 종료 직전에 시작한 「대기 중」 게시가 「오프라인」을 덮어쓰지 않는다. 앞선 게시가 늦으면 남은 시간만큼만 그린다.
   - 재시도하지 않는다. 마감까지 그리지 못한 사람은 §4.3 과 같이 마지막 성공 화면과 갱신 시각이 남는다. 3초에 몇 명까지 그리는지는 재지 않았다. P3 에서 잰다.

상태가 바뀔 때마다 모두에게 다시 그리는 푸시는 이 RFC 에 넣지 않는다. 사용자별 게시라 열린 사람이 늘면 호출이 늘고, 처음 두 길만으로 요청의 핵심(서버가 꺼졌는지, 일하는지)을 채운다.

### 4.3 하지 않는 것

- 채널에 「온라인/오프라인」 글을 올리지 않는다. 60명이 쓰는 채널에 소음이 된다.
- 봇 프로필·상태 문구를 바꾸지 않는다. 사용자 토큰이나 `users:write` 가 필요하고 신원을 속일 수 있는 길이다.
- scope 를 더하지 않는다. 지금 11개로 된다.
- 비정상 종료(프로세스가 죽음)에서는 「오프라인」 화면을 그리지 못한다. 죽은 쪽이 스스로 알릴 수 없다. 낡은 화면이 남고 갱신 시각이 그 사실을 보인다.
- 다른 연결(Discord 등)의 채널 이름, 대화 내용, 활동 목록을 싣지 않는다. 60명이 여는 화면이다. 자세한 것은 대시보드가 로그인과 권한을 확인한 뒤에 보인다.

### 4.4 대시보드와 맞춘다

사용자 요청(2026-12-17)이다. 홈 탭은 대시보드 Keeper 화면의 「메신저 연결」 카드(`dashboard/src/workspaces/keepers/keeper-messenger-card.ts`)와 같은 톤을 쓴다.

- 상태 한 줄은 `alert` 블록으로 그린다. 대시보드 톤 `ok` 는 `success`, `warn` 은 `warning`, 톤 없음(꺼짐)은 `default` 로 옮긴다. `warn` 은 §4.1 의 「확인 필요」 하나다.
- `alert` 는 문서상 모달과 홈 탭에서 쓴다([문서](https://docs.slack.dev/reference/block-kit/blocks/alert-block)). 홈 탭에서 받는지는 P0 에서 잰다. 받지 않으면 `section` 으로 정하고 이 절을 고친다. 실행 중에 갈아타는 길은 두지 않는다.
- **「masc 에서 활동 보기」 버튼**: 대시보드에서 그 Keeper 의 「활동 보기」를 여는 `url` 버튼이다.
  - 대상은 `connectorTimelinePath({ kind: "service", service: "slack", keeper }, false)` 다. 전체 URL 은 실행 중인 터널의 `public_origin` 끝에 `/dashboard#` 와 이 경로를 붙인 것이다. 공개 주소가 없으면 버튼을 달지 않고 주소를 지어내지 않는다.
  - `dashboard/src/routes/paths.ts` 의 `connectorTimelinePath` 가 경로와 query 이름의 단일 정의다. 서버의 홈 탭 생성기도 같은 경로 정의에서 생성한 모듈을 쓰고 문자열을 따로 베끼지 않는다.
  - 운영자에게만 그린다. 도구 승인 버튼과 같은 규칙(`Slack_tool_approval.authorize_actor`)으로 가린다. 게시가 사람마다 하나라 사람마다 다르게 그릴 수 있다. 링크를 연 뒤에도 대시보드가 로그인과 `CanAdmin` 을 확인한다.

## 5. 어떻게 확인하는가

| 층 | 내용 | 확인 |
|---|---|---|
| P0 | 점 색 실측. 연습 앱의 `always_online` 을 `false` 로 바꾸고 연결한 뒤 점 색을 본다. `users.setPresence` 를 봇 토큰으로 한 번 부른다. 홈 탭에 `alert` 와 날짜 문법을 한 번 게시한다 | 결과를 §6 표에 적는다. 점이 연결을 따르면 `always_online: false` 만 권한다 |
| P1 | 투영 함수(순수). 종료 여부와 관측(`presence`·큐·`Unavailable`)을 받아 보이는 상태를 돌려준다. 홈 탭 블록을 만든다 | 상태 5개 모두와 `blocks` 100개 이하를 시험한다. 다섯 화면 모두에 날짜가 든 갱신 시각이 있다. 종료 중이면 관측이 무엇이든 오프라인이다 |
| P2 | `Slack_rest_client.views_publish` 와 `app_home_opened` 처리 | `tab = "home"` 일 때만 상태를 그리고, `messages` 에서는 호출하지 않는다. 권한 없음·rate limit·네트워크 거절·Slack HTTP 연결·응답 대기 시간 초과에서 마지막 성공 화면이 유지되고, 다음 열기 때만 다시 그린다 |
| P3 | 정상 종료 때 오프라인 화면 | 서버를 내리면 홈 탭에 「오프라인」과 갱신 시각이 남는다. Keeper 정지가 3초를 넘겨도 게시가 나간다. Slack 이나 DNS 가 답하지 않아도 Board 저장은 늦어도 Keeper 정지가 끝나고 `cleanup_timeout_s` 가 지나면 시작한다. Keeper 정지가 오래 걸리거나 Slack 이 답하지 않아도 종료가 감시 시한 안에 끝난다. 마감 안에 그린 사람 수를 §6 에 적는다 |
| P4 | 「masc 에서 활동 보기」 버튼 | 운영자에게만 보인다. 공개 주소가 없으면 없다. 대시보드 라우트 시험이 이 주소가 해당 Keeper 의 Slack 활동 보기를 여는지, 서버와 대시보드가 같은 경로 정의를 쓰는지 본다 |

P1·P2 는 P0 결과와 무관하게 간다. P0 가 점 색 길을 열면 그것은 더하는 것이고, 막으면 홈 탭이 유일한 길이다.

## 6. 실측 결과

(P0 를 하고 채운다.)

## 7. 열린 질문

1. 홈 탭을 연 사람 목록(종료 때 그릴 대상)을 메모리에만 둘 것인가, 저장할 것인가? 처음은 메모리만 제안한다. 서버가 재시작되면 목록이 사라져 그 사람들의 낡은 화면은 다음에 열 때까지 남는다.
