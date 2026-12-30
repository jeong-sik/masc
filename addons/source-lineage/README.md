# 출처 추적

한 원장에서 자료가 인용한 판본을 현재 판본과 대조하는 읽기 전용 Lane Add-on입니다. 문서 본문, 판단의 타당성, 정책 우선순위는 평가하지 않습니다. 원문 수집·열람 권한·정정과 과거 판본 보존은 원본 시스템이 담당합니다.

## 패치베이 강좌 83

**Lanes → 패치베이 강좌 → 업무별 실습**에서 `83` 또는 `lineage_state`를 검색합니다. 가상 명단으로 **출처 추적 현황 변경**을 받을 곳을 고릅니다. 실제 원장을 대조하려면 아래의 선택 설치를 사용하세요.

[예시 원장](example.json)의 출장 지침은 7판입니다.

| 자료 | 인용한 자료 | 마지막 관측에서 다시 볼 내용 |
| --- | --- | --- |
| `travel` 7판 | 원문 | 원장이 지정한 현행 판본 |
| `guide` 3판 | `travel` 6판 | 지침 6판과 7판의 차이 |
| `case-12` 1판 | `guide` 3판 | 요약은 같은 3판이지만 그 근거인 지침이 바뀜 |
| `faq` 2판 | `travel` 7판 | 인용 판본 일치 |

## 선택 설치

1. Python 3.11 이상과 [호스트 실행기](../../docs/guides/lane-addon-first.md)를 준비합니다. 서버에서 운영자만 고칠 수 있는 폴더에 `addons/protocol.py`와 `addons/source-lineage/`를 같은 구조로 둡니다. 패키지는 서버 계정으로 실행됩니다.
2. **Lanes → Add-on → + 등록 → 파일 경로로 찾기**에서 이 폴더의 `lane.toml` 절대 경로를 지정합니다. 예시는 설치 ID `sources`, 실행 그룹 `knowledge`를 사용합니다. **스냅샷 파일 연결**에서 소스 ID를 `kr-policy`로 정하고 서버의 `example.json` 사본을 선택합니다. [꺼진 선언 예시](example.toml)에서 두 경로를 환경에 맞게 바꿔도 됩니다.
3. 실행할 패키지와 원장 범위를 확인한 운영자가 **이 컴퓨터에서 직접 실행하도록 허용**을 선택하고 등록합니다. 설치를 켠 뒤 **상태 갱신**으로 `guide`와 `case-12`의 판본 차이를 봅니다.
4. **패치베이 → 업무 조합 → 83 → 설정 마법사**에서 `addon:knowledge/sources.out.lineage_state`에 해당하는 출력을 고릅니다. 이름이 같은 출력이 여러 개라면 실행 그룹과 설치 ID까지 확인하세요. 정책 해석용 반려 신호가 필요 없다면 해당 알림만 제외할 수 있습니다. 실제 수신자를 고르고 꺼진 초안부터 살펴보세요.

같은 파일의 행 순서를 뒤집어 새로 읽어도 알림이 다시 생기지 않습니다. `travel` 행만 제외한 원장을 읽으면 요약·결정·FAQ 세 건이 자료 누락으로 바뀝니다. 요약을 4판으로 올리고 7판을 인용하도록 고치면 요약은 일치하지만 결정은 계속 3판을 참조하므로 다시 살펴야 합니다.

## 입력

한 설치에는 한 적용 범위의 **현재 전체 원장** 한 개를 연결합니다. 관리 주체·지역·정보 접근 범위가 다르면 원장과 설치를 나누세요. 생산자가 내보낸 범위가 완전한지, 현행 판본이 맞는지는 생산자에게 확인합니다. 호스트가 입력을 보관하므로 본문, 실명이나 인증 정보는 넣지 마세요.

- `snapshot_file`은 예시처럼 `observations[].record`에 한 행을 둡니다. 변경분만 보내지 않습니다. 같은 실행 그룹의 [Lane 출력](../../docs/guides/lane-output-composition.md)을 쓰면 아래 선언을 유일한 소스로 두고 `rows[].fields`에 같은 행을 넣습니다.
- `scope`는 연결한 `source_id`와 같아야 합니다. `item_id`는 그 범위에서 유일한 자료 ID입니다. `revision`은 문자열이며 숫자 순서를 가정하지 않습니다. 공백뿐인 값, 양끝 공백, 제어 문자는 허용하지 않습니다.
- `kind`가 `source`인 원문은 `inputs`가 빈 배열입니다. `document`·`summary`·`decision`은 인용한 `item_id`와 `revision` 쌍이 하나 이상 필요합니다. 파생 자료를 고치면 그 자료의 판본도 갱신합니다.
- 같은 행과 같은 인용의 중복은 한 번만 셉니다. 같은 자료의 현행 행이 서로 다르거나 현재 판본끼리 서로를 인용해 순환하면 전체 대조를 보류합니다.

```toml
[[binding.sources]]
source_id = "kr-policy"
kind = "lane_output"
installation_id = "documents"
output_id = "citations"
selection = "latest_completed"
```

## 결과 읽기

`lineage_state`는 자료별 결과가 달라질 때 울립니다. `inputs`마다 인용 판본 `cited`와 현행 판본 `current`를 비교하세요. 같을 때만 연결을 따라가 그 자료의 근거까지 확인합니다. 다른 판본의 근거는 추정하지 않습니다.

| 상태 | 의미 |
| --- | --- |
| `aligned` | 등록된 원문이거나 연결된 인용 판본이 모두 일치합니다. |
| `review` | 직접 또는 간접 인용한 판본이 현행과 다릅니다. |
| `missing` | 인용한 자료를 전체 원장에서 찾지 못했습니다. 삭제 여부는 원본에서 확인합니다. |
| `mixed` | 판본 차이와 자료 누락이 함께 있습니다. |
| `unavailable` | 불완전한 입력, 범위 불일치, 충돌, 순환 등으로 대조할 수 없습니다. 전체 건수도 보류됩니다. |

마지막으로 성공한 관측 시점의 결과입니다. 입력이 호스트에서 거부되면 이전 결과가 남을 수 있으니 관측 성공 여부와 원장 사본 참조를 함께 확인하세요. 사본 참조는 집계 행에만 남습니다. 파일을 바꾼 직후에는 [상태 갱신](../../docs/guides/lane-addon-refresh.md)을 누르세요. 알림은 복구나 자료 제거 때도 바뀝니다. 알림만으로 정정·판정·집행을 시작하지 마세요.

자료와 파생 관계의 구분은 [W3C PROV-DM](https://www.w3.org/TR/prov-dm/)을, 변경을 따라 확인할 대상을 찾는 용례는 [Google Cloud의 데이터 계보 설명](https://docs.cloud.google.com/knowledge-catalog/docs/about-data-lineage)을 참고했습니다. 이 패키지는 위의 간단한 입력 형식을 사용합니다.

## 검증

GitHub Actions의 **Lane Add-on package images**에서 `mode=package_test`, `package=source-lineage`로 표준 입출력 시험을 실행합니다. **Test**의 `suite=test_lane_addon_native_runtime,test_patchbay_core`와 `patchbay_recipes=true`를 함께 사용하면 MASC가 읽은 예시 파일의 변경 알림과 강좌 배선의 엔진 판정을 각각 확인할 수 있습니다.
