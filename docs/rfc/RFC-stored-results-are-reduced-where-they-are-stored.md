---
rfc: "stored-results-are-reduced-where-they-are-stored"
title: "저장된 큰 도구 결과는 모델이 나눠 읽지 않고 저장된 곳에서 줄인다"
status: Draft
created: 2026-12-22
updated: 2026-12-22
author: claude
supersedes: []
superseded_by: null
related: ["tool-results-age-out-of-context", "retained-results-carrier-shrinks-to-an-address"]
---

# RFC: 저장된 큰 도구 결과는 모델이 나눠 읽지 않고 저장된 곳에서 줄인다

## 1. 결정

1. 먼저 `Execute`의 `stdin_result`를 쓴다. 저장된 결과의 sha256을 주면 명령이 전체를 표준입력으로 읽는다.
2. WASM 실행기는 지금 넣지 않는다. §4의 조건이 하나라도 보이면 §5의 모양으로 만든다.

## 2. 일어난 일

2026-12-22까지 7일 동안의 `keeper_artifact_read` 기록이다. 빈 인자 호출과 실패는 뺐다.

| 항목 | 값 |
|---|---|
| 성공한 읽기 | 8,458번, 70.5 MB |
| 한 턴에서 읽은 결과 | 3,034개 |
| 두 번 이상 나눠 읽은 결과 | 1,123개, 읽기 6,547번 |
| 64 KiB 넘게 읽힌 결과 | 100개, 33.4 MB(전체의 47%) |
| 한 결과에서 가장 많이 읽은 양 | 9.5 MB, 읽기 583번 |

많이 읽힌 100개는 모두 같은 주에 `Execute`를 성공적으로 쓴 Keeper가 읽었다. 그래서 `stdin_result`로 줄일 수 있는 자리다.

## 3. 두 방법의 비교

| | `Execute` + `stdin_result` | host 안의 WASM |
|---|---|---|
| 새 실행기 | 없음 | 필요하다. 저장소에 WASM 실행 코드가 없다 |
| 쓸 수 있는 도구 | sandbox의 `jq`, `rg`, `python3` 등 | 미리 넣은 모듈만 |
| 걸리는 시간 | `Execute` 전체 중앙값 938 ms, p10 101 ms(명령 시간 포함) | 재지 않았다 |
| 격리 | 기존 sandbox와 승인 | 새 경계를 검토해야 한다 |
| `Execute`가 없는 Keeper | 못 쓴다 | 쓸 수 있다 |

WASM의 장점은 시작 시간과 `Execute`가 없는 Keeper다. 지금은 둘 다 근거가 약하다. 많이 읽힌 결과는 한 주에 100개라서, 호출마다 1초를 줄여도 한 주에 2분이 안 된다. `Execute`를 쓰지 않은 Keeper는 결과를 읽은 56개 중 1개였다.

## 4. 다시 판단하는 조건

`stdin_result`가 운영에 들어간 뒤 7일을 같은 방법으로 잰다. 아래 중 하나가 보이면 §5로 간다.

- 64 KiB 넘게 읽힌 결과의 바이트가 절반 이하로 줄지 않았고, 남은 것이 `Execute`를 못 쓰는 Keeper의 읽기다.
- `stdin_result` 호출에서 명령이 아니라 sandbox를 준비하는 시간이 절반을 넘는다.

줄지 않은 이유가 모델이 `stdin_result`를 고르지 않아서라면 WASM도 같은 문제를 겪는다. 그때는 도구 설명을 먼저 고친다.

## 5. 만든다면

- 입력은 sha256 하나와 필터 식 하나다. 읽을 권한은 `keeper_artifact_read`와 같은 곳에서 검사한다.
- 모듈은 빌드에 들어간 것만 쓴다. 모델이 만든 WASM은 받지 않는다.
- 모듈에는 파일, 네트워크, 시계, 환경 변수를 주지 않는다. 입력 바이트와 출력 버퍼만 준다.
- 메모리와 실행량 한도는 TOML에 둔다. 한도를 넘으면 잘린 답이 아니라 typed 오류로 끝난다.
- 큰 출력은 지금처럼 다시 저장하고 주소를 준다.

구현 전에 같은 과제로 셋을 비교한다: 나눠 읽기, `stdin_result`, WASM. 정답률, 입력 토큰, 걸린 시간을 적는다. 정답률이 `stdin_result`보다 낮으면 만들지 않는다.

## 6. 확인하지 못한 것

- WASM 실행기의 시작 시간과 OCaml 5.5에서의 연결 방법은 재거나 확인하지 않았다.
- 938 ms는 모든 `Execute` 명령의 시간이다. sandbox 준비 시간만 따로 재지 않았다.
- `stdin_result`의 운영 효과는 아직 없다. 모의 서버 실험만 했다.
