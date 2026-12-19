---
rfc: "a-keeper-reads-the-operator-situation-from-dashboard-devices"
title: "Keeper 가 대시보드 기기에서 운영자의 지금 상황을 읽는다"
status: Draft
created: 2026-12-19
updated: 2026-12-19
author: claude
related: ["a-wait-reaches-the-operator-with-the-dashboard-closed", "a-turn-that-read-others-text-asks-before-acting-outward"]
---

# RFC: Keeper 가 대시보드 기기에서 운영자의 지금 상황을 읽는다

Keeper 는 운영자의 지금 상황을 모른다. 어디 있는지, 자리에 있는지, 어느 기기를 보는지 모른다.
그래서 언제 무엇을 꺼낼지를 시각만 보고 정한다.

이 RFC 는 운영자가 대시보드를 연 기기에서 신호를 하나씩 켜게 한다.
서버는 받은 날값을 사실로 바꿔 기기마다, 신호마다 마지막 하나만 둔다.
Keeper 는 도구 하나로 「휴대폰: 회사 안, 12:40 / 노트북: 화면 잠김, 12:31」 같은 사실을 읽는다.
이 도구는 좌표를 Keeper 에게 주지 않는다. 파일을 직접 읽는 Keeper 는 §5 에 따로 적었다. 확인되지 않은 사람이 시킨 턴은 이 도구로 아무것도 읽지 못한다.

- 사용자 요청(12-19): 「위치정보도 이용하게끔해서 맥락 넣어주길」, 「추가해줘 음 근본 개선」, 「웹으로 할 수 있는 모든 연결을 다 수집했으면」.
- 받은 방향(12-19)
  - 위치는 이름 붙인 장소로 바꿔 넘긴다. Keeper 는 필요할 때 도구로 읽는다. 매 턴 자동으로 넣는 안은 §6 에 둔다.
  - 「모든 연결」은 상황 신호와 기기 연결 둘 다다. 상황 신호는 이 RFC 하나로 넓힌다. 기기 연결은 다음 RFC 로 따로 쓰고, 첫 기기는 MIDI 다(§6).
  - 읽는 턴: 확인된 사람의 턴은 그 사람 기기만, 계정 없는 콘솔과 operator Keeper 의 자율 깨어남은 Admin 기기 전부, 나머지는 거절한다(§3.6).
- 근거 기준: 코드는 main `90b6b2c50cf` 에서 읽었다. 바깥 사실은 2026-12-19 에 원문으로 확인했다(§2).
- 독립 리뷰(새 맥락, 읽기만)를 다섯 번 거쳤다.
  - 장소만 다룬 첫 초안: P2 다섯, P3 여덟.
  - 신호를 넓힌 둘째 초안: P1 둘(끈 신호가 되살아남, 누구의 턴이든 읽힘), P2 여덟.
  - 그것을 고친 셋째 초안: P2 다섯. 기기마다 둔 순서 번호가 겹치고, 닫는 탭의 숨음이 못 가고, 창 둘이 연결과 「보는 중」을 서로 덮었다. 서버가 다시 켜진 뒤의 연결 시각이 틀렸고, 대표 탭이 아닌 탭에서 켠 신호가 시작되지 않았다.
  - 탭 단위로 바꾼 넷째 초안: P1 하나, P2 셋. 같은 탭이 다시 연결하면 옛 연결의 늦은 닫힘이 살아 있는 탭을 지웠다. 첫 보고가 탭 등록보다 먼저 닿을 수 있었다. 실패한 보고는 네트워크가 끊기지 않으면 다시 가지 않았고, 켠 직후에는 값을 보내지 않았다.
  - 그것을 고친 다섯째 초안: P2 하나. 실패한 보고의 재시도가 SSE 프레임마다 나갔다.
  - 모두 코드와 원문으로 다시 확인하고 반영했다. 셋째 리뷰 뒤 순서와 연결을 기기 단위에서 탭 단위로, 넷째 리뷰 뒤 탭 단위에서 연결 단위로 바꿨다(§3.3).

## 0. 요약

- 운영자는 대시보드 「상황」 화면에서 이 기기를 이름(「휴대폰」, 「회사 노트북」)으로 등록하고, 알릴 신호를 하나씩 켠다.
- 신호는 여섯이다. 장소, 시간대, 자리 비움, 보는 중, 배터리, 네트워크. 서버에서는 닫힌 합타입이다.
- 신호의 켬·끔은 서버가 쥔다. 꺼진 신호의 보고는 서버가 거절한다.
- 브라우저는 신호를 켤 때, 값이 바뀔 때, observer 연결이 (다시) 열릴 때 보낸다. 시간 간격(timer)으로 묻지 않는다. 장소는 탭이 보일 때만 읽는다.
- 보고의 순서는 탭마다 메모리에서 하나씩 늘어나는 번호로 정한다. 시계에도 브라우저 저장소에도 기대지 않는다.
- 서버는 날값을 사실로 바꾼다. 좌표는 장소마다 「안」·「걸침」·「밖」으로 바꾸고 버린다.
- 서버는 대시보드 탭이 열어 둔 observer 연결로 열린 탭을 안다. 기기의 연결과 「보는 중」은 열린 탭들에서 셈한다.
- Keeper 는 새 읽기 도구 `keeper_operator_context` 로 읽는다. 누가 시킨 턴인지에 따라 읽는 범위가 정해진다.
- Keeper 의 다른 행동은 바꾸지 않는다. 상황을 보고 무엇을 할지는 Keeper 가 정한다.
- Keeper 와 모델 회사에 가는 것: 장소 이름과 판정, 정확도, 시간대, 자리 비움, 보는 중, 배터리, 네트워크, 연결 상태, 기기 이름, 시각, 계정 id.
- 새 의존성은 없다. TOML 파서(Otoml)는 이미 쓰고, 거리 계산은 몇 줄이다.

## 1. 지금 모양

### 1.1 브라우저 신호를 서버로 보내는 곳이 없다

- 대시보드는 `navigator.geolocation` 을 부르지 않는다. `lib` 의 위도·경도 코드는 Keeper 가 조종하는 브라우저에 가짜 위치를 넣는 기능뿐이다(`lib/browser_lane/browser_action.mli:16,23`, `lib/browser_ego_peer.ml:1169-1174`).
- 대시보드는 창이 앞에 있는지(`windowFocused`) 안다(`dashboard/src/app.ts:620-636`). 화면 속성(`data-window-focused`, `:772`)에만 쓰고 서버로 보내지 않는다.
- 브라우저 시간대는 화면 표시와 스케줄 편집기만 읽는다(`dashboard/src/workspaces/work/schedule-editor.ts:184`, `dashboard/src/workspaces/knowledge/world-memory-time-views.ts:38` 등).
- 서버 pulse 는 KST 를 박아 둔다(`lib/pulse/pulse.ml:70-73` `kst_hour`). 스케줄 시간대는 고정 오프셋이다(`lib/schedule/schedule_domain.mli:36`). 서버에는 IANA 시간대 자료(tzdata)를 읽는 라이브러리가 없다. pulse 가 이 RFC 의 시간대를 읽게 바꾸는 일은 이 RFC 밖이다.
- 계정·Keeper·설정 어디에도 장소나 기기 상황 필드가 없다.

### 1.2 대시보드가 열어 두는 연결

- 로그인한 Admin·worker 의 대시보드는 observer SSE `GET /api/v1/auth/events` 를 `fetch` 로 늘 열어 둔다(`dashboard/src/core/observer.ts:4`, `:197-203`).
- 서버는 쿠키로 그 요청을 인가하고 스트림을 붙잡는다(`lib/server/server_account_dashboard_bridge.ml:3`, `:231-262`).
- 탭마다 연결을 따로 연다. 연결 상태가 그 탭의 모듈 변수다(`dashboard/src/core/observer.ts:50-53`). 대표 탭이 대신 여는 구조가 아니다.
- 요청 헤더는 연결을 열 때 한 번 정한다(`resolveObserverEndpoint`, 같은 파일 `:197`). 연 뒤에 바꾸려면 연결을 다시 열어야 한다.
- 지금 그 연결은 어느 기기, 어느 탭의 것인지 모른다. 그것을 알리는 헤더가 없다.

### 1.3 Keeper, 운영자 계정, 턴의 주인

- operator Keeper 에는 주인 계정이 없다. `Registered_operator_keeper` 는 계정을 들고 있지 않다(`lib/runtime/runtime_account_access.mli:410-436`).
- 운영자는 계정 하나가 아닐 수 있다. 서버를 띄운 Mac 의 로컬 운영자와 OAuth 로 들어온 Admin 이 있다(`lib/server/server_auth_context.mli:33-37`).
- person Keeper 는 지금 도구를 하나도 받지 않는다. 도구는 operator Keeper 에게만 열린다(`lib/keeper/keeper_meta_contract.ml:368-375`, `:402-406`).
- 턴의 주인(principal)은 턴을 열 때 누가 말했는지로 한 번 정해진다(`lib/keeper/keeper_turn_principal.ml:95-122`).
  - 말한 쪽(speaker)은 닫힌 타입이다(`lib/outside_text_laws/outside_text_laws.mli:92-100`). 대시보드, 링크된 채널 사람, 확인 안 된 채널 사람, 에이전트 세션, 다른 Keeper, 자율 깨어남, 예약 틱, 재개가 있다.
  - 주인은 `Person | Operator | Nobody` 다(같은 파일 `:23-26`). 확인 안 된 사람과 operator Keeper 의 자율 깨어남은 둘 다 `Nobody` 다.
  - 주인은 도구 묶음에 넘어간다(`lib/keeper/keeper_run_tools_setup.ml:509`, `lib/keeper/keeper_tool_runtime.mli:27`). 지금은 surface 읽기가 글쓴이를 표시하는 데만 쓴다(`lib/keeper/keeper_surface_read.ml:50-61`).
- 말한 쪽은 walk 의 주인(`walk_owner`)과 들어온 글의 말한 쪽(`Keeper_input_speaker.t`)의 짝에서 셈한다(`lib/keeper/keeper_turn_principal.ml:27-61`). 셈한 결과는 짝보다 거칠다.
  - person Keeper 의 턴은 바깥 사람(`External`)을 모두 그 주인으로 본다(`:40`). 확인한 사실이 아니다.
  - Fleet 턴이 아닌 walk(Fork, Patch, Guest, One-shot)의 자율 깨어남도 operator Keeper 의 것처럼 `Autonomous_wake None` 이 된다(`:43-48`).
  - 예약 틱(`Schedule_tick`)은 이 함수가 만들지 않는다.
- walk 의 주인은 닫힌 타입이다(`lib/keeper/keeper_turn_driver.mli:305-323`). Fork walk 는 도구를 모두 끄고 돈다(`:311`). Guest walk 는 도구 없이 시작한다(`:299`). Patch walk 는 선언한 도구만 받는다.
- 자율 깨어남 프롬프트는 답한 Ask 를 그 답한 사람과 같이 싣는다(`lib/keeper/keeper_input_speaker.mli:39-43` `answered_asks`).
  - 답한 사람의 `Owner` 는 인증한 사실이 아니라 「connector 사람도, 다른 Keeper 도, 에이전트 세션도 아님」이다(같은 파일 `:28-29`).
  - 대시보드의 Ask 답 길은 그 Keeper 에 `Private_mutate` 를 묻는다(`lib/server/server_routes_http_keeper_asks.ml:122`). operator Keeper 에서 그 권한은 Admin 세션이나, operator Keeper 를 다루라고 허락받은 Admin 의 PAT 만 가진다(`lib/keeper_access.ml:117-138`).
- 요청 없이 계정의 권한을 묻는 길이 있다. Slack 링크가 가리키는 사람의 권한을 묻는 길이다. 계정의 역할과 좁힘을 읽어 `Auth_gate.permits` 에 넘긴다(`lib/slack_sender_access.ml:75-83`, `lib/auth_gate.mli:129-138`).
- 도구 결과는 Keeper 대화 checkpoint 의 메시지로 남는다(`packages/agent_core/lib/checkpoint.mli:24`, `:119`). 다음 턴에도 다시 모델로 간다.

### 1.4 Keeper 읽기 도구가 놓이는 길

- 선언은 `config/tools/<name>.toml` 이다. 빌드할 때 실행 파일에 들어간다(`lib/embedded_config/dune:31-37`). 인자 없는 도구도 있다(`config/tools/keeper_constitution_read.toml`).
- 늘 실리는 Keeper 도구 schema 는 `Tool_shard_types.base_tools` 에 적는다(`lib/tool_surface/tool_shard_types.ml:7-22`). descriptor 는 `base_schema_declared` 로 그 schema 를 찾는다(`lib/keeper/keeper_tool_descriptor.ml:1134`).
- descriptor 는 `in_process_descriptor_with_schema_source` 에 handler variant 를 붙인다(같은 파일 `:2102-2115`).
- dispatch 는 이름 문자열이 아니라 닫힌 variant 로 고른다(같은 파일 `:70-139`, `lib/keeper/keeper_tool_runtime.ml:290`, `:405-406`). 새 variant 를 넣으면 컴파일러가 빠진 match 를 잡는다.
- 도구마다 권한 표에 행이 있어야 한다(`lib/tool/tool_catalog.ml:553`). 행이 없으면 CanAdmin 으로 떨어져 Keeper 가 못 부른다(같은 파일 `:661-670`).

### 1.5 운영자 설정 파일과 비공개 파일

- 설정 폴더는 `Config_dir_resolver` 가 정한다(`lib/config_dir_resolver/config_dir_resolver.mli:1-10`). 설정 파일 이름은 같은 파일의 SSOT 목록에 둔다(`:43-48`).
- `places.toml` 을 읽는 규칙: 파일이 없으면 빈 목록이고, 모르는 키는 거절하고, 쓸 때마다 다시 읽는다. 파일 이름은 설정 파일 이름의 SSOT 목록(`lib/config_dir_resolver/config_dir_resolver.mli`)에 넣는다.
- 대시보드가 고칠 수 있는 설정은 runtime.toml, Keeper, 그룹뿐이다(`lib/config_schema_projection.ml:238-260`). 새 파일에는 새 쓰기 길이 필요하다.
- 비공개 파일을 통째로 바꾸는 길이 있다. 0600 임시 파일에 쓰고 이름을 바꿔 넣는다. 이 서버 안의 쓰기는 경로마다 차례를 지킨다(`lib/fs_compat/fs_compat.mli:2557-2573`). Web Push 파일 둘은 이 길이 아니라 덧붙이기만 하는 JSONL 이다(`lib/web_push/web_push_file.mli:1-16`).
- Web Push 는 기기를 서버가 만든 id 로만 구분한다. 기기 이름은 없다(`lib/web_push/web_push_subscription.mli:23-29`). 다른 기기에서 지운 구독은 되살리지 않는다(`dashboard/src/shell/notifications/web-push-device.ts:7-11`).

### 1.6 대시보드에서 서버로

- GraphQL mutation 은 POST 로만 돈다. GET 은 `~allow_mutations:false` 로 돈다(`lib/server/server_routes_http_pages.ml:1186`). 그래서 좌표는 요청 줄(URL)에 실리지 않는다.
- 상태를 바꾸는 요청은 `x-masc-csrf-token` 헤더를 싣는다(`dashboard/src/api/core.ts:328`, `:356-363`). 헤더를 못 싣는 `navigator.sendBeacon` 은 쓸 수 없다.
- GraphQL 변수를 로그에 적는 줄은 없다(main `90b6b2c50cf` 에서 `rg 'Log\.[A-Za-z_.]+.*variables' lib` 0건). GraphQL 오류는 부른 쪽에만 돌아간다.
- GraphQL 필드마다 권한 행이 있어야 한다. Web Push 필드 넷은 CanAdmin 이다(`lib/graphql_api.ml:247-251`). 행이 없으면 실행할 때 실패한다(`:1813-1825`).
- 대시보드 응답에는 Permissions-Policy 헤더가 없다(`lib/http_server_eio.ml:361-389`). 같은 origin 페이지의 위치·자리 비움 읽기를 막는 헤더가 없다.
- path prefix 뒤 workspace 는 다른 서버로 본다(`dashboard/src/shell/notifications/push.ts:124-130`). account 서버에는 GraphQL 이 없다(`dashboard/src/shell/notifications/web-push-device.ts:102`).
- 한 브라우저의 대시보드 탭들은 Web Lock 하나로 알림의 대표 탭을 고른다. 대표 탭이 닫히면 줄의 다음 탭이 이어받는다(`dashboard/src/shell/notifications/notice-lead.ts:1-13`). 이 RFC 의 대표 탭은 같은 모양에 다른 이름의 lock 을 쓴다(§3.2).
- 탭이 다시 보일 때 브라우저 권한을 다시 읽는 본보기가 있다(`dashboard/src/shell/notifications/install.ts:172-176`).

## 2. 바깥 사실 (2026-12-19 원문 확인)

브라우저 지원은 MDN browser-compat-data(BCD) main 의 `version_added` 다. 「숨은 탭」은 규격 IDL 과 본문에서 읽었고 브라우저에서 시험하지 않았다.

| 신호 | 브라우저 API | 숨은 탭 | Chrome | Firefox | Safari(mac / iOS) | 규격 | 신뢰도 |
|---|---|---|---|---|---|---|---|
| 장소 | `Geolocation`. 권한을 묻는다. Window 에만 있다 | 보이는 문서에만 갱신이 온다(§6.5 step 5.2 note) | 5 | 3.5 | 5 / ≤3 | W3C CRD 2026-11-18 | High |
| 시간대 | `Intl.DateTimeFormat().resolvedOptions().timeZone`, `Date.getTimezoneOffset` | 어디서나 | 35 | 53 | 10 / 10 | ECMA-402 | High |
| 자리 비움 | `IdleDetector`. 권한을 묻고, 누를 때만 물을 수 있다. 문턱은 60초 이상이어야 한다 | 숨어도 온다. service worker 에는 없다 | 94 | 없음 | 없음 / 없음 | WICG 초안 | High |
| 보는 중 | `document.visibilityState`, `visibilitychange` | 해당 없음 | 모두 | 모두 | 모두 | HTML | High |
| 배터리 | `navigator.getBattery`. 묻지 않는다. 보안 맥락만(Chrome 103~) | 확인 필요 | 38 | 52 에서 지움 | 없음 / 없음 | W3C WD | High |
| 네트워크 | `navigator.connection`(`effectiveType`, `saveData`). 묻지 않는다 | 확인 필요. worker 에도 있다 | 61 | 32 에서 지움 | 없음 / 없음 | WICG 초안 | High |
| (대표 탭) | Web Locks `navigator.locks`. 보안 맥락만 | 해당 없음 | 69 | 96 | 15.4 / 15.4 | W3C 초안(w3c.github.io/web-locks) | High |
| (탭 사이 알림) | `BroadcastChannel` | 해당 없음 | 54 | 38 | 15.4 / 15.4 | HTML | High |
| (탭 id) | `crypto.randomUUID()`. 보안 맥락만 | 해당 없음 | 92 | 95 | 15.4 / 15.4 | Web Cryptography | High |

| 사실 | 출처 | 신뢰도 |
|---|---|---|
| 보안 맥락(HTTPS, localhost)에서만 위치를 쓸 수 있다 | MDN Geolocation API | High |
| 위치의 Permissions-Policy 기능 이름은 `geolocation`, 기본 허용은 `'self'` 다. 자리 비움의 기본 허용은 확인 필요다 | W3C Geolocation API(요약본으로 읽음) | Medium |
| 네트워크 값은 지문 채취를 막으려 뭉갠다. `effectiveType` 은 `slow-2g`, `2g`, `3g`, `4g` 넷이다 | WICG Network Information | High |
| 정확도를 높인 `watchPosition` 은 서 있어도 흔들린 위치를 계속 준다 | 리뷰어 지적. 시험하지 않음 | Medium |
| Chrome 은 5분 넘게 숨은 탭의 타이머 사슬을 1분에 한 번만 깨운다 | developer.chrome.com, Chrome 88 timer throttling | Medium |
| 같은 origin 의 `fetch` `keepalive` 요청은 사용자 헤더를 실을 수 있고 페이지가 닫혀도 끝까지 간다. `sendBeacon` 은 헤더를 못 싣는다 | Fetch Standard, Beacon | High |
| localStorage 는 여러 프로세스 사이에 잠금이 없다고 보라고 한다. 값을 읽고 하나 올려 다시 쓰는 번호는 두 탭에서 겹칠 수 있다고 규격이 예로 든다 | HTML Living Standard, Web storage 의 `localStorage` 주의 | High |
| Home Assistant Companion 앱은 센서마다 따로 켠다. Android 는 대부분 꺼진 채로 시작한다 | companion.home-assistant.io/docs/core/sensors | High |
| 같은 앱은 위치를 「Exact」, 「Zone Name Only」, 「Never」 중에서 고르게 한다 | companion.home-assistant.io/docs/core/location | High |
| Home Assistant zone 은 이름, 위도, 경도, 반경(기본 100 m)이다. 정확도 원이 zone 에 닿으면 안으로 본다. 실험 옵션은 정확도 원이 다 들어가야 안으로 본다 | home-assistant.io/integrations/zone | High |
| OwnTracks 는 원형 region(desc, lat, lon, rad)을 두고 들어감·나감을 낸다. 위치 메시지에 지금 들어 있는 region 목록(`inregions`)을 싣는다 | owntracks.org/booklet/features/waypoints | High |

- push 를 받는 service worker 는 위치도 자리 비움도 못 읽는다. 신호는 열린 대시보드 페이지만 읽는다.
- 숨은 탭에서도 오는 신호는 자리 비움 하나다. 나머지는 탭이 보일 때 바뀐 값을 읽는다.
- iPhone 홈 화면 앱에서는 장소, 시간대, 보는 중만 된다.
- 신호를 하나씩 켜는 것과 좌표 대신 장소 이름만 보내는 것은 Home Assistant 가 이미 쓰는 모양이다. 이 RFC 는 그 모양을 따른다.
- 정확도 원이 장소에 닿기만 해도 「안」으로 볼지, 다 들어가야 「안」으로 볼지는 제품마다 갈린다. 이 RFC 는 둘을 나눠 그대로 넘긴다(§3.4).

## 3. 설계

### 3.1 기기

- 설정에 「상황」 칸을 둔다. Admin 만 본다. 보안 맥락이 아니면(`isSecureContext` 가 거짓) 칸을 숨긴다. 위치, 자리 비움, Web Locks, `crypto.randomUUID` 가 모두 보안 맥락에서만 돈다.
- 이 기기가 등록되지 않았으면 「이 기기 등록」과 이름 칸을 보인다. 이름은 운영자가 쓴다. User-Agent 나 Client Hints 로 짐작하지 않는다.
- 등록은 `startContextDevice(label: String!)` mutation 이다. 서버가 기기 id 를 만들어 돌려준다. 여섯 신호는 모두 꺼진 채로 시작한다.
- 브라우저는 기기 id 를 localStorage 에 둔다. 키에는 workspace 와 계정 id 를 넣는다. 한 브라우저에서 계정을 바꾸면 다른 기기로 다룬다. 순서 번호는 저장하지 않는다(§3.3).
- 등록하거나 지우면 그 탭은 같은 브라우저의 다른 탭에 BroadcastChannel 로 알린다(§3.2). 탭마다 observer 연결을 다시 열어 기기 헤더를 새로 싣거나 뺀다(§1.2).
- 이름은 앞뒤 공백을 뺀 뒤 비어 있으면 거절한다. 같은 계정에 같은 이름이 있으면 거절한다. Keeper 가 두 기기를 가르지 못하기 때문이다.
- 화면은 자기 계정의 기기 목록(이름, 신호별 켬·끔과 값, 연결 상태, 마지막 시각)을 보인다. 어느 기기든 지울 수 있다(`forgetContextDevice(deviceId)`). 브라우저 저장소를 지운 기기나 잃어버린 기기는 여기서 지운다.
- 화면은 다른 계정의 기기도 이름, 계정 id, 마지막 시각만 보이고 지울 수 있게 한다. 값은 보이지 않는다. Admin 이 아니게 된 계정은 자기 기기를 지울 수 없어서, 남은 Admin 이 지운다.
- 지운 기기에서 보내면 서버는 「지워진 기기」로 답한다. 브라우저는 id 를 지우고 「다른 곳에서 이 기기를 지웠습니다」를 보인다. 저절로 다시 등록하지 않는다(Web Push 와 같은 모양, §1.5).
- 다른 계정의 기기 id 로 보내도 「지워진 기기」로 답한다. 다른 계정의 기기가 있는지 알려 주지 않는다.
- path prefix 뒤 workspace 와 account 서버에서는 이 칸을 숨긴다(§1.6). Web Push 기기 목록과 같은 조건이다.

### 3.2 신호

| 신호 | 브라우저가 읽는 것 | 보내는 탭 | 보내는 때 | 서버가 남기는 사실 | 브라우저 |
|---|---|---|---|---|---|
| 장소 | `getCurrentPosition` (`enableHighAccuracy: true`, `timeout` 없음) | 보이게 된 탭 | 켤 때, 탭이 보이게 될 때, 장소를 저장한 뒤 | 그때 있던 장소마다 「안」·「걸침」·「밖」, 정확도. 좌표는 버린다(§3.4) | 모두 |
| 시간대 | IANA 이름, UTC 오프셋(분, `-getTimezoneOffset()`. KST 는 +540) | 보이게 된 탭 | 켤 때, 탭이 보이게 될 때. 같은 값이면 서버는 `reported_at` 만 고친다 | 이름, 오프셋 | 모두 |
| 자리 비움 | `IdleDetector` 의 사용자 active/idle, 화면 locked/unlocked | 대표 탭 | 켤 때, 바뀔 때. 숨은 탭에서도 | 두 값 | Chromium |
| 보는 중 | `visibilityState` | 탭마다 | 켤 때, 보임·숨음이 바뀔 때 | visible/hidden | 모두 |
| 배터리 | `getBattery()` 의 충전 중, 잔량 | 대표 탭 | 켤 때, 충전·잔량이 바뀔 때 | 충전 중, 잔량(0~1) | Chromium |
| 네트워크 | `navigator.connection` 의 `effectiveType`, `saveData` | 대표 탭 | 켤 때, 바뀔 때 | 두 값 | Chromium |

- 대표 탭은 Web Lock `masc-context-lead:<기기 id>` 로 고른다. 알림의 대표 탭 lock(§1.6)과 다른 이름이다. 대표 탭은 살아 있는 동안 lock 을 쥐고, 닫히면 줄의 다음 탭이 이어받는다. 기기 id 가 바뀌면(기기를 지움, 계정을 바꿈) 탭은 옛 기기의 lock 을 놓는다. 자리 비움, 배터리, 네트워크는 대표 탭만 읽고 보낸다. 탭마다 같은 이벤트가 와도 한 번만 간다.
- 탭 사이 알림은 BroadcastChannel `masc-context:<workspace>:<계정 id>` 하나로 한다. 알리는 일은 기기 등록·지움(§3.1), 신호 켬·끔, 권한 없음으로 멈춤(아래) 셋이다.
- 켬·끔은 서버가 쥔다. 켜기는 `startContextSignal(deviceId, tabId, signal)`, 끄기는 `stopContextSignal(deviceId, signal)` 이다.
  - 켜기는 부른 탭의 기기에만 한다. 서버는 `tabId` 가 그 기기의 열린 탭인지 본다. 권한 묻기와 읽기 시작은 그 기기에서만 되기 때문이다. 다른 기기의 신호는 「상황」 화면에서 끄기만 된다.
  - 켜기: 필요한 권한을 먼저 받고, 서버에서 켠 뒤, 읽기 시작한다.
  - 끄기: 읽기를 먼저 멈추고(`AbortController`, 이벤트 리스너 해제) 서버에서 끈다. 서버는 그 신호의 값을 지운다.
  - 스위치는 요청이 끝날 때까지 막는다. 그래서 한 탭의 켜기와 끄기가 서로 앞지르지 않는다. 두 탭에서 거의 함께 누르면 서버에 나중에 닿은 쪽이 남는다.
  - 끄기가 실패하면(네트워크, 5xx, `ContextNotSaved`) 스위치를 「꺼짐」으로 보이지 않는다. 「서버에서 끄지 못했습니다」와 다시 시도 버튼을 보인다.
  - 켜기·끄기가 성공하면 그 탭은 BroadcastChannel 로 알린다. 모든 탭이 스위치를 고친다. 대표 탭은 그 신호의 읽기를 시작하거나 멈춘다. 그래서 대표 탭이 아닌 설정 탭에서 켜도 자리 비움이 시작된다.
  - 켜면 지금 값을 한 번 보낸다. 모든 탭이 자기 보는 중을, 대표 탭이 자리 비움·배터리·네트워크를, 보이는 탭이 장소·시간대를 보낸다. 바뀌기를 기다리면 충전기에 꽂아 둔 노트북의 배터리처럼 `waiting` 에 머문다. 함께 보이는 창 둘 중 하나만 보내면, 그 창이 숨을 때 다른 창이 보이는데도 「숨음」이 된다.
  - 서버는 꺼진 신호의 보고를 「꺼진 신호」로 거절한다. 그 답을 받은 탭은 그 신호를 멈춘다. BroadcastChannel 알림을 놓친 탭도 이 답으로 멈춘다.
  - 탭은 신호마다 켠 차례를 센다. 「꺼진 신호」 답이 그 탭이 마지막으로 켜기 전에 보낸 보고의 답이면 무시한다. 켬 → 끔 → 켬을 빨리 누르면, 첫 켬 때 보낸 보고의 늦은 답이 다시 켠 읽기를 멈추지 않는다.
  - 화면의 스위치는 서버의 켬·끔(`myContextDevices`)을 보인다. 탭이 보이게 될 때 다시 읽는다.
- 보고나 켜기가 권한 없음(CanAdmin 아님)으로 거절되면 그 탭은 모든 신호를 멈추고 「Admin 권한이 없어 보내지 않습니다」를 보인다. BroadcastChannel 로 알려 다른 탭도 멈춘다. 그 뒤 탭이 보이게 될 때 `myContextDevices` 읽기가 성공하면 다시 시작하고, BroadcastChannel 로 알려 숨은 대표 탭도 다시 시작한다. 그때까지 보내지 않는다.
- 끄는 화면에는 「Keeper 가 이미 읽은 값은 그 Keeper 대화에 남습니다」를 보인다(§1.3).
- 지원하지 않는 브라우저에서는 스위치를 막고 「이 브라우저는 지원하지 않습니다」를 보인다. 지원 여부는 API 가 있는지(`'IdleDetector' in window`)로 본다. 브라우저 이름으로 짐작하지 않는다.
- 장소와 자리 비움은 켤 때 브라우저가 권한을 묻는다. 스위치를 누른 것이 묻기에 필요한 누름(user activation)이다.
- 스위치는 켜져 있는데 권한이 `prompt` 로 돌아가 있으면 「권한을 다시 허용해야 합니다」와 다시 묻는 버튼을 보인다. 조용히 멈추지 않는다. iOS Safari 가 위치 권한을 되돌리는지는 확인 필요다.
- 권한이 거절되거나 값을 못 읽으면 화면에 그 까닭(`PERMISSION_DENIED`, `POSITION_UNAVAILABLE`)을 보인다. 서버에는 보내지 않는다.
- 장소는 `watchPosition` 으로 지켜보지 않는다. 보이게 될 때 한 번 읽는다. 지켜보면 서 있어도 흔들린 위치가 계속 와서 GPS 가 켜져 있고 판정이 계속 돈다(§2).
- 자리 비움 문턱은 규격이 허용하는 가장 작은 값인 60초다. 이름 붙인 상수로 두고 규격을 주석에 적는다.

### 3.3 탭, 연결, 순서

- 시간 간격(timer)은 두지 않는다. 브라우저가 이벤트로 새 값을 줄 때만 보낸다. 숨은 탭의 타이머는 1분에 한 번으로 줄고(§2), 바뀌지 않은 값을 보내는 것은 쓸모가 없다.
- 대시보드 탭은 페이지를 열 때 탭 id(`crypto.randomUUID()`)를 만들어 메모리에만 둔다. 서버는 보고를 탭 id 로 묶는다.
- 탭은 observer 연결(§1.2)에 기기 id 헤더(`x-masc-context-device`)와 탭 id 헤더(`x-masc-context-tab`)를 싣는다.
  - 서버는 그 기기가 부른 계정의 것일 때만 연결을 그 기기의 탭으로 붙인다. 아니면 두 헤더를 무시하고 연결은 그대로 둔다.
  - 서버는 observer 연결마다 연결 표지(token)를 새로 만든다. 열린 탭 표는 (기기, 탭)마다 열린 연결 표지의 모음을 둔다. 모음이 비어 있지 않은 탭이 열린 탭이다.
  - 서버는 응답 머리(header)를 보내기 전에 연결 표지를 표에 넣는다. 응답을 만드는 `try` 안, `respond` 바로 앞이다. 브라우저가 연결이 열렸다고 볼 때 서버는 이미 그 탭을 안다.
  - 연결이 끝나면 그 연결의 표지만 뺀다. 끝나는 길은 둘이다. `serve` 의 `release` 와, 응답을 만들다 실패한 길(`lib/server/server_account_dashboard_bridge.ml:342-344`)이다. 모음이 비면 그 탭을 지운다.
  - `release` 에서 표지 빼기는 다른 정리(`unsubscribe`)와 따로 돈다. 한쪽이 예외를 내도 다른 쪽은 끝까지 돈다. 표지가 남아 닫힌 탭이 열린 채로 보이지 않게 한다.
  - 같은 탭이 다시 연결하면 새 표지가 더해진다. HTTP/1.1 에서 서버는 옛 연결의 닫힘을 그 연결에 다음에 쓸 때 안다(`lib/server/server_sse_response.mli:120-127`). 조용한 연결이면 30초마다 가는 keepalive 때다. 그 늦은 닫힘은 옛 표지만 빼고, 다시 연결한 탭은 지우지 않는다.
  - 열린 연결이 없는 탭의 보고는 「닫힌 탭」으로 거절한다. 닫힌 탭에서 늦게 온 보고는 아무 값도 덮지 않는다.
  - 연결이 열렸다고 보는 탭이 「닫힌 탭」을 받으면 observer 연결을 다시 연다. 다시 열리면 아래 규칙대로 지금 값을 보낸다. 타이머가 아니라 그 답이 계기다.
  - 서버는 보고를 받으면 기기를 먼저 보고 탭을 본다. 지운 기기나 다른 계정 기기는 「지워진 기기」로 답하므로, 헤더가 무시된 연결이 「닫힌 탭」과 다시 열기를 되풀이하지 않는다.
  - 다시 열기는 연결 하나에 한 번이다. 다시 연 연결에서도 「닫힌 탭」을 받으면 그 탭은 보내기를 멈추고 「서버가 이 탭의 연결을 모릅니다」를 보인다. 다음에 연결이 새로 열리면 다시 시작한다.
- 탭은 연결이 열린 뒤에만 보낸다. 연결이 처음 열리거나 다시 열리면, 켜진 신호의 지금 값을 새로 읽어 보낸다.
  - 보는 중은 늘 보낸다.
  - 장소와 시간대는 그 탭이 보일 때만 보낸다.
  - 자리 비움, 배터리, 네트워크는 대표 탭일 때만 보낸다.
- 탭마다 순서 번호(`seq`)를 메모리에 둔다. 보고마다 하나씩 늘린다. 저장소도 lock 도 거치지 않아서 번호를 바로, 기다리지 않고 얻는다.
- 서버는 열린 탭마다, 신호마다 마지막으로 받아들인 번호를 둔다. 그보다 큰 번호만 받아들인다.
  - 작은 번호는 「뒤처짐」으로 답하고 버린다. 브라우저는 따로 할 일이 없다.
  - 한 탭의 보임과 숨음이 뒤바뀌어 닿아도 늦게 닿은 옛 보고가 버려진다.
  - 번호는 시계가 아니다. 기기 시계를 돌려도 순서가 흔들리지 않는다.
  - 탭을 새로 열면 탭 id 도 새것이다. 번호가 되돌아가 옛 번호와 부딪칠 일이 없다.
- 탭 사이의 순서는 서버에 닿은 순서다. 그래도 되는 까닭은 신호마다 다르다.
  - 보는 중은 탭마다 따로 둔다(§3.5). 두 탭의 보고가 서로를 덮지 않는다.
  - 자리 비움, 배터리, 네트워크는 대표 탭 하나만 보낸다. 대표는 옛 대표 탭이 닫히거나 기기 id 가 바뀔 때만 바뀐다. 새 대표는 옛 대표가 lock 을 놓은 뒤에 읽기 시작하므로, 옛 대표의 마지막 보고가 먼저 떠난다. 둘이 뒤바뀌어 닿는 것은 거의 같은 때 읽은 두 값 사이뿐이다.
  - 장소와 시간대는 보내기 바로 전에 읽은 값만 보낸다. 실패한 값을 들고 있다가 나중에 보내지 않는다. 그래서 두 탭의 보고가 뒤바뀌어 닿는 것은 거의 같은 때 읽은 두 값 사이뿐이다.
- 값이 생기면 바로 보낸다. 앞 요청을 기다리는 줄은 두지 않는다.
  - 그래서 한 탭의 두 보고가 서버 안에서 동시에 돈다. 서버는 번호 검사를 파일 차례 안에서 한다(`Operator_context_devices.record ~admit`). 번호 순서가 곧 파일에 쓰는 순서다. 검사와 쓰기가 따로 차례를 받으면 뒤 번호를 먼저 쓰고 앞 번호가 덮을 수 있다.
- 「보는 중」의 숨음은 `fetch` 의 `keepalive` 로 보낸다. 번호가 메모리에 있어서 탭을 닫는 중에도 기다리지 않고 바로 보낸다. 요청은 페이지가 닫혀도 끝까지 간다(§2).
  - 서버가 연결이 닫힌 것을 먼저 보면 이 보고는 「닫힌 탭」으로 거절된다. 그 탭은 이미 지워져서 결과는 같다.
  - CSRF 헤더를 실어야 해서 `sendBeacon` 은 쓰지 않는다(§1.6).
- 보내기가 실패하면(네트워크, 5xx, `ContextNotSaved`) 그 신호에 「다시 보낼 것」 표시만 한다. 값은 들고 있지 않는다.
  - 표시가 남은 신호는 다음 세 때 가운데 먼저 오는 때에 그때의 값을 새로 읽어 보낸다. observer 연결로 무엇이든 받을 때(`onActivity`, `dashboard/src/lib/sse-reader.ts:59`), `online` 이벤트가 올 때, 연결이 다시 열릴 때다. 장소는 그때 탭이 보일 때만 읽는다. 연결이 열려 있지 않으면 표시만 남기고, 연결이 열릴 때 보낸다.
  - 서버는 조용해도 30초마다 keepalive 를 보낸다(`lib/server/server_mcp_transport_http_headers.ml:272`). 그래서 네트워크와 연결이 살아 있는 채로 한 요청만 실패해도, 브라우저 타이머 없이 다시 보낸다.
  - 다시 보내기는 신호마다 한 번에 하나만 떠 있다. 같은 신호의 마지막 시도 뒤 `CONTEXT_RETRY_GAP_MS`(30초, 서버 keepalive 간격과 같다)가 지나지 않았으면 그 계기는 건너뛴다. `onActivity` 는 frame 마다 오므로, 이 둘이 없으면 디스크가 가득 찬 서버에 frame 마다 파일 쓰기와 위치 읽기를 쏟는다. 시각을 견주기만 하고 타이머는 두지 않는다.
  - `onActivity` 는 지금 observer 가 넘기지 않는다(`dashboard/src/core/observer.ts:631-642`). 4단계에서 넘긴다.
- 다른 탭이 기기를 등록하거나 지웠다는 알림(§3.2)을 받으면, 탭은 observer 연결을 다시 열어 헤더를 새로 정한다.

### 3.4 장소: 파일, 화면, 판정

`<base-path>/.masc/operator/places.toml`(운영자와 서버만 읽는 폴더). 설정 폴더(`.masc/config`)에 두지 않는다. Keeper 의 Docker 샌드박스는 설정 폴더를 통째로 꽂지만 이 폴더는 꽂지 않는다(`lib/keeper/keeper_sandbox_runtime_setup.ml` 의 마운트 목록).

```toml
[[place]]
name = "회사"
latitude = 37.0
longitude = 127.0
radius_m = 150
```

- 키는 이 넷뿐이다. 수는 정수와 실수를 다 받는다.
- 파일 전체를 거절하는 경우: TOML 이 아님, 모르는 키, 빠진 키, 빈 이름, 같은 이름 둘, 범위 밖 값. 범위는 위도 −90~90, 경도 −180~180, 반경은 0 보다 큰 유한값이다.
- 거절 까닭은 닫힌 합타입이다. 값을 싣지 않는다. 경도를 잘못 친 값도 실제 좌표에 가깝기 때문이다.

```ocaml
type place_key = Name | Latitude | Longitude | Radius_m

type places_error =
  | Not_toml                                   (* 파서 원문은 화면에만 보인다 *)
  | Unknown_key of { entry : int; key : string }
  | Missing_key of { entry : int; key : place_key }
  | Empty_name of { entry : int }
  | Duplicate_name of { name : string }
  | Out_of_range of { entry : int; key : place_key }
```

- Keeper 도구에는 이 타입만 간다. 「상황」 화면은 운영자 것이라 파서 원문도 보인다. 거절된 파일로 「밖」을 적지 않는다.
- 파일이 없으면 장소가 없는 것이다. 쓸 때마다 다시 읽는다. `docs/TOML-RELOAD-MATRIX.md` 에 `request_dynamic` 으로 적는다.
- 파일 이름은 `Config_dir_resolver` 의 SSOT 목록에 `places_toml_filename` 으로 더한다.
- 대시보드로 저장한 파일은 0600 이다. 손으로 만든 파일의 권한은 바꾸지 않는다. 장소 중심은 운영자의 집·회사 좌표다. 공개 저장소에는 넣지 않고, 시험은 지어낸 좌표만 쓴다.

화면:

- 「상황」 화면에 장소 목록(이름, 반경), 「지금 위치를 장소로 저장」, 「지우기」를 둔다.
- 「지금 위치를 장소로 저장」은 누를 때 위치를 한 번 읽고, 그 정확도를 보인 뒤 이름과 반경을 받는다. 반경 입력의 처음 값은 100 m 다(Home Assistant zone 기본값).
- 저장은 `savePlace(name, latitude, longitude, radiusM)`, 지우기는 `deletePlace(name)` mutation 이다. 둘 다 CanAdmin 이다.
- 같은 이름이 있으면 `savePlace` 는 그 장소를 바꾼다. 장소를 옮기거나 반경을 고치는 길이다. 화면은 누르기 전에 「같은 이름의 장소를 바꿉니다」를 보인다.
- 장소 파일이 거절된 상태면 저장·지우기도 거절한다. 거절된 파일 위에 새 목록을 쓰면 손으로 고친 내용이 사라진다(constitution `authoritative_read_only`). 화면은 거절 까닭을 보이고, 운영자가 파일을 고친다.
- 서버는 차례를 받아 파일을 읽고, 바꾼 목록 전체를 임시 파일에 써서 바꿔 넣는다(§1.5). 손으로 단 주석은 이때 사라진다. 읽기는 차례를 받지 않는 평범한 읽기다. 바꿔 넣기라서 반쯤 쓴 파일을 읽을 일이 없고, 읽기가 파일을 만들거나 권한을 바꾸지 않는다.
- 저장이 끝났고 이 기기의 장소 신호가 켜져 있으면, 브라우저는 같은 위치로 `reportPosition` 을 한 번 보낸다. 운영자는 지금 그 자리에 서 있기 때문이다.
- 목록 읽기(`places`)는 이름과 반경만 돌려준다. 중심 좌표는 서버 밖으로 다시 나가지 않는다.
- 감사 기록에는 바뀐 장소 이름만 적는다. 좌표는 적지 않는다.

판정:

```ocaml
(* 생성자를 숨긴 위치. 범위 밖이거나 유한하지 않은 값은 만들 수 없다. *)
type position
val position :
  latitude:float -> longitude:float -> accuracy_m:float ->
  (position, position_error) result

type fit =
  | Inside      (* 정확도 원이 반경 안에 다 든다: d + accuracy <= radius *)
  | Overlapping (* 정확도 원이 반경에 걸친다: d - accuracy <= radius < d + accuracy *)
  | Outside     (* 정확도 원이 반경 밖에 있다: radius < d - accuracy *)

type place_judgement =
  { fits : (judged_place * fit) list  (* 그때 있던 장소 전부 *)
  ; accuracy_m : float
  }
and judged_place = { name : string; place_digest : string (* 그 장소의 중심·반경 digest *) }
```

- `d` 는 장소 중심과 위치 사이의 구면 거리(haversine)다. 지구 반지름은 평균 반지름 6,371,008.8 m 를 쓴다.
- 세 판정은 기하로만 가른다. 사이에 문턱 숫자를 두지 않는다. 정확도가 나쁘면 「걸침」이 되고, 얼마나 믿을지는 Keeper 가 정한다.
- 그때 있던 장소를 모두 판정해 싣는다. 겹친 장소도 모두 「안」이나 「걸침」이 된다(OwnTracks `inregions` 와 같다). 하나를 고르지 않는다.
- 거리는 싣지 않는다. 여러 장소까지의 거리가 있으면 위치를 되짚을 수 있다.
- 좌표는 저장하지 않고 응답에도 넣지 않는다. 그래서 장소가 바뀌어도 다시 판정할 수 없다. 대신 장소마다 digest 를 남긴다. 읽을 때 지금 장소마다 견준다.
  - 같은 이름, 같은 digest: 그 판정을 그대로 준다.
  - 같은 이름, 다른 digest: 「판정 안 됨(바뀐 장소)」.
  - 판정에 없는 이름: 「판정 안 됨(새 장소)」.
  - 판정에만 있고 지금 없는 장소: 뺀다.
- 장소 파일이 거절된 상태에서 위치가 오면 판정하지 않는다. 기기에 남은 장소 값은 그대로 두고 「장소 파일 거절」로 답한다.

### 3.5 서버: 보고를 받아 기기마다 둔다

```ocaml
type signal = Place | Time_zone | Presence | Viewing | Battery | Network

type report =
  | Position of position            (* 서버가 장소 판정으로 바꾼다 *)
  | Time_zone of time_zone
  | Presence of presence
  | Viewing of viewing
  | Battery of battery
  | Network of network

and time_zone = { name : Time_zone_name.t; utc_offset : Utc_offset.t }
and presence = { user : user_state; screen : screen_state }
and user_state = Active | Idle
and screen_state = Locked | Unlocked
and viewing = Visible | Hidden
and battery = { charging : bool; level : Battery_level.t }
and network = { effective_type : effective_type; save_data : bool }
and effective_type = Slow_2g | Two_g | Three_g | Four_g

type 'a signal_state =
  | Off
  | Waiting                     (* 켰지만 아직 값이 오지 않았다 *)
  | Reported of 'a reading

and 'a reading =
  { value : 'a
  ; changed_at : float          (* 값이 마지막으로 바뀐 때. 서버가 파일 차례 안에서 읽은 시각 *)
  ; reported_at : float         (* 마지막으로 받은 때. 같은 값이 다시 오면 더 나중 시각만 남는다. 늘 changed_at 이상 *)
  }

(* operator_context.json 에 쓴다 *)
type device =
  { id : Device_id.t
  ; account : Authz_types.User_id.t
  ; label : Device_label.t
  ; place : place_judgement signal_state
  ; time_zone : time_zone signal_state
  ; presence : presence signal_state
  ; viewing_on : bool             (* 보는 중의 켬·끔. 값은 아래 메모리에서 셈한다 *)
  ; battery : battery signal_state
  ; network : network signal_state
  }

(* 서버 메모리에만 둔다. 서버가 다시 켜지면 비어 있고,
   브라우저가 observer 연결을 다시 열면 다시 찬다. *)
type tab =
  { id : Tab_id.t
  ; streams : Stream_token.Set.t    (* 이 탭의 열린 observer 연결. 비면 탭을 지운다 *)
  ; last_seq : Seq.t Signal_map.t   (* 신호마다 이 탭에서 마지막으로 받아들인 번호 *)
  ; viewing : viewing option        (* 이 탭이 아직 보는 중을 보내지 않았으면 None *)
  }

type live =
  { tabs : tab Tab_id.Map.t         (* observer 연결이 열린 탭만 *)
  ; connection : connection
  ; viewing : viewing signal_state  (* 열린 탭들에서 셈한 값 *)
  }

and connection =
  | Open of { since : float }                             (* 처음 탭이 열린 때 *)
  | Closed of { since : float }                           (* 마지막 탭이 닫힌 것을 서버가 안 때 *)
  | Not_seen_since_start of { server_started_at : float } (* 서버가 켜진 뒤 이 기기의 탭을 못 봤다 *)
```

- 열린 탭 표는 기기 id 아래에서 탭 id 로 찾는다. 다른 기기의 같은 탭 id 는 다른 탭이다.
- 열린 탭 표는 SSE 응답이 도는 domain 과 GraphQL·Keeper 도구가 도는 domain 이 같이 쓴다. 잠금 하나 아래에서만 읽고 바꾼다. 잠금 안에서는 I/O 를 하지 않고 기다리지 않는다(본보기 `lib/server/server_routes_http_routes_activity.ml:999` 의 `Stdlib.Mutex`).
- 열린 탭이 하나라도 있으면 `Open` 이다. 마지막 탭이 닫혀야 `Closed` 가 된다. 탭 둘 중 하나를 닫아도 `Open` 이다.
- 서버가 켜진 뒤 그 기기의 탭을 한 번도 못 봤으면 `Not_seen_since_start` 다. 그 전에 언제 닫혔는지는 모른다. 서버가 켜진 시각을 닫힌 시각으로 쓰지 않는다.
- 기기의 보는 중은 열린 탭들에서 셈한다.
  - 꺼져 있으면 `Off` 다. 켜는 순간 탭마다의 값은 비어 있다.
  - 서버가 켜진 뒤 또는 켠 뒤 아무 탭도 보내지 않았으면 `Waiting` 이다.
  - 열린 탭 가운데 하나라도 보이면 `Visible` 이다. 아니면 `Hidden` 이다. 열린 탭이 없어도 `Hidden` 이다.
  - `changed_at` 은 셈한 값이 바뀐 때다. 탭의 보고나 탭의 닫힘이 값을 바꾼다.
  - `reported_at` 은 셈에 쓴 마지막 사건(탭의 보고나 탭의 닫힘)을 서버가 받은 때다.

- 값을 만드는 함수는 모두 `result` 를 돌려준다. 모르는 값을 편한 기본값으로 바꾸지 않는다.
  - `Time_zone_name` 은 비어 있지 않고 공백·제어 문자가 없는 ASCII 다. 서버에 tzdata 가 없어서(§1.1) 이름이 실제로 있는지는 보지 않는다. Keeper 는 이름을 읽기만 한다.
  - `Utc_offset` 은 −720~+840 분이다. 쓰이는 시간대의 양 끝(UTC−12:00, UTC+14:00)이다. 이름 붙인 상수로 둔다.
  - `Battery_level` 은 0~1 의 유한값이다.
  - `Tab_id` 는 UUID 글꼴(16진수 8-4-4-4-12)만 받는다. 브라우저가 `crypto.randomUUID()` 로 만든다. 서버는 모양만 보고 뜻을 읽지 않는다.
  - `effective_type` 은 규격의 네 값만 받는다. 다른 문자열은 거절한다.
- 장소 값이 「바뀌었다」는 것은 `fits` 가 바뀌었다는 뜻이다. 정확도만 바뀌면 `reported_at` 과 정확도만 바뀐다.
- GraphQL 은 신호마다 보고 mutation 하나를 둔다. 입력 모양이 신호마다 달라서다. 모두 `deviceId`, `tabId`, `seq` 를 받는다.
  - `reportPosition(latitude, longitude, accuracyM)`
  - `reportTimeZone(name, utcOffsetMinutes)`
  - `reportPresence(user: IdleUserState!, screen: IdleScreenState!)`
  - `reportViewing(state: ViewingState!)`
  - `reportBattery(charging, level)`
  - `reportNetwork(effectiveType: EffectiveConnectionType!, saveData)`
- 그 밖의 필드: `startContextDevice(label)`, `forgetContextDevice(deviceId)`, `startContextSignal(deviceId, tabId, signal: ContextSignal!)`, `stopContextSignal(deviceId, signal: ContextSignal!)`, `savePlace`, `deletePlace`, query `places`, `myContextDevices`, `otherAccountContextDevices`(이름·계정 id·마지막 시각만).
- 보고와 켬·끔의 결과는 닫힌 union `ContextWrite` 다.
  - `ContextApplied`: 받아들였다. 지금 상태를 싣는다.
  - `ContextBehind`: 그 탭의 번호가 작아 버렸다. 지금 상태를 싣는다.
  - `ContextTabClosed`: 그 탭의 observer 연결이 열려 있지 않다. 보고와 켜기에 온다.
  - `ContextNotSaved`: 저장 파일을 쓰지 못해 받아들이지 않았다. 브라우저는 실패로 다룬다(§3.3).
  - `ContextSignalOff`: 꺼진 신호다.
  - `ContextDeviceForgotten`: 지워진 기기다.
  - `PlacesRejected`: 장소 파일이 거절됐다. 위치 보고만 받는다.
- 모두 CanAdmin 이고, 부른 계정(`Human` principal)의 기기만 다룬다. 다른 계정 기기 지우기만 예외다(§3.1). `Service` principal 은 Web Push 와 같이 거절한다.
- observer 연결의 두 헤더는 연결을 인가한 뒤 읽는다. 인가 결과의 호출자(`authorized.caller`)가 그 기기의 계정과 같을 때만 탭을 붙인다. 지금 handler 는 그 값을 버린다(`lib/server/server_account_dashboard_bridge.ml:251`).
- 저장은 파일 하나 `<base-path>/.masc/operator/operator_context.json`(0600)이다. `places.toml` 과 같은 운영자 폴더라 Keeper 의 Docker 샌드박스에 꽂히지 않는다. §1.5 의 길로 기기 목록 전체를 바꿔 쓴다. 기기·신호마다 마지막 값 하나만 있다. 열린 탭, 연결, 보는 중, 순서 번호는 파일에 쓰지 않는다.
- 시간이 지났다고 값을 지우거나 「모름」으로 바꾸지 않는다(constitution `no_wall_clock_death`). 값을 지우는 것은 운영자가 신호를 끄거나 기기를 지울 때뿐이다.

### 3.6 Keeper 도구 `keeper_operator_context`

읽는 범위는 턴을 열 때 정한다. 사용자 결정(12-19)이다.

```ocaml
type context_scope =
  | Every_admin                         (* Admin 계정의 기기 전부 *)
  | Own_devices of Authz_types.User_id.t (* 그 사람의 기기만 *)
  | Refused                             (* 아무것도 읽지 않는다 *)
```

| walk 의 주인 | 말한 쪽(`Keeper_input_speaker.t`) | 범위 |
|---|---|---|
| `Fleet_keeper_turn` | `Person Owner`, 대시보드에서 보낸 사람 p 가 턴을 열 때 활성 | `Own_devices p` |
| `Fleet_keeper_turn` | `Person Owner`, 계정 없이 도는 설치(콘솔) | `Every_admin` |
| `Fleet_keeper_turn` | `Person Owner`, 계정이 있는데 확인된 사람이 없음 | `Refused` |
| `Fleet_keeper_turn` | `Person External`, 링크되고 허락된 사람 p | `Own_devices p` |
| `Fleet_keeper_turn` | `Person External`, 그 밖(링크 없음, 손님, 허락 안 됨, 권한을 못 읽음) | `Refused` |
| `Fleet_keeper_turn` | `Person Keeper`, `Person Agent_session` | `Refused` |
| `Fleet_keeper_turn` | `Autonomous_wake`, 실린 Ask 답이 없거나 모두 `Owner` | `Every_admin` |
| `Fleet_keeper_turn` | `Autonomous_wake`, `Owner` 가 아닌 답이 하나라도 실림 | `Refused` |
| `Fleet_keeper_turn` | `Official_client_resume` | `Refused` |
| `Person_keeper_turn` | 모두 | `Refused` |
| `Fork_walk`, `Patch_walk`, `Guest_walk`, `One_shot_walk` | 모두 | `Refused` |
| 모두 | 재개(`Resumes s`) | 같은 walk 주인과 `s` 의 짝의 범위 |

- 범위는 `Keeper_turn_principal` 이 주인(principal)을 셈하는 같은 자리에서 walk 의 주인과 말한 쪽의 짝으로 셈한다. 주인에서 셈하지 않는다. 주인은 짝보다 거칠다(§1.3).
  - person Keeper 의 바깥 사람은 모두 `Person owner` 가 된다. 주인에서 셈하면 Slack 손님이 주인의 기기를 읽는다.
  - Fleet 밖 walk 의 자율 깨어남도 `Nobody` 다. 주인에서 셈하면 operator Keeper 의 자율 깨어남과 가르지 못한다.
- 문자열을 보지 않고 닫힌 타입만 본다. 짝마다 갈래를 적고 `_ ->` 로 묶지 않는다. 새 walk 주인이나 말한 쪽을 더하면 컴파일러가 빠진 갈래를 잡는다.
- 줄마다의 까닭:
  - person Keeper 는 지금 도구가 없다(§1.3). 도구를 받게 되면 바깥 사람을 주인으로 보는 규칙을 먼저 고치고 이 줄을 다시 정한다.
  - Fork walk 는 도구를 모두 끄고, Guest walk 는 도구 없이 시작한다. Patch walk 는 선언한 도구만 받고, One-shot walk 는 완료 리뷰 같은 한 번짜리 일이다. 운영자의 상황을 읽을 일이 아니다.
  - Ask 답의 `Owner` 는 대시보드 Ask 답 길로 온 답이다. operator Keeper 에서 그 길은 Admin 세션이나 operator Keeper 를 다루는 Admin 의 PAT 만 쓴다(§1.3). 그래서 Admin 기기 전부를 읽게 둔다.
  - 예약 틱(`Schedule_tick`)은 짝에 없다. `Keeper_turn_principal` 이 만들지 않는다(§1.3).
- 범위는 주인처럼 도구 묶음에 넘어간다(§1.3). 턴이 없는 호출(시험, 직접 dispatch)은 `Refused` 다.
- `Refused` 면 도구는 `{"refused": "no_confirmed_person"}` 을 돌려준다. 다른 내용은 싣지 않는다.
- `scope` 는 `every_admin` 이나 `own_devices` 다. 거절한 응답에는 `scope` 가 없다.
- 계정 권한을 못 읽으면(`Authz_zone.uncertain`) `{"error": "accounts_unreadable"}` 을 돌려준다. 빈 목록을 주지 않는다. Keeper 가 「기기 없음」으로 읽기 때문이다.
- 두 범위 모두 읽을 때 계정의 지금 권한을 묻는다. Slack 링크와 같은 길이다(§1.3).
  - `Every_admin` 은 지금 CanAdmin 을 가진 계정의 기기만 싣는다. Admin 이 아니게 된 계정의 기기는 읽지 않는다.
  - `Own_devices p` 에서 p 가 지금 CanAdmin 이 아니면 `{"refused": "not_admin"}` 을 돌려준다. 기기를 등록할 수 없는 계정이라 빈 목록은 「기기 없음」으로 잘못 읽힌다.
- 인자가 없고, 읽기만 하고, Concurrent 로 돈다.
- `config/tools/keeper_operator_context.toml` 에 `defer_loading` 을 두지 않는다. 프롬프트가 이름을 부르므로 schema 가 처음부터 실려야 한다. `base_tools` 에도 적는다(§1.4).
- 권한 표 행은 `("keeper_operator_context", No_keeper, keeper_shard_read)` 다. `keeper_constitution_read` 와 같은 꼴이다(`lib/tool/tool_catalog.ml:553`).
- 돌려주는 JSON:

```json
{
  "read_at": "2026-12-19T03:42:00Z",
  "scope": "every_admin",
  "named_places": ["집", "회사", "카페"],
  "accounts": [
    {
      "account": "<계정 id>",
      "devices": [
        {
          "label": "휴대폰",
          "connection": { "state": "open", "since": "2026-12-19T00:09:50Z", "tabs": 2 },
          "place": {
            "state": "reported",
            "places": [
              { "name": "회사", "fit": "inside" },
              { "name": "집", "fit": "outside" },
              { "name": "카페", "fit": "not_judged", "reason": "new_place" }
            ],
            "accuracy_m": 35,
            "changed_at": "2026-12-19T00:10:31Z",
            "reported_at": "2026-12-19T03:40:12Z"
          },
          "time_zone": {
            "state": "reported", "name": "Asia/Seoul", "utc_offset_minutes": 540,
            "changed_at": "2026-12-18T23:02:10Z", "reported_at": "2026-12-19T03:40:12Z"
          },
          "presence": { "state": "off" },
          "viewing": {
            "state": "reported", "value": "visible",
            "changed_at": "2026-12-19T03:41:55Z", "reported_at": "2026-12-19T03:41:55Z"
          },
          "battery": { "state": "waiting" },
          "network": { "state": "off" }
        }
      ]
    }
  ]
}
```

- 신호의 `state` 는 `off`(꺼짐), `waiting`(켰지만 아직 안 옴), `reported` 셋이다. 지원하지 않는 브라우저는 켤 수 없어서 `off` 다.
- `changed_at` 은 값이 마지막으로 바뀐 때, `reported_at` 은 마지막으로 받은 때, `read_at` 은 이 도구가 읽은 때다. 셋 다 서버 시각이다.
- `connection` 은 그 기기의 대시보드 탭이 서버와 observer 연결을 열어 두었는지다. 셋 중 하나다.
  - `{"state": "open", "since", "tabs"}`: 열린 탭이 있다. `tabs` 는 그 수다.
  - `{"state": "closed", "since"}`: 마지막 탭이 닫힌 것을 서버가 그때 알았다. 브라우저가 닫혔거나 잠들었다. HTTP/1.1 에서는 실제로 닫힌 때보다 keepalive 한두 번만큼 늦을 수 있다.
  - `{"state": "not_seen_since_start", "server_started_at"}`: 서버가 켜진 뒤 이 기기의 탭을 못 봤다. 그 전에 언제 닫혔는지는 모른다.
- `viewing` 은 열린 탭 가운데 하나라도 보이면 `visible` 이다. 연결이 `open` 이 아니면 `hidden` 이거나, 서버가 켜진 뒤 아무 탭도 보내지 않아 `waiting` 이다.
- 장소가 하나도 없으면 `named_places` 가 빈 목록이고 `place.places` 도 비어 있다. 「모든 장소 밖」은 장소마다 `outside` 로 온다.
- 장소 파일이 거절되면 `named_places` 대신 `places_error` 에 §3.4 의 합타입을 싣는다. 판정은 지금 목록과 견줄 수 없어서 모두 `not_judged` 다.
- `config/prompts/keeper.md` 에 한 줄을 더한다.
  > 운영자의 상황(어디 있는지, 자리에 있는지, 어느 기기를 보는지, 그곳이 몇 시인지)이 판단에 닿으면 `keeper_operator_context` 를 부른다. `changed_at`, `reported_at`, `connection` 을 보고 얼마나 믿을지 정한다. 이 상황은 운영자를 위한 것이다. Board·Slack·Discord 처럼 다른 사람이 보는 곳에 쓰지 않고, 기억에도 적지 않는다.

### 3.7 무엇이 어디로 가는가

| 데이터 | 브라우저 | 서버 디스크 | 서버 로그 | Keeper·모델 회사 | Keeper 대화 기록 | 도구를 부른 뒤 |
|---|---|---|---|---|---|---|
| 지금 좌표 | 읽는다 | 저장 안 함 | 안 적음 | 안 감 | 없음 | 해당 없음 |
| 장소 중심 좌표 | 저장할 때 한 번 보냄 | `places.toml`(0600) | 안 적음 | masc 도구는 안 실음. 파일을 직접 읽는 Keeper 는 읽을 수 있다(§5) | 없음 | 해당 없음 |
| 장소 판정·시간대·자리 비움·보는 중·배터리·네트워크·연결 | 「상황」 화면(자기 것만) | `operator_context.json`(0600). 보는 중과 연결은 메모리만 | 안 적음 | 읽을 수 있는 턴이 도구를 부를 때 간다(§3.6) | checkpoint 에 남아 다음 턴에도 모델로 간다(§1.3). 신호를 끄거나 기기를 지워도 닿지 않는다 | Keeper 가 Slack·Board·기억에 옮길 수 있다. 프롬프트로만 막는다(§5) |
| 기기 이름·계정 id | 「상황」 화면 | `operator_context.json`(0600) | 안 적음 | 위와 같다 | 위와 같다 | 위와 같다 |
| 탭 id·순서 번호 | 탭 메모리 | 저장 안 함. 열린 탭만 서버 메모리에 | 안 적음 | 안 감 | 없음 | 해당 없음 |

## 4. 단계 (native stack)

1. **서버 핵심.** `lib/operator_context/` 에 장소 파일 파싱과 거절 합타입, 위치·신호 파싱, 거리·판정, 기기 저장(켬·끔), 열린 탭 표(탭별 번호 규칙, 보는 중과 연결 셈), 신호·기기 지우기를 둔다. 열린 탭 표는 I/O 없는 순수 함수로 둔다.
   - 시험: 지어낸 좌표로 안·걸침·밖, 겹친 두 장소, 장소가 바뀐 뒤 `not_judged`, 거절되는 파일과 거절 까닭에 값이 없음, 거절된 파일에 쓰기 거절, 저장 파일에 좌표가 없음, 꺼진 신호 보고 거절, 범위 밖 오프셋·잔량·모르는 `effectiveType` 거절.
   - 열린 탭 표 시험: 한 탭의 작은 번호 버림, 닫힌 탭의 보고 거절, 같은 탭의 새 연결이 열린 뒤 옛 연결이 끝나도 탭이 남음, 보이는 창 둘 중 하나가 숨어도 `visible`, 탭 둘 중 하나를 닫아도 `Open`, 마지막 탭이 닫히면 `Closed`, 서버가 켜진 뒤 못 본 기기는 `Not_seen_since_start`.
2. **GraphQL 과 연결.** §3.5 의 필드, 권한 행, `schema.graphql`, 감사 기록. observer 연결의 기기 헤더와 메모리의 연결 상태.
   - 시험: 권한 없는 호출 거절, `Service` principal 거절, 다른 계정의 기기 id 는 「지워진 기기」, 신호 끄면 그 값만 지워짐, 기기 지우면 다 지워짐, 같은 이름 기기 거절, 다른 계정 기기 헤더는 무시됨, 응답 머리를 보내기 전에 탭이 표에 있음, observer 연결이 끝나면 그 연결의 표지만 빠짐, 응답을 만들다 실패해도 표지가 빠짐, 켜기는 그 기기의 열린 탭에서만 됨, 저장 실패는 `ContextNotSaved`, 지운 기기의 보고는 탭보다 먼저 「지워진 기기」.
3. **턴의 읽기 범위, Keeper 도구, 프롬프트 한 줄.**
   - 시험: §3.6 표의 짝마다 범위, `Refused` 응답에 다른 내용 없음, 권한을 못 읽으면 `accounts_unreadable`, Admin 이 아닌 계정의 기기는 안 실림, Admin 이 아닌 확인된 사람은 `not_admin`, 신호 상태 셋과 연결 셋을 도구 JSON 으로 읽기.
4. **대시보드: 모든 브라우저에서 되는 신호.** 「상황」 화면, 기기 등록·목록·지우기, 탭 id 와 탭 번호, 장소, 시간대, 보는 중, observer 헤더, BroadcastChannel, Relay 산출물.
   - 시험: 꺼져 있으면 안 보냄, 끄기 실패는 화면에 남음, 보이게 될 때만 위치를 읽음, 숨음은 기다리지 않고 `keepalive` 로 보냄, 실패한 값은 들지 않고 다음에 연결로 무엇이든 받을 때·`online`·다시 연결될 때 새로 읽어 보냄, 연결이 열리기 전에는 안 보냄, 「닫힌 탭」을 받으면 observer 연결을 한 번만 다시 엶, 다시 보내기는 신호마다 하나만 뜨고 30초 안에는 되풀이하지 않음, 켬·끔·켬을 빨리 눌러도 늦은 「꺼진 신호」 답이 다시 켠 읽기를 멈추지 않음, 켜면 모든 탭이 보는 중을 한 번 보냄, 등록·지우기 뒤 다른 탭도 observer 연결을 다시 엶, 「지워진 기기」 답을 받으면 기기를 잊음, 권한 없음 답이면 모든 탭이 멈춤, 계정이 바뀌면 다른 기기.
5. **대시보드: Chromium 신호.** 대표 탭, 자리 비움, 배터리, 네트워크.
   - 시험: API 가 없으면 스위치를 막음, 대표 탭만 보냄, 대표 탭이 닫히면 다음 탭이 이어받음, 대표 탭이 아닌 탭에서 켜도 대표 탭이 읽기 시작하고 지금 값을 한 번 보냄, 끄면 `AbortController` 로 자리 비움을 멈춤.

운영 확인은 대시보드에서 기기를 등록하고 신호를 켠 뒤, operator Keeper 의 자율 턴이 도구로 장소 이름과 자리 비움을 읽는 것을 본다.
masc 는 공개 저장소다. PR 본문의 증거에는 진짜 좌표가 담긴 요청·응답·화면을 넣지 않는다. 장소 이름과 판정만 보인다.

## 5. 받아들인 한계

- 장소는 탭이 보이게 될 때만 바뀐다. 휴대폰 홈 화면 대시보드를 닫고 이동하면, 다음에 열 때까지 마지막 값이 남는다. `reported_at` 과 `connection` 이 그것을 말한다.
- 자리 비움, 배터리, 네트워크는 Chromium 에서만 된다. iPhone 은 장소, 시간대, 보는 중만 알린다.
- 탭 사이의 순서는 서버에 닿은 순서다(§3.3). 두 탭이 거의 같은 때 읽은 장소는 늦게 닿은 쪽이 남는다.
- 끄고 바로 다시 켜면, 끄기 전에 떠난 보고가 다시 켠 뒤에 닿아 받아들여질 수 있다. 켬·끔과 보고는 다른 탭에서 올 수 있어 번호로 견주지 않는다. 꺼져 있는 동안의 보고는 모두 거절되고, 다시 켠 것은 운영자가 다시 나누기로 한 것이다.
- 대표 탭은 살아 있는 동안 lock 을 쥔다. Chrome 이 숨은 대표 탭을 얼리면(메모리 절약) 자리 비움, 배터리, 네트워크가 멈추는지 확인 필요다. 사이트를 Chrome 의 「항상 활성 상태로 유지」에 넣으면 얼리지 않는다.
- 잠든 휴대폰이나 끊긴 네트워크의 연결은 서버가 그 연결에 쓰다가 실패할 때 닫힘이 된다. 그때까지 `open` 으로 남는다. 얼마나 늦는지는 확인 필요다.
- 탭의 연결이 모두 끊겨 표에서 지워졌다가 다시 오면, 서버는 그 탭의 번호를 처음부터 센다. 끊기기 전에 떠난 보고가 그 뒤에 닿으면 받아들여질 수 있다. 끊긴 동안 보낸 보고는 대개 실패하고, 탭은 다시 연결되면 지금 값을 새로 보낸다.
- 계정 없이 도는 설치(콘솔)에서는 세션 기록을 쓸 수 없다(`lib/auth/authz_state.ml:1363`). 그 대시보드에 `Human` 호출자가 있는지는 확인 필요다. 없으면 기기를 등록할 수 없어서, 콘솔 행(§3.6)은 계정이 켜져 있던 때 남은 기기만 읽는다.
- 서버가 다시 켜지면 열린 탭 표와 보는 중이 비어 있다. 탭이 observer 연결을 다시 열 때까지 연결은 `not_seen_since_start`, 보는 중은 `waiting` 이다. 장소처럼 파일에 쓴 값은 남는다.
- 시간대 이름은 모양만 본다. 서버에 tzdata 가 없다.
- operator Keeper 의 자율 턴은 Admin 기기 전부를 읽는다. 그 턴이 나중에 Slack 손님의 글을 읽고 그 손님에게 답하면, 읽은 상황이 답에 섞일 수 있다. 프롬프트 한 줄과 「남이 쓴 글을 읽은 턴은 밖으로 나가는 일 전에 묻는다」 RFC 의 규칙에 맡긴다.
- Keeper 가 읽은 상황은 Keeper 대화 checkpoint 에 남는다. 신호를 끄거나 기기를 지워도 그 기록은 지우지 않는다. 대화가 압축되거나 새로 시작될 때 사라진다.
- 장소 목록은 workspace 의 Admin 이 같이 쓴다. 계정마다 다른 「집」은 없다. 지금은 사용자가 한 명이라 문제가 없다(constitution `gates/order`).
- `Every_admin` 범위는 Admin 계정을 계정 id 로만 가른다. 같은 사람의 로컬 계정과 OAuth 계정은 둘로 보인다. 기기 이름이 그것을 메운다.
- person Keeper 의 턴은 모두 `Refused` 다. person Keeper 가 도구를 받게 되면 바깥 사람을 주인으로 보는 지금 규칙(§1.3)을 먼저 고치고 범위를 다시 정한다.
- 파일을 직접 읽는 도구(native read)를 받은 Keeper 는 서버와 같은 OS 사용자로 돈다(`lib/runtime/runtime_native_tools.ml`). 0600 은 그 Keeper 가 `places.toml` 을 읽는 것을 막지 않는다. 그러면 장소 중심 좌표가 그 Keeper 의 모델 회사로 갈 수 있다. 그 Keeper 는 `operator_context.json` 도 읽을 수 있어서 §3.6 의 범위를 넘는다. `.masc` 아래 다른 파일과 같은 처지다.
  - 사용자 결정(12-19): 내장 도구는 Keeper 자기 작업 폴더만 읽는다. 런타임마다 제 장치로 막고, 막을 수 없는 런타임은 내장 읽기를 받지 못한다. 이 경계는 따로 RFC 로 다룬다. 그 경계가 들어오기 전까지 이 한계가 남는다.
- Keeper 가 도구로 읽은 상황을 Slack·Board·기억에 옮기는 것은 프롬프트로만 막는다. 나가는 글에서 장소 이름을 찾아 막는 검사는 문자열 비교라 하지 않는다(constitution `string_matching`).
- 기기 이름은 운영자가 쓴 그대로 Keeper 와 모델 회사에 간다.
- Admin 이 아니게 된 계정의 기기는 파일에 남는다. 읽지 않고, 남은 Admin 이 지울 수 있다. 다시 Admin 이 되면 옛 값이 `changed_at` 과 함께 다시 보인다.
- localStorage 를 지우면 그 기기는 id 를 잃는다. 다시 등록하면 새 기기가 되고, 옛 기기는 목록에서 지운다.
- 장소 파일에 손으로 단 주석은 대시보드로 저장하면 사라진다.
- 파일을 바꿔 넣는 차례는 이 서버 안에서만 지킨다. 운영자가 장소 파일을 손으로 고치는 사이에 대시보드로 저장하면, 나중에 바꿔 넣은 쪽이 남는다.

## 6. 대안

- **매 턴 맥락에 「운영자 상황」 한 줄을 넣는다.**
  - 장점: Keeper 가 도구를 부르지 않아도 안다.
  - 단점: 상황이 매 턴 모델 회사로 간다. 바뀌는 줄이 프롬프트 앞쪽에 놓이면 프롬프트 캐시가 깨진다. 지금 Keeper 턴에는 시각 줄 같은 자리가 없어서 새 틀을 만들어야 한다.
  - 도구로 시작한다. Keeper 가 부르지 않아 쓸모가 없다고 드러나면 이쪽으로 간다.
- **읽는 턴을 다르게 정한다.** 사용자가 12-19 에 §3.6 의 표를 골랐다. 버린 둘은 이렇다.
  - `Nobody` 턴은 모두 거절: 가장 단순하지만, 「지금 알릴까」를 정하는 자율 깨어남이 읽지 못한다.
  - operator Keeper 는 늘 전부: Slack 손님이 「어디 계세요?」라고 물어도 읽고 답할 수 있다. 프롬프트로만 막는다.
- **계정마다 결과 하나만 둔다.** 첫 초안이 이랬다. 노트북은 집에, 휴대폰은 회사에 있으면 둘이 번갈아 덮는다. 신호가 여럿이 되면 「휴대폰은 잠김, 노트북은 보는 중」을 담을 수 없다.
- **켬·끔을 브라우저에만 둔다.** 둘째 초안이 이랬다. 끈 뒤에 늦게 온 보고가 값을 되살리고, 끄기 요청이 실패하면 서버 값이 영원히 남는다.
- **기기 시각으로 순서를 정한다.** 둘째 초안이 이랬다. 시계가 앞으로 튄 보고 하나가 그 뒤 보고를 모두 버리게 하고, 같은 ms 의 두 사건은 도착 순서로 갈린다.
- **기기마다 순서 번호 하나를 둔다(localStorage 와 Web Lock).** 셋째 초안이 이랬다.
  - HTML 규격은 localStorage 에 프로세스 사이 잠금이 없다고 보라고 한다(§2). 탭 B 가 lock 을 잡아도 탭 A 가 올린 값을 못 볼 수 있어 번호가 겹친다.
  - lock 은 비동기로 온다. 탭을 닫는 중에는 기다릴 수 없어서 마지막 숨음을 보내지 못한다.
  - IndexedDB 로 옮기면 겹침은 풀리지만, 번호가 여전히 비동기로 와서 닫는 탭의 숨음은 남는다.
- **기기마다 「보는 중」과 연결을 하나씩 둔다.** 셋째 초안이 이랬다. 창 둘이 함께 보이다가 하나만 숨어도 「숨음」이 되고, 탭 둘 중 하나만 닫아도 「닫힘」이 된다. 이 RFC 는 열린 탭마다 두고 기기 값을 셈한다.
- **연결이 닫히면 그 탭을 지운다.** 넷째 초안이 이랬다. 탭 id 는 페이지가 살아 있는 동안 같아서, 다시 연결한 탭을 옛 연결의 늦은 닫힘이 지운다. 그 뒤 보고는 모두 「닫힌 탭」이 되고, 새 연결이 멀쩡하면 몇 시간이고 이어진다. 이 RFC 는 연결마다 표지를 두고 그 연결의 표지만 뺀다.
- **기기마다 값 하나를 도착 순서로 정한다.** 탭 A 의 숨음과 탭 B 의 보임이 함께 날아가 순서가 섞인다. 보는 중을 탭마다 두면 섞일 일이 없다.
- **장소·시간대도 대표 탭 하나가 보낸다.** 보이는 탭이 읽은 값을 BroadcastChannel 로 대표 탭에 넘기면 탭 사이 순서가 한 탭 안의 순서가 된다. 대신 숨은 대표 탭이 얼어 있으면 값이 멈추고, 넘기는 길이 하나 더 생긴다. 읽은 값을 바로 보내고 실패한 값을 들지 않는 쪽이 단순하다(§3.3).
- **`watchPosition` 으로 장소를 지켜본다.** 서 있어도 흔들린 위치가 계속 와서 GPS 가 켜져 있고, 판정과 파일 쓰기가 계속 돈다.
- **기기 이름을 User-Agent·Client Hints 로 짐작한다.** Client Hints 는 Chromium 에만 있고, 짐작은 휴리스틱이다. 운영자가 이름을 쓴다.
- **시간 간격으로 묻는다.** 숨은 탭의 타이머는 1분에 한 번으로 줄고(§2), 바뀌지 않은 값을 계속 보낸다. 이벤트로 보낸다.
- **좌표를 그대로 Keeper 에게 준다.** 정확하지만 좌표가 모델 회사로 간다. 장소 밖 좌표는 이름이 없어서 Keeper 도 쓸 데가 적다.
- **역지오코딩으로 동네 이름을 붙인다.** 좌표가 지오코딩 회사로 나간다.
- **IP 로 위치를 짐작한다.** Cloudflare 터널 뒤에서는 서버가 보는 IP 가 운영자 IP 가 아닐 수 있고, 정확도가 도시 수준이다.
- **장소 판정을 브라우저에서 한다.** 서버가 지금 좌표를 아예 받지 않는다. 대신 브라우저가 장소 중심 좌표를 받아야 하고, 판정 코드가 TypeScript 와 OCaml 두 벌이 된다.
- **좌표를 남겨 장소가 바뀌면 다시 판정한다.** 「판정 안 됨」이 필요 없어진다. 대신 운영자의 마지막 좌표가 디스크에 남는다. 다음 위치가 오면 어차피 새로 판정되니 남기지 않는다.
- **넣지 않은 신호.**
  - 기울기·움직임·센서 묶음(가속도, 자이로, 조도): 보이고 초점이 있을 때만 온다. 「걷는 중」 같은 뜻으로 바꾸려면 문턱 숫자가 필요하다(constitution `magic_number`).
  - CPU 압력(`PressureObserver`): 초점이 있는 문서만 받는다. 대시보드는 대개 초점이 없다.
  - 화면 여러 개(`getScreenDetails`), 화면 방향: Keeper 판단이 바뀌는 경우를 찾지 못했다.
  - 연락처 고르기: 신호가 아니라 사람이 고르는 일이다. Chrome Android 에만 있다.
  - Periodic Background Sync: 값을 주지 않고 service worker 를 깨울 뿐이다. 설치된 앱에만 허락된다.
- **기기 연결(MIDI, Serial, USB, HID, Bluetooth, 폴더, 카메라)도 이 RFC 에 넣는다.** 연결은 신호가 아니다. Keeper 가 기기를 쓰는 일이다.
  - camera Lane Add-on(`addons/camera/`)처럼 로컬 페이지가 장치를 쥐고, Keeper 는 lane 으로 읽고 `masc_lane_act` 로 움직이는 모양이 맞다.
  - 다음 RFC 로 쓴다. 첫 기기는 MIDI 다(사용자 12-19: 「전부 다 할거지만 midi 가 가장 확률이 높음」).
  - 처음 연결은 사람이 누른다. Serial·USB·HID 는 그 뒤 누름 없이 다시 열린다(`getPorts()`, `getDevices()`).
  - camera 페이지는 워커를 2초 타이머로 묻는다(`addons/camera/camera.js:228`). 숨은 탭에서는 1분에 한 번이 되니, 기기 연결은 타이머 대신 열어 둔 연결로 요청을 받아야 한다.
