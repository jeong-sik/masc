<p align="center">
  <img src="docs/assets/candle.svg" alt="" width="96" height="96">
</p>

<h1 align="center">MASC</h1>
<p align="center">
  <a href="README.md">English</a> ·
  <a href="#시작하기">설치</a> ·
  <a href="#패치베이">패치베이</a> ·
  <a href="#대시보드">대시보드</a> ·
  <a href="docs/TUI-GUIDE.md">터미널</a> ·
  <a href="https://github.com/jeong-sik/masc/releases">릴리스</a>
</p>
<p align="center">
  <a href="https://ocaml.org/"><img src="https://img.shields.io/badge/OCaml-5.5-orange.svg" alt="OCaml 5.5"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green.svg" alt="MIT license"></a>
</p>

**워크플로 자율화: 사건을 케이블로 Keeper에 꽂아 두면, 하던 일을 기억하는 AI 에이전트가 알아서 일합니다.**
MASC(Multi-Agent Shared Context)는 내 컴퓨터에서 실행하는 공동 작업 공간입니다.
**Keeper**는 이곳에 상주하는 에이전트입니다. Keeper마다 대화 기록과 지시문, 모델, 샌드박스가 있습니다.
워크플로는 **패치베이**에서 모듈 신시사이저처럼 케이블로 만듭니다.
사건은 출력 단자이고, Keeper나 Keeper 그룹은 입력 단자입니다.
둘을 잇는 케이블이 누구를 언제 깨울지 정합니다.
Keeper가 낸 결과도 출력 단자입니다. 다음 단계가 필요하면 케이블을 하나 더 꽂습니다.

<p align="center">
  <img src="docs/assets/patchbay-flow.ko.svg" width="960" alt="패치베이 도식. 왼쪽 사건은 출력 단자입니다: 웹훅, 예약, 도구 실패, 작업 제출. 케이블이 이 사건을 Keeper 받은함으로 now, at_tick, carry 시점에 맞춰 보내거나, 대응 그룹과 리뷰 그룹의 한 명에게 보냅니다. Keeper의 턴은 오른쪽 결과를 냅니다: 증거를 붙여 제출한 작업, 보드 새 글, 턴 끝. 결과에서 사건으로 돌아가는 점선은 결과도 다시 이을 수 있다는 뜻입니다.">
</p>

밤사이 빌드가 실패했다고 해 볼까요. 빌드 서비스가 서명한 웹훅이 원인을 조사할 Keeper를 깨웁니다.
그 Keeper가 고친 결과를 제출하면, 작성자가 아닌 리뷰어에게 작업이 넘어갑니다.
아침에 **Lanes**를 열어 신호를 따라가면 그 Keeper와 대화할 수 있고,
**Work**에서 제출한 결과와 검증 기록을 확인할 수 있습니다.
급하지 않은 소식은 누구도 깨우지 않고 다음 턴에 읽도록 남겨 두세요.

## MASC로 하는 일

- **워크플로를 한 번 이어 두면 됩니다.** 웹훅, 도구 실패, 작업 제출을 특정 Keeper나
  그룹의 한 명에게 잇습니다. 예약은 그 일정을 맡은 Keeper만 깨웁니다.
  케이블마다 전달 시점을 고릅니다.
- **이어서 일합니다.** 사람과 Keeper, 외부 MCP 클라이언트가 같은 작업과 토론, 산출물을 봅니다.
  지난 턴에 어떤 맥락을 읽고 어떤 도구를 썼는지 다시 살펴볼 수 있습니다.
- **모델은 한 번만 적습니다.** Claude, GPT, GLM을 한 순서에 적으면 연결한 구독과 키가 차례로 답합니다.
  지금 누가 답하는지, 나머지는 언제 돌아오는지 [모델](#모델) 화면에 나옵니다.
  Fusion으로 한 질문에 여러 모델의 답을 받아 판정할 수도 있습니다.
- **결과를 확인합니다.** Keeper는 작업(Task)을 증거와 함께 검증에 제출합니다.
  공동 목표(Goal)는 성공 조건을 따로 검증하고 사람이 최종 확인합니다.

만든 사람의 취향이 꽤 많이 들어간 도구입니다. 키보드로 다루는 터미널,
모듈을 케이블로 잇는 패치베이, 결론에서 근거까지 거슬러 갈 수 있는 작업 기록을 좋아합니다.

> **1.0 이전 버전입니다.** 신뢰하는 로컬 작업 공간을 전제로 합니다.
> 이 문서는 `main` 기준입니다. 무인 운영 전에는 설치한 버전의 문서와 [한계](#한계)를 확인하세요.

## 패치베이

유로랙(Eurorack) 신시사이저처럼 한쪽 모듈의 출력과 다른 쪽의 입력을 케이블로 잇습니다.
**Lanes → Workflows → 패치베이**에서 두 단자를 고르고 신호가 지나는 길을 미리 본 뒤
저장하세요. **목록**에서 최근 신호를 확인할 수 있습니다. 패치베이에서 케이블마다
**통과 기록**을 열면 사건이 전달됐는지, 안 됐다면 왜인지 볼 수 있습니다.

<p align="center">
  <img src="docs/assets/patchbay-practice-example.png" width="800" alt="패치베이 실습 화면의 완성 예시. 기본 이벤트의 작업 생성 출력에서 구현 그룹의 구성원 한 명으로 케이블이 이어지고, 구현 그룹의 작업 제출 출력에서 리뷰 그룹의 구성원 한 명으로 두 번째 케이블이 이어집니다.">
</p>

위 실습 화면은 아무것도 저장하지 않고 Keeper도 깨우지 않습니다.
새 작업은 구현자 한 명에게 갑니다. 구현자가 제출하면 작성자가 아닌 리뷰어 한 명에게 갑니다.
**Lanes → Workflows → 패치베이 실습 ↗** 버튼을 누르고 **완성 예시**를 고르세요.
대시보드 주소 뒤에 `#/lanes?view=patchbay&practice=example`을 붙여도 됩니다.

| 어떤 일이 생기면 | 어디로 연결하나요 | 무엇을 할 수 있나요 |
| --- | --- | --- |
| [라디오 원고](addons/radio/README.ko.md)를 보내면 | 전담 검수자 또는 교대 그룹 | 수정 의견은 작성자에게 돌려보내고 승인된 멘트와 곡을 함께 예약합니다. |
| [웹훅 Add-on](docs/guides/lane-webhooks.md)이 서명된 이벤트를 받으면 | Keeper 받은함 | 바로 깨우거나 다음 턴에 읽도록 남깁니다. |
| 구현 그룹이 작업을 제출하면 | 리뷰 그룹의 한 명(쉬는 사람 먼저) | 작성자를 제외하고 검토를 맡깁니다. |
| [도구 실행이 실패하면](docs/examples/patches/02-tool-failure-tapout-and-carry.toml) | 대응 그룹의 한 명 | 쉬는 Keeper를 깨웁니다. 모두 바쁘면 한 명의 큐에서 기다립니다. |
| `delivery = "patchbay"`로 설정한 예약 시각이 오면 | 그 일정을 맡은 Keeper의 받은함 | 반복 알람이 전달되는 경로를 확인합니다. |
| 작업을 제출하거나 Fusion 결과가 나오면 | 웹훅 Add-on의 `send` 동작 | 운영자가 지정한 HTTPS 수신처로 보냅니다. |

Keeper에게 전달할 때 `now`는 즉시 실행을 요청하고, `at_tick`은 다음 실행 주기까지
기다립니다. `carry`는 새 턴을 예약하지 않고 다음 턴에 읽을 맥락만 남깁니다.
도구에 연결한 이벤트 훅은 실행 결과를 관찰합니다. 도구 선택은 Keeper가 합니다.
[연결 예제와 지원하는 이벤트](docs/guides/patchbay-walkthrough.md)

**서버 템플릿** 탭(`practice=it-studio`)은 서버가 제공하는 IT 템플릿 `preset-it-studio`를 엽니다.
여기에는 분기와 조건이 더해집니다. 제출된 작업은 코드 리뷰어 한 명에게 갑니다.
반려 판정은 원 작성자에게 돌아갑니다.
승인된 작업은 배포 그룹에 쉬는 Keeper가 있을 때만 그 그룹의 한 명에게 갑니다.

<p align="center">
  <img src="docs/assets/patchbay-practice-it-studio.png" width="800" alt="패치베이 실습 화면의 IT 템플릿. 앱 개발 그룹이 제출한 작업은 코드 리뷰 그룹의 한 명에게 갑니다. 판정 분기가 승인과 수정을 나눕니다. 수정은 원 작성자에게 돌아가고, 승인은 배포 그룹에 쉬는 Keeper가 있을 때 열리는 조건을 지나 배포 그룹의 한 명에게 갑니다.">
</p>

**같은 알림이 여러 번 오면 어떻게 될까요?** 격리된 MASC 0.83.60 작업 공간에서
같은 서명 웹훅을 **10번** 보냈을 때 이벤트 ID는 **1개**였습니다.
재전송 9건은 `already_retained`로 응답했고, 같은 ID로 내용을 바꾸자 HTTP 409로 거절했습니다.
모델을 실행하지 않고 수신까지만 확인한 결과입니다.
[직접 재현하기](docs/guides/lane-webhooks.md#check-a-retry)

<a id="작업-공간의-구성"></a>

## 대시보드

[설치](#시작하기) 후 작업 공간이 있는 컴퓨터에서 대시보드를 여세요.
서버가 꺼져 있으면 별도 터미널에서 `masc start --base-path /path/to/your/workspace`를
먼저 실행하고 그 터미널은 열어 두세요.

```sh
masc dashboard --base-path /path/to/your/workspace
```

로컬 운영자로 로그인한 브라우저가 열립니다. 자동으로 열리지 않으면
터미널에 표시된 일회용 링크를 2분 안에 여세요.

| 하고 싶은 일 | 여는 곳 |
| --- | --- |
| 누가 일하고 있는지, 신호가 어디서 멈췄는지 확인하기 | **Lanes → Workflows**에서 패치를 눌러 연결을 보고 Keeper를 눌러 대화합니다. |
| 서비스를 연결하고 입출력 살펴보기 | **Lanes → Add-ons** |
| 대화 읽기, 기억 확인, 모델 바꾸기 | **Keepers → Chat, Memory, Config** |
| 질문에 답하고 작업 결과와 목표 확인하기 | **Work → Inbox, Tasks, Goals** |
| 토론과 문서, [게시한 산출물](docs/design/report-artifacts.md#user-flow) 다시 열기 | **Knowledge → Board, Wiki, Artifacts** |
| 모델 계정을 연결하고 어떤 모델을 어떤 순서로 부를지 정하기 | **Models** |
| 사용량, 할당량과 로그 확인하기 | **Observability** |

**⌘K** 또는 **Ctrl+K**로 화면을 검색하세요. 작업 공간의 기본값은 **Settings**에서,
내 모델 계정과 접근 토큰은 **Account**에서 관리합니다.

## 모델

모델 설정은 세 낱말입니다.

| 낱말 | 뜻 |
| --- | --- |
| **계정** | 호출 값을 내는 곳입니다. CLI 로그인, API 키, 내 컴퓨터의 모델 서버가 계정입니다. |
| **모델** | 모델 이름과 effort, context입니다. |
| **순서** | Keeper가 차례로 부르는 모델입니다. 새 Keeper는 기본 순서를 씁니다. |

<p align="center">
  <img src="docs/assets/models-screen.png" width="960" alt="지어낸 작업 공간의 대시보드 모델 화면. 왼쪽에 순서 넷(main, review, quick, last-resort)이 있습니다. main에서는 claude-opus-5-5와 glm-5.4가 쉬는 중이고 돌아오는 때가 적혀 있으며, gpt-6.2-sol에 지금 답한다는 표시가 있습니다. 오른쪽에는 Claude Code, Codex, GLM Coding Plan, OpenRouter, Studio box 계정이 있습니다. Codex 계정 하나는 로그인이, OpenRouter 계정은 다른 키가 필요합니다. 화면 글자는 영어입니다.">
</p>

순서에 Claude Opus, GPT, GLM을 차례로 적으면 연결한 Claude 계정을 모두 부른 뒤에
Codex로 넘어가고, Codex 계정을 모두 부른 뒤에 GLM으로 넘어갑니다.
계정이 몇 개든 모델은 한 번만 적습니다.

- **가진 것부터 연결합니다.** `masc setup`은 이 컴퓨터에서 찾은 CLI 로그인과 API 키를 골라 두고,
  한 번에 연결한 뒤 하나씩 불러 봅니다. 나머지는 **모델 계정 연결**에 있습니다.
  CLI 구독 일곱(Claude Code, Codex, Kimi Code, Muse Code, Antigravity, Grok Build, Mistral Vibe),
  키로 쓰는 구독 넷과 API 열하나, Ollama, OpenAI API를 쓰는 서버를 연결할 수 있습니다.
- **지금 누가 답하는지 보입니다.** 화면 첫 줄은 답할 수 있는 Keeper가 몇인지 말합니다.
  순서마다 지금 답하는 모델에 표시가 있고, Keeper를 누르면 왜 그 모델인지 나옵니다.
  쉬는 계정은 언제 돌아오는지, 로그인이나 키, 결제가 필요한 계정은 무엇이 필요한지 말합니다.
- **저장하기 전에 틀린 곳을 압니다.** 답할 계정이 없거나, 모델의 context를 아무도 모르거나,
  모델이 받지 않는 effort면 저장하지 않고 그 칸에 까닭을 적습니다.
- **되돌립니다.** 저장하면 바로 적용되고, **되돌리기**를 누르면 앞 설정으로 돌아갑니다.
  계정 연결을 끊는 것은 되돌릴 수 없습니다. 화면이 끊기 전에 그렇게 말합니다.
- **어디서나 같은 말입니다.** 대시보드, 터미널 화면(`Ctrl+L`), `masc models`가 같은 `runtime.toml`을 읽고 씁니다.

2026년 12월 24일에 서버를 띄우고 스크립트로 두 화면을 조작해 쟀습니다. 작업 공간은 지어낸 것으로
Keeper 여덟, 순서 넷, 계정 여섯이 있고, 모델 서비스 자리에는 대역을 세웠습니다.
「번」은 클릭하거나 키를 누른 수이고 「칸」은 직접 적어 넣는 값입니다. 스크롤은 세지 않았습니다.
0.88.0 열은 잰 값이 아닙니다. 누름은 그 대시보드의 코드에서 가장 짧은 길로 셌고,
68줄은 새 모델 하나 때문에 더 큰 설정 파일에서 고친 줄 수입니다.

| 할 일 | 전(0.88.0) | 대시보드 | 터미널 화면 |
| --- | --- | --- | --- |
| Claude Code 구독을 하나 더 연결하기 | 12번, 2칸 | 4번 | 3번, 1칸 |
| GLM 키를 넣고 그 모델 쓰기 | 11번, 2칸 | 4번, 1칸 | 4번, 2칸 |
| context와 effort를 정해 모델 더하기 | 11번, 2칸 | 7번, 1칸 | 15번, 2칸 |
| 모든 Keeper가 A, B, C를 차례로 부르게 하기 | 11번, 5칸 | 7번 | 11번, 3칸 |
| Keeper 하나를 다른 순서로 옮기기 | 6번 | 3번 | 5번, 1칸 |
| Keeper가 왜 이 모델로 답하는지 보기 | 9번, 2칸 | 2번 | 2번, 1칸 |
| 쉬는 계정과 돌아오는 때 보기 | 7번 | 1번 | 2번 |
| 쓰던 모델을 모든 곳에서 바꾸기 | 파일 68줄을 손으로 | 5번 | 5번, 1칸 |

MASC는 값이나 난이도, 벤치마크로 모델을 고르지 않습니다. 적힌 순서를 따릅니다.
새 작업 공간은 context를 400,000토큰까지만 씁니다. 이 상한은 화면에서 바꿉니다.

## 시작하기

### 설치

Apple Silicon Mac(macOS 15 이상)과 Linux(x86_64·ARM64)를 지원합니다.
[바이너리 릴리스](https://github.com/jeong-sik/masc/releases/latest)에 대시보드와 Add-on 실행기, 브라우저 워커가 포함됩니다.
웹훅을 주고받으려면 [웹훅 Add-on](docs/guides/lane-webhooks.md#install-the-webhook-lane)을 따로 설치하세요.
Keeper가 일하려면 모델 연결과 샌드박스가 필요합니다. [플랫폼과 준비물](docs/INSTALL.ko.md#플랫폼과-준비물)을 확인하세요.

```bash
curl -fsSL https://github.com/jeong-sik/masc/releases/latest/download/install.sh \
  -o /tmp/masc-install.sh &&
bash /tmp/masc-install.sh
```

설치 스크립트는 `SHA256SUMS`를 검증하고 설정 마법사를 제공합니다.
설치 디렉터리(기본 `~/.local/bin`)를 `PATH`에 추가하세요.
스크립트를 먼저 살펴보려면 다운로드 명령만 실행하고 파일을 읽은 뒤 실행합니다.

### 첫 Keeper 만나기

1. 마법사가 열리지 않았다면 `masc setup`을 실행하세요. 이 컴퓨터에 있는 CLI 로그인과 API 키를
   찾아 골라 두고, 모델 서버는 목록에 보여 줍니다. 모델 서버도 쓰려면 Space로 고르세요.
   Enter를 누르면 고른 것을 연결합니다. 다른 서비스를 골라 로그인하거나 키를 붙여 넣어도 됩니다.
   연결하면 계정마다 질문을 하나씩 해 봅니다.
2. 샌드박스를 고르세요. 고른 샌드박스를 준비한 뒤 작업 공간 서버를 띄우고
   [대시보드](#대시보드)를 [패치베이](#패치베이)로 엽니다.
3. 새 작업 공간에는 Keeper가 없습니다. 패치베이의 빈 Keeper 칸에서 **+ Keeper 만들기**를 누르고
   첫 Keeper의 이름과 실행할 샌드박스를 정하세요.
4. 그 Keeper의 대화에서 샌드박스 디렉터리를 보여 주고, 함께 할 만한 작업 하나를 Board에 올려 달라고
   해 보세요. **Knowledge → Board**에서 게시한 글을 찾을 수 있습니다.
   그다음 이벤트에서 Keeper의 입력으로 케이블을 잇고 패치를 저장하면, 대화 없이도 일이 Keeper에게 닿습니다.

설치가 멈추면 `masc doctor --base-path /path/to/your/workspace`로 상태를 확인하세요.
[첫 Keeper 만들기](docs/INSTALL.ko.md#패치베이에서-첫-keeper-만들기) · [macOS 음성 대화](docs/INSTALL.ko.md#목소리로-keeper와-대화하기-macos) · [Keeper 추가](#keeper와-설정)

<details>
<summary>소스에서 빌드하기</summary>

### 소스에서

Git, opam, C 개발 도구, Python 3, Node.js 22.18 이상(22.x 또는 24.x), Corepack과 native 라이브러리를 먼저 설치합니다.

- Debian/Ubuntu: `pkg-config m4 libgmp-dev libssl-dev libzstd-dev
  libsqlite3-dev libpq-dev libev-dev libffi-dev zlib1g-dev libncurses-dev`.
- macOS(Homebrew): Xcode 명령줄 도구가 없다면 `xcode-select --install`로 설치합니다.
  빌드할 셸에서 아래 명령을 실행합니다.

  ```bash
  brew install pkg-config gmp libpq openssl@3 zstd
  libpq_prefix="$(brew --prefix libpq)"
  openssl_prefix="$(brew --prefix openssl@3)"
  export PATH="$libpq_prefix/bin:$openssl_prefix/bin:$PATH"
  export PKG_CONFIG_PATH="$openssl_prefix/lib/pkgconfig:$libpq_prefix/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
  export CPATH="$openssl_prefix/include${CPATH:+:$CPATH}"
  export LIBRARY_PATH="$openssl_prefix/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
  export CPPFLAGS="-I$openssl_prefix/include${CPPFLAGS:+ $CPPFLAGS}"
  export LDFLAGS="-L$openssl_prefix/lib${LDFLAGS:+ $LDFLAGS}"
  ```

체크아웃에서 대시보드를 쓰려면 아래 frontend 빌드도 필요합니다.
코딩 에이전트는 [저장소 실행 프로토콜](docs/constitution.xml)을 따릅니다.

```bash
git clone https://github.com/jeong-sik/masc.git
cd masc
opam init --bare
opam switch create . ocaml-base-compiler.5.5.2 --no-install
eval "$(opam env)"
scripts/opam-pin-external-deps.sh
opam install ./masc.opam --deps-only --locked
opam exec -- dune build bin/main_eio.exe bin/masc_tui.exe
corepack enable
corepack prepare pnpm@12.26.0 --activate
scripts/build-dashboard-if-needed.sh --force
```

`--no-install`은 pin 스크립트가 opam-repository에 없는 의존성을 등록하기 전에
switch가 의존성을 풀려다 실패하지 않게 합니다. 컴파일러 버전은 `dune-project`에
고정돼 있습니다. `--locked`를 주면 opam은 `masc.opam.locked`에 기록된
Dune과 라이브러리 버전을 사용합니다. Dune은 두 프로그램을 `_build/default/bin/main_eio.exe`(서버와
CLI)와 `_build/default/bin/masc_tui.exe`(TUI)에 둡니다. `masc`는 자기 옆이나
`PATH`에서 `masc-tui`라는 이름으로 TUI를 찾기 때문에, 이름을 붙여 주기 전까지
체크아웃의 `masc`는 TUI 대신 서버를 띄웁니다.

```bash
mkdir -p ~/.local/bin
ln -sf "$PWD/_build/default/bin/main_eio.exe" ~/.local/bin/masc
ln -sf "$PWD/_build/default/bin/masc_tui.exe" ~/.local/bin/masc-tui
```

대신 `scripts/install-local-build.sh`를 쓰면 `masc`, `masc-tui`와
배포 사전점검 도구를 한 번에 빌드해 `~/.local/bin`에 복사합니다.
pnpm이나 Corepack이 있으면 같은 체크아웃 소스 신원(clean 커밋 또는 로컬 수정 상태)의
Dashboard bundle도 함께 준비해 `~/.local/bin/assets/dashboard`에 두므로, 그 `masc`로
띄운 workspace 는 모두 같은 bundle 을 읽습니다. `--skip-build`를 쓸 때는 서버와
Dashboard를 같은 체크아웃 상태에서 먼저 빌드해야 하며, 체크아웃과 설치 경로 양쪽에
bundle이 없으면 바이너리만 설치할 수 있습니다.
`eval "$(opam env)"`를 적용한 셸에서 실행하세요. 업데이트로 `masc.opam.locked`가
바뀌었다면 같은 스위치에서 `opam install ./masc.opam --deps-only --locked`를
다시 실행한 뒤 빌드하세요. 새 작업 공간은 경로를 명시합니다.

```bash
scripts/install-local-build.sh --base-path "$HOME/MASC"
"$HOME/.local/bin/masc" setup --base-path "$HOME/MASC"
```

설치하는 동안 다른 세션이 체크아웃을 pull 하거나 고친다면 `--from` 으로 커밋을 지정합니다.
그 커밋을 detached worktree `.worktrees/deploy` 에서 빌드해 설치합니다.
이 worktree 는 `--from` 만 옮기므로, 서버, Dashboard와 게스트 exec shim 이 모두 선택한 커밋에서 나옵니다.

```bash
git fetch origin main && scripts/install-local-build.sh --from origin/main
```

새 소스 설치에서는 설정 화면에서 Docker를 고릅니다. Apple Container를 쓰려면
먼저 [같은 체크아웃에서 Linux ARM64 게스트 shim을 빌드해 같은 작업 공간에 설치합니다](docs/MICROVM-REMOTE-RUNBOOK.md#shim-받기).
로컬 설치기는 새 작업 공간에 shim을 추가하지 않습니다. 이미 있는 shim 이 새 빌드와 다른
소스 신원을 적었으면, 릴리즈가 놓은 shim 이어도 서버를 바꾸기 전에 같은 체크아웃에서 다시
빌드합니다(Docker 필요). 빌드가 실패하면 아무것도 설치하지 않습니다. microVM Keeper 를
돌리지 않는 작업 공간은 shim 이 필요 없으니, 그때는 `masc-exec-shim` 을 지우고 다시 설치합니다.
아무것도 바꾸기 전에 새 빌드로 작업 공간의 `runtime.toml`을 검사합니다.
경로가 해석되고 아직 존재하지 않는다고 확인되면 새 작업 공간으로 취급하고 검사는
미실행으로 표시합니다. 경로를 해석하거나 관측할 수 없으면 교체 전에
멈춥니다. 작업 공간을 찾지 못하면 `--base-path DIR`을 주세요. 설정이 거부된 경우에도 설치를 중단합니다.
로컬 설치는 저장 기록 전체를 검사하거나 서버를 재시작하지 않습니다.
따라서 설치 성공이 저장 상태의 호환성을 보증하지는 않습니다. 저장 형식을 바꾸는
빌드라면 기존 상태로 시작하기 전에 후보 빌드의 검사를 별도로 실행하세요.
[저장 상태 배포 검사](docs/guides/DURABLE-STORE-HARD-CUT.md)에 절차가 있습니다.
`masc restart`는 기동 검사를 하며, 전체 기록을 감사하지는 않습니다.

브라우저 경로는 브라우저 Lane Add-on에서 실행되므로, 스크립트는
`masc-native-addon-launcher`, `masc-browser-addon-worker`, `masc-addon-worker`도
같은 설치 경로에 함께 빌드해 설치합니다. 설치된 `masc`는 이어서 작업 공간에
`masc browser-lane-setup --mode addon`을 실행합니다. 작업 공간이 ego lite를 쓰면
빌드에 포함된 패키지를 `.masc/packages/browser-ego`에 쓰고, 작업 공간에 선언이
없을 때 `browser-ego.toml`에 선언을 추가합니다. 서버는 시작할 때 이를 연결합니다.
Add-on을 빼려면 `--no-browser-addon`을 넘기세요. 해당 프로그램은 빌드·설치하지
않고 작업 공간 선언도 건드리지 않으며, 브라우저 경로는 동작하지 않습니다.
[브라우저 Add-on 설정](addons/browser/README.md)을 참고하세요.

`./quickstart.sh`는 `~/masc-quickstart` 아래에 작업 공간을 만들고, 서버를
띄우고, MCP bearer를 `.masc/config/mcp-client.env`에 씁니다. Keeper는 띄우지
않고 프로바이더 키도 필요 없습니다. `--team classic`으로 만드는 Keeper 프리셋은
설정된 기본 런타임을 사용하므로 해당 런타임의 인증 정보가 필요합니다.
새 quickstart 기본 설정은 `claude-code`와 `codex`로 구성된
`[runtime.orders.main]`을 기본값으로 씁니다(다른 공급자는 `masc setup`이나
`masc models connect`로 연결합니다).

</details>

## 터미널 UI

터미널에서 `masc`를 실행하세요. `1`~`6`으로 작업 공간을 옮기고 `Enter`로 상세를 엽니다.
Keeper를 고르고 `c`를 누르면 대화할 수 있습니다. `?`로 현재 화면의 키를 확인하세요.
[화면별 키와 사용법](docs/TUI-GUIDE.md) · [승인 대기열](docs/TUI-GUIDE.md#approvals)

## MCP 클라이언트 연결

같은 작업 공간에 연결할 클라이언트를 고르고 설정을 출력하세요.

```bash
masc mcp-config --client codex           # ~/.codex/config.toml 에 넣을 블록
masc mcp-config --client claude-desktop  # claude_desktop_config.json 에 넣을 항목
masc mcp-config --client env             # 다른 클라이언트용 셸 export
```

명령은 로컬 운영자인 여러분에게 개인 액세스 토큰(PAT)을 발급합니다. 작업 공간의
서버가 실행 중이면 그 서버에서 받습니다. 이때 커널이 그 서버를 작업 공간의 주인으로
확인한 뒤에만 보냅니다. 서버가 없으면 작업 공간에서 바로 발급합니다. PAT는
`.masc/auth/local-operator.pat`(권한 0600)에 저장되고 설정 안에 넣어 출력됩니다.
클라이언트 설정 파일은 고치지 않습니다. 출력된 설정을 클라이언트에 복사하고,
Codex는 클라이언트를 시작할 셸에서 출력된 export도 실행하세요.

PAT는 `--expiring`(24시간)이나 `--expiry-hours N`을 주지 않으면 만료되지 않습니다.
실행할 때마다 새 PAT가 발급되고 저장된 파일을 바꿉니다. 이전 PAT는 대시보드의
Account → Tokens 에서 폐기할 때까지 계속 쓸 수 있습니다.

<details>
<summary>Claude Code 설정과 연결 확인</summary>

Claude Code는 `masc mcp-config --client env`를 실행하고, Claude Code를 시작할 셸에서
출력된 `MASC_TOKEN`을 export한 뒤 `.mcp.json`에 다음을 넣습니다. Claude Code가
`${MASC_TOKEN}`을 환경 변수에서 읽으니 파일에는 토큰이 들어가지 않습니다.

```json
{
  "mcpServers": {
    "masc": {
      "type": "http",
      "url": "http://127.0.0.1:8935/mcp",
      "headers": { "Authorization": "Bearer ${MASC_TOKEN}" }
    }
  }
}
```

다른 작업 공간은 `--base-path /path/to/your/workspace`로, 다른 포트는 `--port`로
지정하세요. 접속 주소는 `http://127.0.0.1:8935/mcp`이고, 토큰 없이 요청하면 `401`을
받습니다.
MCP 클라이언트도 들어와 Task를 맡고 Board에 글을 쓰고 증거를 제출할 수 있습니다.
실제 사용 가능한 도구 목록은 연결한 세션이 반환하는 목록을 기준으로 보세요.

Claude Desktop 연결에는 `npx mcp-remote`를 사용하므로 Node.js/npm이 필요합니다.

다른 클라이언트 설정과 연결 확인은 [MCP 템플릿](docs/MCP-TEMPLATE.md),
서버에 들어오는 모든 길은 [로그인하기](docs/guides/sign-in.ko.md)를 참고하세요.

</details>

## Keeper와 설정

OCaml 네이티브 서버가 내 컴퓨터에서 돌아가며, 설정과 작업 기록은
`<base-path>/.masc/`에 남습니다.

Keeper 하나의 지침과 운영 설정은 `.masc/config/keepers/<name>.toml`에 있습니다.
계정과 [모델](#모델) 순서는 `runtime.toml`에 있습니다. 새 작업 공간에는 Keeper가 없고,
첫 Keeper는 패치베이에서 만듭니다. Keeper는 모델 순서와 샌드박스가 있어야 시작합니다.
Keeper마다 역할, Board 관심사, 일정과 모델 순서를 따로 가질 수 있습니다.

Keeper를 더 만들려면 `masc keeper-create --help`에서 생성 옵션을 확인하세요.
`instructions`에 구체적인 역할을 적고 샌드박스와 네트워크 접근을 선택합니다.
모델은 기본 순서를 쓰고, **Models** 화면에서 다른 순서를 줄 수 있습니다.
생성하면 바로 시작하며, 이미 있는 이름을 지정하면 해당 Keeper의 설정을 바꿉니다.

<details>
<summary>활성화 방식, 그룹, 샌드박스와 설정 파일</summary>

`manual`은 명시적으로 시작하고,
`autonomous`는 주기적으로 턴을 돕니다. `[keeper]` 아래의 선택 항목 `group`은
그룹 파일(`config/groups/<id>.toml`)의 id 입니다. **펄스(Pulse)**,
**키퍼(Keepers)**, **런타임(Runtime)** 지출 화면이 이 값으로 Keeper를 묶고, 비우거나
생략하면 그룹 없음으로 표시합니다. 서버는 그룹 파일이 있는 id 만 저장합니다.
Board 라우팅과는 별개입니다. Board의 직접 멘션은 `mention_targets`로,
수신자가 지정되지 않은 글의 관련성 판단은 `board_interests`로 설정합니다. 관심사
목록이 비어 있어도 직접 멘션과 이미 참여한 대화의 답글은 받을 수 있습니다.

| `<base-path>/.masc/` 아래 위치 | 용도 |
|---|---|
| `config/runtime.toml` | 모델 계정, 부르는 순서, 내부 작업과 TUI 설정 |
| `config/keepers/<name>.toml` | Keeper 지침, 선택 `group`, 활성화, 샌드박스와 도구 설정 |
| `config/sandbox-image-builds.toml` | 이 호스트에서 사용할 샌드박스 빌드. `masc sandbox-image`로 관리 |
| `config/repositories.toml` | **인프라 → 저장소·변경**에 표시할 저장소 |
| `skills/<name>/SKILL.md` | Keeper가 이름으로 사용할 수 있는 절차 |
| `wiki/` | 공유 작업 공간 위키 문서(`index.md`, `log.md`, 주제 문서) |

이미지 이름은 바이너리에 포함되고, 호스트 빌드 파일은 각 이름으로 사용할 로컬 빌드를 기록합니다.

Keeper는 Docker, 지원되는 microVM 백엔드 또는 설정된 원격 SSH 환경에서 실행됩니다.
네트워크는 `none`, `inherit`, `policy` 중에서 명시적으로 설정합니다.
Keeper는 만들 때 샌드박스 프로필과 이미지를 정합니다. 컨테이너나 microVM 백엔드면 setup이 그 백엔드에 `base` 이미지를 만듭니다.
네트워크 모드를 정하지 않은 Keeper는 샌드박스 프로필의 기본값을 따릅니다.
새 샌드박스의 작업 공간은 비어 있습니다. TUI에 등록한 저장소가 Keeper의 샌드박스에
자동으로 마운트되지는 않습니다. [Keeper 작업 디렉터리](docs/KEEPER-USER-MANUAL.md#the-work-surface-playground)를 참고하세요.
승인 대상으로 분류된 도구 호출은 설정에 따라 모델이 판단하거나 사람이 승인·거절합니다.
사람의 결정이 필요한 호출은 승인 대기열에서 확인할 수 있습니다.
[Keeper 매뉴얼](docs/KEEPER-USER-MANUAL.md)과 [파일 계약](docs/KEEPER-FILE-MODEL.md)에
설정 방법이 있습니다.

`--base-path`는 `.masc/`가 **들어 있는 디렉터리**입니다. 실행 중인 서버가 실제로
어느 작업 공간을 사용하는지 확인하려면 다음을 실행하세요.

```bash
curl -fsS -H "Authorization: Bearer $MASC_TOKEN" http://127.0.0.1:8935/health \
  | jq '.paths | {effective_base_path, effective_masc_root, roots_diverge}'
```

`MASC_TOKEN`은 `masc mcp-config`로 받은 PAT입니다([MCP 클라이언트 연결](#mcp-클라이언트-연결)).
자격 없이 부르면 서버는 이름, 버전, 로그인 방법만 답합니다.

직접 작성하는 설정과 스킬 외에 `.masc/`의 파일은 런타임이 관리합니다.
작업, 기록과 승인 상태는 MASC 도구로 변경하세요.

</details>

## 실행

| 명령 | 용도 |
|---|---|
| `masc` | 터미널에서는 TUI, 비대화형 환경에서는 서버 실행 |
| `masc setup --base-path <dir>` | 작업 공간을 설정하고 서버를 띄운 뒤 패치베이 열기 |
| `masc start --base-path <dir>` | 서버를 명시적으로 실행 |
| `masc-tui --base-path <dir>` | TUI를 명시적으로 실행 |
| `masc dashboard --base-path <dir>` | 이 컴퓨터의 브라우저로 대시보드를 로그인된 채 열기 |
| `masc doctor --base-path <dir>` | 모델을 띄우거나 파일을 바꾸지 않고 작업 공간·모델·샌드박스 준비 상태 확인 |
| `masc browser-lane-setup` | 브라우저 레인 설정(`addon` 또는 `ego`) |
| `masc web-search-setup --base-path <dir>` | 작업 공간 웹 검색 확인·설정(`searxng`, `zai` 등) |
| `masc --help` | 명령 목록. 자세한 옵션은 `<command> --help` |

작업 공간 임대(lease)와 포트 점유 동작은
[서버 기동 소유권](docs/guides/server-startup-ownership.md)을 참고하세요.

포트에 응답하는 서버가 없으면 TUI가 로컬 서버를 시작합니다(`--no-auto-start`로 끌 수 있음).
`masc start`나 `masc setup`으로 별도 실행한 서버는 `Ctrl+Q`로 TUI를 닫아도 계속 실행되어
Keeper가 작업을 이어갈 수 있으며, TUI가 자동 시작해 소유한 서버는 종료 시 `SIGTERM`으로 함께
멈춥니다(`/restart`는 소유 서버를 유지합니다). 상주 서버에서 Keeper를 멈추려면 `masc_keeper_down`을 사용하세요.

## 한계

- **대시보드는 실험 단계입니다.** 일부 조작은 [터미널 UI](docs/TUI-GUIDE.md)에서만 지원합니다.
- **신뢰할 수 있는 로컬 환경이 전제입니다.** 실행 승인과 샌드박스는 특정 행동을 제한합니다.
  모든 상황에서 무인 실행의 안전을 보장하지 않습니다. 루프백 기본값으로 원격 운영까지 보장하지 않습니다.
- **동시 편집은 충돌할 수 있습니다.** 공유하는 담당 정보와 기록이 저장소 쓰기를
  직렬화하지는 않습니다. 동시 변경에는 별도 worktree를 사용하세요.
- **모델 전환과 서버 장애 복구는 별개입니다.** 작업 공간은 한 프로세스가 담당합니다.
  클러스터 구성이나 서비스 가용성은 보장하지 않습니다.
- **백엔드마다 지원 범위가 다릅니다.** microVM이나 SSH를 선택하기 전에
  [샌드박스 안내](docs/INSTALL.ko.md)를 확인하세요. 도구와 인증은 실제 실행 환경에 있어야 합니다.
- **연속 동작에는 증거가 필요합니다.** 설치나 한 턴의 성공이 몇 시간 동안의 협업을
  증명하지는 않습니다. [로드맵](docs/RELIABLE-CHANGE-ROADMAP.md)과
  [릴리스 증거 기준](docs/RELEASE-EVIDENCE.md)을 참고하세요.

## 문서 안내

| 하고 싶은 일 | 읽을 문서 |
|---|---|
| 설치, 업그레이드, 작업 공간 복구 | [설치 가이드](docs/INSTALL.ko.md) |
| 대시보드·TUI·MCP 클라이언트에 로그인하기 | [로그인하기](docs/guides/sign-in.ko.md) |
| 다른 사람이 로그인해 자기 구독으로 Keeper 실행하기 | [계정 서버 설정](docs/guides/account-server-setup.md) · [초대](docs/guides/account-server-invitations.md) · [개인 MCP](docs/guides/account-server-mcp.md) |
| 터미널 인터페이스 익히기 | [TUI 가이드](docs/TUI-GUIDE.md) |
| 내 에이전트 연결하기 | [MCP 템플릿](docs/MCP-TEMPLATE.md) |
| Keeper 설정과 운영 | [Keeper 매뉴얼](docs/KEEPER-USER-MANUAL.ko.md) · [파일 모델](docs/KEEPER-FILE-MODEL.md) |
| 라디오 듣기와 방송 원고 검수 | [MASC 라디오 설명서](addons/radio/README.ko.md) · [검수자 연결](addons/radio/README.ko.md#검수자-연결) |
| 이벤트 연결하기 | [패치베이 실습](docs/guides/patchbay-walkthrough.md) · [웹훅](docs/guides/lane-webhooks.md) |
| 외부 서비스 연결하기 | [Keeper 외부 계정](docs/KEEPER-IDENTITY-MANUAL.md) |
| 절차와 스킬 추가하기 | [스킬](docs/SKILLS.md) |
| 실행 설정과 프롬프트 이해하기 | [설정](docs/spec/14-configuration.md) · [환경변수](docs/ENV-CONTRACT.md) · [프롬프트 맵](docs/PROMPT-MAP.md) |
| 설계와 다음 단계 살펴보기 | [명세](docs/spec/SPEC-INDEX.md) · [로드맵](ROADMAP.md) |
| 조사·검증 자료·보고서·실행 산출물 구분하기 | [저장 위치 안내](docs/guides/WORKSPACE-STORAGE.ko.md) |
| 변경에 기여하기 | [기여 안내](CONTRIBUTING.md) · [기여 절차](docs/guides/CONTRIBUTOR-WORKFLOW.ko.md) · [에이전트 지침](AGENTS.md) |

## 라이선스

[MIT](LICENSE). 포함된 폰트와 재사용한 자료에는 별도의
[서드파티 고지](THIRD-PARTY-LICENSES.md)가 있습니다.
