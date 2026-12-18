---
rfc: "a-trpg-table-plays-campaign-after-campaign-and-tallies-each-one"
title: "TRPG 탁자는 캠페인을 이어서 받고, 끝난 캠페인마다 결산을 남긴다"
status: Draft
created: 2026-12-18
updated: 2026-12-18
author: claude
supersedes: []
superseded_by: null
related: ["a-trpg-campaign-picks-a-ruleset-and-the-game-master-draws-each-scene"]
---

# RFC: TRPG 탁자는 캠페인을 이어서 받고, 끝난 캠페인마다 결산을 남긴다

## 0. 요약

탁자는 캠페인 하나를 끝까지 돌리고 멈춘다.
다음 캠페인은 사람이 기록 파일을 옮겨야 열린다.
끝난 캠페인에는 「끝났다」와 글로 쓴 이유만 남는다.
누가 어떤 이야기를 어떤 규칙으로 했는지는 한곳에 모여 있지 않다.
목표를 이뤘는지는 적을 칸조차 없다.

이 RFC 는 네 가지를 바꾼다.
모두 `addons/trpg-table` 패키지, 그 Patchbay 프리셋, 증명 도구 안에서 끝난다.
`lib/`·`bin/`·대시보드는 바뀌지 않는다.

- **이어서 받기**: 캠페인마다 기록 파일을 하나씩 둔다. 진행 중인 캠페인이 없으면 탁자는 새 캠페인을 받는다.
- **목표와 끝**: 캠페인을 열 때 목표를 적는다. 끝은 글이 아니라 닫힌 합타입이다. 이야기를 끝내는 낭독은 목표를 이뤘는지 같이 답한다.
- **결산**: 끝난 캠페인마다 결산을 기록에서 계산한다. 결산에는 참가자, 전제, 목표, 룰셋, 라운드, 걸린 시간, 판정, 결과, 점수가 들어간다. 점수 공식의 값은 룰셋 파일에 있다.
- **다음 판**: 캠페인이 열리고 끝날 때만 바뀌는 출력을 더한다. 따로 켜고 끄는 「다음 판」 패치가 이 출력으로 겜마를 깨운다. 겜마는 결산을 읽고 다음 캠페인을 연다.
  사용자는 「알아서 이어서」, 「끝나면 멈춤」, 「부를 때만」 가운데 하나를 고른다(§5.4).

상태 전이와 점수는 Rocq 로 먼저 모델링하고 증명한다.
Python 워커는 추출한 모델의 대조표와 같은 답을 내야 한다.
Add-on 을 OCaml 로 옮기면 워커가 추출한 함수를 바로 부른다.

## 1. 지금 구조

### 1.1 탁자 하나에 캠페인 하나

- 기록은 상태 폴더의 `log.jsonl` 하나다.
- `Flow.open` 은 기록에 한 줄이라도 있으면 거절한다(`addons/trpg-table/flow.py:134`). 끝난 캠페인이 남아 있어도 거절한다.
- 다시 하려면 사람이 그 파일을 옮겨야 한다. 안내서도 그렇게 적는다.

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

### 1.3 목표가 없다

- `CampaignOpened` 에는 전제(`premise`)만 있다(`events.py:20-32`).
- 낭독 답의 `ended` 는 참·거짓 하나다(`narrate.py:67`). 파티가 이겼는지는 답에 없다.

### 1.4 끝난 뒤에는 아무도 깨지 않는다

- 탁자의 출력은 `scene`·`table` 둘이다(`addons/trpg-table/lane.toml:40-46`).
- 프리셋 케이블은 둘이다(`config/patch-templates/preset-trpg-table/patch.toml`).
  - 장면이 낭독되면 파티를 깨운다.
  - 파티가 모두 행동을 마치면 겜마를 깨운다.
- 겜마 지시문에는 라운드를 닫는 일만 있다.
- 캠페인이 끝나면 새 장면도 파티의 행동도 없다. 그래서 고리가 멈춘다.

### 1.5 Keeper 가 여는 요청 id

Keeper 의 `trpg_open` 요청 id 는 `keeper-` 뒤에 sha256 값을 붙인 것이다(`server.py:322`).
해시에는 자리, 언어, 전제가 들어간다.
캠페인을 이어서 받게 하면 같은 전제로 다시 도전할 때 같은 id 가 나온다.

### 1.6 판정 기록

`Declared.roll` 은 굴린 눈, 보정, 난이도를 남긴다(`rules.py:144`).
합계와 성공은 이 셋에서 읽고, 따로 저장하지 않는다.
결산의 판정 수와 성공 수도 같은 방식으로 읽는다.

## 2. 이어서 받기

### 2.1 기록 자리

- 캠페인마다 파일이 하나다: `campaigns/<번호>.jsonl`.
- 번호는 1부터 시작해 하나씩 는다.
- 파일의 첫 줄은 `campaign_opened` 다. 지금 `log.jsonl` 에 적용하는 규칙을 캠페인 파일 하나에 그대로 적용한다.
- 지금 캠페인은 번호가 가장 큰 파일이다.
- 번호 사이가 비어 있으면 탁자는 기록을 거절하고 까닭을 화면과 도구 답에 보인다.

### 2.2 받기와 거절

탁자의 상태는 셋이다.

| 상태 | 뜻 | 열기 요청 |
|---|---|---|
| `Empty` | 캠페인 파일이 없다 | 받는다. 1번 파일을 만든다 |
| `Playing n` | n번 캠페인이 끝나지 않았다 | 거절한다 |
| `Over n` | n번 캠페인이 `ended` 로 끝났다 | 받는다. n+1번 파일을 만든다 |

선언, 라운드 닫기, 낭독은 `Playing` 에서만 받는다. 지금과 같다.

### 2.3 옛 기록

탁자는 `log.jsonl` 을 읽지 않는다.
옮기는 코드도, 옛 꼴을 읽는 리더도 두지 않는다.
판을 올린 탁자는 `Empty` 에서 시작한다.
옛 파일은 지난 기록으로 그 자리에 남는다.
changelog 에 `Fresh state required` 로 적는다.

### 2.4 Keeper 요청 id

요청 id 의 해시에 새 캠페인 번호를 넣는다.
해시하는 값은 번호, 자리, 언어, 전제, 목표다.
같은 이야기로 다시 열어도 번호가 다르니 id 가 겹치지 않는다.
같은 Keeper 가 같은 요청을 두 번 보내면, 두 번째는 `Playing` 이라 거절된다.

### 2.5 다시 보기

- 화면 API 에 캠페인 목록을 더한다: `GET /api/campaigns`. 번호, 전제, 목표, 결과, 점수를 준다.
- `GET /api/frames` 는 `campaign=<번호>` 를 받는다. 없으면 지금 캠페인이다.
- 화면에는 캠페인을 고르는 목록과 끝난 캠페인의 결산 카드가 보인다.

## 3. 목표와 끝

### 3.1 열 때 적는 목표

- `trpg_open` 과 운영자의 Open 은 `goal` 을 받는다. 한 줄 글이고 꼭 있어야 한다.
- `CampaignOpened` 에 `goal` 을 더한다.
- 낭독 요청에도 목표를 싣는다. 모델은 장면마다 목표를 읽는다.

### 3.2 이야기를 끝내는 낭독

낭독 답의 `ended: bool` 을 `story` 하나로 바꾼다.
값은 셋 중 하나다.

- `goes_on`: 이야기가 이어진다.
- `goal_met`: 목표를 이뤄 이야기가 끝난다.
- `goal_missed`: 목표를 놓쳐 이야기가 끝난다.

「`ended` 가 참이면 다른 필드가 있어야 한다」 같은 조건 필드는 두지 않고, 열거 값 하나로 둔다.
스키마가 닫힌 집합을 검사한다.
틀린 답은 지금처럼 거절된 낭독이 된다.
목표를 이뤘는지는 낭독 모델이 정한다.
탁자는 낭독 글을 다시 읽어 판정하지 않는다.

### 3.3 끝은 합타입이다

`Ended.reason: str` 를 `Ended.outcome` 으로 바꾼다.

```
Outcome =
  | GoalMet               낭독이 목표를 이뤘다며 끝냄
  | GoalMissed            낭독이 목표를 놓쳤다며 끝냄
  | PartyDown             모든 캐릭터가 쓰러짐
  | StoppedByOperator     거절된 낭독 뒤 운영자가 끝냄
  | Broken(cause, detail) 탁자가 더 갈 수 없어 끝남

cause =
  | OperatorAnswerUnkeepable
  | DecisionUnanswered
  | NarrationRequestUnfit
```

- `detail` 은 증거로 남기는 글이다. 이 글을 읽어 갈래를 나누는 코드는 두지 않는다.
- Python 에서는 갈래마다 `@dataclass(frozen=True, slots=True)` 를 두고, `match` 와 `assert_never` 로 다룬다.
- 기록에는 `{"outcome": "goal_met"}` 이나 `{"outcome": "broken", "cause": "…", "detail": "…"}` 로 들어간다.
- 리더는 모르는 값을 거절한다.

## 4. 결산

### 4.1 기록에서 계산한다

결산은 캠페인 파일 하나를 접어 얻는 값이다.
따로 저장하지 않는다.
같은 파일이면 언제 계산해도 같은 결산이 나온다.

| 칸 | 읽는 곳 |
|---|---|
| 번호, id | 파일 번호, `campaign_opened.campaign_id` |
| 전제, 목표, 언어, 주제 | `campaign_opened` |
| 룰셋 | `campaign_opened.ruleset` 의 이름과 제목 |
| 참가자 | `characters` 와 `seat_joined`. 자리, 이름, 운영자 여부, 마지막 HP, 쓰러졌는지 |
| 라운드 | 마지막 `round_no` |
| 걸린 시간 | `campaign_opened.at` 부터 `ended.at` 까지 |
| 선언 | 자리마다 `declared` 수 |
| 판정 | 자리마다 굴린 판정 수와 그중 성공한 수 |
| 거절된 낭독 | `narration_refused` 수 |
| 결과 | `ended.outcome` |
| 목표까지 | 결과가 `GoalMet` 일 때의 라운드 수와 걸린 시간 |
| 점수 | §4.2 |

진행 중인 캠페인은 결과와 점수만 빈 채로 같은 칸을 보인다.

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

규칙은 넷이다.

- 세 값은 0 이상의 정수다. 리더는 음수와 빠진 키를 거절한다.
- 라운드 수와 걸린 시간은 점수에 넣지 않고 옆에 따로 보인다. 빨리 끝낼수록 점수를 주면 이야기를 서둘러 끝낼 이유가 생긴다.
- 룰셋 파일에는 이미 `score` 키가 있고, 능력치의 범위를 뜻한다(`rulesets/basic.json`). 그래서 새 키 이름은 `points` 다.
- `basic` 룰셋의 값은 위 예와 같다.

### 4.3 결산이 보이는 곳

- **화면**: 끝난 캠페인의 마지막 장면 뒤에 결산 카드가 나온다. 캠페인 목록도 보인다.
- **도구**: `trpg_table` 답에 `campaigns` 를 더한다. 끝난 캠페인의 결산을 최근 것부터 싣는다. 몇 개를 실을지는 패키지 상수 하나로 정한다(처음 값 5).
- **대시보드**: Lane 행 `trpg/campaigns` 를 캠페인마다 하나씩 낸다. readings 로 결과, 점수, 라운드를 보인다. 코어를 고치지 않아도 Add-ons 탭에 나온다.

## 5. 스스로 다시 열기

### 5.1 출력

```toml
# 캠페인이 열리거나 끝날 때만 바뀐다. 겜마를 다음 캠페인으로 깨우는 출력이다.
[world.outputs.campaigns]
lanes = ["trpg/campaigns"]
```

### 5.2 「다음 판」 패치

Patchbay 는 케이블 하나만 끌 수 없다.
켜고 끄는 `enabled` 는 패치 전체에 붙는다(`lib/patchbay/patchbay_toml.ml:503`).
그래서 다음 판을 여는 케이블은 놀이 패치에 넣지 않고, 프리셋 템플릿 `preset-trpg-table-next-campaign` 의 패치 하나로 따로 둔다.
이 패치를 꺼도 장면→파티, 파티→겜마 케이블은 그대로 돈다.

```toml
[[cables]]
id = "campaigns-to-gm"
from = "addon:trpg-table/trpg-table.out.campaigns"
to = "group:trpg-gm.in.dispatch_one"
wake = "now"
```

### 5.3 겜마 지시문

겜마 그룹 지시문에 갈래 하나를 더한다.

1. `trpg_table` 을 부른다.
2. 캠페인이 진행 중이면 지금 지시문의 라운드 닫기로 간다.
3. 캠페인이 없거나 끝났으면 `campaigns` 의 결산을 읽는다.
4. 전제, 목표, 룰셋, 주제를 정해 `trpg_open` 을 부른다. 같은 이야기에 다시 도전해도 되고, 새 이야기를 지어도 된다.

캠페인이 열릴 때도 `trpg/campaigns` 행이 바뀌므로 겜마가 한 번 더 깬다.
그 깨움은 2번에서 끝난다.

### 5.4 다음 판을 여는 세 가지 방식

사용자는 셋 중 하나를 고른다. 탁자 코드는 셋을 구별하지 않는다. 열기 요청이 어디서 왔는지만 다르다.

| 방식 | 하는 법 | 끝난 뒤 |
|---|---|---|
| 알아서 이어서 | 「다음 판」 패치를 켠다 | 겜마가 결산을 읽고 바로 다음 판을 연다 |
| 끝나면 멈춤 | 「다음 판」 패치를 끈다 | 탁자는 `Over` 로 남는다. 결산과 다시 보기는 그대로 보인다 |
| 부를 때만 | 패치를 끈 채로 연다 | 운영자가 대시보드의 **Open** 을 누르거나, 겜마나 다른 Keeper 에게 「새 판 열어 줘」라고 말한다. 그 Keeper 가 `trpg_open` 을 부른다 |

- 탁자에는 「몇 판까지」 같은 Gate 를 두지 않는다.
- 캠페인 하나는 라운드마다 낭독 한 번과 자리마다 Keeper 턴 한 번을 쓴다. 「알아서 이어서」는 이 비용을 쉬지 않고 쓴다. 「다음 판」 패치가 그 스위치다.

## 6. Rocq

### 6.1 모델

새 스위트는 `proofs/trpg_campaigns/` 다.

- 탁자 상태 `Empty | Playing n | Over n outcome` 과 사건(열기, 끝내기, 그 밖의 쓰기)의 전이 함수
- 결산 사실(성공한 판정 수, 살아남은 수, 결과)과 `points` 로 점수를 내는 함수

모델에는 법칙이 읽는 것만 둔다. 이름, 글, 시각은 두지 않는다.

### 6.2 법칙

| 이름 | 법칙 |
|---|---|
| C1 | `Playing` 에서 열기는 언제나 거절된다 |
| C2 | `Empty` 에서 열면 `Playing 1`, `Over n` 에서 열면 `Playing (n+1)` 이 된다 |
| C3 | 끝난 캠페인의 결과는 하나다. `Over` 에서는 열기 말고 모든 쓰기가 거절된다 |
| C4 | 다른 사실이 같으면 `GoalMet` 의 점수가 다른 어떤 결과의 점수보다 작지 않다 |
| C5 | 성공한 판정 수나 살아남은 수가 늘면 점수가 줄지 않는다 |
| C6 | 점수는 `goal + success × 판정 수 + survivor × 캐릭터 수` 를 넘지 않는다 |

### 6.3 정리로 보장되는 것과 전제로 남는 것

| 정리로 보장되는 것 | 전제로 남는 것 |
|---|---|
| 열기 요청의 받기와 거절 | 기록 한 줄 쓰기가 원자적으로 끝난다 |
| 끝난 뒤 쓰기의 거절 | 워커는 요청을 하나씩 처리한다. 새 번호를 정하는 동안 다른 쓰기가 끼지 않는다 |
| 점수 공식과 그 성질 | 낭독 모델이 목표를 옳게 판정한다 |
| 결과 갈래가 닫혀 있다 | 겜마가 지시문대로 연다 |

### 6.4 Python 과의 대조

대조는 룰셋 증명(#60577)과 같은 방식으로 한다.

- 추출한 모델로 상태 전이와 점수의 대조표를 만든다.
- Python 의 같은 함수가 같은 답을 내는지 시험한다.
- 시험은 `scripts/ci/tests/` 에 둔다.
- `scripts/ci/pr_source_changes.py` 의 `is_rocq_input` 에 새 경로를 더한다.

Add-on 을 OCaml 로 옮기면 대조표 대신 워커가 추출한 함수를 바로 부른다.

## 7. 판 올리기

- `Fresh state required`: 탁자는 옛 `log.jsonl` 을 읽지 않는다. 판을 올린 탁자는 빈 탁자로 시작한다.
- 룰셋 파일에 `points` 가 생긴다. 그래서 룰셋 리더와 룰셋 대조 시험(`scripts/ci/tests/test_rocq_trpg_rules.py`)이 같이 바뀐다. 룰셋 Rocq 모델은 법칙이 읽는 칸만 두므로 바뀌지 않는다.
- 안내서의 「새 캠페인으로 다시 하기」 절을 「Open 으로 바로 연다」로 바꾼다. 파일을 옮기라는 단계는 지운다.

## 8. 측정

성공 조건은 둘이다.

- 운영 탁자에서 캠페인 하나가 끝난 뒤, 사람 손 없이 다음 캠페인이 열린다.
  - 앞 캠페인 파일의 `ended.at` 과 다음 파일의 `campaign_opened.at` 으로 확인한다.
  - 겜마의 `trpg_open` 도구 기록으로도 확인한다.
- 같은 캠페인의 결산이 화면, `trpg_table`, 대시보드 행에서 같은 값으로 보인다.

가짜 요청으로 운영을 돌리지 않는다.
실제 캠페인이 끝날 때 본다.

## 9. 층

| 층 | 내용 | 바뀌는 곳 |
|---|---|---|
| 1 | Rocq 모델, 법칙, 추출, 대조표 | `proofs/trpg_campaigns/`, 증명 목록 |
| 2 | 캠페인 파일, 이어서 받기, 끝 합타입, 목표, 낭독 `story`, 요청 id, 대조 시험 | `addons/trpg-table/`, `scripts/ci/` |
| 3 | 결산, `points`, 화면의 목록과 카드, `trpg_table` 의 `campaigns`, `trpg/campaigns` 행 | `addons/trpg-table/`, 룰셋 대조 시험 |
| 4 | `campaigns` 출력, 「다음 판」 패치 템플릿, 겜마 지시문, 안내서 | `addons/trpg-table/lane.toml`, `config/patch-templates/preset-trpg-table/`, `config/patch-templates/preset-trpg-table-next-campaign/`, `docs/guides/trpg-table.md` |

- 층 2 가 나가면 운영 탁자는 빈 탁자에서 다시 시작한다.
- 층 4 가 나가야 겜마가 스스로 연다. 그 사이에는 운영자의 Open 이나 겜마에게 보낸 말로 연다.
- 룰셋 RFC 의 남은 층(두 번째 룰셋, 그림)은 이 RFC 다음에 간다.

## 10. 이 RFC 밖의 것

- 화면 주소를 대시보드에서 버튼으로 여는 일. Add-on 계약에 「이 기기에서 여는 주소」 형식을 두는 RFC 를 따로 쓴다. 카메라, 라디오, 탁자가 같이 쓴다.
- 탁자 여럿을 잇는 순위표
- 캐릭터를 캠페인 사이에 이어 가는 일(경험치, 성장)

## 11. 열린 질문

1. 목표를 꼭 적게 할지. 이 RFC 는 꼭 적게 한다. 목표가 없으면 결과가 `GoalMet`·`GoalMissed` 가 될 수 없다.
2. `basic` 룰셋의 `points` 값(100, 5, 20)
3. `trpg_table` 에 싣는 결산 수(처음 값 5)
