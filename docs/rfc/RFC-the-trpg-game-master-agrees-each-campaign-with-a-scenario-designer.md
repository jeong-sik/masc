---
rfc: "the-trpg-game-master-agrees-each-campaign-with-a-scenario-designer"
title: "TRPG 겜마는 다음 캠페인의 이야기와 난이도를 시나리오 설계자와 정한다"
status: Draft
created: 2026-12-19
updated: 2026-12-19
author: claude
supersedes: []
superseded_by: null
related: ["a-trpg-table-plays-campaign-after-campaign-and-tallies-each-one", "a-trpg-scene-offers-choices-and-the-add-on-keeps-their-stakes", "a-trpg-campaign-picks-a-ruleset-and-the-game-master-draws-each-scene"]
---

# RFC: TRPG 겜마는 다음 캠페인의 이야기와 난이도를 시나리오 설계자와 정한다

## 0. 요약

결산 RFC(`a-trpg-table-plays-campaign-after-campaign-and-tallies-each-one`)가 들어가면 TRPG Add-on(`trpg-table`)은 캠페인이 끝날 때 결산을 남긴다.
그다음 겜마(게임 진행을 맡는 game master Keeper)가 다음 캠페인을 연다.
그런데 다음 캠페인이 얼마나 어려울지는 룰셋 파일이 정한다.
같은 룰셋이면 매번 목표 칸 길이도, 난이도 범위도 같다.
파티가 쉽게 이겼든 크게 졌든 다음 판은 같다.

이 RFC 는 시나리오 설계자를 둔다.

- 설계자는 Patchbay 그룹 `trpg-designer` 에 든 Keeper 다.
- 캠페인이 끝나면 설계자가 결산을 읽는다. 그리고 다음 캠페인의 전제, 목표, 난이도를 제안한다(`trpg_design`).
- 겜마는 제안을 읽고 그대로 연다(`trpg_open` 의 `design`).
- 겜마가 어긋난 곳을 짚을 수 있으면 메모로 남긴다(`trpg_design_note`). 어긋난 곳은 둘 중 하나다. 제안의 난이도가 끝난 캠페인의 결산과 맞지 않거나, 제안의 난이도가 제안 자신의 전제·목표와 맞지 않는 곳이다. 메모를 받은 설계자는 다시 제안한다.
- 난이도는 룰셋을 좁히는 값이다. 세 칸(목표, 위험, 머뭇거림)의 길이와 판정 난이도, 선택지가 올리는 칸, 실패가 깎는 HP 의 범위를 룰셋 안에서 고른다.
- 얼마나 어렵게 할지는 설계자가 판단한다. TRPG Add-on 은 제안이 룰셋 안에 있는지만 본다.
- 좁힌 룰셋도 선택지 RFC 의 가정을 모두 지킨다. 그래서 R1~R6 이 설계한 캠페인마다 그대로 맞는다. 이것은 Rocq 정리로 둔다.

코어(`lib/`·`bin/`·대시보드)는 바뀌지 않는다.
바뀌는 곳은 `addons/trpg-table/`, 프리셋 `config/patch-templates/preset-trpg-table/`, 안내서 `docs/guides/trpg-table.md`, `proofs/trpg_rules/`, `proofs/trpg_campaigns/`, `scripts/ci/` 다.

## 1. 지금

### 1.1 누가 무엇을 정하나

- 프리셋의 케이블은 둘이다(`config/patch-templates/preset-trpg-table/patch.toml:11-25`). 그룹 지시문은 `groups/trpg-gm.toml`, `groups/trpg-party.toml` 에 있다. 장면이 나오면 파티가 깨고, 파티가 모두 쉬면 겜마가 깬다.
- 결산 RFC §5.3 은 케이블 `campaigns-to-gm` 을 더한다. 캠페인이 끝나 `opens_next` 가 참이면, 겜마가 결산을 읽고 다음 판을 연다(결산 RFC §5.4).
- 캠페인은 룰셋 하나로 열린다. 첫 줄 `campaign_opened` 가 그 룰셋을 통째로 담는다(`addons/trpg-table/events.py:20-29`, `:245`). 기록을 읽을 때도, 패키지가 거절할 룰셋이면 읽지 않는다(`events.py:296-303`).
- 열기는 룰셋을 이름으로만 고른다(`addons/trpg-table/server.py:149-152`, `flow.py:125-126`). 룰셋 안의 숫자를 캠페인마다 바꾸는 길은 없다.

### 1.2 난이도가 닿는 곳

룰셋의 숫자가 이미 캠페인 하나의 판을 정한다.

- 낭독 요청은 그 캠페인 룰셋으로 좁힌 스키마를 싣는다. 호스트는 답을 그 스키마로 검사한다(`addons/trpg-table/scenes.py:70`, `narrate.py:126`).
- 프롬프트에 적히는 난이도와 HP 범위도 그 룰셋에서 온다(`narrate.py:29-35`). 답의 `dc` 가 룰셋 범위 밖이면 거절한다(`narrate.py:153-154`).
- 선택지 RFC 가 들어가면 두 칸의 길이와 선택지의 `gain`·`danger`·`hp_delta` 범위도 룰셋이 정한다(선택지 RFC §4.1).

그래서 캠페인을 열 때 룰셋을 좁혀 기록에 담으면, 낭독과 결과 계산이 그 좁힌 값을 따른다.
낭독, 결과 계산, 화면은 고칠 곳이 없다.

### 1.3 Keeper 둘이 서로를 깨우는 길

- Add-on 출력이 바뀌면 Patchbay 신호가 나간다. 그 신호에는 누가 바꿨는지가 없다(`lib/patchbay/patchbay_producer.ml:335-347`, `actor = None`).
- 그래서 케이블의 `exclude_actor`(`lib/patchbay/patchbay_engine.ml:364-366`)로 「자기가 쓴 것에 자기가 깨지 않기」를 할 수 없다.
- 호스트는 `observed_at` 말고 행의 모든 칸을 견줘 바뀐 출력을 고른다(`lib/lane_addon/lane_addon_types.ml:282-297`). 칸 하나만 달라져도 그 출력이 울린다.
- 출력 하나에 두 그룹을 이으면, 설계자의 제안이 설계자 자신도 깨운다. 그래서 제안과 메모는 출력을 따로 두고, 어느 칸을 어느 행에 둘지 정한다(§4.2).

## 2. 다음 판을 누가 만드나

결산 RFC 의 `then` 은 `next` 와 `stop` 이다(결산 RFC §3.1).
여기에 `design` 을 더한다.

| `then` | 끝난 뒤 |
|---|---|
| `next` | 겜마가 결산을 읽고 직접 연다. 결산 RFC 그대로다 |
| `design` | 설계자가 제안하고, 겜마가 그 제안으로 연다 |
| `stop` | 아무도 열지 않는다 |

- `opens_next` 는 `next` 와 `design` 에서 같다. 끝났고 `Broken` 이 아니면 참이다(결산 RFC §5.2).
- 새 사실 `designs_next` 는 `then` 이 `design` 이고 `opens_next` 가 참일 때만 참이다. `trpg_table` 답과 `trpg/campaigns` 행에 싣는다.
- 겜마와 설계자는 이 사실로 판단한다. 어느 케이블로 깼는지로 판단하지 않는다. 결산 RFC §5.2 와 같은 까닭이다.
- `then = design` 이어도 `campaigns-to-gm` 은 겜마를 깨운다. 겜마 지시문(§4.3)이 `designs_next` 를 보고 그때는 직접 열지 않는다. 케이블을 빼서 막지 않는다. 케이블 모양은 기록에 남지 않지만 `then` 은 남기 때문이다.
- 운영자는 진행 중에 **Then** 동작으로 `design` 을 고를 수 있다.
- 끝난 캠페인의 `then` 은 바꿀 수 없다. 끝난 캠페인은 새 캠페인 열기 말고 어떤 요청도 받지 않는다(결산 RFC §6.2 C3, `proofs/trpg_campaigns/TrpgCampaignsLaws.v:100-105`). 그래서 끝난 뒤에 설계를 그만두는 길은 열기뿐이다.
- 설계자 그룹에 Keeper 가 없거나 설계자가 다시 제안하지 않으면, 판은 「설계 기다림」에 머문다(§4.5).

## 3. 제안

### 3.1 `trpg_design`

설계자가 부르는 도구다.

| 입력 | 뜻 |
|---|---|
| `premise` | 다음 캠페인의 전제. 한 줄 이상 |
| `goal` | 다음 캠페인의 목표. 한 줄(결산 RFC §3.1) |
| `ruleset` | 좁힐 룰셋의 이름 |
| `difficulty` | §3.2 |
| `reason` | 왜 이 난이도인가. 한 줄 |

- `ruleset` 은 패키지에 든 룰셋 파일의 이름이다. 다섯 입력 모두 빠질 수 없다.
  - 직접 열기는 `ruleset` 이 없으면 기본 룰셋으로 연다. 제안은 그러지 않는다. 설계자가 룰셋을 빼먹으면 다음 판이 아무도 고르지 않은 룰셋으로 바뀌기 때문이다. 설계자는 끝난 캠페인의 룰셋을 넣고, 바꿀 때만 다른 이름을 넣는다.
  - 좁히기는 늘 패키지 파일에서 시작한다. 끝난 캠페인의 기록에 담긴 좁힌 룰셋에서 시작하지 않는다. 기록에서 시작하면 난이도가 좁아지기만 하고 다시 넓어질 수 없다.
- 답은 제안 id 다. id 는 `<캠페인 번호>-<그 번호의 제안 순번>` 이다. 예: `4-2` 는 4번 캠페인을 위한 두 번째 제안이다. 기록에서 셀 수 있으므로 무작위 값이 아니다.
- 누가 불렀는지는 호스트가 알려 주는 Keeper 이름으로 적는다. 부를 수 있는 Keeper 를 고르는 목록은 두지 않는다. 누가 부를지는 그룹 지시문이 말한다.

### 3.2 난이도

```json
"difficulty": {
  "tracks": {"goal": 4, "danger": 6, "idle": 1},
  "dc": {"low": 10, "high": 15},
  "option": {"gain": {"low": 1, "high": 1}, "danger": {"low": 1, "high": 2}},
  "scene_hp": {"low": -6, "high": 0}
}
```

- 모든 키가 있어야 한다. 모르는 키는 거절한다.
- TRPG Add-on 이 검사하는 것은 「룰셋 안」 하나다.
  - `tracks` 의 세 값은 1 이상, 그 룰셋의 값 이하
  - `dc`, `option.gain`, `option.danger`, `scene_hp` 는 위아래가 뒤집히지 않고, 그 룰셋의 범위 안
- 「룰셋 안」이면 선택지 RFC 의 하한(A7~A9)과 「HP 변화는 회복하지 않는다」(A5)가 저절로 지켜진다. 범위 안의 범위는 바깥 범위의 하한 아래로도, 상한 위로도 가지 않기 때문이다. 이것을 정리로 둔다(§6.1, D1).
- `dc` 는 Rocq 모델에 없다(`proofs/trpg_rules/TrpgRulesLaws.v:28`). 그 범위를 읽는 법칙이 없기 때문이다.
  - `dc` 범위를 쓰는 곳은 넷이다. 낭독 스키마(`scenes.py:70`), 낭독 프롬프트(`narrate.py:29-35`), 낭독 답 검사(`narrate.py:153-154`), 기록 읽기(`events.py:303`)다. 넷 다 Python 이다.
  - 그래서 `dc` 의 「룰셋 안」 검사는 Python 만 한다.
- 쉬운지 어려운지는 TRPG Add-on 이 판단하지 않는다. 승률이나 점수로 난이도를 고르는 공식은 코드에 두지 않는다. 설계자가 결산을 읽고 정한다.

### 3.3 받기와 거절

- 제안은 「다음에 열릴 번호」를 위한 것이다. `Empty` 이면 1, `Playing n` 이나 `Over n` 이면 n+1 이다.
- 진행 중인 캠페인이 있어도 제안을 받는다. n+1 번을 위한 제안은 n 번 캠페인의 룰셋을 건드리지 않는다. 낡은 제안은 열 때 다시 검사해 거절한다(§4.4).
- 이런 제안은 거절하고, 거절문에 어긴 칸의 이름을 적는다.
  - 룰셋 밖의 난이도
  - 패키지에 없는 룰셋 이름
  - 빈 전제, 빈 목표, 빈 이유
- 같은 번호에 제안이 여럿이어도 된다. 앞 제안은 지워지지 않는다.

## 4. 협의

### 4.1 메모: `trpg_design_note`

겜마가 부르는 도구다.

| 입력 | 뜻 |
|---|---|
| `proposal` | 제안 id |
| `note` | 제안이 무엇과 어긋나는가. 한 줄 이상 |

- 다음에 열릴 번호의 최신 제안에만 메모를 남길 수 있다. 지난 번호의 제안이나, 뒤에 다른 제안이 온 제안이면 거절한다.
  - 제안과 메모는 따로 보인다. 그래서 옛 제안에 단 메모는 새 제안보다 앞인지 뒤인지 답에서 가릴 수 없다.
  - 최신 제안에만 메모하면 「최신 메모가 최신 제안을 가리킨다」와 「최신 메모가 최신 제안보다 뒤다」가 같다. 지시문 두 곳(§4.3)이 이 뜻으로 읽는다.
- 메모는 요청이다. 설계자에게 답할 의무를 만들지 않는다. 설계자가 다시 제안하지 않아도 TRPG Add-on 은 기다리지 않는다.
- TRPG Add-on 은 언제든 열기를 받는다. 다만 겜마 지시문은 자기 메모가 최신이면 열지 않는다(§4.3). 그 사이에 아무 행도 바뀌지 않으면 판은 「설계 기다림」에 머문다(§4.5).

### 4.2 출력, 행, 케이블

```toml
# 다음 번호의 최신 제안이 바뀔 때 바뀐다. 겜마를 깨운다.
[world.outputs.design]
lanes = ["trpg/design"]

# 다음 번호의 최신 메모가 바뀔 때 바뀐다. 설계자를 깨운다.
[world.outputs.design_notes]
lanes = ["trpg/design-notes"]
```

두 행이 담는 것:

| 행 | 담는 것 | 없을 때 |
|---|---|---|
| `trpg/design` | 다음 번호, 최신 제안의 id·누가·목표·룰셋·난이도·이유 | 다음 번호에 제안이 없으면 행이 없다 |
| `trpg/design-notes` | 다음 번호, 최신 메모의 제안 id·누가·메모, 그 번호의 메모 수 | 다음 번호에 메모가 없으면 행이 없다 |

- 메모 수는 `trpg/design-notes` 에만 둔다. `trpg/design` 에 두면 겜마의 메모가 그 행을 바꿔 겜마 자신을 깨운다(§1.3).
- 진행 중인 n 번 캠페인 동안 두 행은 n+1 번의 것이다. 보통은 제안이 없으니 행도 없다.
- 열면 다음 번호가 바뀌어 두 행이 사라진다. 여는 쓰기는 `trpg/campaigns` 행도 바꾼다(결산 RFC §5.4).
  - 그래서 겜마는 `design-to-gm` 과 `campaigns-to-gm` 으로 두 번 깰 수 있다. 설계자도 `notes-to-designer` 와 `campaigns-to-designer` 로 두 번 깰 수 있다.
  - 겜마의 깨움은 진행 중인 캠페인을 보고 지시문 2번에서 끝난다. 설계자의 깨움은 `designs_next` 가 거짓이라 끝난다. 몇 번 깨도 아무것도 쓰지 않는다.
- 그 밖의 쓰기에서는 Keeper 가 자기 쓰기에 깨지 않는다.

프리셋에 그룹 하나와 케이블 셋을 더한다.

| 케이블 | 보내는 곳 | 받는 곳 |
|---|---|---|
| `campaigns-to-designer` | `addon:trpg-table/trpg-table.out.campaigns` | `group:trpg-designer.in.dispatch_one` |
| `design-to-gm` | `addon:trpg-table/trpg-table.out.design` | `group:trpg-gm.in.dispatch_one` |
| `notes-to-designer` | `addon:trpg-table/trpg-table.out.design_notes` | `group:trpg-designer.in.dispatch_one` |

- 결산 RFC 의 `campaigns-to-gm` 은 그대로 둔다.
- 설계자 그룹에 Keeper 가 없으면 두 케이블은 아무도 깨우지 않는다. 다른 케이블과 겜마의 일은 그대로 돈다.

### 4.3 지시문

설계자 그룹 `trpg-designer` 의 지시문:

1. `trpg_table` 을 부른다.
2. `designs_next` 가 거짓이면 아무것도 하지 않는다.
3. 다음 번호에 제안이 없거나, 최신 메모가 최신 제안보다 뒤면, 결산과 메모를 읽고 `trpg_design` 을 한 번 부른다.
4. 그 밖이면 아무것도 하지 않는다. 겜마의 답을 기다리는 것은 일이 아니다.

결산 RFC §5.4 의 겜마 지시문 3번을 이렇게 바꾼다.

3. `opens_next` 가 참이면:
   - `designs_next` 가 거짓이면, 결산을 읽고 전제와 목표를 정해 `trpg_open` 을 한 번 부른다. 결산 RFC 그대로다.
   - `designs_next` 가 참이고 다음 번호에 제안이 없으면, 이번 깨움에서는 열지 않는다.
   - `designs_next` 가 참이고 자기의 최신 메모가 최신 제안보다 뒤면, 아무것도 하지 않는다. 설계자 지시문 3번과 짝이다. 이 상태가 길어지는 경우는 §4.5 다.
   - 그 밖이면 최신 제안을 읽는다. 어긋난 곳을 짚을 수 있을 때만 `trpg_design_note` 를 부르고, 메모에 그곳을 적는다.
     - 제안의 난이도가 끝난 캠페인의 결산과 맞지 않는 곳
     - 제안의 난이도가 제안 자신의 전제·목표와 맞지 않는 곳
   - 짚을 곳이 없으면 `trpg_open` 에 `design` 으로 그 제안 id 를 넣어 연다.
   - `design` 으로 열 때는 `premise`·`goal`·`ruleset` 을 넣지 않는다. 셋은 제안에서 온다(§4.4).
   - `then`·`theme`·`language` 는 끝난 캠페인 것을 그대로 넘긴다. 결산 RFC §5.4 3번과 같다. `then` 을 빼면 `stop` 으로 열려, 설계로 연 판 하나 뒤에 사슬이 끊긴다.

- 메모와 제안이 오간 횟수로 그만두지 않는다. 그만두는 것은 짚을 곳이 없을 때다. 메모 수는 화면과 행에 보이기만 한다.

### 4.4 `trpg_open` 의 `design`

`trpg_open` 은 두 갈래로 부른다.

| 갈래 | 꼭 있는 것 | 있어도 되는 것 |
|---|---|---|
| 제안으로 열기 | `design`, `language` | `theme`, `then` |
| 직접 열기 | `premise`, `goal`, `language` | `then`, `ruleset`, `theme` |

- 직접 열기 갈래는 결산 RFC 층 2 의 입력 그대로다.
- `then` 은 `next`·`stop`·`design` 이다. 두 갈래 모두 없으면 `stop` 이다.
- 제안으로 열기 갈래에서 전제, 목표, 룰셋은 제안에서 온다.
- 입력 스키마는 모든 필드를 맨 위 `properties` 에 두고, `required` 는 `language` 하나다. 갈래는 도구 설명에 적는다.
- 갈래를 가르는 것은 worker 다. 이런 호출은 거절하고, 거절문에 필드 이름을 적는다.
  - `design` 과 `premise`·`goal`·`ruleset` 중 하나를 같이 넣은 호출. 출처가 둘이 되기 때문이다.
  - `design` 이 없고 `premise`·`goal` 중 하나라도 빠진 호출
- 스키마에 두 갈래를 `oneOf` 로 적어도 그것은 읽는 쪽을 위한 힌트다. 그것으로 거절하는 곳은 없다.
  - 호스트가 `oneOf` 로 검사하는 것은 `lane_act` 의 action 스키마뿐이다(`lib/lane_addon/lane_addon_action.ml:67-79`).
  - Keeper 도구 입력은 manifest 가 `validate_input` 훅을 걸 때만 검사한다(`lib/lane_addon/lane_addon_tool_hooks.ml:21-41`). `addons/trpg-table/lane.toml` 은 훅을 걸지 않는다.
  - worker 의 검사(`addons/trpg-table/schemas.py:38-45`)는 맨 위 `required` 와 `properties` 만 읽는다.
  - Anthropic·OpenAI 백엔드는 맨 위 `oneOf` 를 떼고 보낸다(`packages/agent_core/lib/llm_provider/backend_anthropic.ml:632-680`, `backend_openai_serialize.ml:1220-1247`). 필드를 갈래 안에만 두면 겜마는 필드 없는 객체 스키마를 본다.
- 운영자의 Open 동작도 같은 두 갈래를 받고, 같은 worker 검사를 거친다.
- TRPG Add-on 은 열 때 다시 검사한다. 이런 경우 거절한다.
  - 제안이 이번에 열릴 번호의 것이 아니다.
  - 그사이 패키지 룰셋 파일이 바뀌어, 난이도가 그 룰셋 밖이 되었다.
- 열면 좁힌 룰셋을 `campaign_opened.ruleset` 에 통째로 담는다(`events.py:245`). 좁힌 룰셋의 이름은 바탕 룰셋 이름 그대로다.
- 여는 쓰기는 `campaign_opened` 바로 뒤에 `design_applied`(제안 id) 사건을 같이 쓴다. 결산과 다시 보기는 이 사건에서 어떤 제안으로 열렸는지 읽는다. 결산의 「룰셋」 칸(결산 RFC §4.1)은 이름과 함께 제안 id 를 보인다.
- 접기는 한 줄(한 번의 쓰기)씩 읽는다. 여는 쓰기는 한 줄에 `campaign_opened`, `design_applied`, `narration_requested` 를 차례로 쓴다. 그래서 규칙은 「첫 줄의 두 번째 사건」이다.
  - 접기(`table.opening`)는 `design_applied` 를 첫 줄의 두 번째 사건, 곧 같은 줄의 `campaign_opened` 바로 다음일 때만 받는다. 두 사건이 다른 줄에 있는 기록은 Add-on 이 쓰지 않으므로 거절한다.
  - 받으면 `Table` 의 칸 하나(연 제안 id)를 한 번 채운다.
  - 다른 자리에 오거나 두 번 오면 `LogError` 다.
- 이 검사를 접기에 두는 까닭이 있다. 결산 RFC 층 2 의 `request_of` 는 `campaign_opened` 로 시작하지 않는 쓰기를 모두 `Play` 로 읽고, `Playing` 은 `Play` 를 받는다. 그래서 늦게 오거나 거듭 온 `design_applied` 를 막을 수 있는 곳은 접기뿐이다.

### 4.5 설계 기다림

- 「설계 기다림」은 `designs_next` 가 참인데 판이 열리지 않은 채 아무 행도 바뀌지 않는 상태다. 이런 때 생긴다.
  - 설계자 그룹에 Keeper 가 없다.
  - 겜마의 메모가 최신인데, 설계자가 다시 제안하지 않는다.
  - 설계자의 `trpg_design` 이 거절되었다. 거절된 제안은 기록에 남지 않아 행이 바뀌지 않는다.
- 이때 어떤 케이블도 누구도 깨우지 않는다. 판은 `Over` 로 남는다.
- TRPG Add-on 은 화면의 다음 번호 자리와 `trpg_table` 답의 `design` 에 「설계 기다림」을 보인다.
  - Lane 행에는 싣지 않는다. 행의 칸이 바뀌면 그 출력의 케이블이 Keeper 를 깨운다(§1.3). 메모가 이 칸을 바꾸면 겜마가 자기 메모에 깬다.
- 나가는 길은 둘이다.
  - 운영자가 **Open** 을 누른다. 직접 열어도 되고, 남은 제안 id 로 열어도 된다.
  - 운영자가 겜마에게 말한다. 겜마는 운영자의 말을 받으면 `design` 없이 연다. 설계자에게 말해 다시 제안하게 해도 된다.
- 끝난 캠페인의 `then` 은 바꿀 수 없다(§2). 그래서 `then` 을 바꾸는 길은 출구가 아니다.
- Patchbay 의 고리 검사는 Keeper 가 고른 일(도구 호출 등)을 따라가지 않는다(`lib/patchbay/patchbay_loop.mli:18-19`). 그래서 호스트에는 겜마와 설계자의 주고받기를 끝내는 장치가 없다. 각 깨움은 제 턴에서 끝난다. 주고받기는 「짚을 곳이 있을 때만 메모한다」는 지시문 규칙으로만 끝난다.

## 5. 기록과 보이는 곳

### 5.1 기록

- 제안과 메모는 캠페인 폴더 밖의 기록 하나에 쓴다: `<state>/trpg-table/designs/log.jsonl`.
  - 캠페인 폴더에 두지 않는 까닭이 둘이다.
  - 결산 RFC §2.1 은 가장 큰 번호 폴더에 끝까지 쓰인 줄이 없으면 「아직 열리지 않음」으로 읽는다. n+1 번 폴더에 제안을 쓰면 그 규칙이 흔들린다.
  - 끝난 캠페인은 새 캠페인 말고 어떤 쓰기도 받지 않는다(결산 RFC §6.2 C3).
- 사건은 둘이다.
  - `design_proposed`: 번호, 순번, 누가, 언제, 전제, 목표, 룰셋 이름, 난이도, 이유
  - `design_noted`: 제안 id, 누가, 언제, 메모
- `records.Log` 를 그대로 쓴다. 한 번의 쓰기가 한 줄이다.
- 리더는 이런 줄을 거절한다.
  - 모르는 필드나 빠진 필드가 있는 줄
  - 없는 제안을 가리키는 메모, 그 번호의 최신 제안이 아닌 제안을 가리키는 메모
  - 번호나 순번이 1보다 작은 제안
- 제안 id 의 두 수는 각각 아홉 자리까지다. Python 은 4300 자리가 넘는 수를 읽지 못하고 예외를 낸다. 자리 수를 묶지 않으면 긴 id 하나가 worker 를 멈춘다.
- 거절하면 제안 도구와 `design` 열기만 멈추고, 캠페인 진행은 그대로 간다. 까닭은 화면과 도구 답에 보인다.

### 5.2 옛 기록과 운영에 올리기

- `designs/log.jsonl` 은 새 파일이다. 옛 꼴이 없다.
- 캠페인 기록에는 필수 키를 더하지 않는다. `design_applied` 는 제안으로 연 캠페인에만 있는 사건이다. 그 사건이 없는 기록은 제안 없이 연 캠페인이고, 지금까지의 모든 캠페인이 그렇다.
- 그래서 이 RFC 의 층은 `Fresh state required` 를 만들지 않는다. 새 worker 는 옛 기록을 그대로 읽는다. 결산 RFC 와 선택지 RFC 의 운영 올리기(선택지 RFC §7)를 기다리게 하지도 않는다. 그 둘이 먼저 운영에 올라가도 되고, 이 RFC 는 그 뒤에 따로 올라가도 된다.
- 알려진 한계: 옛 빌드로 되돌리면 그 빌드는 이 RFC 뒤에 쓴 캠페인 폴더를 거절한다.
  - 옛 빌드의 사건 리더는 모르는 kind 를 거절한다. 그래서 `design_applied` 가 든 폴더를 통째로 읽지 않는다.
  - 옛 빌드의 `then` 리더는 `design` 을 모른다. 그래서 `then = design` 으로 연 캠페인도 읽지 않는다.
  - 되돌림은 드물고 기록은 지워지지 않는다. 다시 올리면 그대로 읽힌다. 그래서 호환용 리더를 두지 않는다.

운영에 올리는 순서:

1. TRPG Add-on 패키지를 게시한다.
2. 운영의 `trpg-gm` 그룹 지시문을 §4.3 으로 바꾼다.
   - 템플릿을 다시 입혀도 워크스페이스에 이미 있는 그룹은 그대로 쓴다(`lib/patchbay_templates.mli:11-12`).
   - 그래서 지시문을 따로 바꾸지 않으면 겜마는 `then = design` 에서도 결산 RFC §5.4 의 3번대로 직접 연다.
3. 설계자 그룹 `trpg-designer` 를 더한다. 워크스페이스에 없는 그룹이라 템플릿이 새로 만든다.
4. 케이블 셋(`campaigns-to-designer`, `design-to-gm`, `notes-to-designer`, §4.2)을 운영 patch 에 더한다.
5. 설계자 그룹에 Keeper 하나를 넣는다. 넣지 않으면 `then = design` 인 판은 「설계 기다림」에서 멈춘다(§4.5).

- 설계자를 두지 않는 운영도 된다. `then` 을 `design` 으로 고르지 않으면 이 RFC 의 도구는 불리지 않는다.

### 5.3 보이는 곳

- `trpg_table` 답에 `design` 을 더한다. 담는 것:
  - 다음 번호와 `designs_next`
  - 「설계 기다림」인지(§4.5)
  - 바탕 룰셋에서 고를 수 있는 범위
  - 그 번호의 제안들과 메모들. 최근 것부터, 결산 RFC §4.3 의 상수로 자른다.
- Lane 행 `trpg/design`, `trpg/design-notes`(§4.2)를 readings 로 보인다. 코어를 고치지 않아도 Add-ons 탭에 나온다.
- 화면의 캠페인 카드에 그 캠페인을 연 제안의 난이도와 이유를 보인다. 다음 번호 자리에는 오간 제안과 메모가 보인다.

## 6. Rocq

### 6.1 룰셋 스위트 `proofs/trpg_rules/`

- `design` 레코드: `design_goal_track`, `design_danger_track`, `design_idle_track`, `design_option_gain`, `design_option_danger`, `design_scene_hp`.
  - 필드마다 `design_` 을 붙인다. Rocq 레코드 필드는 모듈 안에서 이름이 겹치면 안 되는데, 룰셋 레코드가 같은 이름을 이미 쓴다(`TrpgRulesLaws.v:40-45`). `design_within` 과 같은 까닭이다.
- `design_within d rs`: §3.2 의 검사. 이름이 `design_within` 인 까닭은 범위끼리의 `within` 이 이미 있기 때문이다(`TrpgRulesLaws.v:25`).
- `apply_design d rs`: 그 여섯 값을 바꾼 룰셋.

| 이름 | 법칙 |
|---|---|
| D1 | `kept_assumptions rs` 가 모두 참이고 `design_within d rs` 이면, `kept_assumptions (apply_design d rs)` 도 모두 참이다. 그래서 R1~R6 이 설계한 캠페인마다 맞는다 |
| D2 | `design_within d rs` 이면, 설계한 캠페인의 길이 상한 `goal + danger - 1`(R3)은 바탕 룰셋의 상한을 넘지 않는다 |

- 새 버그 모델은 두지 않는다. `design_within` 을 어긴 설계가 만드는 룰셋은 `TrpgRulesLaws.v` 에 이미 있는 버그 모델이 보인다.
  - 목표 칸이 0 인 룰셋: `goalless` 가 A9 가 거짓임을 보인다.
  - 장면이 HP 를 회복시키는 룰셋: `healing_scene` 이 A5 가 거짓임을 보인다.
  - 선택지 `gain` 하한이 0 인 룰셋: `free_gain` 이 보인다.
  - 셋 다 D1 의 `design_within` 전제가 빠지면 `apply_design` 이 만들 수 있는 룰셋이다. 정리 `a_design_outside_may_break_an_assumption` 이 `sound` 를 `goalless` 로 좁히는 범위 밖 설계를 보인다.
- 추출에 `design_within` 과 `apply_design` 을 더한다.
- 대조 시험은 Python 의 「룰셋 안」 검사와 좁힌 룰셋이 추출과 같은지 본다. 대상은 패키지에 든 룰셋마다, 그리고 `sound` 에서 값 하나씩 벗어난 설계다.

### 6.2 캠페인 스위트 `proofs/trpg_campaigns/`

- `choice` 에 `Design` 을 더한다(`proofs/trpg_campaigns/TrpgCampaignsLaws.v:137-139`).
- `opens_next Design e` 는 `opens_next Next e` 와 같다(`:153-157`).
- `designs_next c e` 를 더한다. `Design` 이고 `Broken` 이 아닐 때만 참이다.
- `next_number t` 를 더한다. 열기가 쓸 번호, 곧 `S (number t)` 다(`number Empty = 0`). 제안이 겨눈 번호가 열기가 쓰는 번호라는 것은 이미 `open_takes_the_next_number`(`TrpgCampaignsLaws.v:91-96`)가 말한다. 새 법칙으로 다시 두지 않는다.
- `next_number` 의 Python 짝은 `campaigns.next_number` 다. 대조 시험은 모델 상태마다 그 값이 추출과 같은지 본다.
  - 결산 RFC 층 2 의 `Current.opens`(`campaign_folders.py`)는 폴더에서 읽은 상태에 이 함수를 부른 값이다. 폴더를 상태로 읽는 일은 결산 RFC 층 2 의 시험이 맡는다.
- 지금 정리 셋은 `Design` 까지 넓혀 다시 증명한다.
  - `a_stop_or_a_break_opens_nothing`(`:160`)
  - `next_opens_unless_broken`(`:166`)
  - `opens_next_needs_an_ended_campaign`(`:181-183`). 지금은 `c = Next` 를 결론에 담아, `Design` 이 생기면 거짓이 된다. `c` 가 `Stop` 이 아니라는 말로 바꾼다.
- 새 법칙:

| 이름 | 법칙 |
|---|---|
| C10 | `step (Playing n) (Finish e) = Some t'` 이면 `next_number t' = next_number (Playing n)` 이다. 진행 중에 한 제안은 캠페인이 끝난 뒤에도 같은 번호를 겨눈다 |

## 7. 확인

- 스크래치 state 에서 캠페인 하나를 `then = design` 으로 열어 끝낸다.
  - 설계자가 제안하고, 겜마가 메모 한 번 뒤 두 번째 제안으로 연다.
  - 새 캠페인의 `campaign_opened.ruleset` 이 제안의 난이도와 같다.
  - 낭독 요청 스키마의 `dc` 범위가 좁혀져 있다.
- 이런 열기와 제안은 거절된다. 거절문에 칸 이름이 있다.
  - 범위 밖 난이도로 제안
  - 지난 번호의 제안으로 열기
  - 두 갈래에 걸친 `trpg_open` 입력
  - `design` 도, 전제·목표도 없는 `trpg_open` 입력
- 겜마가 메모한 뒤 설계자가 다시 제안하지 않으면, 화면과 `trpg_table` 답에 「설계 기다림」이 보인다. 운영자가 **Open** 을 누르면 그 상태에서 나온다.
- 운영 측정은 따로 두지 않는다. 화면과 행에 보이는 제안 수와 메모 수로 충분하다.

## 8. 이 RFC 밖의 것

- 진행 중인 캠페인의 난이도를 바꾸기. 캠페인의 룰셋이 바뀌면 R3 의 길이 상한과 결산의 비교가 깨진다. 다음 판에서 바꾼다.
- 결산으로 난이도를 자동으로 고르는 공식이나 학습. 판단은 설계자 Keeper 가 한다.
- 능력치와 주사위를 좁히기.
- 설계자가 주제나 언어를 고르기.

## 9. 열린 질문

- `then = design` 인 캠페인 뒤에 다음 판은 언제나 열리는가.
  - 겜마는 짚을 곳이 없으면 연다. 끝난 뒤에는 운영자가 **Open** 을 누르거나 겜마에게 말한다. `then` 은 끝난 뒤에 바꿀 수 없다(§2).
  - 그래도 설계자와 겜마가 서로 짚을 곳을 계속 찾으면 판이 열리지 않은 채 제안과 메모만 쌓인다. 이 RFC 는 횟수로 막지 않는다(헌장 `docs/constitution.xml:385`). Patchbay 고리 검사도 이 주고받기를 따라가지 않는다(§4.5).
  - 실제로 이렇게 되는지는 운영에서 판이 돌아가는 것을 보고 정한다.
- `Empty` 에서 설계자를 깨우는 길은 없다. 1번 캠페인도 늘 제안으로 열고 싶으면 운영자가 설계자에게 말한다. 이것으로 충분한가.

## 10. 층

| 층 | 내용 | 바뀌는 곳 |
|---|---|---|
| 1 | Rocq 룰셋 스위트: `design`, `design_within`, `apply_design`, D1·D2 와 버그 모델, 추출. `rulesets.py` 에 난이도를 읽고 「룰셋 안」을 검사하고 좁힌 룰셋을 만드는 순수 함수. 대조 시험. `rulesets.py` 는 이미 `ROCQ_COMPARED` 에 있어(`scripts/ci/pr_source_changes.py:74`) 그 파일을 고치면 대조 시험이 돈다 | `proofs/trpg_rules/`, `addons/trpg-table/rulesets.py`, `scripts/ci/` |
| 2 | 캠페인 스위트의 `Design`, `designs_next`, `next_number`, C10. 패키지: `then` 의 `design`, 설계 기록, `trpg_design`, `trpg_design_note`, `trpg_open` 의 두 갈래, `design_applied`, 출력 둘과 행, `trpg_table` 의 `design`, 시험 | `proofs/trpg_campaigns/`, `addons/trpg-table/`, `scripts/ci/` |
| 3 | 화면 카드, 프리셋 그룹과 케이블, 설계자·겜마 지시문, 안내서 | `addons/trpg-table/screen*`, `config/patch-templates/preset-trpg-table/`, `docs/guides/trpg-table.md` |

- 층 1 은 지금 열 수 있다. 룰셋 스위트는 main 에 있고, 층 1 은 패키지의 동작을 바꾸지 않는다. 선택지 RFC 층 1 처럼 대조 시험이 읽을 Python 함수만 더한다.
- 층 2 는 결산 RFC 층 2·3 과 선택지 RFC 층 2 뒤에 연다.
  - 결산 RFC 층 2 의 대조 시험은 `step` 과 `number` 만 견준다. `opens_next` 와 점수는 결산 RFC 층 3 에서 견준다.
  - `choice` 에 `Design` 을 더하면 층 3 의 `opens_next` 대조가 바뀐다. 그래서 그 층들이 main 에 들어간 뒤에 바꾼다.
- 층 3 은 결산 RFC 층 4 와 같은 파일을 고친다. 그 층 뒤에 열거나 같은 PR 로 묶는다.
