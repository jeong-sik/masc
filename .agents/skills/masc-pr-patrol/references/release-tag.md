# Release/Tag 검증

`release/vX.Y.Z`에서 명시적으로 `release-candidate.yml` Full CI Cycle을 실행한다.
소스 리뷰 승인은 CI가 끝나기 전에 낼 수 있다. Release 병합·게시 판정에는 현재 head·branch의 최신 `release-candidate.yml` run이 완료·성공하고 필수 빌드·타입·기능·설치 검증도 성공해야 한다. 완료된 Full CI run은 별도로 기록한다. 발견한 결함은 head와 근거를 담아 남기고 run을 지어내지 않는다.
필수 작업이 실패·대기·skip·미등록이면 릴리스 성공 증거가 아니다. 일반 스택에 이 조건을 확대하지 않는다.

로그를 읽을 때 source review, 실행 결과, 병합, 배포, 실제 동작을 구분한다.
CI를 확인하는 동안 피처 개발을 멈추지 않는다. CI 자체 개선은 별도 스택에서 진행한다.

[릴리스 후보 규약](../../../../docs/guides/RELEASE-FREEZE.md)에 따라 릴리스 담당 작업에서
선택한 버전과 후보 SHA를 먼저 확인한다. 변경 이력 PR의 병합 결과를 후보로 제안했다면
GitHub의 `mergeCommit.oid`로 그 결과를 검사하고, 이미 후보가 정해져 있으면 그 SHA를 검사한다.
전체 이력을 가진 저장소에서 후보의 `dune-project` 버전을 읽고
`python3 scripts/changelog-fragments.py release-coverage --version VERSION --head CANDIDATE_SHA`를 실행한다.
누락은 검사한 SHA와 함께 기존 릴리스 작업에 기록한다. 후보 이후의 병합은 다음 버전 작업으로 둔다.
릴리스 담당자가 차단 사유와 포함 범위를 기록하고 후보를 교체하면 새 SHA에서 다시 검증한다.
