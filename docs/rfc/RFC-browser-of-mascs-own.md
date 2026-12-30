---
rfc: "browser-of-mascs-own"
title: "A browser that MASC runs itself, at the level of ego lite"
status: Draft
created: 2026-12-30
author: vincent + claude
related: ["browser-live-ego", "browser-ego-spaces"]
---

# RFC — masc 가 직접 띄우는 브라우저

## 1. 문제

masc 브라우저 도구는 ego lite 하나로만 돈다. ego lite 가 없거나, 답하지 않거나, 어떤 일을 막아 두면 Keeper 에게 남는 브라우저가 없다.
ego lite 는 우리가 고칠 수 없는 앱이고 macOS 에만 있다. Linux 서버에는 브라우저 경로가 아예 없다.

전에 있던 자체 Chromium 은 지웠다. 로그인이 남지 않아 Keeper 가 쓰지 않았기 때문이다.
새 브라우저가 쓰이려면 두 가지가 필요하다.

- 한 번 한 로그인이 남는다.
- ego lite 로 하던 일이 같은 요청으로 된다. 일부만 되면 Keeper 는 막힐 때마다 다른 방법을 찾아야 한다.

## 2. 결정

### 2.1 ego 와 같은 약속을 지키는 실행 파일을 만든다

masc 는 ego lite 를 두 명령으로만 부른다. `ego-browser --version` 과 `ego-browser nodejs` 다.
작업 공간, 되찾기, workflow, 업로드·다운로드는 모두 `nodejs` 에 보내는 스크립트가 SDK 함수를 불러서 한다.
그래서 같은 두 명령과 같은 함수를 주는 `masc-browser` 를 만들면 그 스크립트를 고치지 않고 쓴다(`tools/browser/`).

다른 방법과 견줬다.

| 방법 | 고르지 않은 이유 |
|---|---|
| 도구마다 Playwright 를 부르는 두 번째 구현 | 같은 도구가 두 벌이 되고, 한쪽만 고쳐진다 |
| ego 연결 코드에서 CDP 를 직접 부르기 | 요소 찾기, 누를 수 있는지 보기, iframe, 파일 선택을 새로 만들어야 한다 |
| 맥 화면을 보고 마우스를 움직이기(Computer Use) | 화면 하나를 사람과 Keeper 들이 나눠 쓴다. 웹에는 브라우저가 맞고, 맥 앱 조작은 다른 RFC 로 다룬다 |

페이지 조작은 `playwright-core`(Apache-2.0)가 한다. 요소 찾기와 누를 수 있을 때까지 기다리기가 이미 들어 있다.

### 2.2 브라우저를 쥔 프로세스는 스크립트보다 오래 산다

```
masc worker ── masc-browser nodejs -e … ──(Unix socket)── masc-browser host ──(pipe)── Chromium
               스크립트마다 하나, 시간이 넘으면 죽는다        브라우저·작업 공간·로그인을 쥔다
```

스크립트가 죽어도 브라우저와 작업 공간은 남는다. 첫 스크립트가 host 를 띄우고, Chromium 이 끝나면 host 도 끝난다.
작업 공간의 이름, 소유자, 페이지 주소는 파일에 남아 다음에 켤 때 다시 열린다.

### 2.3 디버깅 포트를 열지 않는다

Chromium 과는 파이프(`--remote-debugging-pipe`)로 말한다.
TCP 포트를 열면 거기 닿는 프로그램은 누구나 로그인된 사이트를 조작한다. Keeper 의 컨테이너도 호스트 포트에 닿을 수 있다.
host 의 Unix socket 은 이 사용자만 들어가는 폴더(0700)에 있다.

### 2.4 로그인은 사람이 보통 창에서 한다

`masc-browser login [주소]` 는 같은 프로필을 자동화 없이 연다. 사람이 로그인하고 닫으면 쿠키가 프로필에 남는다.
자동화된 브라우저라는 것을 사이트에 숨기지 않는다. 사이트가 로그인된 자동화 창도 막으면 그 사이트에서는 쓸 수 없다.

### 2.5 ego 가 있으면 ego 를 먼저 고른다

두 브라우저는 서로 다른 설치다. 자동 선택은 ego 부터 본다.

| ego 의 상태 | 자동 선택 |
|---|---|
| 준비된 연결이 있다 | ego. masc 브라우저로 넘어가지 않는다 |
| 준비된 연결이 없고, 켜지거나 꺼지는 중인 설치가 있다 | 고르지 않고 거절한다 |
| 준비된 연결이 없고, 설치가 실패했거나 답하지 않거나 없다 | masc 브라우저 |

가운데 줄이 없으면, 한 Keeper 가 ego 작업 공간을 여는 몇 초 동안 다른 Keeper 가 로그인이 없는 브라우저로 간다.
설치가 하나 늘었다고 "브라우저가 둘 이상이니 고르라"는 거절이 늘지 않는다.
작업 공간 번호는 브라우저마다 따로 센다. 같은 번호가 두 브라우저에 있어도 충돌로 보지 않는다.
한 브라우저의 설치를 읽지 못해도 다른 브라우저의 명령은 막지 않는다.

Keeper 가 새 이름으로 작업 공간을 열 때도 같다. 운영자가 붙인 ego 설치가 살아 있으면 ego 에, 아니면 masc 브라우저에 연다.
이미 있는 이름은 그 이름을 가진 브라우저에서 연다.

### 2.6 설정은 ego 와 같은 모양이다

`runtime.toml` 의 `[browser.live.masc]` 에 `command` 와 `space` 를 적는다. 키와 뜻은 `[browser.live.ego]` 와 같다.
`masc browser-lane-setup --mode masc` 가 이 표를 쓴다. ego 와 달리 `space` 도 적는다.
프로필이 하나뿐이고 운영자가 만든 작업 공간이 없어서, 물어볼 것이 없기 때문이다.

worker 는 하나를 같이 쓴다. 전송 방식의 이름도 `ego_task_space` 그대로다. 같은 약속으로 말하기 때문이다.
어느 브라우저인지는 연결의 `browser` 값(`ego_lite`, `masc_browser`)이 말한다.

## 3. ego lite 와 견준 것

같은 시험을 두 실행 파일에 돌린다(`tools/browser/test/contract.test.ts`).

| 하는 일 | masc 브라우저 |
|---|---|
| 작업 공간 만들기·다시 열기·끝내기, 페이지 라벨 | 같다 |
| 사람에게 넘기기, 되찾기, 가져오기 | 같다. 창을 띄울 화면이 없으면 넘기기를 거절한다 |
| 스냅샷과 `@번호`, 역할·글자·CSS·XPath·주소로 찾기, iframe | 같다 |
| 누르기 전에 거절한 것인지 알려 주는 오류, 대화상자, 새 창, 다운로드, 파일 선택 | 같다 |
| 진짜 키 입력, 화면 캡처 좌표 | 같다 |
| CDP 와 페이지 이벤트 | 같다 |

다른 점은 넷이다.

- 페이지마다 창이 하나씩이다. ego 는 한 창의 탭이다. 사람에게 보여 준 페이지 때문에 다른 Keeper 의 화면이 가려지지 않게 하려고 나눴다.
- 프로필이 하나다. ego 는 사용자의 프로필 여러 개를 쓴다.
- 붙여넣기는 사용자의 클립보드를 건드리지 않는다. 대신 페이지가 받는 붙여넣기 이벤트의 `isTrusted` 는 `false` 다.
- 사용자가 평소 쓰는 브라우저가 아니라서, 사이트마다 한 번은 로그인해야 한다.

## 4. 확인

`tools/browser/test/contract.test.ts` 가 실제 Chromium 으로 위 표를 확인한다. 마지막 시험은 `assets/browser/` 의 workflow 스크립트를 그대로 돌린다.
PR 자동 검사에는 넣지 않았다. 손으로 돌리는 `Manual probe artifacts` 의 `own-browser` 가 Linux 와 macOS 에서 창이 없을 때와 있을 때를 돌린다.

아직 모르는 것은 하나다. 자동화된 창을 막는 사이트가 어디인지는 사람이 로그인해 봐야 안다.

## 5. 순서

1. 실행 파일과 계약 시험.
2. masc 연결: 설정, Add-on 패키지, 선택 규칙, 설치.
3. 사람이 로그인한 뒤 자주 쓰는 사이트에서 확인.
