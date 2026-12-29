---
rfc: "published-pages-that-move"
title: "게시한 페이지가 움직인다. 스크립트는 가둔 틀에서, 읽는 사람이 눌렀을 때만 돈다"
status: Draft
created: 2026-12-29
updated: 2026-12-29
author: claude
related: ["keepers-draw-designs-and-people-choose-them"]
---

# 게시한 페이지가 움직인다. 스크립트는 가둔 틀에서, 읽는 사람이 눌렀을 때만 돈다

- **사용자 요청(2026-12-29)**. Keeper 가 게시하는 HTML 산출물이 공들여 만든 웹 페이지만큼 좋아야 한다. 스크립트는 따로 켠 산출물에만, 로그인 정보와 외부 접속을 막은 채 허용한다. WebRTC 로 잇는 기능도 만든다.
- **바뀌는 동작**: 스크립트를 쓴다고 적은 산출물에 「움직이기」 단추가 생긴다. 누르면 페이지가 움직인다. 나머지 산출물은 지금과 같다.
- 코드 기준: main `1e1f4739ba3`.

## 0. 요약

| 무엇 | 결정 |
|---|---|
| 켜는 법 | 게시할 때 형식을 `html_with_scripts` 로 적는다(D1) |
| 도는 곳 | 출처가 없는 틀. 쿠키, 저장소, 대시보드 API, 다른 산출물에 닿지 못한다(D2) |
| 도는 때 | 읽는 사람이 「움직이기」를 누른 뒤(D3) |
| 스크립트 없이 | 글과 그림이 다 읽혀야 한다. 내보내기와 터미널 화면은 스크립트를 돌리지 않는다(D4) |
| 밖으로 나가는 연결 | Chromium 에서는 WebRTC 까지 막는다. Firefox 와 Safari 에는 WebRTC 를 막는 방법이 없다(§3) |
| 여럿이 함께 | 같은 판을 연 구성원끼리 대시보드가 WebRTC 로 잇는다(D5) |
| 운영자가 정한 것 | 셋(§6) |

## 1. 지금

- 대시보드는 산출물을 `<iframe sandbox="" srcDoc>` 로 연다(`dashboard/src/workspaces/knowledge/artifacts-tab.ts:681`). 스크립트가 돌지 않는다.
- 공유 링크는 `sandbox; default-src 'none'` 정책으로 답한다(`lib/server/server_routes_http_routes_published_artifacts.ml:282`). 스크립트가 돌지 않는다.
- 그래서 스크롤에 맞춰 바뀌는 그림, 직접 값을 바꿔 보는 설명, 캔버스는 첫 모습에서 멈춘다.

`sandbox` 에 `allow-scripts` 를 더하는 것만으로는 돌지 않는다. `srcdoc` 문서는 자기를 담은 페이지의 정책을 물려받는다([CSP3 §7.8](https://www.w3.org/TR/CSP3/#security-inherit-csp)). 대시보드 정책은 `script-src 'self'` 라서 페이지 안의 스크립트를 거절한다. 대시보드 정책을 느슨하게 하면 대시보드가 약해진다.

이 문제를 푼 틀이 이미 하나 있다. Add-on 미리보기의 `workshop_frame` 이다(`lib/server/server_account_console.ml:54`). 출처 없는 빈 문서를 따로 열고, 한 번만 쓰는 통로로 페이지를 받아 그 안의 틀에 넣는다.

## 2. 결정

### D1. 판마다 형식으로 적는다

`Published_artifact.format` 에 `Html_with_scripts` 를 더한다. 저장과 요청에서는 `"html_with_scripts"` 다.

- 참·거짓 필드를 따로 두지 않는다. `Markdown` 에 스크립트를 켠 상태처럼 뜻이 없는 조합이 생기기 때문이다.
- OCaml 의 `match` 와 GraphQL 변환은 새 경우를 적어야 컴파일된다. 그림 찾기, 초안 열기, 공유 보기, 내보내기가 여기에 든다.
- 컴파일러가 잡지 못하는 곳은 직접 고친다. 대시보드의 `format === 'html'` 비교(`artifacts-tab.ts`)는 새 형식을 Markdown 으로 다룬다. 터미널 화면은 형식이 아니라 MIME 으로 가른다(`lib/masc_tui/protocol/wire_artifacts.ml`).
- 옛 서버로 되돌리면 이 형식이 한 판이라도 있는 산출물은 통째로 읽히지 않는다. 앞서 올린 `html` 판도 열리지 않는다. 파일은 남으므로 서버를 다시 올리면 읽힌다.
- 이미 저장된 산출물은 `html` 그대로다. 읽는 법이 바뀌지 않고, 스크립트도 켜지지 않는다.
- 게시한 Keeper 가 적는다. 막는 일은 틀이 하고, 돌릴지는 읽는 사람이 정한다. 사람의 승인은 따로 받지 않는다(§6).

### D2. 도는 곳은 출처 없는 틀 하나다

`workshop_frame` 을 두 화면이 함께 쓰는 틀로 옮긴다. 틀은 두 겹이다.

| 겹 | 하는 일 |
|---|---|
| 바깥 | 서버가 주는 고정된 문서. CSP 는 `sandbox allow-scripts; default-src 'none'; base-uri 'none'; form-action 'none'; connect-src 'none'; frame-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; webrtc 'block'` 이다. 대시보드가 여는 틀에는 `frame-ancestors 'self'` 가 더 붙는다. 응답에 `Connection-Allowlist: ()` 를 함께 보낸다 |
| 안쪽 | 산출물. `sandbox="allow-scripts"` 인 `srcdoc`. 바깥의 정책을 물려받는다 |

- `allow-same-origin` 을 주지 않는다. 페이지는 이름 없는 출처에서 돈다. 쿠키와 저장소를 읽지 못하고, 대시보드의 문서와 API 에 닿지 못한다.
- 안쪽 페이지가 다른 주소로 옮겨 가며 정보를 내보내는 길은 바깥의 `frame-src 'none'` 이 막는다.
- 새 창, 내려받기, 알림창, 맨 위 창 옮기기는 허용하지 않는다. 바깥 링크도 틀 안에서는 열리지 않는다.
- 그림, 글꼴, 소리는 파일 안에 든 것(`data:`)만 쓴다. 지금 틀의 정책에는 `media-src` 가 없어 소리가 막힌다. 위 정책은 `media-src data:` 를 더했다.

**공유 링크.** 공유 화면은 맨 위 창이라 페이지를 넘겨 줄 부모가 없다. 그래서 공유 화면 자체가 바깥 겹이 된다.

- 서버가 같은 정책과 헤더로 고정된 문서를 답한다. 산출물의 본문은 `<iframe sandbox="" srcdoc="…">` 의 속성 값으로 이스케이프해 담는다. 부모와 통로는 쓰지 않는다. 읽는 사람의 브라우저가 스크립트를 꺼 두어도 멈춘 모습은 보인다.
- 본문에 `</script>` 나 따옴표가 있어도 속성 밖으로 나오지 않아야 한다. 이 경계를 시험으로 확인한다.
- 「움직이기」 단추와 안내는 이 고정된 문서가 그린다. 정책의 `sandbox` 때문에 이 문서도 이름 없는 출처에서 돈다. 대시보드와 출처가 같지 않다.
- 누르면 처음의 안쪽 틀을 버리고, 같은 본문으로 `sandbox="allow-scripts"` 인 틀을 새로 만든다.
- `html` 산출물의 공유 화면은 바뀌지 않는다. 주소와 권한도 그대로다.

대시보드에서 `message` 를 받는 곳은 둘이다(`dashboard/src/core/keeper-oauth-flow.ts`, `dashboard/src/workspaces/runtime/addon-workshop-preview.ts`). 둘 다 보낸 창과 출처를 확인한다. 틀 안의 페이지가 보낸 말은 버려진다.

### D3. 누르면 움직인다

산출물을 열면 지금처럼 스크립트 없이 보인다. 「움직이기」를 누르면 틀로 바뀌고, 단추는 「멈추기」가 된다. 고른 것을 저장하지 않는다. 다시 열면 멈춘 모습이다. 누른 상태는 보고 있던 판에만 묶인다. 보는 중에 새 판이 오면 새 판은 멈춘 모습으로 시작한다.

단추 옆에는 누르기 전부터 이렇게 적는다. 대시보드와 공유 화면이 같은 말을 쓴다.

> 이 페이지의 스크립트를 실행합니다. 브라우저에 따라 페이지 내용, 여기에 입력한 글, IP 주소가 밖으로 전송될 수 있습니다.

여는 것만으로 돌리지 않는 이유는 둘이다.

- Firefox 와 Safari 에서는 페이지가 WebRTC 로 밖에 말을 보낼 수 있다(§3). 누르기 전에는 이 길도 없다.
- 끝나지 않는 스크립트가 있어도 산출물 목록과 다른 화면을 쓸 수 있다.

### D4. 스크립트 없이도 읽힌다

PDF 와 문서로 내보낼 때는 스크립트를 돌리지 않는다. 터미널 화면과 누르기 전의 화면도 같다. 그래서 글, 숫자, 그림의 첫 모습은 HTML 에 들어 있어야 한다. 스크립트는 거기에 움직임을 더한다.

**내보내기**는 PR #64623 의 변환기를 쓴다. 이 PR 이 먼저 병합되어야 한다. PDF, 문서, Markdown 은 스크립트를 끈 브라우저가 연 모습에서 만든다. HTML 은 브라우저로 열지 않고 원문에 그림만 넣으므로 스크립트가 남는다. 그래서 새 형식에서는 HTML 내보내기를 빼고, HTML 파일은 다운로드 한 길로만 받는다. 메뉴에 보이지 않게 하고 서버도 이 조합을 거절한다.

**다운로드**로 받는 `.html` 은 틀 밖에서 열린다. 그 파일에서 스크립트가 돌면 외부 접속을 막을 것이 없다. 그래서 `<head>` 맨 앞에 `script-src 'none'` 정책을 `<meta>` 로 넣는다. `data-masc-foundation="off"` 인 문서도 원문을 그대로 주지 않고 이 줄을 넣는다. 파일을 열면 스크립트 없는 모습이 보인다. 「본문 복사」는 지금처럼 게시한 원문을 준다.

이 규칙은 `skills/html-artifact-design` 과 게시 도구의 설명에 적는다. 서버가 검사해 거절하지는 않는다. 스크립트가 만드는 글과 이미 있는 글을 서버가 가려낼 방법이 없다.

### D5. 같은 페이지를 연 사람끼리 바로 잇는다 (WebRTC)

함께 움직이는 커서, 둘이 하는 게임, 같이 푸는 문제처럼 여러 사람이 한 페이지를 동시에 쓰는 산출물을 만들 수 있다.

**페이지는 연결을 직접 맺지 않는다.** 대시보드 창이 `RTCPeerConnection` 을 맺고, 페이지에는 통로(`MessagePort`) 하나만 준다. 페이지는 보낼 말과 받은 말만 다룬다. 상대와 주소를 고르지 못한다. 그래서 D2 의 틀은 그대로 외부 접속을 막는다.

| 누가 | 하는 일 |
|---|---|
| 페이지 | 통로로 말을 보내고 받는다 |
| 대시보드 창 | 상대마다 연결을 맺고 끊는다. 페이지가 보낸 말을 데이터 채널로 넘긴다 |
| 서버 | 연결 정보(제안, 응답, 후보)를 전한다. 저장하지 않는다. 주고받는 말은 서버를 지나지 않는다 |

- 상대는 같은 산출물의 같은 판에서 「움직이기」를 누른 구성원뿐이다. 서버는 산출물을 읽을 권한을 확인한 뒤에만 연결 정보를 전한다.
- 게시할 때 이 기능을 쓴다고 따로 적은 산출물에서만 켜진다. 누르기 전 안내에 「함께 보는 구성원에게 IP 주소가 보일 수 있습니다」를 더한다.
- 「멈추기」를 누르거나 창을 닫으면 연결도 끊긴다.
- 서버는 WebRTC 의 상대가 되지 않는다. 서버 쪽 스택은 다른 기기와 연결되지 않아 지웠다(PR #28776). 이 결정은 그 스택을 되살리지 않는다.
- 공유 링크를 연 로그인하지 않은 사람에게는 켜지 않는다. 서버가 누구인지 확인할 수 없다.
- 서로 다른 네트워크에 있는 사람을 이으려면 STUN 이나 TURN 서버가 필요하다. 운영자가 주소를 적은 경우에만 쓴다. 적지 않으면 바로 닿는 네트워크에서만 이어지고, 이어지지 않으면 화면에 그렇게 적는다.
- 목소리와 카메라는 다음 문서에서 정한다. 페이지에 넘기는 방법이 브라우저마다 다르다.

## 3. 무엇이 막히고 무엇이 남나

| 페이지가 하려는 일 | 결과 | 막는 것 |
|---|---|---|
| 쿠키, 저장소, 대시보드 문서 읽기 | 막힌다 | 출처 없는 틀 |
| 대시보드 API 부르기 | 막힌다 | `connect-src 'none'` |
| `fetch`, `WebSocket`, 외부 그림·글꼴·스크립트 | 막힌다 | `default-src 'none'` |
| 폼 보내기, 다른 주소로 옮겨 가기 | 막힌다 | `form-action 'none'`, `frame-src 'none'` |
| 새 창 열기, 맨 위 창 옮기기 | 막힌다 | `sandbox` |
| WebRTC 로 밖에 연결하기 | Chromium 에서는 막힌다. **Firefox 와 Safari 에서는 남는다** | `Connection-Allowlist` |
| 끝나지 않는 계산 | 남는다 | 「멈추기」, 탭 닫기 |

이 표는 확인한 길의 목록이다. 다른 길이 없다는 뜻이 아니다. 그래서 확인할 때는 표에 적힌 길만 보지 않고 브라우저가 내보낸 것을 모두 센다(§5).

**WebRTC.** CSP 표준의 `webrtc 'block'`([CSP3 §6.2.1](https://www.w3.org/TR/CSP3/#directive-webrtc))을 구현한 브라우저는 찾지 못했다. Chromium 의 지시어 목록에 없고([content_security_policy.mojom](https://chromium.googlesource.com/chromium/src/+/main/services/network/public/mojom/content_security_policy.mojom)), Firefox([1783489](https://bugzilla.mozilla.org/show_bug.cgi?id=1783489))와 Safari([255651](https://bugs.webkit.org/show_bug.cgi?id=255651))의 요청은 `NEW` 다.

Chromium 에는 다른 응답 헤더 `Connection-Allowlist` 가 있다. Chrome 은 데스크톱과 Android 모두 152 부터다([Chrome Status](https://chromestatus.com/feature/5175745573945344)). 159.0.8154.113 의 소스에서 확인한 것은 셋이다.

- 기본으로 켜져 있다([features.cc](https://chromium.googlesource.com/chromium/src/+/refs/tags/159.0.8154.113/services/network/public/cpp/features.cc#325)).
- 정책이 있으면 `RTCPeerConnection` 은 연결 후보를 쓰지 못한다. 따로 허용하지 않는 한 막는 쪽이 기본이다([rtc_peer_connection.cc](https://chromium.googlesource.com/chromium/src/+/refs/tags/159.0.8154.113/third_party/blink/renderer/modules/peerconnection/rtc_peer_connection.cc#335), [connection_allowlist.h](https://chromium.googlesource.com/chromium/src/+/refs/tags/159.0.8154.113/services/network/public/cpp/connection_allowlist.h)).
- `about:srcdoc` 문서는 부모의 정책 묶음을 그대로 이어받는다. 이 정책도 그 묶음에 들어 있다([navigation_policy_container_builder.cc](https://chromium.googlesource.com/chromium/src/+/refs/tags/159.0.8154.113/content/browser/renderer_host/navigation_policy_container_builder.cc#269)). 그래서 안쪽 겹에도 걸린다.

Firefox 와 Safari 에서 이 헤더를 구현한 기록은 찾지 못했다. Firefox 는 취지에 찬성하지만 헤더의 모양은 논의하고 있다([standards-positions 1322](https://github.com/mozilla/standards-positions/issues/1322)). 표준이 정해지면서 문법이 바뀔 수 있다. 두 브라우저까지 묶어 「외부 접속을 모두 막는다」고 약속할 수 없다. CSP 의 `webrtc` 지시어도 함께 넣는다. 브라우저가 구현하면 그때부터 막힌다.

나갈 수 있는 것은 페이지에 든 글, 읽는 사람이 그 페이지에 적은 말, 읽는 사람의 IP 주소다. 로그인 정보, 다른 산출물, 대시보드의 내용은 페이지가 읽지 못하므로 나가지 않는다. 문제가 되는 경우는 하나다. 외부 글에 속은 Keeper 가 비공개 자료를 담은 페이지에 내보내는 스크립트를 함께 적는 경우다. D3 은 읽는 사람이 누르기 전에는 이 일이 일어나지 않게 한다. Firefox 와 Safari 에서는 누른 뒤에 막지 못한다.

**계산.** 데스크톱 Chromium 은 127.0.6483.0 부터 이런 틀을 다른 프로세스로 옮긴다. Android 에서는 조건이 붙는다([process_model_and_site_isolation.md](https://chromium.googlesource.com/chromium/src/+/main/docs/process_model_and_site_isolation.md)). Firefox 와 Safari 는 확인하지 못했다. 같은 프로세스라면 끝나지 않는 스크립트가 그 탭을 멈춘다.

브라우저 자료는 2026-12-29 에 확인했다.

## 4. 고르지 않은 길

| 길 | 고르지 않은 이유 |
|---|---|
| 여는 순간 돌린다 | 보기에는 가장 좋고, Chromium 만 쓴다면 WebRTC 때문에 미룰 이유는 없다. 다만 Firefox 와 Safari 에서는 비공개 산출물을 여는 것만으로 내용이 나갈 수 있다. 브라우저마다 다르게 열면 같은 링크가 사람마다 다르게 보인다. 두 브라우저가 이 길을 막으면 다시 정한다 |
| 산출물만 다른 도메인에서 준다 | 출처를 나누는 효과는 이 틀과 같고 WebRTC 는 똑같이 남는다. 설치하는 사람마다 도메인이 하나 더 필요하다 |
| 틀 안에서 `RTCPeerConnection` 을 지운다 | 페이지가 `srcdoc` 틀을 하나 더 만들면 지우지 않은 것을 다시 얻는다. 막은 것처럼 보이기만 한다 |
| 정해진 라이브러리만 허용한다 | 움직임마다 목록을 늘려야 하고, 라이브러리도 스크립트라 틀이 똑같이 필요하다 |

## 5. 만드는 차례

| 단계 | 무엇이 보이면 끝인가 |
|---|---|
| 1. 형식과 틀 | `html_with_scripts` 로 게시하고 읽는다. 두 화면이 같은 틀을 쓰고, Add-on 미리보기가 그대로 열린다 |
| 2. 대시보드 | 누르기 전에는 스크립트가 돌지 않는다. 누르면 움직이고, 멈추면 틀이 사라진다 |
| 3. 공유 링크 | 로그인하지 않은 읽는 사람도 같은 단추로 본다 |
| 4. 안내 | 게시 도구와 스킬이 D4 를 말한다 |
| 5. 실시간 연결 | 두 사람이 같은 판을 열어 말을 주고받는다. 권한이 없는 사람은 연결 정보를 받지 못한다. 페이지가 직접 만든 WebRTC 연결은 Chromium 에서 여전히 막힌다 |

가둔 틀은 실제 브라우저로 확인한다. Chromium, Firefox, WebKit 에서 대시보드의 틀과 공유 화면을 각각 연다. 단계 1 은 틀을, 단계 3 은 공유 화면을 병합하기 전에 잰다.

- §3 의 길을 하나씩 시도하는 페이지를 연다. 받는 서버에 도착한 요청과, 그 브라우저의 네트워크에서 나간 이름 조회·TCP·UDP 를 모두 센다.
- 같은 페이지를 가두지 않고 연 대조군에서는 시도한 길이 모두 보여야 한다.
- 끝나지 않는 계산을 돌리는 페이지에서 「멈추기」가 실제로 멈추는지 본다.

합격 조건은 셋이다.

- §3 에서 막힌다고 적은 길로 나간 것이 하나도 없다. 표에 없는 연결이 하나라도 나가면 병합하지 않고 §6 의 첫 질문을 다시 묻는다.
- 대조군에서 보이지 않은 길은 「막힘」이 아니라 「미확인」으로 적는다. 시험용 WebKit 에 없는 기능은 막힌 것처럼 보일 수 있다.
- 시험용 WebKit 의 결과를 Safari 의 결과라고 적지 않는다.

세 브라우저를 고르는 `linux-x64-probe.yml` 에서 수동으로 돌린다. 지금 `test.yml` 은 Firefox 와 WebKit 을 설치하지 않는다.

## 6. 운영자가 정한 것

2026-12-29 에 정했다.

| 물음 | 답 |
|---|---|
| Firefox 와 Safari 에서 페이지가 직접 만든 WebRTC 연결이 남는 것 | 누르기 전에 안내하고 받아들인다. 잰 결과에서 다른 길이 나오면 다시 묻는다 |
| 사람의 승인 없이 Keeper 가 이 형식을 게시하는 것 | 된다. 누르기 전에는 돌지 않는다 |
| 로그인하지 않은 사람이 공유 링크에서 스크립트를 돌리는 것 | 된다. 같은 안내를 보고 직접 누른다. D5 의 연결은 켜지 않는다 |

## 7. 아직 모르는 것

- §3 은 표준과 브라우저 소스를 읽고 적었다. 이 틀로 잰 값은 아직 없다.
- 캔버스와 WebGL 을 쓰는 무거운 페이지가 휴대폰에서 어떤지는 재지 않았다.
- D5 의 연결이 실제 두 기기 사이에서 맺어지는지는 재지 않았다. STUN 이나 TURN 없이 어디까지 닿는지도 모른다.
- 라이브러리도 파일 안에 들어 있어야 한다. Keeper 가 큰 라이브러리를 다시 쓰지 않고 넣는 길은 이 문서에서 정하지 않는다.
