---
name: diagram-in-chat
description: "Draws a flow, pipeline, state machine, message exchange or set of groups as a mermaid fence in chat, within what the terminal renderer can draw: graph or flowchart, sequenceDiagram, and stateDiagram/stateDiagram-v2, in a pane about 80 cells wide. Use when explaining steps, states or groupings to the operator instead of writing them out as a list."
---

# 채팅에 그림을 그린다

```` ```mermaid ```` 펜스는 대시보드와 TUI 채팅에서 그림이 된다. TUI 는 `masc-pele` 러너가 있으면
그림으로, 없으면 글자로 상자와 선을 그린다. 운영자가 어느 쪽으로 읽을지 모르니 글자로 그릴 수 있는
범위 안에서 쓴다. Slack·Discord·Telegram 에서는 그림이 되지 않고 소스가 보인다.

글자로 그리는 것은 세 종류다. `graph`/`flowchart`, `sequenceDiagram`, 그리고 `stateDiagram`/`stateDiagram-v2`.
나머지(`classDiagram`, `erDiagram`, `gantt`, `pie` …)는 러너가 없으면 소스가 그대로 보인다.

상태 머신은 `stateDiagram-v2` 로 쓰거나 `graph TD` 로 쓴다. `[*]` 는 시작/종료 상태로 그려진다.
전이 화살표는 `-->` 하나다. `note` 는 글자 그림에 나오지 않으니, 꼭 보여야 하는 말은
전이 라벨이나 상태 설명(`상태 : 설명`)에 넣는다.

## 폭이 제일 자주 문제다

터미널 창은 대개 80칸 언저리다. 옆으로 늘어놓은 사슬은 같은 사슬을 아래로 놓은 것보다
몇 배 넓다. **세로가 기본이다.** `graph TD` 로 쓰고, 정말 가로가 나은 것만 `LR` 로 쓴다.

`LR` 이 창보다 넓으면 TUI 가 스스로 `TD` 로 다시 그린다. 그래도 안 들어가면 그림 대신 소스가 보인다.
그럴 만큼 넓으면 라벨을 줄이거나 그림을 쪼갠다. `sequenceDiagram` 은 돌려 그릴 방향이 없다.

## 모양

| 쓰는 법 | 나오는 것 |
|---|---|
| `A[사각]` | 각진 상자 (`┌───┐`) |
| `A>깃발]` | 왼쪽이 `›` 로 들어간 상자 |
| `A[[서브루틴]]` | 이중선 상자 (`╔═══╗`, 서브루틴/프로세스) |
| `A[(데이터베이스)]` | 원통/실린더 상자 (`╓───╖`, 데이터베이스) |
| `A(둥금)` | 둥근 상자 (`╭───╮`) |
| `A([스타디움])` | 옆이 `( )` 인 둥근 상자 |
| `A((원))` | 모서리가 `/ \` 이고 옆이 `( )` 인 상자 |
| `A{판단}` | `⟨판단⟩` 이 든 각진 상자 |
| `A{{준비}}` | 모서리가 `/ \` 이고 옆이 `‹ ›` 인 육각 상자 |
| `A --> B` | 화살표 |
| `A --- B` | 머리 없는 선 |
| `A -.-> B` | 점선 |
| `A ==> B` | 굵은 선 |
| `A -->|라벨| B` · `A -- 라벨 --> B` | 선 옆에 글자 |
| `A & B --> C` | 두 노드에서 한 노드로 |

`<br/>` 은 `[ ]`·`( )` 상자에서 줄을 바꾸고, 다른 모양과 선 라벨에서는 공백이 된다. `%%` 로 시작하는 줄은 주석으로 건너뛴다.

## 묶음

```mermaid
graph TD
    subgraph Review ["심사 대기"]
        PR1["#33120 Patchbay 패널 심의"]
        PR2["#33121 JoJ 렌즈"]
    end
    subgraph Ready ["머지 대기"]
        PR3["#33110 support library"]
    end
    Review --> Ready
```

제목 붙은 상자가 나오고, 중첩도 된다. `direction LR` 을 subgraph 안에 쓰면 그 상자만
가로로 눕는다. `graph` 맨 위에 쓴 `direction` 은 무시된다. 헤더가 이미 방향을
정했기 때문이다. `stateDiagram` 은 맨 위의 `direction` 을 따른다.

**묶음끼리 잇는 선은 묶음 이름으로 쓴다** (`Review --> Ready`). 한쪽 끝은 묶음 안, 다른
쪽 끝은 묶음 밖에 있는 선이 하나라도 있으면 글자 그림 전체가 소스로 바뀐다. 이유는 화면에 나오지 않는다. 같은 묶음 안의 노드끼리 잇는 선은
그린다. 앞에서 노드로 쓴 이름을 subgraph 이름으로 다시 써도 소스가 보인다.

## 라벨에 괄호가 들어가면 따옴표로 감싼다

`A["고침 [HOLD: #1 참고]"]` 는 대괄호를 글자로 읽는다. 따옴표 없이 쓰면 첫 `]` 에서
라벨이 끊긴다.

## 안 그리는 것

`classDef`, `class`, `style`, `linkStyle`, `click` 은 글자 그림에서 읽고 버린다. 색으로 뜻을 실으려 하지 말고 라벨에 적는다.

노드가 자기 자신으로 가는 선이 있으면 글자 그림 전체가 소스로 바뀐다. `sequenceDiagram` 에서 자기에게 보내는
메시지는 그린다.

## 그리기 전에

- 노드가 열 개를 넘으면 대개 그림보다 표가 낫다.
- 순서가 정보가 아니면 화살표를 쓰지 않는다. 묶음만 보이면 되면 `subgraph` 로 충분하다.
- 라벨은 짧게. 라벨 폭이 곧 상자 폭이고, 상자 폭이 곧 그림 폭이다.

## 상태 머신(FSM)·형식 증명 도해를 표·코드와 짝짓기

`stateDiagram-v2` 나 `graph TD` 로 상태 머신이나 증명·관계 도해를 그릴 때는 그림 하나에 모든 조건과 코드를 구겨 넣지 않는다.

- **그림(`stateDiagram-v2` / `graph TD`)**: 상태·단계 이름과 핵심 전이 방향만 간결하게 보여준다.
- **Markdown 상태 전이·성질 표**: 각 행에 `현재 상태 | 입력/조건 | 다음 상태 | 불변식·성질` 을 정리해 검색·비교 가능하게 둔다.
- **언어 태그 펜스 코드 블록**: 정의·정리·구현 조각은 ```` ```rocq ````, ```` ```ocaml ````, ```` ```html ```` 처럼 정확한 언어 태그로 감싸 구문 강조와 복사를 살린다.

예시 조합:

````markdown
```mermaid
stateDiagram-v2
    [*] --> Even
    Even --> Odd : succ (+1)
    Odd --> Even : succ (+1)
```

| 현재 상태 | 전이 조건 | 다음 상태 | 성질 |
|---|---|---|---|
| `Even n` | `S n` | `Odd (S n)` | 홀짝 교대 |
| `Odd n` | `S n` | `Even (S n)` | 두 번 적용 시 항등 |

```rocq
Inductive even : nat -> Prop :=
| ev_0 : even 0
| ev_SS : forall n, even n -> even (S (S n)).
```
````
