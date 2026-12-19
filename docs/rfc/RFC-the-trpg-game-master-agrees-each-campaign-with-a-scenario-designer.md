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

결산 RFC(`a-trpg-table-plays-campaign-after-campaign-and-tallies-each-one`)가 들어가면 캠페인이 끝날 때 결산이 남고, 겜마가 다음 캠페인을 연다.
그런데 다음 캠페인이 얼마나 어려울지는 룰셋 파일이 정한다.
같은 룰셋이면 매번 같은 목표 칸 길이, 같은 난이도 범위다.
파티가 쉽게 이겼든 크게 졌든 다음 판은 같다.

이 RFC 는 시나리오 설계자를 둔다.

- 설계자는 Patchbay 그룹 `trpg-designer` 에 든 Keeper 다.
- 캠페인이 끝나면 설계자가 결산을 읽고 다음 캠페인의 전제, 목표, 난이도를 제안한다(`trpg_design`).
- 겜마는 제안을 읽고 그대로 열거나(`trpg_open` 의 `design`), 고칠 점을 메모로 남긴다(`trpg_design_note`). 메모를 받은 설계자는 다시 제안한다.
- 난이도는 룰셋을 좁히는 값이다. 목표 칸과 위험 칸의 길이, 판정 난이도의 범위, 선택지가 올리는 칸의 범위, 실패가 깎는 HP 의 범위를 룰셋 안에서 고른다.
- 얼마나 어렵게 할지는 설계자가 판단한다. Add-on 은 제안이 룰셋 안에 있는지만 본다.
- 좁힌 룰셋도 선택지 RFC 의 가정을 모두 지킨다. 그래서 R1~R6 이 설계한 캠페인마다 그대로 맞는다. 이것은 Rocq 정리로 둔다.

코어(`lib/`·`bin/`·대시보드)는 바뀌지 않는다.
바뀌는 곳은 `addons/trpg-table/`, 프리셋 `config/patch-templates/preset-trpg-table/`, 안내서 `docs/guides/trpg-table.md`, `proofs/trpg_rules/`, `proofs/trpg_campaigns/`, `scripts/ci/` 다.

## 1. 지금

### 1.1 누가 무엇을 정하나

- 프리셋은 그룹 둘과 케이블 둘이다(`config/patch-templates/preset-trpg-table/patch.toml:12-26`). 장면이 나오면 파티가 깨고, 파티가 모두 쉬면 겜마가 깬다.
- 결산 RFC §5.3 이 케이블 `campaigns-to-gm` 을 더한다. 캠페인이 끝나 `opens_next` 가 참이면 겜마가 결산을 읽고 다음 판을 연다(결산 RFC §5.4).
- 캠페인은 룰셋 하나로 열리고, 첫 줄 `campaign_opened` 가 그 룰셋을 통째로 담는다(`addons/trpg-table/events.py:20-29`, `:245`). 기록을 읽을 때도 패키지가 거절할 룰셋이면 읽지 않는다(`events.py:296-303`).
- 열기는 룰셋을 이름으로만 고른다(`addons/trpg-table/server.py:149-152`, `flow.py:125-126`). 룰셋 안의 숫자를 캠페인마다 바꾸는 길은 없다.

### 1.2 난이도가 닿는 곳

룰셋의 숫자는 이미 캠페인 하나의 판을 정한다.

- 낭독 요청은 그 캠페인 룰셋으로 좁힌 스키마를 싣고, 호스트가 답을 그 스키마로 검사한다(`addons/trpg-table/scenes.py:70`, `narrate.py:126`).
- 프롬프트의 난이도와 HP 범위도 그 룰셋에서 온다(`narrate.py:29-35`). 답의 `dc` 가 룰셋 범위 밖이면 거절한다(`narrate.py:153-154`).
- 선택지 RFC 가 들어가면 선택지의 `gain`·`danger`·`hp_delta` 범위와 두 칸의 길이도 룰셋이 정한다(선택지 RFC §4.1).

그래서 캠페인을 열 때 룰셋을 좁혀 기록에 담으면, 낭독과 결과 계산이 그 좁힌 값을 따른다.
낭독, 결과 계산, 화면은 고칠 곳이 없다.

### 1.3 Keeper 둘이 서로를 깨우는 길

- Add-on 출력이 바뀌면 Patchbay 신호가 나간다. 그 신호에는 누가 바꿨는지가 없다(`lib/patchbay/patchbay_producer.ml:335-347`, `actor = None`).
- 그래서 케이블의 `exclude_actor`(`lib/patchbay/patchbay_engine.ml:364-366`)로 「자기가 쓴 것에 자기가 깨지 않기」를 할 수 없다.
- 출력 하나에 두 그룹을 이으면, 설계자의 제안이 설계자 자신도 깨운다. 그래서 제안과 메모는 출력을 따로 둔다(§4.2).

## 2. 다음 판을 누가 만드나

결산 RFC 의 `then` 은 `next` 와 `stop` 이다(결산 RFC §3.1).
여기에 `design` 을 더한다.

| `then` | 끝난 뒤 |
|---|---|
| `next` | 겜마가 결산을 읽고 직접 연다. 결산 RFC 그대로다 |
| `design` | 설계자가 제안하고, 겜마가 받아들여 연다 |
| `stop` | 아무도 열지 않는다 |

- `opens_next` 는 `next` 와 `design` 에서 같다. 끝났고, `Broken` 이 아니면 참이다(결산 RFC §5.2).
- 새 사실 `designs_next` 는 `then` 이 `design` 이고 `opens_next` 가 참일 때만 참이다. `trpg_table` 답과 `trpg/campaigns` 행에 싣는다.
- 겜마와 설계자는 이 사실 하나로 판단한다. 어느 케이블로 깼는지로 판단하지 않는다. 결산 RFC §5.2 와 같은 까닭이다.
- 「누가 다음 판을 만드나」를 케이블 모양에 맡기지 않는 까닭이 하나 더 있다. 두 케이블이 겜마와 설계자를 함께 깨우면, 겜마가 제안을 보기 전에 판을 열 수 있다. `then` 은 기록에 남는 사실이라 둘이 같은 답을 읽는다.
- 운영자는 진행 중에 **Then** 동작으로 `design` 을 고를 수 있다. 설계자 그룹에 Keeper 가 없으면 아무도 제안하지 않는다. 화면과 행에 「설계 기다림」이 보이고, 운영자는 `then` 을 바꾸거나 **Open** 을 누른다.
- 첫 캠페인(`Empty`)은 지금처럼 운영자나 겜마가 연다. 운영자가 설계자에게 말하면 1번 캠페인도 제안을 받을 수 있다(§3.3).

## 3. 제안

### 3.1 `trpg_design`

설계자가 부르는 도구다.

| 입력 | 뜻 |
|---|---|
| `premise` | 다음 캠페인의 전제. 한 줄 이상 |
| `goal` | 다음 캠페인의 목표. 한 줄(결산 RFC §3.1) |
| `ruleset` | 좁힐 룰셋 이름. 없으면 끝난 캠페인의 룰셋 |
| `difficulty` | §3.2 |
| `reason` | 왜 이 난이도인가. 한 줄 |

- 답은 제안 id 다. id 는 `<캠페인 번호>-<그 번호의 제안 순번>` 이다. 예: `4-2` 는 4번 캠페인을 위한 두 번째 제안이다. 기록에서 셀 수 있으므로 무작위 값이 아니다.
- 누가 불렀는지는 호스트가 알려 주는 Keeper 이름으로 적는다. 부를 수 있는 Keeper 를 고르는 목록은 두지 않는다. 그룹 지시문이 누가 부를지 말한다.

### 3.2 난이도

```json
"difficulty": {
  "tracks": {"goal": 4, "danger": 6},
  "dc": {"low": 10, "high": 15},
  "option": {"gain": {"low": 1, "high": 1}, "danger": {"low": 1, "high": 2}},
  "scene_hp": {"low": -6, "high": 0}
}
```

- 모든 키가 있어야 한다. 모르는 키는 거절한다.
- Add-on 이 검사하는 것은 「룰셋 안」 하나다.
  - `tracks.goal`, `tracks.danger` 는 1 이상, 그 룰셋의 값 이하
  - `dc`, `option.gain`, `option.danger`, `scene_hp` 는 위아래가 뒤집히지 않고, 그 룰셋의 범위 안
- `tracks.idle` 은 좁히지 않는다. 룰셋 값을 그대로 쓴다.
- 「룰셋 안」이면 선택지 RFC 의 하한(A7~A9)과 「장면은 회복하지 않는다」(A5)가 저절로 지켜진다. 범위 안의 범위는 바깥 범위의 하한과 상한을 넘지 않기 때문이다. 이것을 정리로 둔다(§6, D1).
- 쉬운지 어려운지는 Add-on 이 판단하지 않는다. 승률이나 점수로 난이도를 고르는 공식은 코드에 두지 않는다. 설계자가 결산을 읽고 정한다.

### 3.3 받기와 거절

- 제안은 「다음에 열릴 번호」를 위한 것이다. `Empty` 이면 1, `Over n` 이면 n+1 이다.
- `Playing` 에서 제안은 거절한다. 진행 중인 캠페인의 룰셋은 바꾸지 않는다(§9).
- 룰셋 안에 없는 난이도, 없는 룰셋 이름, 빈 전제·목표·이유는 거절한다. 거절문은 어긴 칸의 이름을 말한다.
- 같은 번호에 제안이 여럿이어도 된다. 앞 제안은 지워지지 않는다.

## 4. 협의

### 4.1 메모: `trpg_design_note`

겜마가 부르는 도구다.

| 입력 | 뜻 |
|---|---|
| `proposal` | 제안 id |
| `note` | 고칠 점. 한 줄 이상 |

- 다음에 열릴 번호의 제안에만 메모를 남길 수 있다. 지난 번호의 제안이면 거절한다.
- 메모는 요청이다. 설계자에게 답할 의무를 만들지 않는다. 설계자가 다시 제안하지 않아도 Add-on 은 기다리지 않고, 겜마는 언제든 열 수 있다.

### 4.2 출력과 케이블

```toml
# 다음 번호의 최신 제안이 바뀔 때만 바뀐다. 겜마를 깨운다.
[world.outputs.design]
lanes = ["trpg/design"]

# 다음 번호의 최신 메모가 바뀔 때만 바뀐다. 설계자를 깨운다.
[world.outputs.design_notes]
lanes = ["trpg/design-notes"]
```

프리셋에 그룹 하나와 케이블 셋을 더한다.

| 케이블 | 보내는 곳 | 받는 곳 |
|---|---|---|
| `campaigns-to-designer` | `addon:trpg-table/trpg-table.out.campaigns` | `group:trpg-designer.in.dispatch_one` |
| `design-to-gm` | `addon:trpg-table/trpg-table.out.design` | `group:trpg-gm.in.dispatch_one` |
| `notes-to-designer` | `addon:trpg-table/trpg-table.out.design_notes` | `group:trpg-designer.in.dispatch_one` |

- 출력이 둘이라 설계자의 제안은 겜마만, 겜마의 메모는 설계자만 깨운다(§1.3).
- 결산 RFC 의 `campaigns-to-gm` 은 그대로 둔다. `then` 이 `next` 인 판은 그 케이블로 연다.
- 설계자 그룹에 Keeper 가 없으면 두 케이블은 아무도 깨우지 않는다. 다른 케이블과 겜마의 일은 그대로 돈다.

### 4.3 지시문

설계자 그룹 `trpg-designer` 의 지시문:

1. `trpg_table` 을 부른다.
2. `designs_next` 가 거짓이면 아무것도 하지 않는다.
3. 다음 번호에 제안이 없거나, 최신 메모가 최신 제안보다 뒤면 `campaigns` 의 결산과 메모를 읽고 `trpg_design` 을 한 번 부른다.
4. 그 밖이면 아무것도 하지 않는다. 겜마의 답을 기다리는 것은 일이 아니다.

겜마 그룹 지시문(결산 RFC §5.4)에 더하는 것:

1. `designs_next` 가 참이고 다음 번호의 최신 제안이 있으면 그 제안을 읽는다.
2. 받아들이면 `trpg_open` 에 `design` 으로 제안 id 를 넣어 한 번 부른다.
3. 고칠 점이 있으면 `trpg_design_note` 를 한 번 부른다. 같은 번호에 메모를 두 번 남겼으면, 세 번째 제안은 받아들이거나 `design` 없이 직접 연다.
4. `designs_next` 가 참이고 제안이 없으면 이번 깨움에서는 열지 않는다.

- 「두 번」은 지시문의 말이다. Add-on 은 메모 수를 세어 보이기만 하고 막지 않는다(§10 열린 질문).

### 4.4 `trpg_open` 의 `design`

- `trpg_open` 과 운영자의 Open 은 `design` 을 받는다.
- `design` 이 있으면 전제, 목표, 룰셋은 제안에서 온다. 같은 호출에 `premise`·`goal`·`ruleset` 을 함께 주면 거절한다. 출처가 둘이 되기 때문이다.
- 언어, 주제, `then` 은 지금처럼 호출에서 온다.
- Add-on 은 열 때 다시 검사한다. 제안이 이번에 열릴 번호의 것이 아니거나, 그사이 패키지 룰셋 파일이 바뀌어 난이도가 룰셋 밖이 되었으면 거절한다.
- 열면 좁힌 룰셋을 `campaign_opened.ruleset` 에 통째로 담는다(`events.py:245`). `campaign_opened` 에 `design`(제안 id)도 더한다. 그래서 결산과 다시 보기는 어떤 제안으로 열렸는지 기록에서 읽는다.
- 좁힌 룰셋의 이름은 바탕 룰셋의 이름 그대로다. 결산의 「룰셋」 칸(결산 RFC §4.1)은 이름과 함께 제안 id 를 보인다.

## 5. 기록과 보이는 곳

### 5.1 기록

- 제안과 메모는 캠페인 폴더 밖의 기록 하나에 쓴다: `<state>/trpg-table/designs/log.jsonl`.
  - 캠페인 폴더에 두지 않는 까닭: 결산 RFC §2.1 은 가장 큰 번호 폴더에 끝까지 쓰인 줄이 없으면 「아직 열리지 않음」으로 읽는다. n+1 번 폴더에 제안을 쓰면 그 규칙이 흔들린다. 그리고 끝난 캠페인은 새 캠페인 말고 어떤 쓰기도 받지 않는다(결산 RFC §6.2 C3).
- 사건은 둘이다. `design_proposed`(번호, 순번, 누가, 언제, 전제, 목표, 룰셋 이름, 난이도, 이유)와 `design_noted`(제안 id, 누가, 언제, 메모).
- `records.Log` 를 그대로 쓴다. 한 번의 쓰기가 한 줄이다.
- 리더는 모르는 필드, 빠진 필드, 없는 제안을 가리키는 메모를 거절한다. 거절하면 제안 도구와 `design` 열기만 멈추고, 캠페인 진행은 그대로 간다. 까닭은 화면과 도구 답에 보인다.
- 옛 기록은 없다. 새 파일이다.

### 5.2 보이는 곳

- `trpg_table` 답에 `design` 을 더한다: 다음 번호, `designs_next`, 바탕 룰셋에서 고를 수 있는 범위, 그 번호의 제안들과 메모들(최근 것부터, 결산 RFC §4.3 의 상수로 자른다).
- Lane 행 `trpg/design` 과 `trpg/design-notes` 는 최신 제안과 최신 메모 하나씩이다. readings 로 제안 id, 목표, 목표 칸 길이, 메모 수를 보인다. 코어를 고치지 않아도 Add-ons 탭에 나온다.
- 화면의 캠페인 카드에 그 캠페인을 연 제안(난이도와 이유)을 보인다. 다음 번호 자리에는 오간 제안과 메모가 보인다.

## 6. Rocq

### 6.1 룰셋 스위트 `proofs/trpg_rules/`

- `design` 레코드: 목표 칸, 위험 칸, `option_gain`, `option_danger`, `scene_hp`.
  - `dc` 는 모델에 없다. 지금 룰셋 모델에도 없다(`proofs/trpg_rules/TrpgRulesLaws.v:28`). `dc` 의 「룰셋 안」 검사는 Python 만 한다.
- `within d rs`: §3.2 의 검사. `apply_design d rs`: 그 다섯 값을 바꾼 룰셋.

| 이름 | 법칙 |
|---|---|
| D1 | `kept_assumptions rs` 가 모두 참이고 `within d rs` 이면, `kept_assumptions (apply_design d rs)` 도 모두 참이다. 그래서 R1~R6 이 설계한 캠페인마다 맞는다 |
| D2 | `within d rs` 이면 설계한 캠페인의 길이 상한 `goal + danger - 1`(R3)은 바탕 룰셋의 상한을 넘지 않는다 |

- 버그 모델: `option_gain` 의 하한이 0 인 설계(룰셋 밖)를 `sound` 에 입히면 `kept_assumptions` 의 A7 이 거짓이다. D1 의 `within` 전제가 필요하다는 것을 보인다.
- 추출에 `within` 과 `apply_design` 을 더한다. 대조 시험은 Python 의 「룰셋 안」 검사와 좁힌 룰셋이 추출과 같은지 본다. 대상은 출하 룰셋마다, 그리고 `sound` 에서 한 칸씩 벗어난 설계다.

### 6.2 캠페인 스위트 `proofs/trpg_campaigns/`

- `choice` 에 `Design` 을 더한다(`proofs/trpg_campaigns/TrpgCampaignsLaws.v:137-139`).
- `opens_next Design e` 는 `opens_next Next e` 와 같다(`:153-157`).
- `designs_next c e` 를 더한다. `Design` 이고 `Broken` 이 아닐 때만 참이다.
- 지금 법칙 C8(`a_stop_or_a_break_opens_nothing`, `:160`)과 `next_opens_unless_broken`(`:166`)은 `Design` 까지 넓혀 다시 증명한다.
- 새 법칙 C9: `designs_next` 가 참이면 `opens_next` 도 참이다. 설계자가 제안하는 판은 언제나 열 수 있는 판이다.

## 7. 운영에 올리기

- 이 RFC 의 층은 선택지 RFC 와 결산 RFC 의 층 뒤에 온다. 결산(`campaigns`, `then`, `opens_next`)과 선택지 범위(`option`, `tracks`)를 쓰기 때문이다.
- 운영에는 선택지 RFC §7 의 한 번에 같이 올린다. 그때 프리셋을 다시 입히고, 설계자 그룹에 Keeper 하나를 넣는다.
- 설계자를 두지 않는 운영도 된다. `then` 을 `design` 으로 고르지 않으면 이 RFC 의 도구는 불리지 않는다.

## 8. 확인

- 스크래치 state 에서: 캠페인 하나를 `then = design` 으로 열어 끝낸다. 설계자가 제안하고, 겜마가 메모 한 번 뒤 두 번째 제안으로 연다. 새 캠페인의 `campaign_opened.ruleset` 이 제안의 난이도와 같고, 낭독 요청 스키마의 `dc` 범위가 좁혀져 있다.
- 범위 밖 난이도, `Playing` 중 제안, 지난 번호 제안으로 열기는 거절된다. 거절문이 칸 이름을 말한다.
- 운영 측정은 따로 두지 않는다. 화면과 행에 보이는 제안 수와 메모 수로 충분하다.

## 9. 이 RFC 밖의 것

- 진행 중인 캠페인의 난이도를 바꾸기. 캠페인의 룰셋이 바뀌면 R3 의 길이 상한과 결산의 비교가 깨진다. 다음 판에서 바꾼다.
- 결산으로 난이도를 자동으로 고르는 공식이나 학습. 판단은 설계자 Keeper 가 한다.
- `tracks.idle` 과 능력치·주사위를 좁히기.
- 설계자가 주제나 언어를 고르기.

## 10. 열린 질문

- 겜마와 설계자가 메모와 제안을 끝없이 주고받으면 Keeper 턴 비용이 계속 든다. 이 RFC 는 Add-on 에 횟수 제한을 두지 않는다. masc 는 행동을 막는 장치를 Add-on 에 두지 않는다. 겜마 지시문의 「두 번」과 화면의 메모 수로 충분한지는 운영 한 판을 본 뒤 정한다.
- `Empty` 에서 설계자를 깨우는 길은 없다. 1번 캠페인도 늘 제안으로 열고 싶으면 운영자가 설계자에게 말한다. 이것으로 충분한가.

## 11. 층

| 층 | 내용 | 바뀌는 곳 |
|---|---|---|
| 1 | Rocq: `design`, `within`, `apply_design`, D1·D2 와 버그 모델, 추출. 캠페인 스위트의 `Design`, `designs_next`, C9. 대조 시험 | `proofs/trpg_rules/`, `proofs/trpg_campaigns/`, `scripts/ci/` |
| 2 | 패키지: `then` 의 `design`, 설계 기록, `trpg_design`, `trpg_design_note`, `trpg_open` 의 `design`, `campaign_opened.design`, 출력 둘과 행, `trpg_table` 의 `design`, 시험 | `addons/trpg-table/` |
| 3 | 화면 카드, 프리셋 그룹·케이블, 설계자·겜마 지시문, 안내서 | `addons/trpg-table/screen*`, `config/patch-templates/preset-trpg-table/`, `docs/guides/trpg-table.md` |

- 층 1 은 지금 열 수 있다. 두 스위트 모두 main 에 있다.
- 층 2 는 결산 RFC 층 3 과 선택지 RFC 층 2 뒤에 연다.
- 층 3 은 결산 RFC 층 4 와 같은 파일을 고친다. 그 층 뒤에 열거나 같은 PR 로 묶는다.
