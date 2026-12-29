위에서 **예제 제목을 펼치면 파일 전문**이 보입니다. **예제 TOML 복사**는 클립보드에만 복사합니다. 일곱 예제 모두 `enabled = false`입니다. 각 예제에서 **바꿀 곳 → 들어올 사건 → 확인할 결과 → 반대 사례** 순으로 읽으세요. 실제 사용 환경에 맞춰 작성한 뒤 저장할 때는 패치의 ID와 소유권, 활성화 상태를 별도로 확인합니다.

### 처음 보는 한 줄을 화면으로 읽기

`group:builders.out.task_submitted`는 `builders` 그룹이 내보내는 **작업 제출**, `group:reviewers.in.dispatch_one`은 `reviewers` 그룹의 **구성원 1명** 잭입니다. `[[cables]]` 하나가 선 한 가닥입니다.

| 파일에 보이는 값 | 화면에서 확인할 것 |
|---|---|
| `[patch]`의 `enabled = false` | 패치 활성화 꺼짐. 보관만 함 |
| `operator_authority` | 운영자 전용 기능이 필요한 패치인지 확인 |
| `id`, `from`, `to` | 케이블 ID, 내보냄 잭, 받음 잭 |
| `when` | 이 선에서 다룰 사건의 필터 |
| `gate` | 해당 사건이 생겼을 때 통과 여부. 닫혀 있으면 건너뜀 |
| `wake` | `now` 즉시, `at_tick` 주기, `carry` 다음 턴, `steer` 진행 중 알림 |
| `exclude_actor` | 사건을 만든 사람을 수신 후보에서 제외할지 |
| `archetype` | `goal`·`pipeline`·`watch`·`solo` 중 표시할 분류. 사건 자체는 케이블이 고름 |

### 파일을 보고 직접 배선으로 옮기는 방법

1. **파일 01**을 펼쳐 `from`과 `to` 두 쌍을 읽으세요. 패치 ID는 파일 이름이나 저장할 ID로 정합니다. `[patch]` 안에 `id`를 더하지 않습니다.
2. 일반 편집기에서 같은 그룹이 있는지 확인합니다. 그룹 ID가 다르면 해당 그룹이 등장하는 모든 출발점과 목적지, 그룹을 참조하는 조건을 함께 바꿉니다. Keeper는 표시명과 실제 이름을 구분합니다.
3. **+ 새 패치**로 꺼진 초안을 만듭니다. 각 `[[cables]]`마다 내보냄과 받음을 직접 잇고 표의 조건을 선택합니다. **TOML** 미리보기에서 양끝과 시점, 제외 설정을 대조합니다. UI가 부여한 케이블 ID는 예제와 다를 수 있습니다.
4. **변경 검토**에서 빠진 선이 없는지 확인합니다. 그룹이나 설치가 없으면 이름만 흉내 내어 활성화하지 마세요. 꺼진 저장본에서 수신 대상을 먼저 확인합니다.

### 개인 MCP로 작업할 때

**읽기부터** `masc_my_patches`에서 패치 ID와 `editable`, `revision`을 확인합니다. `masc_my_patch_jacks`에 `module`로 `group:reviewers` 또는 `tool:masc_lane_act`처럼 한 모듈을 지정하면 완전한 잭 이름을 볼 수 있습니다. `produced`는 신호가 실제로 나오는 출력인지 알려 줍니다.

**쓰기 전** 새 ID에는 `create_only: true`를 사용하고, 저장된 패치를 수정할 때는 읽은 `revision`을 `expected_revision`으로 보냅니다. 두 값을 동시에 쓰지 않습니다. 원본이 바뀌었다면 최신 TOML부터 다시 읽습니다. 관리자 개인 토큰도 운영자 세션과 권한이 다릅니다. 예제 07과 패널·심판 설정은 운영자 화면에서 확인하세요.

**저장 후** `undelivered_cables`가 있으면 `keeper_absent`는 선언 누락, `owner_mismatch`는 소유자 불일치, `operator_patch_required`는 해당 Keeper가 받을 수 있는 패치 종류, `patch_owner_inactive`는 패치 주인의 계정 상태부터 봅니다. 이 목록만으로 그룹의 실제 전달 가능성까지 증명할 수 없습니다.
