<p align="center">
  <img src="docs/assets/candle.svg" alt="" width="96" height="96">
</p>

<h1 align="center">MASC</h1>
<p align="center">
  <a href="README.md">English</a> ·
  <a href="#일-하나를-따라가-보기">일 하나를 따라가 보기</a> ·
  <a href="#시작하기">설치</a> ·
  <a href="#자리를-비우기-전에">한계</a> ·
  <a href="#문서">문서</a> ·
  <a href="https://github.com/jeong-sik/masc/releases">릴리스</a>
</p>
<p align="center">
  <a href="https://ocaml.org/"><img src="https://img.shields.io/badge/OCaml-5.5-orange.svg" alt="OCaml 5.5"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green.svg" alt="MIT license"></a>
</p>

**내 컴퓨터의 AI 에이전트에게 일을 맡기고 창을 닫으세요. 무엇을 했는지는 내일 읽으면 됩니다.**

MASC(Multi-Agent Shared Context)는 내가 직접 켜는 서버입니다. 여기서 일하는 에이전트를
**Keeper**라고 부릅니다. Keeper마다 이름과 지시문, 대화, 기억, 샌드박스가 있습니다.
답은 내가 연결한 구독이나 API 키, 로컬 모델로 합니다. 여러 Keeper가 작업 공간 하나를
같이 쓰고, 나는 브라우저나 터미널, 메신저에서 그 일을 봅니다.

<p align="center">
  <picture>
    <source media="(max-width: 500px)" srcset="docs/assets/readme/phone-keeper-ko.png">
    <img src="docs/assets/readme/desktop-keeper-ko.png" width="960" alt="Keeper dawn과 나눈 대화. 재고가 없는 책을 물으니 dawn이 브라우저로 주문 화면을 열었습니다. 실행한 단계가 차례로 적혀 있고, 화면에는 dawn이 누른 자리가 표시돼 있습니다. 그 아래에서 dawn은 「느린 산책」의 재고가 없고, 출판사에 보낼 글은 초안만 쓰고 보내지 않았다고 답합니다.">
  </picture>
</p>

*`dawn`이 브라우저로 가게 주문을 살펴봤습니다. 화면에 표시된 곳이 `dawn`이 누른 자리입니다.
이 문서의 그림에 나오는 가게와 책은 모두 지어낸 것입니다.*

## 일 하나를 따라가 보기

동네 책방에서 주문받은 책 가운데 재고가 없는 책을 아침마다 알고 싶어 합니다.
이 일을 맡기면 다음과 같이 흘러갑니다.

### 부탁하면, 무엇을 했는지 보여 줍니다

동료에게 말하듯 `dawn`에게 씁니다. `dawn`은 [브라우저](docs/INSTALL.md#giving-a-keeper-a-browser-and-a-github-login)로
주문 화면을 열어 목록을 읽고 답합니다. 거쳐 간 단계와 누른 자리, 그때의 화면이 대화에 남습니다.
중간에 실패하면 어느 단계에서 멈췄고 몇 단계를 하지 못했는지 나옵니다.

### 아침마다 다시 합니다

「매일 아침 아홉 시에 주문을 확인해 줘」라고 덧붙입니다. `dawn`이 예약을 만들고,
그때부터 서버가 아홉 시마다 `dawn`을 깨웁니다. 예약은 **작업 → 예약**에서 고치거나 지웁니다.
브라우저 창은 닫아도 되지만 서버는 켜져 있어야 합니다.

### 다른 Keeper가 확인합니다

**Patchbay**에서는 무슨 일이 생겼을 때 누구에게 알릴지 케이블로 잇습니다.
첫 번째 케이블은 새 Task를 구현 그룹의 한 명에게 보냅니다. 그 Keeper가 결과를 내면
두 번째 케이블이 리뷰 그룹의 한 명에게 넘깁니다. 자기가 만든 것을 자기가 검토하지는 않습니다.

<p align="center">
  <img src="docs/assets/readme/desktop-patchbay.png" width="880" alt="Patchbay 실습의 완성 예시. 케이블 하나는 새 Task에서 구현 그룹의 한 명으로, 다른 하나는 제출한 Task에서 리뷰 그룹의 한 명으로 이어집니다.">
</p>

Keeper는 자기 Task를 스스로 끝났다고 할 수 없습니다. 근거를 붙여 제출하면
따로 있는 검증기나 사람이 받아들이거나 돌려보냅니다. **Lanes → 워크플로 → Patchbay 실습 ↗**에서는
아무도 깨우지 않고 케이블을 이어 볼 수 있습니다.

### 바깥에 손대기 전에 묻습니다

`dawn`이 출판사에 보낼 글을 써 두었습니다. 보내려면 Gmail처럼 내가 연결한 서비스를 불러야 합니다.
이런 요청은 처음 설정에서는 **작업 → 승인 · 질문**에서 내 승인을 기다립니다.
작업 공간 안의 명령과 파일 수정은 모델이 먼저 읽고 승인하거나, 거절하거나, 나에게 넘깁니다.
[두 방식 모두 바꿀 수 있고](docs/KEEPER-USER-MANUAL.md#the-gate), Keeper 하나만 다르게 둘 수도 있습니다.

### 계정 하나가 한도에 닿으면 다음 계정이 답합니다

누가 먼저 답할지 **모델 순서**로 정해 둡니다. 첫 계정이 한도에 닿으면 다음 계정을 부릅니다.
어느 계정이 언제까지 쉬는지도 화면에 나옵니다.

<p align="center">
  <img src="docs/assets/readme/desktop-models-ko.png" width="960" alt="순서가 두 개 있는 모델 화면. main에서는 Claude Code 계정이 쉬고 있어 다음에는 Codex 계정이 답합니다. review는 GLM부터 시작합니다.">
</p>

도구를 이미 실행한 뒤에 모델 호출이 실패하면 다른 계정으로 다시 하지 않고 그 턴을 끝냅니다.
같은 도구가 두 번 실행될 수 있기 때문입니다. [모델 순서가 움직이는 법(영문)](docs/guides/models.md)

### 다음 날에도 기억합니다

턴이 끝나면 **Librarian**이라는 모델이 남겨 둘 만한 내용을 적습니다. Keeper는 다음 턴부터
그 내용을 받아 봅니다. **Keepers → 기억**에서 무엇을 기억하고 어디서 알게 됐는지 볼 수 있습니다.
모두에게 필요한 내용은 공유 기억이나 위키에 두면 다른 Keeper도 찾아볼 수 있습니다.

**지식 → 공유 기억 → 세계 보기**는 작업 공간 전체를 한곳에 그립니다. 누가 일하는지,
Board와 공유 기억, Task와 Goal에 무엇이 있는지 보이고, 건물을 누르면 그곳의 기록을 따라갑니다.

<p align="center">
  <img src="docs/assets/readme/desktop-world.png" width="960" alt="해 질 녘 도시로 그린 예시 작업 공간의 세계 보기. 건물마다 Keeper, Board 글, 공유 기억, Task, Goal의 수가 적혀 있고, 아래에는 Keeper 여섯 명이 지금 무엇을 하는지 나옵니다.">
</p>

## 시작하기

> **아직 1.0 전입니다.** 이 문서는 `main`을 따라가고, 설치 스크립트는
> [최신 릴리스](https://github.com/jeong-sik/masc/releases/latest)를 받습니다.
> 화면이 다르면 `masc --version`으로 설치한 버전을 확인하세요.

### 설치

macOS 26 이상을 쓰는 Apple Silicon 맥이나 Linux(`x86_64`, `ARM64`)가 필요합니다.
Docker나 Apple Container 같은 [샌드박스](docs/INSTALL.md#platforms-and-prerequisites)도 있어야 합니다.

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o ~/masc-install.sh &&
bash ~/masc-install.sh
```

설치 스크립트는 받은 파일을 `SHA256SUMS`와 맞춰 본 뒤 설정을 시작합니다. 설정에서는 세 가지를 정합니다.

1. **작업 공간 폴더.** `~/MASC`를 권합니다.
2. **모델.** 이 컴퓨터에서 찾은 로그인과 API 키를 보여 줍니다.
   서비스에 새로 로그인하거나 키를 붙여 넣거나 로컬 서버를 적어도 됩니다.
3. **샌드박스.** Keeper가 명령을 실행하는 곳입니다.

그다음 서버를 켜고 브라우저에서 Patchbay를 엽니다. 모델 연결을 미뤘다면 **모델** 화면을 먼저 엽니다.
막히면 `masc doctor --base-path ~/MASC`를 실행하세요. 작업 공간을 점검만 하고 아무것도 바꾸지 않습니다.
[설치, 업그레이드와 복구(영문)](docs/INSTALL.md)

### 첫 Keeper 만들기

1. Patchbay에서 **+ Keeper 만들기**를 누르고 이름을 `dawn`으로 적습니다.
2. **개별 지시문**에 맡길 일을 적습니다. 예: 「가게 주문을 챙긴다. 어디서 본 내용인지 함께 적는다.」
3. 준비한 샌드박스를 고릅니다. Docker나 microVM이면 `base` 이미지를 고르세요.
   **언제 일하나**는 **부르면 답하기**로 두고 **만들기**를 누릅니다.
4. **Keepers → dawn**을 열고 「샌드박스에서 `pwd`와 `ls`를 실행하고 뭐가 보이는지 알려 줘」라고 물어보세요.
   답이 오지 않으면 **작업 → 승인 · 질문**에 기다리는 승인이 있는지 봅니다.

[더 자세한 순서(영문)](docs/INSTALL.md#your-first-keeper-on-the-patchbay) ·
[소스에서 빌드하기](docs/guides/build-from-source.ko.md)

## 어디서 만나나

- **브라우저.** `masc dashboard --base-path ~/MASC`를 실행하면 이 컴퓨터에서 로그인한 채로 열립니다.
  [화면별 안내](docs/guides/dashboard.ko.md)
- **터미널.** `masc`를 실행하면 터미널 화면이 열립니다. `Ctrl+G`로 Keeper를 고르고 `Ctrl+K`로 무엇이든 찾습니다.
  단축키는 `?`에 있습니다. [터미널 안내(영문)](docs/TUI-GUIDE.md)
- **메신저.** Slack, Discord, Telegram, iMessage에서 Keeper가 답합니다.
  [Slack 연결 순서](docs/guides/slack-keeper-app.ko.md)
- **다른 에이전트.** Claude Code나 Codex 같은 MCP 클라이언트도 같은 작업 공간에서 일할 수 있습니다.
  `masc mcp-config --client codex`가 설정을 출력합니다. [클라이언트별 설정](docs/MCP-TEMPLATE.md)

## 무엇을 다룰 수 있나

- **외부 서비스.** GitHub, Atlassian, Notion, Linear, Google Workspace, Sentry, Figma 등을 연결합니다.
  로그인은 Keeper마다 따로 둡니다. [서비스 연결(영문)](docs/KEEPER-IDENTITY-MANUAL.md)
- **맥 앱.** 방금 만든 앱을 끝까지 눌러 보라고 맡길 수 있습니다. Keeper마다 따로 켜야 하고,
  실행할 때마다 승인을 묻습니다. [맥 앱 쓰기](docs/guides/mac-apps.md)
- **문서.** 게시한 산출물을 PDF, 한글, Word, PowerPoint, Excel 파일로 저장합니다.
  [산출물 내보내기](docs/guides/artifact-export.ko.md)
- **스킬.** 한 번 적어 두면 Keeper가 필요할 때 펼쳐 보는 작업 방법입니다. [스킬](docs/SKILLS.md)
- **Add-on.** [뮤직 스튜디오](addons/music-studio/README.md), [라디오 방송국](addons/radio/README.md),
  [내 작업 공간으로 푸는 퀴즈](docs/guides/operator-quiz.md), [탁상 롤플레잉 게임](docs/guides/trpg-table.md)이 있고
  [직접 만들](docs/guides/lane-addon-first.md) 수도 있습니다.

[디자인 스튜디오](docs/guides/design-studio.md)에서는 Keeper가 한 화면을 여러 시안으로 그립니다.
시안에 의견을 남기거나 요소를 손으로 옮길 수 있습니다. 고른 시안은 웹, React, iOS, Android,
React Native 코드로 받습니다.

<p align="center">
  <img src="docs/assets/readme/desktop-design-by-hand.png" width="960" alt="주말 경기 안내 시안을 연 디자인 스튜디오. 화면에서 요소 하나를 골랐고, 옆 패널에 위치와 크기, 여백, 색을 고치는 칸이 있습니다.">
</p>

## 자리를 비우기 전에

- **믿을 수 있는 컴퓨터와 사람을 전제로 합니다.** 승인과 샌드박스는 정해진 동작을 막을 뿐,
  지켜보지 않는 실행이 모두 안전해지는 것은 아닙니다. 승인은 샌드박스를 대신하지 않습니다.
- **Keeper는 내가 준 계정과 브라우저에서 나로서 움직입니다.** 그 일에 필요한 만큼만 권한이 있는 계정을 주세요.
- **두 Keeper가 같은 파일을 고칠 수 있습니다.** Git worktree를 따로 주세요.
- **작업 공간 하나는 서버 프로세스 하나가 맡습니다.** 서버가 멈추면 다시 켤 때까지 일이 기다립니다.
  대신 이어받는 서버는 없습니다.
- **샌드박스마다 되는 일이 다릅니다.** microVM이나 원격 SSH를 고르기 전에 [설치 문서(영문)](docs/INSTALL.md)에서 비교하세요.
- **몇 주씩 혼자 두어도 된다고 약속하지 않습니다.** 무엇을 시험했는지는 [릴리스 증거(영문)](docs/RELEASE-EVIDENCE.md)에 있습니다.

## 명령

| 명령 | 하는 일 |
|---|---|
| `masc setup` | 작업 공간을 준비하고 서버를 켠 뒤 대시보드를 엽니다 |
| `masc start --base-path <폴더>` | 작업 공간의 서버를 켭니다 |
| `masc dashboard --base-path <폴더>` | 이 컴퓨터에서 로그인한 대시보드를 엽니다 |
| `masc` | 터미널 화면을 엽니다 |
| `masc doctor --base-path <폴더>` | 작업 공간과 모델, 샌드박스를 점검만 합니다 |
| `masc browser-lane-setup` | Keeper가 쓸 브라우저를 연결합니다 |
| `masc web-search-setup --base-path <폴더>` | 웹 검색 설정을 보거나 바꿉니다 |

`<폴더>`는 `.masc/`가 들어 있는 폴더입니다. MASC가 남기는 것은 모두 그 안에 있습니다.
모델 순서는 `config/runtime.toml`, Keeper는 `config/keepers/<이름>.toml`, 스킬은 `skills/`,
위키는 `wiki/`에 있고 직접 고쳐도 됩니다. Task와 승인, 기록은 파일을 고치지 말고 MASC에서 바꾸세요.
다른 명령은 `masc --help`에 있습니다.

## 문서

| 하고 싶은 일 | 읽을 문서 |
|---|---|
| 설치, 업그레이드, 복구 | [설치(영문)](docs/INSTALL.md) · [로그인(영문)](docs/guides/sign-in.md) |
| 화면 익히기 | [대시보드](docs/guides/dashboard.ko.md) · [테마](dashboard/docs/themes.md) · [터미널(영문)](docs/TUI-GUIDE.md) |
| Keeper와 매일 일하기 | [Keeper 안내서(영문)](docs/KEEPER-USER-MANUAL.md) · [Keeper 파일(영문)](docs/KEEPER-FILE-MODEL.md) |
| 누가 답할지 정하기 | [모델과 순서(영문)](docs/guides/models.md) · [`runtime.toml`(영문)](docs/RUNTIME-TOML-REFERENCE.md) |
| 이벤트를 Keeper에게 잇기 | [Patchbay](docs/guides/patchbay-walkthrough.md) · [Webhook(영문)](docs/guides/lane-webhooks.md) · [PR 검토 요청](docs/guides/keeper-review-wake.md) |
| 여러 사람이 서버 같이 쓰기 | [계정 서버(영문)](docs/guides/account-server-setup.md) · [초대(영문)](docs/guides/account-server-invitations.md) |
| MCP 클라이언트 연결 | [클라이언트별 설정](docs/MCP-TEMPLATE.md) · [계정 서버의 MCP(영문)](docs/guides/account-server-mcp.md) |
| Add-on 만들기 | [작은 워커 두 개(영문)](docs/guides/lane-addon-first.md) · [인터페이스(영문)](docs/guides/lane-addon-interface.md) |
| 어떻게 만들었는지 알기 | [명세](docs/spec/SPEC-INDEX.md) · [설정](docs/spec/14-configuration.md) · [프롬프트](docs/PROMPT-MAP.md) |
| MASC 고치기 | [소스에서 빌드하기](docs/guides/build-from-source.ko.md) · [리뷰와 CI](docs/CI-REVIEW-WORKFLOW.md) · [에이전트 지침](AGENTS.md) |

## 라이선스

[MIT](LICENSE). 함께 넣은 글꼴과 가져다 고친 자료에는 [각각의 고지](THIRD-PARTY-LICENSES.md)가 따로 있습니다.
