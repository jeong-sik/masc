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

## 0. 요약

- 서버가 VAPID 키 한 쌍을 처음 쓸 때 만들어 `<base-path>/.masc/web_push/` 에 둔다. 설정 키는 없어도 된다.
- 대시보드의 알림 패널에 「이 기기에서도 받기」 버튼을 둔다. 누르면 브라우저가 push 구독을 만들고, 서버가 그 구독을 저장한다.
- `Server_operator_waiting` 이 기다림의 시작(`Began`)을 알리면, 서버가 저장된 구독마다 암호화한 push 를 보낸다. 기다림의 끝(`Ended`)은 push 로 보내지 않는다(§3.4).
- 대시보드에 service worker(`/dashboard/sw.js`)를 둔다. push 를 받으면 알림을 띄우고, 누르면 그 항목의 Inbox 화면을 연다.
- 대시보드에 web app manifest 를 둔다. iPhone·iPad 는 홈 화면에 추가한 웹 앱에서만 push 를 받기 때문이다.
- 새 의존성은 없다. 암호화·서명·전송에 쓸 라이브러리가 이미 masc 에 있다(§1.5).

## 1. 지금 모양

### 1.1 무엇이 운영자를 기다리는가

- `Server_operator_waiting` 이 Inbox 목록 넷을 읽는다. 질문, 멈춘 도구 호출, Gate 요청, 확인할 Goal 이다(`lib/server/server_operator_waiting.mli:9-41`).
- 운영자 자신의 Keeper 것만 센다. 사람 계정의 Keeper 것은 그 사람의 몫이다(같은 파일 `:9-10`, `.ml:37-45`).
- 목록이 바뀔 때마다 다시 읽고, 시작과 끝을 `change = Began of item | Ended of item` 로 낸다(`.mli:47-49`). 서버가 켜질 때의 첫 읽기는 아무것도 알리지 않는다(`.mli:61-62`).
- 받는 쪽은 `install ~tell_operator` 의 함수 하나다(`.mli:56`). 부트스트랩은 지금 데스크톱 알림 함수를 넘긴다(`lib/server/server_runtime_bootstrap.ml:1767-1768`).
- 항목마다 대시보드 경로가 하나 있다(`inbox_path`, `.ml:142-153`). 질문의 알림 본문에는 질문 글이 들어간다(`.ml:182-189`).

### 1.2 데스크톱 알림

- `Notify.notify_operator` 가 `terminal-notifier` 로 띄운다. 누르면 `-open` 으로 대시보드의 그 화면이 열린다(`lib/notify.mli:13`).
- 기다림이 끝나면 `Notify.withdraw_operator_notice` 가 그 알림을 거둔다(`lib/notify.mli:34`, `server_operator_waiting.ml:191-196`).
- 서버를 띄운 Mac 에서만 뜬다.

### 1.3 대시보드 알림

- 대시보드는 페이지의 `Notification` API 로 알림을 띄운다. service worker 가 없어서 대시보드가 열려 있을 때만 뜬다(`dashboard/src/shell/notifications/push.ts:1-8`).
- 알림마다 `tag: masc.shell.notification:<id>` 를 붙인다. 같은 tag 는 겹치지 않고 바뀐다(`push.ts:64-68`).
- 권한은 패널 버튼을 누를 때만 묻는다(`push.ts:36-50`).

### 1.4 대시보드를 내주는 길

- `/dashboard/assets/*` 는 Vite 가 해시를 붙인 파일이다. 1년 동안 캐시한다(`lib/server/server_routes_http_routes_frontend.ml:63-70`, `server_routes_http_pages.ml:564-569`).
- `/dashboard` 와 `/dashboard/` 아래 경로는 SPA 의 `index.html` 을 준다(`server_routes_http_routes_frontend.ml:72-91`). `index.html` 은 캐시하지 않는다(`server_routes_http_pages.ml:291`).
- `dashboard/index.html` 에는 manifest 링크가 없다. service worker 도 없다.

### 1.5 이미 있는 부품

- P-256 키 교환과 서명: `mirage-crypto-ec`(`dune-project:158`).
- AES-128-GCM: `mirage-crypto`(`dune-project:155`). HMAC-SHA-256: `digestif`(`dune-project:181`).
- ES256 JWT: `jose`. `Jwk.Es256_priv` 가 `Mirage_crypto_ec.P256.Dsa.priv` 를 감싼다(`dune-project:166`).
- 바깥 HTTPS 요청: `Masc_http_client.request ~method_ ~url ~headers ?body`. 실패를 타입으로 돌려준다(`lib/masc_http_client/masc_http_client.mli:46-56`).
- 0600 파일 쓰기: `Fs_compat_private_file_update`.
- 대시보드의 쓰기는 GraphQL mutation 으로 한다. 권한은 `lib/graphql_api.ml:226-233` 의 표가 정한다.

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
| Chrome 은 웹 페이지의 구독에 `userVisibleOnly: true` 를 요구한다. 알림 없는 push 가 이어지면 「백그라운드에서 업데이트됨」 알림을 대신 띄운다 | Chromium 토론과 확장 문서(확장만 121 부터 예외) | Medium |

## 3. 제안

### 3.1 VAPID 키

- 서버가 처음 push 를 보내거나 공개 키를 내줄 때 P-256 키 한 쌍을 만든다.
- `<base-path>/.masc/web_push/vapid_key.json` 에 0600 으로 둔다. 지우면 다음에 새로 만든다. 그러면 기존 구독은 모두 무효가 된다. 브라우저가 다시 구독해야 한다.
- JWT 는 push service origin 마다 만들어 두고 쓴다. `exp` 는 12시간 뒤로 잡고, 남은 시간이 1시간 아래로 내려가면 새로 만든다. Apple 의 「한 시간에 한 번보다 자주 만들지 말라」를 지킨다.
- `sub` 는 `runtime.toml` 의 선택 키 `[web_push] subject` 다. 없으면 구독을 만든 대시보드 origin(`https://…` 또는 `http://localhost:…`)을 쓴다. §6 의 첫 질문을 본다.

### 3.2 구독

- GraphQL 을 셋 더한다.
  - `webPushKey: String`: 서버 공개 키(base64url). 브라우저의 `applicationServerKey` 로 쓴다.
  - `saveWebPushSubscription(endpoint, p256dh, auth): Boolean!`: 구독을 저장한다. 같은 `endpoint` 면 덮어쓴다.
  - `deleteWebPushSubscription(endpoint): Boolean!`: 구독을 지운다.
- 권한은 둘 다 `Holds Masc_domain.CanAdmin` 이다. 보내는 기다림이 운영자 자신의 Keeper 것이기 때문이다(§1.1).
- 저장 위치는 `<base-path>/.masc/web_push/subscriptions.json` 이고 0600 이다. 항목은 `endpoint`, `p256dh`, `auth`, `origin`, `saved_at` 이다. `endpoint` 와 `auth` 를 가진 사람은 그 기기에 push 를 보낼 수 있어서 비밀로 다룬다.
- push service 가 404 나 410 을 돌려주면 그 구독을 지운다.

### 3.3 보내는 길

- 부트스트랩이 `install ~tell_operator` 에 함수 둘을 차례로 부르는 함수를 넘긴다. 데스크톱 알림과 Web Push 다.
- Web Push 쪽은 `change` 를 자기 fiber 가 읽는 `Eio.Stream` 에 넣는다. stream 이 차면 넣는 쪽이 기다린다. 바깥 요청이 느려도 버리지 않고, 앞선 데스크톱 알림을 막지 않는다.
- fiber 는 `Began item` 하나마다 저장된 구독 모두에 push 를 하나씩 보낸다.
- 요청 헤더:
  - `TTL: 86400`. 기기가 하루 동안 꺼져 있으면 그 알림은 버린다. 기다림은 대시보드 Inbox 에 남는다.
  - `Urgency: high`. 기다림은 바로 봐야 하는 일이다.
  - `Topic`: `inbox_path item` 의 SHA-256 을 base64url 로 쓴 앞 32자. 같은 기다림을 다시 보내면 아직 안 간 옛 것을 바꾼다.
  - `Content-Encoding: aes128gcm`, `Authorization: vapid t=…, k=…`.
- 404·410 이 아닌 실패는 구독을 남기고, 구독 origin·상태 코드와 함께 로그에 남긴다. 그 기다림은 Inbox 와 데스크톱 알림에 그대로 있다. 다시 보내지 않는다.

### 3.4 본문과 끝난 기다림

- 평문은 JSON 하나다: `{ "title", "body", "path", "tag" }`.
  - `title`·`body` 는 데스크톱 알림의 `subtitle`·`message` 와 같다(§1.1).
  - `path` 는 `inbox_path item` 이다. `tag` 는 `masc.wait:` 뒤에 `path` 를 붙인 것이다.
  - 3993 바이트를 넘으면 `body` 를 자른다.
- 본문은 기기까지 암호화된 채 간다(RFC 8291). push service 는 endpoint, 크기, 시각만 본다.
- 기다림의 끝은 push 로 보내지 않는다. Safari 는 알림 없는 push 를 받으면 권한을 거두고, Chrome 은 경고 알림을 띄운다(§2).
- 대신 대시보드가 열릴 때 끝난 기다림의 알림을 닫는다. service worker 의 `getNotifications()` 로 `masc.wait:` tag 를 모으고, 지금 Inbox 목록에 없는 경로의 것을 닫는다.
- 닫히지 않은 옛 알림을 누르면 Inbox 의 그 항목이 열린다. 이미 답한 항목이면 그 화면이 답한 상태를 보여 준다.

### 3.5 대시보드

- `/dashboard/sw.js` 를 고정 경로로 내준다. `cache-control` 은 `index.html` 과 같은 `no-store` 다. 경로가 `/dashboard/` 아래라 기본 범위가 대시보드 전체다.
- service worker 가 하는 일:
  - `push`: 본문을 읽고 `showNotification(title, { body, tag, data: { path } })` 를 반드시 부른다. 본문을 못 읽어도 「masc: 확인할 일이 있습니다」 알림을 띄운다. Safari 가 권한을 거두지 않게 하려는 것이다.
  - `notificationclick`: 열린 대시보드 창이 있으면 그 창을 앞으로 가져와 `path` 로 옮긴다. 없으면 `/dashboard` 에 `path` 를 붙여 새 창을 연다.
- 알림 패널에 「이 기기에서도 받기」 버튼을 둔다. 클릭 핸들러에서 바로 아래를 차례로 한다.
  1. `Notification.requestPermission()`
  2. `navigator.serviceWorker.register('/dashboard/sw.js')`
  3. `pushManager.subscribe({ userVisibleOnly: true, applicationServerKey })`
  4. `saveWebPushSubscription`
- 구독한 브라우저에서는 페이지가 띄우던 `Notification`(§1.3)을 띄우지 않는다. 같은 기다림이 두 번 뜨지 않게 하려는 것이다. 배지와 패널은 그대로다.
- 「이 기기에서 그만 받기」 버튼은 `unsubscribe()` 와 `deleteWebPushSubscription` 을 부른다.

### 3.6 manifest

- `/dashboard/manifest.webmanifest` 를 둔다. `name`, `start_url: "/dashboard/"`, `scope: "/dashboard/"`, `display: "standalone"`, 아이콘을 적는다.
- `index.html` 에 `<link rel="manifest">` 를 더한다.
- iPhone·iPad 에서는 Safari 의 「홈 화면에 추가」로 대시보드를 설치한 뒤 그 앱에서 버튼을 눌러야 한다.

### 3.7 origin

- service worker 와 push 구독은 origin 마다 따로다. HTTPS 이거나 `localhost` 여야 한다.
- 터널 주소(HTTPS)와 `localhost` 를 둘 다 쓰면, 각각 따로 구독한다. 둘 다 구독하면 같은 기기에 두 번 온다.
- LAN 주소(`http://192.168.…`)에서는 service worker 를 등록할 수 없다. 버튼은 그 이유를 보여 준다.

## 4. 하지 않는 것

- 기다림의 끝을 push 로 보내지 않는다(§3.4).
- 사람 계정의 Keeper 기다림은 보내지 않는다. 데스크톱 알림과 같은 범위다(§1.1). 사람 계정이 push 를 원하면 구독에 계정을 적고 그 계정의 Keeper 기다림을 보내도록 넓힌다.
- 본문 없는 push 를 받고 service worker 가 서버에서 내용을 읽어 오는 방식은 쓰지 않는다. service worker 가 로그인 상태로 서버를 읽어야 해서 길이 하나 더 생긴다. 본문은 이미 기기까지 암호화된다.
- 보내는 횟수 제한, 쿨다운, 중복 거르기를 두지 않는다. 같은 기다림을 다시 보내는 일은 `Topic` 이 맡는다.
- 실패한 push 를 다시 보내지 않는다(§3.3).
- 데스크톱 알림을 끄는 설정을 더하지 않는다. 서버 Mac 에서 브라우저도 구독하면 같은 기다림이 두 번 뜬다. 운영자가 그 브라우저의 알림을 끄면 된다.

## 5. 단계와 확인

각 단계는 PR 하나다. 확인은 시험으로 한다. 실제 기기에서 받는 것은 운영자가 쓰면서 본다.

1. **VAPID·암호화·서명.** `lib/web_push/` 에 키 만들기·읽기, RFC 8291 암호화, VAPID 헤더를 둔다.
   - 확인: RFC 8291 부록 A 의 시험 값으로 암호문이 같다. JWT 를 공개 키로 검증하면 통과하고 `aud`·`exp`·`sub` 가 맞다.
2. **구독 저장과 보내기.** GraphQL 셋, 구독 파일, stream·fiber, 부트스트랩 연결.
   - 확인: 시험 안의 가짜 push service 가 `Began` 에서 요청 하나를 받고, 헤더 다섯이 맞으며, 본문을 구독 키로 풀 수 있다. `Ended` 에서는 요청이 없다. 404·410 이면 구독이 지워지고, 500 이면 남는다.
3. **대시보드.** `/dashboard/sw.js`, manifest, 버튼, 페이지 알림 끄기, 열릴 때 끝난 알림 닫기.
   - 확인: `/dashboard/sw.js` 와 manifest 의 응답 헤더 시험. service worker 의 `push`·`notificationclick` 처리와 「끝난 알림 고르기」는 순수 함수로 떼어 vitest 로 본다.
4. **문서.** `docs/KEEPER-USER-MANUAL.md` 와 한국어판의 「When something begins to wait for you」 절에 휴대폰·다른 브라우저에서 받는 법을 더한다.

## 6. 열린 질문

1. `sub` 의 기본값. `http://localhost:8935` 같은 origin 을 Apple 이 URL 로 받는지 확인하지 못했다(확인 필요). 받지 않으면 `localhost` 대시보드에서 Safari 구독을 만든 경우에만 `[web_push] subject` 를 적어야 한다.
2. 서버 Mac 의 중복(§4). 지금은 운영자가 브라우저 알림을 끄는 쪽이다. 데스크톱 알림을 끄는 선택 키가 필요한지는 써 보고 정한다.
