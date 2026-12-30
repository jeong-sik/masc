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
| 같은 함수를 Playwright 위에 새로 만들기 | Playwright 는 페이지마다 `Runtime.enable` 을 켠다. 사이트는 그것을 알아챈다(2.4) |
| ego 연결 코드에서 CDP 를 직접 부르기 | 요소 찾기, 누를 수 있는지 보기, iframe, 파일 선택을 새로 만들어야 한다 |
| 맥 화면을 보고 마우스를 움직이기(Computer Use) | 화면 하나를 사람과 Keeper 들이 나눠 쓴다. 웹에는 브라우저가 맞고, 맥 앱 조작은 다른 RFC 로 다룬다 |

페이지 조작은 ego lite 의 SDK 가 그대로 한다. [citrolabs/ego-lite](https://github.com/citrolabs/ego-lite) 가 SDK 의 소스를 MIT 로 공개한다. 브라우저 본체는 공개하지 않는다.
SDK 는 본체가 넣어 주는 `globalThis.ego` 로만 브라우저와 말한다. masc 는 그 자리를 채운다: 작업 공간, 탭, CDP 전달, 스냅샷, 창이 없을 때의 붙여넣기.
SDK 는 커밋 하나로 고정한다. 판을 올릴 때는 계약 시험을 다시 돌린다.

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
Keeper 가 쓰는 창도 사이트에는 보통 Chrome 으로 보인다. 사람의 로그인을 담은 사람의 브라우저이고, ego lite 도 그렇게 보인다.
그래서 Keeper 가 한 일은 그 사람의 계정으로 한 일이 된다. 약관에서 자동화를 금지하는 사이트는 그 계정을 제한할 수 있다. 설치 안내에도 적는다.
파이프로 켠 Chromium 은 모든 페이지에 `navigator.webdriver = true` 를 알린다. 그래서 그 표시를 끄고 켠다.
CDP 의 `Runtime.enable` 도 켜지 않는다. 켜면 페이지가 콘솔에 쓴 값을 브라우저가 모두 풀어서 내보낸다. 페이지는 자기 콘솔이 느려진 것으로 프로그램이 듣고 있음을 안다.
ego lite 의 본체에는 스크립트가 이것을 켜도 숨기는 기능(`egoAutomated`)이 있다. 보통 Chrome 에는 없어서 host 가 맡는다. 숨기는 동안에는 잠깐 켜서 실행 환경 목록만 받고 바로 끈다.
콘솔 읽기는 ego lite 에서도 숨김을 풀고 한다. 그 순간에는 두 브라우저 모두 사이트가 알 수 있다.
창이 없는 서버에서는 User-Agent 에 `HeadlessChrome` 이 남는다. 다른 기기인 척하거나 캡차를 대신 푸는 기능은 없다.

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
ego 설치가 모두 끝난 뒤 ego 에서 쓰던 이름을 부르면 masc 브라우저에 새 작업 공간이 열린다. 탭과 로그인은 이어지지 않는다.
막지 않고 알린다. 모든 답이 `browser` 로 어느 브라우저인지 말하고, ego 의 작업 공간은 ego 에 그대로 남는다.
이름을 막으면 ego 가 없을 때 대신 쓴다는 목적이 그 이름에서만 어긋난다.

`lane=live` 만 적은 요청과 이름 없는 문서 읽기도 위 표를 따른다.

### 2.6 설정은 ego 와 같은 모양이다

`runtime.toml` 의 `[browser.live.masc]` 에 `command` 와 `space` 를 적는다. 키와 뜻은 `[browser.live.ego]` 와 같다.
`masc browser-lane-setup --mode masc` 가 이 표를 쓴다. ego 와 달리 `space` 도 적는다.
프로필이 하나뿐이고 운영자가 만든 작업 공간이 없어서, 물어볼 것이 없기 때문이다.

worker 는 하나를 같이 쓴다. 전송 방식의 이름도 `ego_task_space` 그대로다. 같은 약속으로 말하기 때문이다.
어느 브라우저인지는 연결의 `browser` 값(`ego_lite`, `masc_browser`)이 말한다.

## 3. ego lite 와 견준 것

페이지를 조작하는 코드가 같다. 다를 수 있는 것은 masc 가 채운 자리다. 같은 시험을 두 실행 파일에 돌릴 수 있다(`tools/browser/test/contract.test.ts`).

| 하는 일 | masc 브라우저 |
|---|---|
| 작업 공간 만들기·다시 열기·끝내기, 페이지 라벨 | 같다 |
| 사람에게 넘기기, 되찾기, 가져오기 | 같다. 사람이 맡은 동안 페이지를 건드린 스크립트는 거기서 끝난다. 창을 띄울 화면이 없으면 넘기기를 거절한다 |
| 역할·글자·CSS·XPath·주소로 찾기, iframe | 같다 |
| 스냅샷과 `@번호` | 글 모양과 쓰는 법은 같다. masc 가 따로 만들어서, 묶음이나 이름이 조금 다르게 나올 수 있다 |
| 누르기 전에 거절한 것인지 알려 주는 오류, 대화상자, 새 창, 다운로드, 파일 선택 | 같다 |
| 진짜 키 입력, 화면 캡처 좌표 | 같다 |
| CDP 와 페이지 이벤트 | 같다 |

그 밖에 다른 점은 일곱이다.

- 페이지마다 창이 하나씩이다. ego 는 한 창의 탭이다. 사람에게 보여 준 페이지 때문에 다른 Keeper 의 화면이 가려지지 않게 하려고 나눴다.
- 프로필이 하나다. ego 는 사용자의 프로필 여러 개를 쓴다.
- 붙여넣기는 진짜 키로 한다. macOS 의 창에서는 ego 처럼 사용자의 클립보드를 잠깐 쓰고 되돌린다. Linux 의 창에서는 그 화면의 클립보드에 남는다. 창이 없으면 브라우저 안의 클립보드만 쓴다.
- 사용자가 평소 쓰는 브라우저가 아니라서, 사이트마다 한 번은 로그인해야 한다.
- 설치된 ego lite 에는 공개 SDK 보다 새 SDK 가 들어 있다. CSS 선택자 중간에 쓰는 `:has-text`(`tr:has-text("Kim") button`)와 사이트별 플러그인은 masc 브라우저에 아직 없다. `:has-text` 를 끝에 쓰는 것은 된다.
- 스크립트가 대화상자를 띄워 두고 끝나면, masc 브라우저는 다음 스크립트에 그 대화상자를 알린다. 그 페이지를 누르면 누르지 않고, 대화상자가 있다고 바로 답한다. ego lite 에서도 다음 스크립트가 답할 수는 있지만, 대화상자를 읽거나 페이지를 누르면 15초 넘게 기다린 뒤 실패한다.
- 새 탭을 열어 시작하는 다운로드를 ego lite 는 누른 페이지에 알려 주지 않는다. masc 브라우저는 알려 준다.

### 설치

`masc-browser` 는 masc 와 함께 깔린다. `scripts/build-masc-browser.sh` 가 ego SDK 까지 파일 하나로 묶어, 설치한 곳에 `node_modules` 가 없어도 돈다. Node.js 와 Chromium 은 넣지 않고 그 기계에 있는 것을 쓴다.

브라우저는 masc 를 다시 켜도 계속 떠 있다. 그래서 스크립트가 붙을 때마다 브라우저 프로세스가 자기가 켜진 파일을 다시 읽는다. 내용이 바뀌었으면 스스로 끝나고, 새 판이 작업 공간을 다시 연다.
다른 스크립트가 붙어 있거나 사람이 쓰는 탭이 있으면 끝내지 않는다. 다시 연 탭에는 입력하던 내용이 남지 않기 때문이다. 바로 바꾸려면 `masc-browser quit` 를 쓴다.
부르는 쪽의 판은 보지 않는다. 다른 곳에 있는 옛 판이 붙어도 떠 있는 브라우저를 그대로 쓴다. 두 판이 주고받는 형식이 다르면 거절된다. 새 판으로 바꾸는 `stepAside` 와 `quit` 만은 형식을 바꾸지 않는다.
Playwright 를 쓰던 판은 릴리스에 나간 적이 없다. 그래서 그 판의 작업 공간 파일은 읽지 않고, 새 이름(`task-spaces.json`)으로 시작한다.

## 4. 확인

`tools/browser/test/contract.test.ts` 가 실제 Chromium 으로 위 표를 확인한다. 마지막 시험은 `assets/browser/` 의 workflow 스크립트를 그대로 돌린다.
PR 자동 검사에는 넣지 않았다. 손으로 돌리는 `Manual probe artifacts` 의 `own-browser` 가 Linux 와 macOS 에서 돌린다. 창이 없을 때와 있을 때 모두 설치되는 파일로 돌린다.

아직 모르는 것은 하나다. 어느 사이트가 막는지는 사람이 로그인해 봐야 안다.
ego lite 도 막히는 사이트가 있다([hCaptcha](https://github.com/citrolabs/ego-lite/issues/1023), [Instagram](https://github.com/citrolabs/ego-lite/issues/376)).

## 5. 순서

1. 실행 파일과 계약 시험.
2. masc 연결: 설정, Add-on 패키지, 선택 규칙, 설치.
3. 사람이 로그인한 뒤 자주 쓰는 사이트에서 확인.
