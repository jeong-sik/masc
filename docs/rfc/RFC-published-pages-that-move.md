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

- **사용자 요청(2026-12-29)**. Keeper 가 게시하는 HTML 산출물이 공들여 만든 웹 페이지만큼 좋아야 한다. 스크립트는 따로 켠 산출물에만, 로그인 정보와 외부 접속을 막은 채 허용한다.
- **바뀌는 동작**: 스크립트를 쓴다고 적은 산출물에 「움직이기」 단추가 생긴다. 누르면 페이지가 움직인다. 나머지 산출물은 지금과 같다.
- 코드 기준: main `1e1f4739ba3`.

## 0. 요약

| 무엇 | 결정 |
|---|---|
| 켜는 법 | 게시할 때 형식을 `html_with_scripts` 로 적는다(D1) |
| 도는 곳 | 출처가 없는 틀. 쿠키, 저장소, 대시보드 API, 다른 산출물에 닿지 못한다(D2) |
| 도는 때 | 읽는 사람이 「움직이기」를 누른 뒤(D3) |
| 스크립트 없이 | 글과 그림이 다 읽혀야 한다. 내보내기와 터미널 화면은 스크립트를 돌리지 않는다(D4) |
| 못 막는 것 | WebRTC 로 나가는 연결. 지금 브라우저에는 막는 방법이 없다(§3) |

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
- 형식을 쓰는 곳은 새 경우를 모두 적어야 컴파일된다. 그림 찾기, 초안 열기, 공유 보기, 내보내기, GraphQL, 터미널 화면이다.
- 이미 저장된 산출물은 `html` 그대로다. 읽는 법이 바뀌지 않고, 스크립트도 켜지지 않는다.
- 게시한 Keeper 가 적는다. 사람의 승인 단계는 두지 않는다. 막는 일은 틀이 하고, 돌릴지는 읽는 사람이 정한다.

### D2. 도는 곳은 출처 없는 틀 하나다

`workshop_frame` 을 두 화면이 함께 쓰는 틀로 옮긴다. 틀은 두 겹이다.

| 겹 | 하는 일 |
|---|---|
| 바깥 | 서버가 주는 고정된 문서. `sandbox allow-scripts; default-src 'none'; connect-src 'none'; frame-src 'none'; form-action 'none'` |
| 안쪽 | 산출물. `sandbox="allow-scripts"` 인 `srcdoc`. 바깥의 정책을 물려받는다 |

- `allow-same-origin` 을 주지 않는다. 페이지는 이름 없는 출처에서 돈다. 쿠키와 저장소를 읽지 못하고, 대시보드의 문서와 API 에 닿지 못한다.
- 안쪽 페이지가 다른 주소로 옮겨 가며 정보를 내보내는 길은 바깥의 `frame-src 'none'` 이 막는다.
- 새 창, 내려받기, 알림창, 맨 위 창 옮기기는 허용하지 않는다. 바깥 링크도 틀 안에서는 열리지 않는다.
- 그림, 글꼴, 소리는 파일 안에 든 것(`data:`)만 쓴다.
- 공유 링크도 같은 두 겹으로 답한다. 주소와 권한은 그대로다.

대시보드에서 `message` 를 받는 곳은 둘이다(`dashboard/src/core/keeper-oauth-flow.ts`, `dashboard/src/workspaces/runtime/addon-workshop-preview.ts`). 둘 다 보낸 창과 출처를 확인한다. 틀 안의 페이지가 보낸 말은 버려진다.

### D3. 누르면 움직인다

산출물을 열면 지금처럼 스크립트 없이 보인다. 제목 줄의 「움직이기」를 누르면 틀로 바뀌고, 단추는 「멈추기」가 된다. 고른 것을 저장하지 않는다. 다시 열면 멈춘 모습이다.

여는 것만으로 돌리지 않는 이유는 둘이다.

- 페이지가 밖으로 말을 보낼 길이 하나 남아 있다(§3). 누르기 전에는 그 길도 없다.
- 끝나지 않는 스크립트가 있어도 산출물 목록과 다른 화면을 쓸 수 있다.

### D4. 스크립트 없이도 읽힌다

PDF 와 문서로 내보낼 때는 스크립트를 돌리지 않는다. 터미널 화면과 누르기 전의 화면도 같다. 그래서 글, 숫자, 그림의 첫 모습은 HTML 에 들어 있어야 한다. 스크립트는 거기에 움직임을 더한다.

이 규칙은 `skills/html-artifact-design` 과 게시 도구의 설명에 적는다. 서버가 검사해 거절하지는 않는다. 스크립트가 만드는 글과 이미 있는 글을 서버가 가려낼 방법이 없다.

## 3. 무엇이 막히고 무엇이 남나

| 페이지가 하려는 일 | 결과 | 막는 것 |
|---|---|---|
| 쿠키, 저장소, 대시보드 문서 읽기 | 막힌다 | 출처 없는 틀 |
| 대시보드 API 부르기 | 막힌다 | `connect-src 'none'` |
| `fetch`, `WebSocket`, 외부 그림·글꼴·스크립트 | 막힌다 | `default-src 'none'` |
| 폼 보내기, 다른 주소로 옮겨 가기 | 막힌다 | `form-action 'none'`, `frame-src 'none'` |
| 새 창 열기, 맨 위 창 옮기기 | 막힌다 | `sandbox` |
| **WebRTC 로 밖에 연결하기** | **남는다** | 없다 |
| 끝나지 않는 계산 | 남는다 | 「멈추기」, 탭 닫기 |

**WebRTC.** 표준에는 `webrtc 'block'` 이 있다([CSP3 §6.2.1](https://www.w3.org/TR/CSP3/#directive-webrtc)). 구현한 브라우저를 찾지 못했다.

- Chromium 의 지시어 목록 `CSPDirectiveName` 에 없다([content_security_policy.mojom](https://chromium.googlesource.com/chromium/src/+/main/services/network/public/mojom/content_security_policy.mojom)).
- Firefox([1783489](https://bugzilla.mozilla.org/show_bug.cgi?id=1783489))와 Safari([255651](https://bugs.webkit.org/show_bug.cgi?id=255651))의 요청은 `NEW` 다.

그래서 「외부 접속을 모두 막는다」고 약속할 수 없다. 정책에는 이 지시어를 넣는다. 브라우저가 구현하면 그때부터 막힌다.

나갈 수 있는 것은 페이지에 든 글, 읽는 사람이 그 페이지에 적은 말, 읽는 사람의 IP 주소다. 로그인 정보, 다른 산출물, 대시보드의 내용은 페이지가 읽지 못하므로 나가지 않는다. 문제가 되는 경우는 하나다. 외부 글에 속은 Keeper 가 비공개 자료를 담은 페이지에 내보내는 스크립트를 함께 적는 경우다. D3 은 읽는 사람이 누르기 전에는 이 일이 일어나지 않게 한다. 누른 뒤에는 막지 못한다.

**계산.** 데스크톱 Chromium 은 127.0.6483.0 부터 이런 틀을 다른 프로세스로 옮긴다. Android 에서는 조건이 붙는다([process_model_and_site_isolation.md](https://chromium.googlesource.com/chromium/src/+/main/docs/process_model_and_site_isolation.md)). Firefox 와 Safari 는 확인하지 못했다. 같은 프로세스라면 끝나지 않는 스크립트가 그 탭을 멈춘다.

브라우저 자료는 2026-12-29 에 확인했다.

## 4. 고르지 않은 길

| 길 | 고르지 않은 이유 |
|---|---|
| 여는 순간 돌린다 | 보기에는 가장 좋다. 다만 비공개 산출물을 여는 것만으로 내용이 나갈 수 있다. 브라우저가 `webrtc` 지시어를 구현하면 다시 정한다 |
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

가둔 틀은 실제 브라우저로 확인한다. §3 의 길을 하나씩 시도하는 페이지를 열고, 밖에서 받는 서버에 도착한 것을 센다. 같은 페이지를 가두지 않고 연 대조군에서는 모두 도착해야 한다. 이 확인은 브라우저가 든 이미지를 만드는 수동 Test workflow 에서 돌린다.

## 6. 아직 모르는 것

- §3 의 표는 표준과 브라우저 자료를 읽고 적었다. 이 틀로 잰 값은 아직 없다. 단계 1 을 병합하기 전에 위 확인을 돌린다.
- 캔버스와 WebGL 을 쓰는 무거운 페이지가 휴대폰에서 어떤지는 재지 않았다.
