---
rfc: "a-radio-script-is-judged-in-the-patchbay-and-the-station-records-and-airs-it"
title: "라디오 대본은 Patchbay 에서 판정을 받고, 방송국은 녹음하고 내보낸다"
status: Draft
created: 2026-12-31
updated: 2026-12-31
author: jeong-sik
related: ["the-operator-quiz-runs-on-patchbay-cables-and-only-the-operator-reads-its-answers", "the-radio-station-core-runs-in-ocaml-on-a-rocq-proved-channel-state", "every-add-on-worker-runs-in-ocaml-and-calls-the-extracted-proofs", "a-patch-cable-connects-named-jacks-across-modules"]
---

# RFC: 라디오 대본은 Patchbay 에서 판정을 받고, 방송국은 녹음하고 내보낸다

## 0. 요약

- 방송국은 장치다. 시계, 녹음, 대기열을 맡고 OCaml 로 만든다.
- 대본은 내용물이다. 대본이 판정을 받고 기다리는 일은 패치가 맡는다.
- masc 는 라디오를 모른다. 라디오를 빼도 masc 와 다른 패치는 그대로 돈다.
- 판정에 쓸 부품은 대부분 있다. Add-on 이 형식이 정해진 답을 요청하고 호스트가 기다려 주는 exact output 이다. 빠진 것은 그 요청을 패치로 내보내는 잭(`out.exact:<출력>`)이다. 이 잭은 퀴즈 RFC 의 C4 가 이미 설계했다. 라디오는 두 번째로 쓰는 곳이다.
- 심의(panel)도 이 요청에 답할 수 있게 한다. 여러 모델이 대본을 읽고 답 하나를 내는 검수를 케이블로 짤 수 있다.
- 이 구조 위에서 다음 프로그램의 여는 말을 방송 전에 판정받고 녹음해 둔다. 프로그램이 시작하면 바로 나간다.

## 1. 지금 모습

기준은 `origin/main` `4fc7278814d` 다.

| 하는 일 | 지금 어디서 하나 |
|---|---|
| 「검수할 대본이 있다」 알림 | 케이블. `out.script_review` 에서 검수 Keeper 의 받은함으로 간다 |
| 판정 | 검수 Keeper 가 라디오 도구 `radio_script_review` 를 부른다. 케이블을 지나지 않는다 |
| 판정 기다리기, 다시 묻기, 고쳐쓰기 상태 | 라디오 DB. `addons/radio/script_desk.py` |
| 「고쳐 주세요」 알림 | 케이블. `out.script-<진행자>` 에서 진행자의 받은함으로 간다 |

- 패치는 알림만 나른다. 누가 판정하고 얼마나 기다리는지는 패치에 보이지 않는다. 검수자를 심의로 바꾸려면 라디오 코드를 고쳐야 한다.
- 첫 대본은 프로그램이 시작한 뒤에만 낼 수 있다. 대본이 그때 방송 중인 프로그램에 묶이기 때문이다(`script_desk.py` 의 `submit`). 그래서 진행자의 첫 말은 방송국이 고른 곡 뒤에 나간다.

## 2. 누가 무엇을 맡나

```mermaid
flowchart LR
  host["진행자 Keeper"] -->|대본| desk["방송국<br/>(Add-on)"]
  desk -->|"out.exact:script_verdict"| judge["패치의 판정<br/>walk 또는 심의"]
  judge -.->|"호스트가 답을 읽어 돌려줌"| desk
  desk -->|"고칠 것: out.script-진행자"| host
  desk -->|"통과: 녹음 → 대기열"| air["방송"]
```

| | 맡는 일 | 모르는 것 |
|---|---|---|
| 방송국 | 대본이 어느 프로그램 것인지, 녹음, 대기열, 정각에 내보내기 | 누가 어떻게 판정하는지 |
| 패치 | 누가 판정하는지, 지시문, 모델 순서, 고칠 것을 누구에게 보내는지 | 방송 시각과 대기열 |
| masc | 요청을 기록하고, 답의 형식을 확인하고, 재시작 뒤에도 이어서 기다리기 | 라디오 |

녹음이 끝난 여는 말이 정각까지 기다리는 것은 대기열의 일이다. 시계를 아는 방송국이 맡는다.

## 3. 판정 부품

### 3.1 요청과 답

라디오 패키지가 출력 하나를 선언한다.

```toml
[world]
exact_protocol = 1

[world.exact_outputs.script_verdict]
description = "방송에 낼 대본을 검수합니다."
schema = "schemas/script-verdict.json"
```

답은 셋 가운데 하나다. 지금 검수자가 고르는 판정과 같다.

| `verdict` | 뜻 | `note` |
|---|---|---|
| `approve` | 이 글 그대로 녹음한다 | 비워도 된다 |
| `revise` | 말을 고친다 | 고칠 곳을 적는다 |
| `reselect` | 곡을 바꾼다 | 까닭을 적는다 |

- 요청에는 판정에 필요한 재료를 모두 담는다. 대본, 프로그램, 곡 자료, 최근에 나간 말, 앞 판과 그 지적이다. 지금 검수자는 이것을 `radio_scripts` 로 읽는다. 패치의 판정은 라디오 도구를 부르지 않는다.
- 요청 하나는 대본의 판 하나다. 고쳐 쓴 대본은 새 요청이다.
- 방송국은 답을 자기 기록에 쓴 뒤에 `accepted: true` 로 답한다. 이 규약은 지금 있다(`docs/guides/lane-addon-toml.md` 「host 에게 요청하기」).

### 3.2 잭: 퀴즈 RFC 의 C4 를 쓴다

퀴즈 RFC §3.4 C4 는 `runtime.toml` 에 표가 없는 출력의 요청을 `out.exact:<출력>` 으로 울린다. 패치의 walk 가 답하면 호스트가 그 영수증을 읽는다. 답이 스키마에 맞으면 요청의 결과로 적는다. 라디오에 맞춰 바꿀 것은 없다. 아직 구현되지 않았다.

운영자가 긋는 배선의 예다. `editor` 와 `host-a` 는 자리 이름이다.

```toml
[patch]
name = "라디오 대본 검수"
enabled = false
operator_authority = true

[[walks]]
id = "script-editor"
keeper = "editor"
tools = []
memory = "digest"
instructions = """
대본이 이 프로그램에 맞는지, 소리 내어 읽기 좋은지, 자료와 다른 말이 없는지 본다.
요청에 적힌 스키마에 맞는 JSON 하나만 답한다.
"""

[[cables]]
id = "script-to-editor"
from = "addon:radio/radio.out.exact:script_verdict"
to = "walk:script-editor.in.run"

[[cables]]
id = "changes-to-host"
from = "addon:radio/radio.out.script-host-a"
to = "keeper:host-a.in.inbox"
wake = "now"
```

walk 는 검수 Keeper 의 말투와 지시문, 기억 요약을 빌린다. 그 Keeper 의 턴은 열지 않는다. 그래서 검수가 그 Keeper 의 다른 일에 밀리지 않는다.

### 3.3 심의도 답한다

기존 심의로 되는 것과 안 되는 것을 코드에서 확인했다.

| 필요한 것 | 심의 |
|---|---|
| 요청 글 읽기 | C4a 가 넣는다. walk 와 심의가 같은 함수로 읽는다 |
| 여러 모델의 답을 모아 하나로 쓰기 | 된다 |
| 재시작해도 끝을 잃지 않기 | 된다. 돌던 심의는 `out.degraded` 로 끝난다 |
| 승인과 반려를 가르기 | 안 된다. 끝 잭은 `out.settled` 와 `out.degraded` 둘이고, 답은 자유 글이다 |
| 답을 Add-on 으로 돌려주기 | 안 된다. 심의에서 같은 Add-on 의 동작으로 케이블을 이으면 저장이 거절된다. Keeper 턴이 없는 고리다(`Turnless_async_cycle`) |

C4 의 방식이 뒤의 둘을 함께 푼다. 호스트가 심의의 영수증을 읽고, 고른 출력의 글이 스키마에 맞는지 확인해 결과로 적는다. 승인인지 반려인지는 스키마 안의 값이 정한다. 돌아오는 케이블이 없으니 고리도 없다.

- 퀴즈 RFC 는 심의가 채우지 않는다고 정했다. 심의의 답이 자유 글이기 때문이다. walk 의 답도 글이고, 호스트가 스키마로 확인한다. 같은 확인을 심의의 답에도 쓴다. 심의가 JSON 을 약속할 필요는 없다.
- 심의의 새 잭과 새 역할은 만들지 않는다.
- 형식에 맞지 않는 답과 `out.degraded` 는 C4d 의 「답이 없는 끝」으로 읽는다. 다시 물을지는 같은 규칙이 정한다.
- 이 결정이 병합되면 퀴즈 RFC 의 「Fusion 은 채우지 않는다」 절을 같은 PR 에서 고친다.

### 3.4 만들지 않는 것

- 라디오 전용 판정 모듈이나 잭
- Keeper 가 판정을 울리는 새 도구. walk 가 검수 Keeper 의 지시문과 기억을 빌려 같은 일을 한다. 모자라면 그때 더한다.
- 심의에서 Add-on 동작으로 가는 고리의 예외

## 4. 방송국

`lib/radio_store` 와 `proofs/radio_scripts`, `proofs/radio_clock` 을 고친다. Python `addons/radio` 에는 넣지 않는다.

- 대본은 프로그램 하나에 속한다. 지금 방송 중인 프로그램이거나 다음 프로그램이다. 다음 프로그램의 여는 말은 그 프로그램이 시작하는 시각으로 이름을 정한다. 그래서 시작 전과 뒤의 이름이 같다.
- 대본의 상태는 다음과 같다. 「다음 프로그램」 칸이 새로 생긴다.

| 상태 | 지금 프로그램의 대본 | 다음 프로그램의 여는 말 |
|---|---|---|
| 판정을 기다림 | 진행자의 순서를 잡는다 | 잡지 않는다. 고른 곡만 예약한다 |
| 고칠 것이 있음 | 진행자에게 알린다 | 진행자에게 알린다 |
| 통과 | 녹음해서 대기열에 넣는다 | 녹음해서 들고 있는다 |
| 녹음됨 | — | 시작하면 대기열 맨 앞에 넣는다 |
| 철회 | 프로그램이 끝나거나 바뀜 | 편성이나 진행자가 바뀜 |

- 여는 말은 프로그램마다 하나다. 시작할 때까지 답이 없으면 보통 대본이 된다.
- 시작하는 순간의 규칙을 시계에 더한다. 녹음된 여는 말이 있으면 방송국은 곡을 고르지 않는다. 예약된 정각 안내와 시작 음악은 그대로 먼저 나간다. 이 규칙이 없으면 같은 틱에 방송국 곡이 먼저 시작된다.
- 다시 켜지면 승인은 남고 녹음만 다시 한다.

Rocq 로 증명할 것:

1. 답이 `approve` 가 아닌 판은 녹음하지 않는다.
2. 다음 프로그램의 대본은 시작 전에 대기열에 들어가지 않는다.
3. 다음 프로그램의 대본은 지금 진행자의 순서와 알림을 바꾸지 않는다.
4. 녹음된 여는 말이 있는 시작에서는 방송국이 곡을 고르지 않는다.

## 5. 라디오를 빼도 masc 는 돈다

- 이 RFC 가 masc 에 더하는 것에는 라디오 이름이 없다. `out.exact` 와 심의가 답하는 길은 exact output 을 선언한 모든 Add-on 이 쓴다.
- 라디오를 빼면 라디오 잭에서 나가는 케이블만 울리지 않는다. 3층의 시험이 이것을 확인한다. 라디오 설치 없이 서버를 띄우고, 라디오 잭을 부르는 패치와 다른 패치를 함께 켠다. 다른 패치의 사건이 그대로 전달돼야 한다.
- 지금 본체에는 라디오만 아는 코드가 있다. 이 RFC 는 늘리지 않는다. 빼내는 일은 따로 한다.

| 자리 | 하는 일 |
|---|---|
| `lib/keeper_fork/keeper_fork_radio.ml`, `lib/server/server_keeper_fork_radio.ml` | 패널 초대를 받은 Keeper 의 갈래를 연다. 라디오 도구 이름을 안다 |
| `lib/lane_addon/lane_addon_radio_source.ml` | 라디오 워커에게 소스 판을 알려 준다 |
| `lib/patchbay_keeper_delivery.ml` | 라디오 패널 초대를 줄 없이 받는 경우를 가른다 |
| `dashboard/src/workspaces/runtime/addon-radio-*`, `radio-voice*` | 라디오 설정 화면 |

## 6. 층

| 층 | 하는 일 | 확인 |
|---|---|---|
| 1 | 퀴즈 RFC 의 C4a~C4e. `out.exact` 와 walk 의 답 | 그 RFC 의 시험 |
| 2 | 심의의 답도 결과로 적는다 | 맞는 답, 틀린 형식, `degraded`, 재시작 네 경우에 요청의 결과가 하나만 남는다 |
| 3 | 라디오의 대본 저장소가 `script_verdict` 를 요청한다. 검수 패치 템플릿과 라디오를 뺀 시험을 넣는다 | 대본 하나가 요청, 답, 녹음까지 가고 고쳐쓰기가 새 요청이 된다 |
| 4 | 다음 프로그램의 여는 말(§4) | 시작 틱에 여는 말이 먼저 나간다. 지금 진행자의 순서가 그대로다 |
| 5 | 방송을 OCaml 워커로 넘길 때 `radio_script_review` 도구와 `out.script_review` 잭을 지운다 | 라디오 RFC §6 의 전환 |

1층과 2층은 라디오를 기다리지 않는다. 퀴즈가 먼저 쓴다.

## 7. 대가

- 방송에서 쓰는 때는 OCaml 워커가 방송을 맡은 뒤다. 그 전까지 첫 말은 지금처럼 시작한 뒤에 나온다.
- 요청에 재료를 모두 담으므로 판정 한 번의 글이 길어진다. 대신 검수자가 도구를 여러 번 부르지 않는다.
- 검수 Keeper 의 턴에 검수 기록이 남지 않는다. 판정과 그 까닭은 요청 기록과 대본의 판에 남는다.
- 대본을 쓴 Keeper 를 검수 walk 의 주인으로 고를 수 있다. 지금은 라디오가 자기 검수를 거절한다. 패치에서는 배선을 짜는 사람이 고른다.
- 뉴스와 패널이 미리 준비한 답도 지금 같은 검수를 지난다. 3층은 진행자 대본부터 옮기고, 5층 전에 나머지를 같은 출력으로 옮긴다.
