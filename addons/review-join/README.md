# 합의 대조

여러 역할이 같은 안건을 검토했는지 보여 주는 읽기 전용 Lane Add-on이다. 예를 들어 계약서 7판에는 법무의 7판 의견과 재무의 6판 의견만 있으면 재무 검토가 남아 있다. 새 원장을 읽을 때마다 현재 상태를 계산한다. 결재 접수, 신원 확인, 권한 부여, 서명은 원래 업무 시스템에서 처리한다.

## 연결하기

1. Python 3.11 이상과 [호스트 실행기](../../docs/guides/lane-addon-first.md)가 준비된 곳에서 `addons/protocol.py`와 이 폴더를 함께 둔다. 서버 계정으로 실행되므로 운영자만 변경할 수 있는 경로를 사용한다.
2. **Lanes → Add-on → + 등록 → 파일 경로로 찾기**에서 서버의 `lane.toml` 절대 경로를 적는다. 설치 ID는 `joint-review`, 실행 그룹은 `contracts`로 정한다. **스냅샷 파일 연결**에서 소스 ID는 `contracts`, 서버의 스냅샷 경로는 [가상 계약 한 건](example.json)을 둔 절대 경로로 지정한다. 운영자가 실행 파일을 신뢰하는 경우에만 **이 컴퓨터에서 직접 실행하도록 허용**을 선택한다. **설정 저장 및 등록** 시 [선언 예시](example.toml)와 같이 꺼진 상태로 저장된다. 등록한 입력과 범위를 확인한 후 켜면 관측이 시작된다.
3. **패치베이 → 업무 조합**에서 01을 고른다. 첫 두 알림은 업무를 제출했을 때 검토 담당에게 전달한다. 합의 대조 알림은 별도로 설치한 `addon:contracts/joint-review.out.review_state`를 고르고 계약 담당에게 연결한다. 두 검토 요청을 보냈다는 사실만으로 원장에 의견이 기록되지는 않는다.
4. 재무 의견의 `revision`만 `"6"`으로 바꾼 파일을 넣고 Add-on의 **상태 갱신**을 누른다. `waiting`과 `finance`가 보인다. 7판으로 복원하고 다시 갱신하면 `ready`가 된다. 외부에서 파일을 바꿀 때는 [갱신 조건](../../docs/guides/lane-addon-refresh.md)을 확인한다.

출력은 **현황이 바뀌었다는 신호**다. 동의 철회, 입력 장애, 안건이 사라진 경우에도 바뀐다. 수신자는 결과 행을 다시 읽어야 한다. 특히 실행 전에는 원래 시스템에서 현재 권한과 같은 요청의 유효 상태를 다시 확인한다. 이 출력만으로 외부 작업을 시작하지 않는다.

## 원장 형식

이번 관측에 유효한 신청과 의견을 한 번에 내보낸다. 변경분만 보내지 않는다. 원본 시스템이 철회 및 대체 이력과 각 역할의 유효 자격을 관리한다. `snapshot_file`은 예시처럼 `observations[].record`에 각각 한 행을 둔다. 같은 실행 그룹의 [Lane 출력](../../docs/guides/lane-output-composition.md)을 쓰려면 선언의 유일한 `[[binding.sources]]`를 다음처럼 바꾸고 각 `rows[].fields`에 같은 행을 넣는다.

```toml
[[binding.sources]]
source_id = "contracts"
kind = "lane_output"
installation_id = "contracts-erp"
output_id = "register"
selection = "latest_completed"
```

- 두 행 모두 `tenant`, `case_id`, `action`, `revision`, `policy`, `request_id`가 일치해야 한다. 같은 법인·안건·행위에는 현재 요청 하나만 둔다. 요청자나 결재선이 바뀌면 새 회차로 내보낸다.
- `type = "request"`에는 `requester`와 필요한 역할의 중복 없는 배열 `roles`를 둔다. `type = "review"`에는 `role`, `actor`, `decision`(`agree`, `reject`, `withdraw`), 법인 내 고유한 `receipt`를 둔다. 각 역할의 현재 결정만 내보낸다.
- 역할 목록 외의 값은 모두 비어 있지 않은 문자열이다. 계정이 여러 개여도 같은 사람은 동일한 내부 식별자를 쓴다. 원본은 호스트가 보관하므로 본문, 실명, 인증 정보는 넣지 않는다.
- 한 요청의 검토가 빠지거나 철회되면 `waiting`, 반려가 있으면 `rejected`, 모든 필수 역할이 독립적으로 동의하면 `ready`다. 같은 영수증의 같은 행은 한 번 센다.
- 자기 검토·겸직 검토·역할 충돌은 `invalid`다. 읽기 실패, 불완전한 원장, 모호한 활성 요청, 같은 영수증의 충돌, 알 수 없는 값은 `unavailable`과 불완전한 coverage로 드러난다. 입력 자체가 호스트에서 거절되면 이전 성공 행이 남을 수 있으므로 현재 관측의 성공 여부도 확인한다.
- 출력에 신청자와 검토자 이름을 복사하지 않는다. 검토 대상과 영수증 번호, 빠진 역할, 반려한 역할을 대조할 수 있다. 권한 있는 원장으로 돌아갈 때 해당 식별자를 쓴다.

### 동작 시험

저장소 루트에서 공유 호스트의 실행 조건에 맞춰 `agent-check -- python3 addons/tests/test_review_join.py -v`를 실행한다. 테스트는 실제 표준 입출력 명령으로 원장 바꿈, 누락, 중복, 충돌, 서로 다른 법인, 입력 복구를 확인한다.

원격에서는 수동 워크플로 **Lane Add-on package images**에서 `mode=package_test`와 `package=review-join`을 선택한다. 이 패키지의 표준 입출력 시험만 실행하며 이미지는 만들지 않는다.
