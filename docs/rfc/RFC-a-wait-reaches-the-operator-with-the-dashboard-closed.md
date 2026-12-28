---
rfc: "a-wait-reaches-the-operator-with-the-dashboard-closed"
title: "대시보드를 닫아도 나를 기다리는 일이 브라우저로 온다"
status: Draft
created: 2026-12-17
updated: 2026-12-17
author: claude
related: []
---

# RFC: 대시보드를 닫아도 나를 기다리는 일이 브라우저로 온다

Keeper 가 질문을 하거나 승인을 기다리면, 지금은 두 곳에 알림이 뜬다.
서버를 띄운 Mac 의 데스크톱, 그리고 열려 있는 대시보드 탭이다.
대시보드 탭을 닫았거나 휴대폰만 들고 있으면, 운영자는 그 기다림을 모른다.

이 RFC 는 표준 Web Push 로 같은 기다림을 운영자가 고른 브라우저와 기기에 보낸다.
대시보드 탭이 닫혀 있어도, 서버와 다른 기기여도 알림이 온다.

- 사용자 결정(12-17)
  - 「알림을 제대로 만들든가 음 브라우저 알림도」. 1단계(대시보드 알림)는 #60408, 2단계(macOS 알림)는 #60409 로 병합됐다.
  - 3단계 Web Push 는 RFC 를 먼저 쓴다. 이 문서가 그 RFC 다(「진행해요」, 12-17).
- 근거 기준: 코드는 main `a9621856059` 에서 읽었다. 바깥 사실은 2026-12-17 에 원문으로 확인했다(§2).
- 독립 리뷰(새 맥락, 읽기만)를 한 번 거쳤다. P1 넷과 P2 여덟을 코드로 다시 확인하고 반영했다.
- PR 리뷰(#60447) 두 차례의 P2 넷과 P3 다섯을 반영했다. 다시 기다림의 알림, 서버가 지운 구독, 다른 기기의 구독 끊기, 페이지 알림 닫기, 재시작이다.

## 0. 요약

- 서버가 VAPID 키 한 쌍을 처음 쓸 때 만들어 `<base-path>/.masc/web_push/` 에 둔다. 새 설정 키는 없다.
- 대시보드 알림 패널에 「이 기기에서도 받기」 버튼을 둔다. 누르면 브라우저가 push 구독을 만들고, 서버가 그 구독을 저장한다.
- 같은 패널에 「받는 기기」 목록을 둔다. 다른 기기의 구독도 여기서 지운다.
- 기다림이 시작되면(`Began`) 서버가 구독마다 암호화한 push 를 보낸다. 끝난 기다림(`Ended`)은 push 로 보내지 않는다(§3.5).
- 대시보드에 service worker(`/dashboard/sw.js`)를 둔다. push 를 받으면 알림을 띄우고, 누르면 그 항목의 Inbox 화면을 연다.
- 탭과 worker 는 받은편지함 주소별로 알림을 교체한다(§3.6).
- 대시보드에 web app manifest 를 둔다. iPhone·iPad 는 홈 화면에 추가한 웹 앱에서만 push 를 받기 때문이다.
- 새 의존성은 없다. 암호화·서명·전송에 쓸 라이브러리가 이미 masc 에 있다(§1.5).

## 1. 지금 모양

### 1.1 무엇이 운영자를 기다리는가

- `Server_operator_waiting` 이 Inbox 목록 넷을 읽는다. 질문, 멈춘 도구 호출, Gate 요청, 확인할 Goal 이다(`lib/server/server_operator_waiting.mli:9-41`).
- 운영자 자신의 Keeper 것만 센다. 사람 계정의 Keeper 것은 그 사람의 몫이다(같은 파일 `:9-10`, `.ml:37-45`).
- 목록이 바뀔 때마다 다시 읽고, 시작과 끝을 `change = Began of item | Ended of item` 로 낸다(`.mli:47-49`). 서버가 켜질 때의 첫 읽기는 아무것도 알리지 않는다(`.mli:62-66`).
- 받는 쪽은 `install ~tell_operator` 의 함수 하나다(`.mli:56-57`). 부트스트랩은 지금 데스크톱 알림 함수를 넘긴다(`lib/server/server_runtime_bootstrap.ml:1767-1768`).
- `change` 는 크기 제한 없는 `Eio.Stream` 에 들어가고, fiber 하나가 꺼내 `tell_operator` 를 부른다. 그래서 목록을 읽는 쪽은 알림 때문에 기다리지 않는다(`.ml:245-258`).
- 항목마다 대시보드 경로(`inbox_path`, `.ml:142-153`), 제목(`subtitle`), 본문(`message`, `.ml:182-189`)이 있다. 셋 다 `.mli` 에 나오지 않는다.
- 알림 자리 이름(`group`)은 `"masc-waiting-"` 뒤에 `inbox_path` 의 MD5 hex 32자를 붙인 것이다(`.ml:170`).

### 1.2 데스크톱 알림

- `Notify.notify_operator` 가 `terminal-notifier` 로 띄운다(`lib/notify.mli:13`). 누르면 `/dashboard/#<경로>` 가 열린다(`lib/notify.ml:72-75`).
- 기다림이 끝나면 `Notify.withdraw_operator_notice` 가 그 알림을 거둔다(`lib/notify.mli:34`, `server_operator_waiting.ml:191-196`).
- 서버를 띄운 Mac 에서만 뜬다.

### 1.3 대시보드 알림

- 대시보드는 hash 로 화면을 고른다(`dashboard/src/routes/router.ts:648`, `:686-687`). `/dashboard/work/...` 는 기본 화면으로 간다.
- 페이지의 `Notification` API 로 알림을 띄운다. service worker 가 없어서 대시보드가 열려 있을 때만 뜬다(`dashboard/src/shell/notifications/push.ts:1-8`).
- 알림마다 `tag: masc.shell.notification:<id>` 를 붙인다(`push.ts:64-68`). 권한은 패널 버튼을 누를 때만 묻는다(`push.ts:36-50`).
- `showPushNotification` 을 부르는 곳은 둘이다.
  - `engine.ts:91`: 보드, task, 답한 질문, 예약, 런타임 경보.
  - `waiting.ts:159`: 기다림 넷. id 는 `approval:tool:<revision>#<n>` 꼴이다. 같은 항목이 다시 기다리면 `n` 이 늘어 다시 알린다(`waiting.ts:130-150`).
- 기다림 알림은 그 목록을 제대로 읽었을 때만 비교한다(`waiting.ts:171-182`).

### 1.4 대시보드를 내주는 길

- `/dashboard/assets/*` 는 Vite 가 해시를 붙인 파일이다. `.html` 이 아니면 모두 1년 동안 캐시한다(`lib/server/server_routes_http_pages.ml:564-569`).
- 확장자 → 형식 표(`asset_content_type`, `:253-279`)에 `.webmanifest` 가 없다.
- `/dashboard/` 아래 나머지 경로는 모두 SPA 의 `index.html` 을 준다(`lib/server/server_routes_http_runtime.ml:9-11`). 지금 `/dashboard/sw.js` 를 부르면 HTML 이 온다.
- 정확한 경로 route 가 접두어 route 보다 먼저 맞는다(`lib/http_server_eio.ml:918-922`).
- 주 대시보드의 `index.html` 에는 CSP 헤더가 없다.
- 다중 계정 모드의 계정 서버도 같은 번들을 내준다. 그쪽 CSP 는 `default-src 'none'` 이고 `manifest-src`·`worker-src` 가 없다(`lib/server/server_account_console.ml:17-23`, `:166-170`).
- 빌드는 `dashboard/public/` 을 출력 폴더로 복사한다. unreached 검사의 진입점은 `src/main.ts` 하나다(`dashboard/scripts/check-unreached-modules.mjs:22`).
- 저장소에 PNG 아이콘이 없다. `favicon.svg` 하나다(`dashboard/index.html:7`).

### 1.5 이미 있는 부품

- P-256 키 교환과 ECDSA 서명: `mirage-crypto-ec`(`dune-project:158`). 지금 masc 는 이 함수를 직접 부르지 않는다(`dune-project:152` 주석).
- AES-128-GCM: `mirage-crypto`(`dune-project:155`). HMAC-SHA-256: `digestif`(`dune-project:181`). HKDF 는 `lib` 에 없다.
- 바깥 HTTPS 요청: `Masc_http_client.request`. `?timeout_sec`, `?resolved_addresses` 를 받고 실패를 타입으로 돌려준다(`lib/masc_http_client/masc_http_client.mli:46-56`).
- 바깥에서 받은 URL 의 접속 허용: `Outbound_address.resolve_allowed_host`. loopback·사설망·link-local 을 거절한다(`lib/outbound_address/outbound_address.mli:1-30`, `:58`).
- 잠금을 잡고 0600 파일을 만들거나 고치기: `Fs_compat_private_file_update.reconcile_private_file_durable_locked_result`(`.mli:25`).
- 대시보드 쓰기는 GraphQL mutation 으로 한다. 필드마다 권한 줄이 있어야 하고, 없으면 거절한다(`lib/graphql_api.ml:92-241`, `:1805-1815`).
- 대시보드 세션은 Admin 이면 `CanAdmin` 을 가진다. PAT 는 `CanAdmin` 을 갖지 못한다.

## 2. 바깥 사실

확인 시각은 2026-12-17 이다.

| 사실 | 출처 | 신뢰도 |
|---|---|---|
| push service 는 4096 바이트 이하 본문을 413 으로 거절하지 않는다 | RFC 8030 §7.2 | High |
| `TTL` 은 push service 가 메시지를 맡아 두는 초다. 지나면 보내지 않는다 | RFC 8030 §5.2 | High |
| 같은 `Topic` 의 새 메시지는 아직 안 보낸 옛 메시지를 바꾼다 | RFC 8030 §5.4 | High |
| 만료된 구독은 404 로 알린다 | RFC 8030 §7.3 | High |
| 암호화는 `aes128gcm` 하나, P-256 ECDH, HKDF-SHA-256, 레코드 하나다 | RFC 8291 §2, §3.3, §4 | High |
| 4096 바이트 본문에 들어가는 평문은 많아야 3993 바이트다 | RFC 8291 §4 | High |
| VAPID 서명은 ES256 이다. `aud` 는 push service 의 origin, `exp` 는 24시간 안이다 | RFC 8292 §2 | High |
| 헤더는 `Authorization: vapid t=<JWT>, k=<공개 키>` 다 | RFC 8292 §3 | High |
| Safari 는 macOS 13 의 Safari 16, iOS·iPadOS 16.4 의 홈 화면 웹 앱에서 Web Push 를 받는다 | Apple 「Sending web push notifications in web apps and browsers」 | High |
| 홈 화면 웹 앱이 되려면 manifest 의 `display` 가 `standalone` 이나 `fullscreen` 이어야 한다 | WebKit 블로그 「Web Push for Web Apps on iOS and iPadOS」 | High |
| Safari 는 보이지 않는 push 를 받지 않는다. push 를 받고 알림을 띄우지 않으면 권한을 거둔다 | Apple 같은 문서 | High |
| 권한 요청과 구독은 클릭·탭 같은 사용자 동작의 핸들러에서 바로 불러야 한다 | Apple 같은 문서, WebKit 블로그 | High |
| Apple 은 JWT 의 `sub` 가 URL 이나 `mailto:` 가 아니면 `BadJwtToken` 으로 거절한다. `TTL` 이 없으면 `BadTtl` 이다 | Apple 같은 문서 | High |
| Apple 은 JWT 를 한 시간에 한 번보다 자주 새로 만들지 말라고 한다 | Apple 같은 문서 | High |
| Apple 은 만료된 구독에 410 을 준다. `Topic` 은 URL-safe base64 글자 32자까지다 | Apple 같은 문서 | High |
| 같은 origin 에서 tag 가 같은 알림은 서로 바뀐다. 페이지가 띄운 것인지 service worker 가 띄운 것인지 따지지 않는다 | WHATWG Notifications §2.6 show steps 4-5 | High |
| Safari 는 tag 가 같은 알림을 바꾸지 않고 둘 다 띄운다(2026-12-18 확인) | MDN browser-compat-data `api.Notification.tag`(safari false, 「설정은 되지만 효과가 없다」), WebKit 버그 258922(NEW, Apple 「We don't support tag yet」) | High |
| `renotify` 의 기본값은 false 다. true 면 바뀐 알림도 다시 알린다 | WHATWG Notifications §2, §3 | High |
| `renotify` 는 Chromium 만 읽는다. Firefox·Safari 는 읽지 않는다(2026-12-18 확인) | MDN browser-compat-data `api.Notification.renotify` | High |
| service worker 의 scope 는 주소 글자의 앞부분으로 맞춘다. `/dashboard/sw.js` 의 scope `/dashboard/` 는 `/dashboard` 를 덮지 않는다 | Service Workers 「Match Service Worker Registration」 | High |
| `getNotifications()` 는 그 service worker 등록이 띄운 알림만 돌려준다 | WHATWG Notifications §4 | High |
| Chrome 은 웹 페이지의 구독에 `userVisibleOnly: true` 를 요구한다. 알림 없는 push 가 이어지면 「백그라운드에서 업데이트됨」 알림을 대신 띄운다 | Chromium 토론과 확장 문서(확장만 121 부터 예외) | Medium |

## 3. 제안

### 3.1 VAPID 키

- 서버가 공개 키를 처음 내주거나 push 를 처음 보낼 때 P-256 키 한 쌍을 만든다.
- `<base-path>/.masc/web_push/vapid_key.json` 에 0600 으로 둔다. 만들기는 잠금을 잡고 「없을 때만 만든다」로 한다(§1.5). 처음 두 요청이 겹쳐도 키는 하나다.
- 이 파일을 지우면 다음에 새 키를 만든다. 옛 키로 만든 구독은 모두 지운다(§3.2).
- 서명은 `Mirage_crypto_ec.P256.Dsa` 로 직접 한다. JWS 서명 값은 `r` 과 `s` 를 이은 64바이트다.
- JWT 는 push service origin 마다 만들어 두고 쓴다. `exp` 는 12시간 뒤다. 남은 시간이 1시간 아래면 새로 만든다. Apple 의 「한 시간에 한 번보다 자주 만들지 말라」를 지킨다.
- `sub` 는 고정값 `https://github.com/jeong-sik/masc` 다. 운영자가 고를 값이 아니라서 설정 키로 두지 않는다(`docs/spec/14-configuration.md:43-44`).
  - 장점: Apple 의 「URL 이나 `mailto:`」를 늘 지킨다. `localhost` 대시보드에서도 같다.
  - 단점: push service 가 문제를 알릴 곳이 운영자가 아니라 프로젝트다.

### 3.2 구독

- GraphQL 필드 넷을 더한다. 권한 표에 넷 다 `Holds Masc_domain.CanAdmin` 으로 적는다.
  - `webPushKey: String`: 서버 공개 키(base64url). 브라우저의 `applicationServerKey` 로 쓴다.
  - `webPushSubscriptions: [WebPushSubscription!]!`: 저장된 구독 목록. 항목마다 `id`, push service origin, `account`, `savedAt`, `endpointDigest` 를 준다. `endpoint` 와 키는 주지 않는다.
  - `saveWebPushSubscription(endpoint, p256dh, auth): WebPushSubscription!`: 구독을 저장한다. 같은 `endpoint` 면 덮어쓴다.
  - `deleteWebPushSubscription(id): Boolean!`: 구독을 지운다. `id` 로 지우므로 다른 기기의 구독도 지울 수 있다.
- 권한이 `CanAdmin` 인 이유: 보내는 기다림이 운영자 자신의 Keeper 것이다(§1.1).
- 저장할 때 `endpoint` 를 typed 값으로 읽는다. `https` 가 아니면 거절한다.
- 저장 위치는 `<base-path>/.masc/web_push/subscriptions.jsonl` 이고 0600 이다. 저장과 지우기는 파일 잠금 아래에서 줄 하나를 덧붙인다. 두 저장이 동시에 와도 둘 다 남는다. 구독 목록은 줄을 처음부터 읽어 모은 결과다. 저장 줄의 항목은 다음과 같다.
  - `id`: 서버가 저장할 때 만든 무작위 값
  - `endpoint`, `p256dh`, `auth`
  - `account`: 저장한 계정(GraphQL caller 의 `Principal.Human` id)
  - `key_id`: 그때 서버 공개 키의 지문
  - `saved_at`
- `endpointDigest` 는 `endpoint` 의 SHA-256 이다. 페이지가 자기 구독의 digest 를 계산해 목록에서 「이 기기」를 찾는다.
- `endpoint` 와 `auth` 를 가진 사람은 그 기기에 push 를 보낼 수 있다. 둘 다 비밀로 다룬다. 로그에는 `endpoint` 의 origin 만 쓴다.
- 보내기 전에 구독 하나마다 두 가지를 본다. 하나라도 어긋나면 그 구독을 지운다.
  - `account` 가 아직 `CanAdmin` 을 가졌는가. 로그아웃만으로는 지우지 않는다. 계정이 Admin 이 아니게 되면 지운다.
  - `key_id` 가 지금 키와 같은가.

### 3.3 보내는 길

- `install` 이 함수 하나 대신 받는 쪽 목록을 받는다. 부트스트랩은 데스크톱 알림과 Web Push 둘을 넘긴다.
- 받는 쪽마다 크기 제한 없는 stream 과 fiber 를 따로 둔다. 지금 `.ml:245-258` 의 모양을 받는 쪽마다 하나씩 둔다.
  - push 가 느려도 데스크톱 알림과 그 거두기는 기다리지 않는다.
  - 한쪽이 예외를 내도 다른 쪽은 그대로 받는다.
- 기다림은 사람이 답하는 속도로 생긴다. 요청마다 시간 제한이 있어 stream 은 비워진다. 그래서 stream 크기를 묶지 않는다.
- `.mli` 에 `notice : item -> notice` 하나를 더한다. `notice` 는 경로, 제목, 본문, digest 를 담는다. 데스크톱 알림과 Web Push 가 같은 값을 쓴다.
- Web Push fiber 는 `Began item` 하나마다 구독 모두에 동시에 보낸다(`Eio.Fiber.List.iter`).
  - 요청마다 `Masc_http_client.request ~timeout_sec` 를 쓴다. 기본값은 10초다.
  - 접속할 주소는 `Outbound_address.resolve_allowed_host` 로 고르고 `?resolved_addresses` 로 넘긴다. 사설망이나 loopback 의 `endpoint` 는 보내지 않는다.
- 요청 헤더:
  - `TTL: 86400`. 기기가 하루 동안 꺼져 있으면 그 알림은 버린다. 기다림은 대시보드 Inbox 에 남는다.
  - `Urgency: high`. 기다림은 바로 봐야 하는 일이다.
  - `Topic`: `group` 과 같은 digest(MD5 hex 32자). 같은 기다림을 다시 보내면 아직 안 간 옛 것을 바꾼다.
  - `Content-Encoding: aes128gcm`, `Authorization: vapid t=…, k=…`.
- 응답은 닫힌 타입으로 가른다.
  - `Delivered`: 2xx.
  - `Gone`: 404·410. 그 구독을 지운다.
  - `Refused_signature`: 401·403. 서버 서명이 틀린 것이다. 구독은 남기고 경고 로그를 남긴다.
  - `Failed of failure`: 그 밖의 응답과 연결 실패. 구독은 남긴다.
- 실패한 push 는 다시 보내지 않는다. 그 기다림은 Inbox 와 데스크톱 알림에 그대로 있다.

### 3.4 본문

- 평문은 JSON 하나다: `{ "source", "path", "title", "body" }`.
  - `source` 는 목록 이름이다(`approvals`, `asks`, `addon_asks`, `gate`, `planning`). 대시보드의 `WaitingSource` 와 같은 말을 쓴다.
  - `path` 는 `inbox_path item` 이다. `title`·`body` 는 데스크톱 알림과 같다.
- [평문 한도](https://www.rfc-editor.org/rfc/rfc8291.html#section-4)는 JSON으로 쓴 뒤 3,993바이트다. 빈 `body`를 넣은 크기를 빼면 본문에 쓸 수 있는 양이 남는다.
  [JSON 이스케이프 규칙](https://www.rfc-editor.org/rfc/rfc8259.html#section-7)에 따라 따옴표와 줄바꿈은 원문보다 더 커진다.
  본문이 넘치면 직렬화한 크기에 맞춰 [한 글자](https://www.unicode.org/reports/tr29/#Grapheme_Cluster_Boundaries)를 더 넣을 수 없는 지점까지 보낸다.
  자모로 쓴 한글이나 이어 붙인 이모지의 일부만 보내지 않는다. 제목과 주소는 자르지 않는다.
- 본문은 기기까지 암호화된 채 간다(RFC 8291). push service 는 endpoint, 크기, 시각만 본다.

#### 대시보드에서 긴 알림을 줄일 때

제목과 본문은 한 줄로 정리한 뒤 기존 UTF-16 길이 한도를 적용한다.
한도에 맞는 문장은 그대로 보여 준다. 넘치면 말줄임표 한 칸을 남긴다.
생략하는 첫 칸이 한 글자의 중간이면 그 글자 전체를 생략한다.
한글 자모와 연결된 이모지는 [유니코드 글자 경계](https://www.unicode.org/reports/tr29/#Grapheme_Cluster_Boundaries)를 따른다.
브라우저의 [`Intl.Segmenter`](https://tc39.es/ecma402/#sec-%intlsegmentsprototype%.containing)가 해당 칸을 포함한 글자의 첫 위치를 알려 준다.
이 기능이 없는 브라우저에서는 코드 포인트까지만 보존한다.
알림을 누를 때 열리는 주소와 서버의 전송 크기 한도는 바뀌지 않는다.

#### 대시보드를 닫은 뒤의 알림 언어

같은 서버에서 보낸 질문을 한 기기에서는 한국어로, 다른 기기에서는 영어로 안내할 수 있다.
질문, Goal 제목, 설치에서 보낸 제목은 번역하지 않는다.
대시보드와 서비스 워커는 같은 문구 함수에서 안내를 고른다.
서버가 Mac에 직접 띄우는 알림은 별개다.

- [앱의 메시지 키와 인수](https://firebase.google.com/docs/cloud-messaging/customize-messages/localize-messages)처럼
  웹에서도 목록 이름으로 문구를 고른다. 영어 문장을 잘라 이름을 알아내지 않는다.
  질문은 Keeper 이름, 설치의 질문은 개수, 승인은 Keeper와 도구 이름을 `labels`에 담는다.
  Gate는 `queued`, `human_required`, `blocked` 중 한 단계만 더 담는다.
  도구 인수와 승인 요청의 질문은 보내지 않는다. Goal은 목록 이름만 있으면 된다.
- 원래 네 필드를 먼저 담는다. 본문을 더 잘라야 하면 `labels`를 넣지 않는다.
  읽을 수 있는 원문과 클릭 주소는 표시 정보가 없거나 잘못되어도 그대로 남긴다.
- [서비스 워커는 localStorage를 읽지 못한다](https://developer.mozilla.org/en-US/docs/Web/API/Service_Worker_API/Using_Service_Workers).
  대시보드는 실제 저장한 언어 코드 `ko` 또는 `en`만 같은 출처의 전용 CacheStorage에 복사한다.
  설정을 지우거나 읽기 권한을 잃으면 그 복사본을 지운다. 쓰기만 거절되면 마지막으로 저장한 값을 쓴다.
  다른 기기와 공유하거나 구독에 붙이지 않는다.
  캐시가 없거나 읽을 수 없으면 [브라우저 언어](https://developer.mozilla.org/en-US/docs/Web/API/WorkerNavigator/language)를 보고
  지원하는 언어가 아니면 대시보드 기본값을 쓴다.
- 저장된 설정은 [쓰기 순서를 잡은 뒤](https://developer.mozilla.org/en-US/docs/Web/API/Web_Locks_API) 다시 읽는다.
  알림은 받은편지함 주소별로 순서를 잡은 다음 언어를 읽는다.
  이전 단계의 느린 읽기가 뒤에 온 중단 안내를 지우지 않게 한다.
  [알림의 언어](https://developer.mozilla.org/en-US/docs/Web/API/ServiceWorkerRegistration/showNotification)는 선택한 문구와 함께 지정한다.
  표시할 때 쓰는 인수는 클릭 데이터에 넣지 않는다.

빌드한 대시보드의 Chromium 시험은 [전체 브라우저](https://playwright.dev/docs/browsers#chromium-headless-shell)를 한 번 띄운다.
[같은 워커를 비교한 실행](https://github.com/jeong-sik/masc/actions/runs/52243118231/job/161556946074)에서
기본 셸은 푸시를 받았지만 알림 표시 권한을 거절했다.
별도 컨텍스트에서 로컬 시험 주소에만 알림을 허용한다. 실제 권한을 확인하고 서비스 워커를 등록한다.
언어를 바꾸고 대시보드 창을 닫은 뒤 [DevTools의 합성 푸시](https://github.com/ChromeDevTools/devtools-protocol/blob/master/pdl/domains/ServiceWorker.pdl)를 그 등록에 보낸다.
화면을 다시 열기 전에 [표시한 알림](https://developer.mozilla.org/en-US/docs/Web/API/ServiceWorkerRegistration/getNotifications)의 언어, 본문과 주소를 확인한다.
세 단계에서 비동기 조회가 끝난 뒤 그 결과를 확인한다. 실제 푸시 서비스와 기기 전달은 이 시험 범위 밖이다.

### 3.5 끝난 기다림

- 기다림의 끝은 push 로 보내지 않는다. Safari 는 알림 없는 push 를 받으면 권한을 거두고, Chrome 은 경고 알림을 띄운다(§2).
- 대신 대시보드가 끝난 기다림의 알림을 닫는다. 목록을 제대로 읽었을 때만 닫는다(`waiting.ts:171-182` 와 같은 조건).
  - 기다림이 목록에서 빠지면, 같은 `path` 의 알림을 닫는다. 앞 읽기에 있던 `path` 만 닫는다. 목록을 읽는 사이 도착한 push 알림은 그 읽기에 없어도 남는다.
  - 대시보드를 열고 처음 읽을 때, 지금 목록에 없는 `path` 의 기다림 알림을 닫는다. 한계: 이 첫 읽기가 오가는 사이 도착한 push 알림도 닫힌다. push 를 받는 브라우저에서는 그 기다림이 Inbox 에만 남는다.
  - 닫기 전에 그 `path` 가 아직 기다리는지 다시 본다. 알림 목록을 받는 사이 다시 기다리기 시작한 일은 알림을 지킨다.
  - 알림은 `getNotifications()` 로 모은다. 기다림 알림인지는 tag 글자가 아니라 `data.kind` 로 가린다(§3.6).
- 대시보드를 열지 않은 기기의 알림은 그 기기에서 대시보드를 열 때까지 남는다. 누르면 Inbox 의 그 항목이 열리고, 이미 답한 상태를 보여 준다.

### 3.6 한 브라우저에 하나만

- 기다림 하나는 한 브라우저에서 한 곳만 알린다. 2026-12-18 사용자 결정이다.
  - push 를 받는 브라우저는 서버가 push 하는 기다림을 push 로만 알린다. 그 브라우저의 대시보드 페이지는 그 기다림의 알림을 띄우지 않고, 끝난 알림을 닫기만 한다(§3.5).
  - 서버가 push 하지 않는 기다림은 push 를 받는 브라우저에서도 페이지가 알린다. Person Keeper 의 질문·승인이 그렇다(§4).
  - push 를 받지 않는 브라우저는 대시보드 탭 하나만 알린다. 탭들은 Web Locks(`navigator.locks`)로 알릴 탭 하나를 고른다. 그 탭을 닫으면 기다리던 다른 탭이 잇는다. Web Locks 가 없는 브라우저(안전한 origin 이 아닌 곳)에서는 탭마다 알린다.
    - 잠금 이름은 워크스페이스의 서버로 짓는다. 세션이 기다림을 읽지 못하는 탭(로그아웃, 다른 탭에서 다른 계정으로 로그인)은 잠금을 놓는다.
    - 알림 권한은 띄울 때 읽는다. 다른 탭에서 권한을 받았을 수 있다.
  - push 가 먼저 오든 페이지가 먼저 읽든, 탭이 몇 개든 한 번 울린다. 둘이 같이 알리면 push 가 대개 먼저 오고(서버는 바로 보내고, 페이지는 관찰자 신호·350ms·GraphQL 읽기 뒤에 안다), 페이지가 다시 울린다.
- push 를 받는지는 Admin 세션에서 이 브라우저의 등록에 구독이 있는지로 본다(`pushManager.getSubscription()`). 서버는 저장한 계정이 Admin 일 때만 보낸다.
- 서버가 push 하는지는 기다림 행마다 서버가 `pushedToOperator` 로 말한다. 질문(`KeeperAsk`), 도구 승인(`KeeperToolApproval`), Gate 행(`DashboardGatePendingApproval`), Goal(`Goal`)에 있다.
  - 서버의 보내는 쪽과 이 필드가 같은 판정(`Operator_wait_push.pushed`)을 읽는다. 판정은 한 곳에만 있다. Gate 행이 사람을 기다리는지도 그 판정의 입력이다.
  - 운영자 Keeper 의 기다림만 `true` 다. Gate 행은 사람을 기다리는 행만 `true` 다. Goal 확인은 늘 `true` 다.
  - 누구 Keeper 인지 인가 영역이 말하지 못하면 `null` 이다. 그때 서버는 그 목록에서 새로 보내지 않으니, 페이지는 `null` 을 push 하지 않는 것으로 보고 알린다.
  - 구독은 origin 뿌리의 서버가 저장한다. 경로 접두어(`baseUrl`)로 붙인 다른 워크스페이스는 다른 서버다. 그 워크스페이스의 탭은 구독과 상관없이 알리고, worker 등록을 쓰지 않고 그 탭이 띄운 알림만 닫는다. 등록은 origin 에 하나라, 그 등록으로 닫으면 뿌리 서버의 알림까지 닫는다(§4).
- 페이지의 기다림 알림(`waiting.ts`)과 push 알림이 같은 주소를 쓴다.
  - tag: `masc.wait:` 뒤에 `path`.
  - `data` 에 `{ kind: 'wait', source, path }` 를 담는다.
  - 페이지가 worker 등록을 써서 표시할 때만 `pageNoticeId` 를 붙인다.
    표시 도중 대기가 끝나면 이 번호로 방금 띄운 알림만 닫는다.
    같은 주소로 온 다른 탭의 알림과 push 를 남긴다.
- service worker 가 등록된 브라우저에서는 페이지도 `registration.showNotification` 으로 띄운다. 그래야 다시 열었을 때 `getNotifications()` 가 그 알림을 돌려준다(§2, §3.5). 등록이 없거나 worker 가 아직 켜지지 않았으면 `new Notification` 을 쓴다. 페이지는 등록을 `getRegistration('/dashboard/')` 로 찾는다. `/dashboard` 에 열린 페이지는 scope 밖이라 `ready` 와 인자 없는 `getRegistration()` 이 등록을 찾지 못한다(§2).
- 알릴 때는 같은 `path` 의 기다림 알림을 먼저 닫고 새로 띄운다. `renotify: true` 도 붙인다. Safari 는 tag 로 바꾸지 않아 알림이 쌓이고, Firefox·Safari 는 `renotify` 를 읽지 않는다(§2). 닫고 띄운 알림은 어느 브라우저에서나 새 알림이라 다시 울린다.
  - 알림은 `getNotifications()` 로 모으고 `data.path` 로 가린다(§3.5 와 같다).
  - 등록이 없는 페이지는 그 탭이 띄운 `Notification` 을 기억했다가 닫는다.
  - [같은 태그의 교체](https://notifications.spec.whatwg.org/#using-the-tag-member-for-a-single-instance)는 표시가 끝나고 알림을 거두기 전에 일어난다.
    먼저 시작한 탭의 표시가 늦게 끝나면 같은 주소로 도착한 푸시를 덮을 수 있다.
    탭과 worker 가 주소별로 [Web Lock](https://www.w3.org/TR/web-locks/#dom-lockmanager-request)을 함께 쓴다.
    목록 읽기부터 표시와 철회까지 순서를 지킨다.
    다른 주소는 기다리지 않는다. 앞선 표시가 실패해도 다음 알림은 띄운다.
  - 잠금을 쓸 수 없으면 탭과 worker 안에서 각각 순서를 지킨다.
    탭은 표시마다 다른 태그를 쓰고 worker 는 푸시 전용 태그를 쓴다.
    닫을 때는 같은 주소로 찾는다. 동시에 도착하면 두 알림이 함께 보일 수 있다.
  - 목록을 읽는 동안 계정이나 대기 항목이 바뀔 수 있다.
    페이지는 닫거나 띄우기 직전에 같은 계정에서 같은 대기가 이어지는지 확인한다.
  - Gate 가 사람을 기다리는 이유가 바뀌면 같은 주소에서도 서버가 `Began` 을 보낸다.
    페이지는 같은 판정 단계로 돌아와도 새 대기라면 다시 알린다.
- 받아들인 한계:
  - push 를 받는 브라우저에서 push 가 실패하거나, 다른 기기가 이 기기를 지웠는데 탭이 열린 채면, 그 기다림은 대시보드 배지와 Inbox 에만 보인다. 지운 구독은 대시보드를 다시 열 때 놓는다(§3.7).
  - worker 는 받은 순서대로 띄운다. 전송 중 순서가 뒤바뀌면 원래 순서를 알 수 없다.
  - 처음 읽을 때 `pushedToOperator` 가 `null` 이던 기다림을 서버가 나중에 push 하면 두 번 울린다. 인가 영역이 잠시 판단하지 못할 때만 생긴다.
  - Admin 이 구독한 브라우저에 Admin 이 아닌 계정으로 로그인하면, 서버가 push 하는 기다림을 그 페이지도 알려 두 번 울린다. 페이지는 구독을 저장한 계정을 모른다.
  - 서버가 목록을 읽다 인가 영역을 못 읽으면 그 회차에 새 기다림을 보내지 않는다. 그 목록이 다음에 바뀌어 다시 읽힐 때 보낸다. 그 사이 행은 `true` 라 구독한 브라우저는 조용하다.
  - 같은 기다림의 push 둘이 거의 함께 오면, 둘째가 첫째의 알림을 아직 못 보고 닫지 못한다. Safari 에서는 둘 다 남는다.
  - 서버가 구독을 저장했는데 응답이 끊기면 페이지는 구독을 놓는다. 「이 기기에서 그만 받기」에서 구독은 놓았는데 서버 삭제가 실패해도 같다. 서버 목록에는 그 브라우저가 다음 push 의 404·410 때까지 남는다.
  - 대시보드를 열 때 구독을 맞추는 일은 계정·워크스페이스가 바뀔 때만 다시 한다. 첫 목록 읽기가 실패하면 새로고침하거나 알림 패널을 열 때 다시 맞춘다.
- `engine.ts` 의 다른 알림(보드, task 등)은 바꾸지 않는다.

### 3.7 대시보드 service worker

- `/dashboard/sw.js` 와 `/dashboard/manifest.webmanifest` 를 정확한 경로 route 로 둔다. 접두어 route 보다 먼저 맞는다(§1.4).
  - 권한은 `Always_public` 이다. 리다이렉트가 끼면 service worker 등록이 실패한다.
  - `cache-control` 은 `index.html` 과 같은 `no-store` 다.
  - 형식과 캐시는 파일 이름 문자열로 가르지 않는다. 내주는 파일의 종류를 닫힌 타입으로 둔다.
- service worker 코드는 TypeScript 로 쓴다. 페이지 빌드 안에서 따로 한 번 더 빌드해 이름이 고정된 `sw.js` 한 파일(classic script)을 낸다. 페이지 빌드의 두 번째 입력으로 넣으면 둘이 같이 쓰는 모듈이 공유 조각으로 빠지고, worker 가 그 조각을 import 해야 한다. import 는 module 로 등록한 worker 만 한다.
  - unreached 검사의 진입점에 service worker 를 더한다.
  - `push` 처리와 알림 고르기는 순수 함수로 떼어 vitest 로 본다.
- service worker 가 하는 일:
  - `push`: 본문을 읽고, 같은 `path` 의 기다림 알림을 닫은 뒤 `showNotification(title, { body, tag, data, renotify: true })` 를 반드시 부른다(§3.6). 대시보드 창이 열려 있어도 같다. 이 브라우저의 페이지는 서버가 push 하는 기다림을 알리지 않는다(§3.6). 본문을 못 읽어도 「masc: 확인할 일이 있습니다」 알림을 띄운다. Safari 가 권한을 거두지 않게 하려는 것이다.
  - `pushsubscriptionchange` 는 처리하지 않는다. 브라우저가 구독을 바꾸면 서버 목록에 새 구독이 없다. 다음에 대시보드가 열릴 때 페이지가 버튼을 보인다(아래).
  - `notificationclick`: `clients.matchAll({ type: 'window', includeUncontrolled: true })` 가 돌려준 창 가운데 URL 경로가 `/dashboard` 이거나 `/dashboard/` 로 시작하는 창을 대시보드 창으로 센다. `/` 와 로그인은 `/dashboard` 로 보낸다.
    - 열려 있으면 그 창을 앞으로 가져와 [메시지](https://www.w3.org/TR/service-workers/#client-postmessage)로 `kind: 'open-wait'` 와 `path` 를 보낸다.
      페이지가 만든 알림이면 [알림 데이터](https://notifications.spec.whatwg.org/#dom-notification-data)의 `pageNoticeId` 도 돌려준다.
      페이지에서 바로 띄운 알림도 같은 방식으로 연다.
    - 같은 주소에서 승인을 다시 기다릴 수 있다. 주소와 표시 번호가 모두 맞는 행만 읽음으로 바꾼다.
      서버가 보낸 푸시에는 이 번호가 없다. 다른 탭이나 새로 연 창에도 해당 행이 없을 수 있다.
      이때는 받은편지함만 열고 다른 행은 읽지 않는다. 표시 번호를 URL에 넣지 않는다.
    - 창을 앞으로 가져오지 못하면 새 창을 연다.
    - 없으면 `/dashboard/#` 뒤에 `path` 를 붙여 새 창을 연다.
    - `path` 는 Inbox 경로(`/work/inbox` 와 그 아래)만 받는다.
- 알림 패널의 「이 기기에서도 받기」 버튼:
  - 패널을 그릴 때 `webPushKey` 를 미리 읽는다. 클릭과 구독 사이에 기다림이 끼면 Safari 가 사용자 동작으로 보지 않을 수 있다.
  - 클릭 핸들러에서 바로 `requestPermission` → `register('/dashboard/sw.js')` → `subscribe({ userVisibleOnly: true, applicationServerKey })` → `saveWebPushSubscription` 을 부른다.
  - 등록할 때는 목록에서 구독이 없음을 확인한 뒤 버튼을 보여 준다.
    클릭한 뒤 [지금 구독](https://www.w3.org/TR/push-api/#dom-pushmanager-getsubscription)이 생겼으면 다시 등록하지 않는다.
    다른 탭에서 받은 구독을 그대로 두고 기기 목록을 새로 읽는다.
  - 저장이 거절되면 방금 만든 구독도 놓는다. 저장되지 않은 구독에는 push 가 오지 않는데, 페이지는 구독이 있으면 서버가 push 하는 기다림을 알리지 않는다(§3.6).
  - 「이 기기에서 그만 받기」는 지금 구독의 `endpointDigest` 와 최신 서버 목록의 `id` 를 모두 확인한다.
    같은 주소를 다시 등록한 경우에도 서버의 구독 번호가 달라진다.
    같은 기기일 때만 [브라우저 구독을 해제](https://www.w3.org/TR/push-api/#dom-pushsubscription-unsubscribe)하고 선택한 서버 항목을 지운다.
    조회에 실패하거나 기기가 바뀌면 둘 다 그대로 둔다.
  - service worker·PushManager 가 없거나 안전한 origin 이 아니면 버튼 대신 그 이유를 보여 준다.
- Admin 으로 대시보드가 열릴 때 이 브라우저의 구독을 서버와 맞춘다. 새로고침은 세션 epoch 를 바꾸지 않으니 세션 자체를 따라간다. 서버는 운영자가 지울 때, 404·410, 키 변경, 권한 상실 때 구독을 지운다. 브라우저는 그것을 모른다(§3.2).
  - 브라우저에 구독이 있는데 `webPushSubscriptions` 에 그 digest 가 없거나, 지금 서버 키가 아닌 키로 만든 구독이면 `unsubscribe()` 하고 버튼을 보인다. 어느 쪽 키든 읽지 못하면 놓지 않는다.
  - 구독은 목록보다 먼저 읽는다. 목록이 오는 사이 다른 탭이 만든 구독은 그 목록에 있을 수 없다.
  - 워크스페이스가 origin 뿌리의 서버일 때만 맞춘다. 페이지를 연 뒤 그 워크스페이스로 바꿔도 맞춘다.
  - 페이지는 구독을 스스로 다시 저장하지 않는다. 저장은 버튼을 누를 때만 한다. 다른 기기에서 지운 구독이 그 기기를 다시 열어도 되살아나지 않는다.
  - 브라우저와 서버를 대조하는 동안에는 구독을 새로 만들거나 해제하지 않는다.
    등록은 브라우저에서 구독을 만들기 전부터 서버에 저장할 때까지 같은 [Web Lock](https://www.w3.org/TR/web-locks/#dom-lockmanager-request)을 쓴다.
    권한은 클릭 직후에 묻는다. [브라우저가 잠금을 거절](https://developer.mozilla.org/en-US/docs/Web/API/LockManager/request#exceptions)하면
    다른 탭이 방금 만든 구독을 저장하는 중인지 구분할 수 없다.
    이 경우 새 등록이나 자동 해제를 하지 않는다.
    현재 기기를 구분하면 다른 기기를 지울 수 있다.
    구독을 확인할 수 없는 동안에는 열린 탭이 기다리는 일을 알린다.
  - 계정이나 작업 공간이 바뀌면 목록을 새로 읽는다. 이전 작업이 새 세션으로 저장하거나 삭제하지 않는다.
    서버에 보내기 전에 세션이 바뀌었다면 방금 만든 구독만 해제한다.
  - 서버는 지운 이유를 남기지 않는다. 버튼 옆에는 「이 기기는 지금 받지 않습니다」만 보인다.
  - 저장이 거절되면(예: 계정이 Admin 이 아님) 버튼 자리에 그 이유를 보인다.
- 알림 패널에 「받는 기기」 목록을 둔다. `webPushSubscriptions` 의 push service, 계정, 저장 시각을 보이고 「이 기기」를 표시한다.
  - 항목마다 「지우기」가 `deleteWebPushSubscription(id)` 를 부른다. 잃어버리거나 넘긴 기기의 구독을 다른 기기에서 끊는 길이다.
- 다중 계정 모드의 계정 서버는 이 RFC 범위 밖이다. 그쪽은 `sw.js` 와 manifest 를 내주지 않는다. 그 화면에서는 버튼이 보이지 않는다.

### 3.8 manifest

- `/dashboard/manifest.webmanifest` 를 둔다. `name`, `start_url: "/dashboard/"`, `scope: "/dashboard"`, `display: "standalone"`, 아이콘을 적는다. scope 에 끝 `/` 를 붙이지 않는 것은 로그인 뒤 돌아오는 `/dashboard` 도 앱 안에 두려는 것이다.
- PNG 아이콘(192·512)과 `apple-touch-icon` 을 더한다. 지금은 SVG 하나뿐이다(§1.4).
- `index.html` 에 `<link rel="manifest">` 를 더한다.
- iPhone·iPad 에서는 Safari 의 「홈 화면에 추가」로 대시보드를 설치한 뒤 그 앱에서 버튼을 눌러야 한다.

### 3.9 origin

- service worker 와 push 구독은 origin 마다 따로다. HTTPS 이거나 `localhost` 여야 한다.
- 터널 주소(HTTPS)와 `localhost` 를 둘 다 구독하면 같은 기기에 두 번 온다. origin 이 다르면 tag 로 겹치지 않는다.
- LAN 주소(`http://192.168.…`)에서는 service worker 를 등록할 수 없다. 버튼은 그 이유를 보여 준다.

## 4. 하지 않는 것

- 기다림의 끝을 push 로 보내지 않는다(§3.5).
- 사람 계정 Keeper 의 기다림은 push 로 보내지 않는다. 데스크톱 알림과 같은 범위다(§1.1).
- 본문 없는 push 를 받고 service worker 가 서버에서 내용을 읽어 오는 방식은 쓰지 않는다. service worker 가 로그인 상태로 서버를 읽어야 해서 길이 하나 더 생긴다. 본문은 이미 기기까지 암호화된다.
- 보내는 횟수 제한, 쿨다운, 중복 거르기를 두지 않는다. 같은 기다림을 다시 보내는 일은 `Topic` 이 맡는다.
- 실패한 push 를 다시 보내지 않는다(§3.3).
- 보낼 push 를 디스크에 두지 않는다. 대기열은 메모리에만 있다.
  - 서버를 다시 켜면 아직 못 보낸 push 는 오지 않는다.
  - 꺼져 있는 동안 시작된 기다림도 push 로 오지 않는다. 첫 읽기는 알리지 않는다(`.mli:62-66`). 데스크톱 알림과 같다.
  - 구독하기 전부터 기다리던 항목은 push 로 오지 않는다. Inbox 에 있다.
- 데스크톱 알림을 끄는 설정을 더하지 않는다(§6).
- 경로 접두어(`baseUrl`)로 붙인 워크스페이스는 push 를 받지 않는다. 한 origin 에는 service worker 등록과 push 구독이 하나뿐이고, 그것은 origin 뿌리의 서버 것이다. 그 워크스페이스에서는 「이 기기에서도 받기」를 보이지 않고, 구독을 맞추지도 않는다. 맞추면 뿌리 서버가 저장한 구독을 놓아 버린다.

## 5. 단계와 확인

각 단계는 PR 하나다. 확인은 시험으로 한다. 실제 기기에서 받는 것은 운영자가 쓰면서 본다.

1. **암호화·서명.** `lib/web_push/` 에 HKDF(digestif HMAC 위), RFC 8291 암호화, VAPID JWT, 키 만들기·읽기를 둔다. `dune-project:152` 주석을 고친다.
   - 확인: RFC 8291 부록 A 의 시험 값으로 암호문이 같다.
   - 확인: JWT 를 공개 키로 검증하면 통과하고, `aud`·`exp`·`sub` 가 맞다.
   - 확인: 두 fiber 가 동시에 키를 처음 만들면 파일 하나, 키 하나다.
2. **구독 저장과 보내기.** GraphQL 넷과 권한 줄, 구독 파일, 받는 쪽 목록, 부트스트랩 연결.
   - 확인: 시험 안의 가짜 push service 가 `Began` 에서 요청 하나를 받는다. 헤더 다섯이 맞고, 본문을 구독 키로 풀 수 있다.
   - 확인: `Ended` 에서는 요청이 없다.
   - 확인: 404·410 이면 구독이 지워지고, 401·403·500 이면 남는다.
   - 확인: 가짜 push service 가 응답하지 않아도 데스크톱 알림 쪽 받는 함수는 바로 불린다.
   - 확인: Admin 이 아닌 계정의 구독과 옛 키의 구독은 보내지 않고 지운다.
   - 확인: 다른 기기의 세션에서 `id` 를 주면 그 구독이 지워진다. 목록은 `endpoint` 와 키를 내주지 않는다.
   - 확인: `http` endpoint 와 loopback 으로 풀리는 endpoint 는 거절한다.
3. **대시보드.** `sw.js` 빌드와 route, manifest·아이콘, 버튼, `waiting.ts` 의 tag·`data`·`renotify`, 끝난 알림 닫기, Relay 생성물.
   - 확인: `/dashboard/sw.js` 와 manifest 의 응답 형식·캐시 헤더 시험.
   - 확인: `push`·`notificationclick` 처리와 「닫을 알림 고르기」를 vitest 로 본다. 목록을 못 읽은 source 의 알림은 닫지 않는다.
   - 확인: 기다림 알림의 tag 가 push 알림과 같다.
   - 확인: push 는 같은 `path` 의 알림을 닫고 `renotify: true` 로 뜬다. 구독이 있는 브라우저의 페이지는 기다림 알림을 띄우지 않는다. 구독이 없으면 Web Locks 로 고른 탭 하나만 띄운다.
   - 확인: 브라우저에 구독이 있고 서버 목록에 없으면 열 때 구독을 풀고 버튼을 보인다. 저장 mutation 은 부르지 않는다.
   - 확인: 다른 기기에서 지운 구독은 그 기기에서 대시보드를 다시 열어도 저장되지 않는다.
   - 확인: 버튼을 누르면 옛 구독을 푼 뒤 새 `endpoint` 로 저장한다.
   - 확인: `/dashboard/` 가 아닌 같은 origin 의 창은 대시보드 창으로 세지 않는다.
   - 확인: service worker 가 등록된 브라우저의 페이지 알림을 다시 연 뒤 `getNotifications()` 로 찾아 닫는다.
4. **문서.** `docs/KEEPER-USER-MANUAL.md` 와 한국어판의 「When something begins to wait for you」 절에 휴대폰·다른 브라우저에서 받는 법을 더한다.

## 6. 열린 질문

1. 서버 Mac 의 중복. 서버 Mac 의 브라우저도 구독하면 데스크톱 알림과 push 알림이 둘 다 뜬다. 지금은 운영자가 그 브라우저의 알림을 끄는 쪽이다. 데스크톱 알림을 끄는 선택 키가 필요한지는 써 보고 정한다.
