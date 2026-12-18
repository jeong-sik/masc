---
rfc: "a-trpg-table-plays-campaign-after-campaign-and-tallies-each-one"
title: "TRPG Add-on 은 캠페인을 이어서 받고, 끝난 캠페인마다 결산을 남긴다"
status: Draft
created: 2026-12-18
updated: 2026-12-18
author: claude
supersedes: []
superseded_by: null
related: ["a-trpg-campaign-picks-a-ruleset-and-the-game-master-draws-each-scene", "a-trpg-scene-offers-choices-and-the-add-on-keeps-their-stakes"]
---

# RFC: TRPG Add-on 은 캠페인을 이어서 받고, 끝난 캠페인마다 결산을 남긴다

## 0. 요약

TRPG Add-on 은 캠페인 하나를 끝까지 돌리고 멈춘다.
다음 캠페인은 사람이 기록 파일을 옮겨야 열린다.
끝난 캠페인에는 「끝났다」와 글로 쓴 이유만 남는다.
누가 어떤 이야기를 어떤 규칙으로 했는지는 한곳에 모여 있지 않다.
목표를 이뤘는지는 적을 칸조차 없다.

이 RFC 는 네 가지를 바꾼다.
모두 `addons/trpg-table` 패키지, 그 Patchbay 프리셋, 증명 도구 안에서 끝난다.
`lib/`·`bin/`·대시보드, 그리고 Add-on 이 같이 쓰는 `addons/records.py` 는 바뀌지 않는다.

- **이어서 받기**: 캠페인마다 기록 폴더를 하나씩 둔다. 진행 중인 캠페인이 없으면 Add-on 은 새 캠페인을 받는다.
- **목표와 끝**: 캠페인을 열 때 목표를 적는다. 끝은 글이 아니라 닫힌 합타입이다. 목표를 이뤘는지는 선택지 RFC 의 목표 칸과 위험 칸이 정한다.
- **결산**: 끝난 캠페인마다 결산을 기록에서 계산한다. 결산에는 참가자, 전제, 목표, 룰셋, 라운드, 걸린 시간, 판정, 결과, 점수가 들어간다. 점수 공식의 값은 그 캠페인이 기록에 담은 룰셋에 있다.
- **다음 판**: 캠페인마다 「끝나면 다음 판」 또는 「끝나면 멈춤」을 기록에 적는다. 운영자는 진행 중에 바꿀 수 있다. Add-on 은 끝난 캠페인에서 「다음 판을 열지」를 계산해 보인다. 겜마는 그 값 하나를 보고 연다. 「부를 때만」은 「멈춤」으로 두고 필요할 때 여는 것이다(§5).

상태 전이, 다음 판 판정, 점수는 Rocq 로 먼저 모델링하고 증명한다.
Python 워커는 추출한 모델의 대조표와 같은 답을 내야 한다.
Add-on 을 OCaml 로 옮기면 워커가 추출한 함수를 바로 부른다.

## 1. 지금 구조

### 1.1 TRPG Add-on 하나에 캠페인 하나

- 기록은 상태 폴더의 `log.jsonl` 하나다. 파일 이름은 `addons/records.py:785-790` 가 정한다. 이 모듈은 다른 Add-on 도 같이 쓴다.
- `Flow.open` 은 기록에 한 줄이라도 있으면 거절한다(`addons/trpg-table/flow.py:134`). 끝난 캠페인이 남아 있어도 거절한다.
- 다시 하려면 사람이 그 파일을 옮겨야 한다. 안내서도 그렇게 적는다.
- 겜마 그룹 지시문(`config/patch-templates/preset-trpg-table/groups/trpg-gm.toml`)과 `trpg_open` 설명(`exports.py:58`)도 「TRPG Add-on 하나에 캠페인 하나」라고 적는다.

### 1.2 끝나는 길과 그 이유

`Ended` 사건은 `reason: str` 하나만 갖는다(`addons/trpg-table/events.py:148`).
끝나는 길은 여섯이다.

| 길 | 기록에 남는 글 | 자리 |
|---|---|---|
| 낭독이 이야기를 끝냄 | `story_concluded` | `flow.py:315` |
| 모두 쓰러짐 | `party_down` | `flow.py:319` |
| 거절된 낭독 뒤 운영자가 끝냄 | `operator_ended_after_refusal` | `flow.py:347` |
| 운영자 답을 기록에 못 씀 | `the operator's answer could not be kept: …` | `flow.py:298` |
| 운영자 질문이 답 없이 끝남 | `the decision ended as …` | `flow.py:336` |
| 낭독 요청이 틀에 안 맞음 | `the narration request does not fit the frame` | `flow.py:401` |

앞 셋은 상수이고 뒤 셋은 문장이다.
결산이 끝을 갈래별로 세려면 이 글을 다시 읽어 나눠야 한다.
그러면 문자열 분류기가 된다.

끝은 `SceneNarrated.ended`(`events.py:55`)에도 한 번 더 적힌다.
기록을 접는 `table.step` 은 `Ended` 뒤의 사건도 받아들인다(`table.py:201-203`).

### 1.3 목표가 없다

- `CampaignOpened` 에는 전제(`premise`)만 있다(`events.py:20-32`).
- 낭독 답의 `ended` 는 참·거짓 하나다(`narrate.py:67`). 파티가 이겼는지는 답에 없다.

### 1.4 끝난 뒤에는 아무도 다음 판을 열지 않는다

- Add-on 의 출력은 `scene`·`table` 둘이다(`addons/trpg-table/lane.toml:40-46`).
- 프리셋 케이블은 둘이다(`config/patch-templates/preset-trpg-table/patch.toml`).
  - 장면이 낭독되면 파티를 깨운다.
  - 파티가 모두 쉬면 겜마를 깨운다. 파티 Keeper 가 쉴 때마다 보낸다(`lib/patchbay_runtime.ml:1905-1931`).
- 겜마는 라운드를 닫고, 운영자가 캠페인 설정을 주면 연다. 끝난 캠페인을 보고 스스로 여는 일은 없다.
- 그래서 마지막 장면 뒤 파티가 쉬어 겜마가 깨어도, 캠페인을 열 수 없으니 아무것도 하지 않는다.

### 1.5 Keeper 가 여는 요청 id

Keeper 의 `trpg_open` 요청 id 는 `keeper-` 뒤에 sha256 값을 붙인 것이다(`server.py:322`).
해시에는 자리, 언어, 전제가 들어간다.
캠페인 id 와 시드는 그 요청 id 에서 나온다(`flow.py:156-158`).
캠페인을 이어서 받게 하면 같은 전제로 다시 도전할 때 같은 캠페인 id 가 나온다.

### 1.6 판정 기록

`Declared.roll`(`events.py:103`)은 굴린 눈, 보정, 난이도를 남긴다(`rules.py:142-155`).
합계와 성공은 이 셋에서 읽고, 따로 저장하지 않는다.
결산의 판정 수와 성공 수도 같은 방식으로 읽는다.

## 2. 이어서 받기

### 2.1 기록 자리

- 캠페인마다 폴더가 하나다: `campaigns/<번호>/log.jsonl`.
- `records.Log` 를 그 폴더에 그대로 쓴다. 공용 모듈은 바뀌지 않는다.
- 번호는 1부터 시작해 하나씩 는다. 지금 캠페인은 번호가 가장 큰 폴더다.
- 가장 큰 번호 폴더에 끝까지 쓰인 줄이 없으면 「아직 열리지 않음」이다. 쓰다가 멈춘 열기가 이렇게 남는다. 다음 열기는 그 번호를 다시 쓴다.
- Add-on 은 다음 경우에 기록을 거절하고, 까닭을 화면과 도구 답에 보인다.
  - 번호가 아닌 폴더가 있다.
  - 번호 사이가 비어 있다.
  - 가장 큰 번호 아래 폴더에 끝까지 쓰인 줄이 없다.
  - 가장 큰 번호 아래 캠페인이 `ended` 로 끝나지 않았다.

### 2.2 받기와 거절

Add-on 의 상태는 셋이다.

| 상태 | 뜻 | 열기 요청 |
|---|---|---|
| `Empty` | 열린 캠페인이 없다 | 받는다. 1번 폴더에 쓴다 |
| `Playing n` | n번 캠페인이 끝나지 않았다 | 거절한다 |
| `Over n` | n번 캠페인이 `ended` 로 끝났다 | 받는다. n+1번 폴더에 쓴다 |

- 선언, 라운드 닫기, 낭독, 운영자 답은 `Playing` 에서만 받는다. 지금과 같다.
- 모델은 쓰기 한 번이 아니라 사건 하나씩 간다. 열자마자 낭독 요청이 틀에 안 맞으면 한 번의 쓰기에 `campaign_opened` 와 `ended` 가 같이 들어간다(`flow.py:160` 과 `:401`). 이것은 `Empty → Playing 1 → Over 1` 두 걸음이다.
- 기록을 접는 함수는 `ended` 뒤의 줄을 거절한다. 지금 `table.step` 이 받아들이는 것을 고친다.

### 2.3 옛 기록

Add-on 은 `log.jsonl` 을 읽지 않는다.
옮기는 코드도, 옛 꼴을 읽는 리더도 두지 않는다.
운영에 올린 Add-on 은 `Empty` 에서 시작한다.
옛 파일은 지난 기록으로 그 자리에 남는다.
changelog 에 `Fresh state required` 로 적는다.

### 2.4 캠페인 id 와 요청 id

- `Flow.open` 이 캠페인 id 와 시드를 새 캠페인 번호와 요청 id 에서 함께 만든다. 운영자의 Open 과 Keeper 의 `trpg_open` 이 둘 다 이 길을 지난다(`server.py:242`, `:322`).
- 그래서 같은 전제로 다시 열어도 캠페인 id 가 겹치지 않는다. 낭독 요청 id 는 캠페인 id 를 담으므로(`flow.py:397`) 앞 캠페인의 낭독 답이 새 캠페인에 들어가지 않는다.
- Keeper 요청 id 의 해시에도 새 캠페인 번호를 넣는다. 같은 Keeper 가 같은 요청을 두 번 보내면, 두 번째는 `Playing` 이라 거절된다.

### 2.5 다시 보기와 내보내기

- 화면 API 에 캠페인 목록을 더한다: `GET /api/campaigns`. 번호, 전제, 목표, 결과, 점수를 쪽으로 나눠 준다.
- `GET /api/frames` 와 `/api/live` 는 `campaign=<번호>` 를 받는다. 없으면 지금 캠페인이다.
- 화면에는 캠페인을 고르는 목록과 끝난 캠페인의 결산 카드가 보인다.
- Export(`server.py:352-363`)는 캠페인 번호를 받는다. 없으면 지금 캠페인이다.

## 3. 목표와 끝

### 3.1 열 때 적는 것

- `trpg_open` 과 운영자의 Open 은 `goal` 과 `then` 을 받는다.
  - `goal`: 한 줄 글이고 꼭 있어야 한다.
  - `then`: `next` 이면 끝난 뒤 다음 판, `stop` 이면 끝나면 멈춤. 없으면 `stop` 이다.
- `CampaignOpened` 에 `goal` 과 `then` 을 더한다.
- 낭독 요청에도 목표를 싣는다. 모델은 장면마다 목표를 읽는다.

### 3.2 끝을 정하는 것

목표를 이뤘는지는 선택지 RFC(`a-trpg-scene-offers-choices-and-the-add-on-keeps-their-stakes`) §4 가 정한다.
캠페인에는 목표 칸과 위험 칸이 있고, Add-on 이 라운드마다 선택지와 주사위로 두 칸을 채운다.
목표 칸이 차면 `GoalMet`, 위험 칸이 차면 `GoalMissed` 다.

- 낭독 답에는 끝을 정하는 필드를 두지 않는다. 모델은 정해진 끝을 마지막 낭독으로 쓴다.
- `SceneNarrated` 에서 `ended` 를 뺀다. 끝은 `Ended` 한 곳에만 적힌다.

### 3.3 끝은 합타입이다

`Ended.reason: str` 를 `Ended.ending` 으로 바꾼다.
`flow.py:63` 에 이미 `Outcome` 이 있으므로 이름은 `Ending` 이다.

```
Ending =
  | GoalMet               목표 칸이 찼다
  | GoalMissed            위험 칸이 찼다
  | PartyDown             캐릭터가 하나 이상 있고 모두 쓰러짐
  | StoppedByOperator     운영 동작으로 끝남: 거절된 낭독 뒤 「끝」, 또는 End 동작
  | Broken(cause, detail) Add-on 이 더 갈 수 없어 끝남

cause =
  | OperatorAnswerUnkeepable
  | DecisionUnanswered
  | NarrationRequestUnfit
```

- `detail` 은 증거로 남기는 글이다. 이 글을 읽어 갈래를 나누는 코드는 두지 않는다.
- Python 에서는 갈래마다 `@dataclass(frozen=True, slots=True)` 를 두고, `match` 와 `assert_never` 로 다룬다.
- 기록에는 `{"ending": "goal_met"}` 이나 `{"ending": "broken", "cause": "…", "detail": "…"}` 로 들어간다.
- 리더는 모르는 값을 거절한다.

## 4. 결산

### 4.1 기록에서 계산한다

결산은 캠페인 기록 하나를 접어 얻는 값이다.
따로 저장하지 않는다.
같은 기록이면 언제 계산해도 같은 결산이 나온다.

| 칸 | 읽는 곳 |
|---|---|
| 번호, id | 폴더 번호, `campaign_opened.campaign_id` |
| 전제, 목표, 다음 판, 언어, 주제 | `campaign_opened`, 그 뒤의 `then_set` |
| 룰셋 | `campaign_opened.ruleset` 의 이름과 제목 |
| 참가자 | `characters` 와 `seat_joined`. 자리, 이름, 운영자 여부, 마지막 HP, 쓰러졌는지 |
| 라운드 | 닫힌 라운드(`round_closed`) 수 |
| 목표 칸, 위험 칸 | 마지막 값과 길이(선택지 RFC §4) |
| 걸린 시간 | `campaign_opened.at` 부터 `ended.at` 까지 |
| 선언 | 자리마다 `declared` 수 |
| 판정 | 자리마다 굴린 판정 수와 그중 성공한 수 |
| 거절된 낭독 | `narration_refused` 수 |
| 결과 | `ended.ending` |
| 목표까지 | 결과가 `GoalMet` 일 때의 라운드 수와 걸린 시간 |
| 다음 판을 열지 | §5.2 |
| 점수 | §4.2 |

- 진행 중인 캠페인은 결과, 점수, 걸린 시간 없이 같은 칸을 보인다. 걸린 시간 대신 열린 시각을 보인다. 지금 시각으로 계산한 값은 두지 않는다.
- 끝난 캠페인의 기록은 다시 바뀌지 않는다. 워커는 끝난 캠페인의 결산을 한 번 계산해 메모리에 둔다. 디스크에는 따로 쓰지 않는다.

### 4.2 점수

점수 공식의 값은 룰셋 파일의 `points` 표에 둔다.
코드에는 숫자를 두지 않는다.

```json
"points": {"goal": 100, "success": 5, "survivor": 20}
```

점수는 세 항을 더한 값이다.

- 결과가 `GoalMet` 이면 `goal`, 아니면 0
- `success` × 성공한 판정 수
- `survivor` × 끝날 때 쓰러지지 않은 캐릭터 수

규칙은 다섯이다.

- 결산은 `campaign_opened.ruleset` 의 `points` 를 쓴다. 이 기록은 룰셋을 통째로 담는다(`events.py:245`). 패키지의 룰셋 파일을 고쳐도 지난 점수는 바뀌지 않는다.
- 세 값은 0 이상의 정수다. 리더는 음수와 빠진 키를 거절한다.
- 라운드 수와 걸린 시간은 점수에 넣지 않고 옆에 따로 보인다. 빨리 끝낼수록 점수를 주면 이야기를 서둘러 끝낼 이유가 생긴다.
- 룰셋 파일에는 이미 `score` 키가 있고, 능력치의 범위를 뜻한다(`rulesets/basic.json`). 그래서 새 키 이름은 `points` 다.
- `basic` 룰셋의 값은 위 예와 같다.

### 4.3 결산이 보이는 곳

- **화면**: 끝난 캠페인의 마지막 장면 뒤에 결산 카드가 나온다. 캠페인 목록도 보인다.
- **도구**: `trpg_table` 답에 `campaigns` 를 더한다. 지금 캠페인과, 끝난 캠페인의 결산을 최근 것부터 싣는다. 몇 개를 실을지는 패키지 상수 하나로 정한다(처음 값 5).
- **대시보드**: Lane 행 `trpg/campaigns` 를 낸다. readings 로 결과, 점수, 라운드를 보인다. 코어를 고치지 않아도 Add-ons 탭에 나온다.
  - 행 수는 `trpg_table` 과 같은 상수로 자른다. 관측 하나는 4 MiB 안에 들어야 한다(`server.py:273-279`). 판이 쌓여도 관측이 커지지 않는다.
  - 진행 중인 캠페인의 행에는 열 때 정해지는 칸(번호, 전제, 목표, 룰셋, 다음 판)만 싣는다. 라운드, 판정 수, 목표 칸과 위험 칸처럼 계속 바뀌는 값은 `trpg/table` 에 둔다. 그래야 §5.1 출력이 판이 열리고 끝날 때만 바뀐다. 호스트는 `observed_at` 말고 행의 모든 칸을 견줘 바뀐 출력을 고른다(`lib/lane_addon/lane_addon_types.ml:283-297`).

## 5. 다음 판

### 5.1 출력

```toml
# 캠페인이 열리거나, 끝나거나, 다음 판 설정이 바뀔 때만 바뀐다.
# 겜마를 다음 캠페인으로 깨우는 출력이다.
[world.outputs.campaigns]
lanes = ["trpg/campaigns"]
```

### 5.2 다음 판을 열지는 기록이 정한다

- Add-on 은 지금 캠페인에서 `opens_next` 를 계산해 `trpg_table` 답과 `trpg/campaigns` 행에 싣는다.
- `opens_next` 는 셋이 모두 맞을 때만 참이다.
  - 캠페인이 끝났다.
  - 그 캠페인의 `then` 이 `next` 다.
  - 결과가 `Broken` 이 아니다.
- `Broken` 으로 끝난 판은 같은 까닭으로 다시 깨질 수 있다(`flow.py:160` 과 `:401`). 그래서 다음 판을 열지 않고 운영자를 기다린다.
- 운영자는 진행 중에 Add-ons 탭의 **Then** 동작으로 `then` 을 바꾼다. 기록에는 `then_set` 사건으로 남는다.
- 끝난 캠페인의 `then` 은 바꾸지 않는다. 끝난 캠페인은 새 캠페인 말고 어떤 쓰기도 받지 않는다(§6.2 C3). 끝난 뒤 다음 판을 원하면 Open 을 누르거나 겜마에게 말한다.

Patchbay 케이블의 `gate = "false"` 로도 케이블 하나를 끌 수 있다(`lib/patchbay/patchbay_toml.ml:838`).
그래도 켜고 끄는 일을 케이블에 맡기지 않는다.
겜마는 다른 케이블(파티→겜마)로도 깬다. 어느 케이블로 깼는지에 따라 판단하면, 마지막 장면 뒤 파티가 쉴 때 「멈춤」인 캠페인에서도 다음 판이 열린다.
판단은 겜마가 읽는 사실 하나(`opens_next`)에 둔다.

### 5.3 프리셋 케이블

지금 프리셋 패치에 케이블 하나를 더한다. 템플릿과 그룹 파일은 늘지 않는다.

```toml
[[cables]]
id = "campaigns-to-gm"
from = "addon:trpg-table/trpg-table.out.campaigns"
to = "group:trpg-gm.in.dispatch_one"
wake = "now"
```

### 5.4 겜마 지시문

겜마 그룹 지시문을 이렇게 바꾼다.

1. `trpg_table` 을 부른다.
2. 캠페인이 진행 중이면 지금처럼 라운드 닫기를 한다.
3. `opens_next` 가 참이면 `campaigns` 의 결산을 읽고, 전제와 목표를 정해 `trpg_open` 을 한 번 부른다. `then` 과 룰셋, 주제는 끝난 캠페인 것을 그대로 넘긴다. 같은 이야기에 다시 도전해도 되고 새 이야기를 지어도 된다.
4. `opens_next` 가 거짓이면 아무것도 열지 않는다. 운영자가 캠페인 설정을 주면 그때 연다.

- 「TRPG Add-on 하나에 캠페인 하나입니다」 문장은 지운다. `trpg_open` 설명(`exports.py:58`)도 같이 고친다.
- 어느 깨움이든 같은 순서를 밟는다. 그래서 겜마가 몇 번 깨든 다음 판은 한 번만 열린다. 두 번째 열기는 `Playing` 이라 거절된다.
- 판이 열릴 때도 `trpg/campaigns` 행이 바뀌므로 겜마가 한 번 더 깬다. 그 깨움은 2번에서 끝난다.
- n+1번 판이 열리면 n번 판의 장면 행이 사라진다. 그래서 파티가 장면 없이 한 번 깬다. 파티 지시문은 장면이 없으면 아무것도 하지 않는다.

### 5.5 다음 판을 여는 세 가지 방식

| 방식 | 하는 법 | 끝난 뒤 |
|---|---|---|
| 알아서 이어서 | `then` 을 `next` 로 연다. 겜마가 연 판은 이 값을 이어받는다 | 겜마가 결산을 읽고 다음 판을 연다 |
| 끝나면 멈춤 | `then` 을 `stop` 으로 연다. 진행 중이면 **Then** 으로 바꾼다 | Add-on 은 `Over` 로 남는다. 결산과 다시 보기는 그대로 보인다 |
| 부를 때만 | 「끝나면 멈춤」으로 둔다 | 운영자가 대시보드의 **Open** 을 누르거나, 겜마에게 「새 판 열어 줘」라고 말한다 |

- Add-on 에는 「몇 판까지」 같은 한도를 두지 않는다.
- 캠페인 하나는 라운드마다 낭독 한 번과 자리마다 Keeper 턴 한 번을 쓴다. 「알아서 이어서」는 이 비용을 쉬지 않고 쓴다. `then` 이 그 스위치다.

## 6. Rocq

### 6.1 모델

새 스위트는 `proofs/trpg_campaigns/` 다.

- Add-on 상태 `Empty | Playing n | Over n ending` 과 요청(열기, 끝내기, 그 밖의 쓰기)의 전이 함수. 상태와 요청의 짝 아홉을 모두 적는다.
- 사건 하나가 한 걸음이다. 쓰기 한 번은 여러 걸음일 수 있다(§2.2).
- `opens_next (then, ending)`.
- 결산 사실과 `points` 로 점수를 내는 함수. 판정은 성공 여부의 목록, 캐릭터는 서 있는지의 목록으로 둔다. 그래서 「성공 ≤ 판정」, 「생존 ≤ 캐릭터」는 가정이 아니라 정리다.

모델에는 법칙이 읽는 것만 둔다. 이름, 글, 시각은 두지 않는다.

### 6.2 법칙

| 이름 | 법칙 |
|---|---|
| C1 | `Playing` 에서 열기는 언제나 거절된다 |
| C2 | `Empty` 에서 열면 `Playing 1`, `Over n` 에서 열면 `Playing (n+1)` 이 된다 |
| C3 | 끝난 캠페인의 결과는 하나다. `Over` 에서는 열기 말고 모든 쓰기가 거절된다. `Empty` 는 열기만 받는다 |
| C4 | 다른 사실이 같으면 `GoalMet` 의 점수가 다른 어떤 결과의 점수보다 작지 않다 |
| C5 | 성공한 판정 수나 살아남은 수가 늘면 점수가 줄지 않는다 |
| C6 | 점수는 `goal + success × 판정 수 + survivor × 캐릭터 수` 를 넘지 않는다 |
| C7 | 요청이 어떻게 이어져도 Add-on 의 번호는 줄지 않는다. 그래서 두 캠페인이 번호를 같이 쓰지 않는다 |
| C8 | `opens_next` 는 `stop` 이거나 `Broken` 이면 언제나 거짓이다 |

### 6.3 정리로 보장되는 것과 전제로 남는 것

| 정리로 보장되는 것 | 전제로 남는 것 |
|---|---|
| 열기 요청의 받기와 거절 | 기록 한 줄 쓰기가 원자적으로 끝난다 |
| 끝난 뒤 쓰기의 거절 | 워커는 요청을 하나씩 처리한다. 새 번호를 정하는 동안 다른 쓰기가 끼지 않는다 |
| 점수 공식과 그 성질 | 칸이 정하는 끝(선택지 RFC §8 의 `decided`)은 `proofs/trpg_rules/` 가 보인다 |
| 다음 판 판정 | 겜마가 `opens_next` 를 읽고 지시문대로 연다 |
| 결과 갈래가 닫혀 있다 | 폴더 번호를 읽는 일(§2.1)이 모델의 번호와 같다 |

### 6.4 Python 과의 대조

대조는 룰셋 증명(#60577)과 같은 방식으로 한다.

- 추출한 모델로 상태 전이, 다음 판 판정, 점수의 대조표를 만든다.
- Python 에서 같은 일을 하는 함수가 같은 답을 내는지 시험한다. 상태 전이는 기록을 접는 함수와 `Flow.open` 이 대상이다.
- 시험은 `scripts/ci/tests/` 에 둔다.
- `proofs/` 와 `test_rocq_*` 는 이미 Rocq 검사를 부른다(`scripts/ci/pr_source_changes.py:67-68`). 대조하는 Python 파일은 `ROCQ_COMPARED` 에 더한다.

Add-on 을 OCaml 로 옮기면 대조표 대신 워커가 추출한 함수를 바로 부른다.

## 7. 운영에 올리기

- `Fresh state required`: Add-on 은 옛 `log.jsonl` 을 읽지 않는다. 운영에 올린 Add-on 은 캠페인 없이(`Empty`) 시작한다.
- 운영자가 한 번 할 일: 이미 만든 겜마 그룹의 지시문을 새 지시문으로 바꾼다. 템플릿은 이미 있는 그룹을 그대로 쓰므로(`lib/patchbay_templates.mli:9-12`) 판을 올려도 저장된 지시문은 바뀌지 않는다. 안내서에 이 단계를 적는다.
- 룰셋 파일에 `points` 가 생긴다. 그래서 룰셋 리더와 룰셋 대조 시험(`scripts/ci/tests/test_rocq_trpg_rules.py`)이 같이 바뀐다. 룰셋 Rocq 모델은 법칙이 읽는 칸만 두므로 바뀌지 않는다.
- 패키지는 이 RFC 층 2·3 과 선택지 RFC 층 2·3 이 모두 main 에 들어간 뒤 운영에 한 번 올린다. 두 RFC 모두 기록 모양이나 룰셋 파일을 바꾸므로, 기록 모양이 바뀌는 때를 한 번으로 모은다.
- 안내서의 「새 캠페인으로 다시 하기」 절은 「Open 으로 바로 연다」로 바꾼다. 파일을 옮기라는 단계는 지운다.

## 8. 측정

성공 조건은 둘이다.

- `then` 이 `next` 인 운영 캠페인이 끝난 뒤, 사람 손 없이 다음 캠페인이 열린다.
  - 앞 캠페인 기록의 `ended.at` 과 다음 기록의 `campaign_opened.at` 으로 확인한다.
  - 겜마의 `trpg_open` 도구 기록으로도 확인한다.
- 같은 캠페인의 결산이 화면, `trpg_table`, 대시보드 행에서 같은 값으로 보인다.

가짜 요청으로 운영을 돌리지 않는다.
실제 캠페인이 끝날 때 본다.

## 9. 층

| 층 | 내용 | 바뀌는 곳 |
|---|---|---|
| 1 | Rocq 모델, 법칙, 추출 | `proofs/trpg_campaigns/`, 증명 목록 |
| 2 | 캠페인 폴더, 이어서 받기, 끝 합타입, 목표와 `then`, id, 접기의 `ended` 뒤 거절, 대조 시험 | `addons/trpg-table/`, `scripts/ci/` |
| 3 | 결산, `points`, `opens_next`, **Then** 동작, 화면의 목록과 카드, `trpg_table` 의 `campaigns`, `trpg/campaigns` 행 | `addons/trpg-table/`, 룰셋 대조 시험 |
| 4 | `campaigns` 출력, 프리셋 케이블, 겜마 지시문, `trpg_open` 설명, 안내서 | `addons/trpg-table/`, `config/patch-templates/preset-trpg-table/`, `docs/guides/trpg-table.md` |

- 패키지를 운영에 올리면(§7) 운영 Add-on 은 캠페인 없이(`Empty`) 다시 시작한다.
- 층 4 가 나가고 운영자가 겜마 지시문을 바꿔야 겜마가 스스로 연다. 그 사이에는 운영자의 Open 이나 겜마에게 보낸 말로 연다.
- 룰셋 RFC 의 남은 층(두 번째 룰셋, 그림)은 이 RFC 다음에 간다.

## 10. 이 RFC 밖의 것

- 화면 주소를 대시보드에서 버튼으로 여는 일. Add-on 계약에 「이 기기에서 여는 주소」 형식을 두는 RFC 를 따로 쓴다. 카메라, 라디오, TRPG Add-on 이 같이 쓴다.
- TRPG Add-on 설치 여럿을 잇는 순위표
- 캐릭터를 캠페인 사이에 이어 가는 일(경험치, 성장)

## 11. 열린 질문

1. 목표를 꼭 적게 할지. 이 RFC 는 꼭 적게 한다. 목표 칸은 Add-on 이 세지만, 무엇을 향해 가는지는 목표 글이 정한다. 낭독 모델은 장면과 선택지를 그 목표에 맞춰 쓴다. 목표 글이 없으면 칸이 차도 무엇을 이뤘는지 말할 수 없다.
2. `then` 이 없을 때의 값. 이 RFC 는 비용이 덜 드는 `stop` 으로 둔다.
3. `basic` 룰셋의 `points` 값(100, 5, 20)
4. `trpg_table` 과 `trpg/campaigns` 에 싣는 결산 수(처음 값 5)
