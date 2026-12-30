---
status: runbook
---

# Release Evidence

> Version source: [`dune-project`](../dune-project)
> Updated: 2026-10-10

증거는 릴리즈 산출물 게시 준비와 운영 준비를 구분합니다. 설치 가능한 후보의 검증과
태그·자산 게시가 성공했다고 fleet 연속성이나 performance SLO까지 통과한 것은 아닙니다.

## Artifact-publication-ready bundle

- exact source SHA: 후보 원장, 독립 소스 리뷰, 모든 후보 검증 단계와 산출물 identity 연결
- full type/compile: development/release OCaml과 Agent Core, dashboard 타입·payload 소비자 검사
- supported-platform installation: macOS ARM64 (macOS 26+)와 Linux x86_64/ARM64의 같은 후보 산출물 설치 검증
- declared essential behavior: 고정된 core flow와 변경 표면의 실제 동작 검사; 고정된 profile 버전·suite 목록·hash를 receipt에 기록
- artifact install smoke: 설치 경로에서 binary를 실행하고 version·isolated boot·`/health` 확인
- public API smoke: MCP `initialize`·`tools/list`, `masc_status`, GraphQL `dashboardShell` raw captures
- raw evidence: 실행 결과와 headers/body/json 정규화본·`server.log`, checksums와 배포 묶음

이 후보의 RC는 `config/release-behavior.json`에 고정된 `release-essential-v2`를 실행합니다.
같은 SHA의 full compile/type·지원 플랫폼 설치 검사·선언된 필수 동작을 모두 통과해야
산출물 게시 준비로 판정합니다. receipt의 profile·정확한 suite 목록·manifest hash가
태그의 manifest와 다르면 게시를 거부합니다. 선택을 실패 후 축소해 통과시킬 수 없습니다.
repository 전체 `@runtest` 회귀는 별도 manual lane이며 필수 profile 통과가 전체 회귀
또는 production-ready 판정을 뜻하지 않습니다.

## Production-ready bundle

위 artifact 증거에 Keeper fleet turn/evidence chain, performance SLO, generic Agent Core
package/source boundary 검증을 모두 추가해야 합니다. 네 gate 모두 REQUIRED이며
누락·blocked·not evaluated를 성공으로 간주하지 않습니다. artifact-publication-ready와
production-ready는 각각의 증거 범위로만 말합니다. 단순 게시 성공은 운영 준비 판정이 아닙니다.

공개 tag·asset·checksum이 검증된 후보와 일치하는지는 검증 후 게시 단계에서 확인합니다.
미게시 후보의 사전 검증에 이미 게시된 자산을 요구하지 않습니다.

## Canonical Commands

기본 smoke:

```bash
scripts/release-binary-smoke.sh _build/default/bin/main_eio.exe
```

evidence bundle 생성:

```bash
scripts/release-evidence.sh _build/default/bin/main_eio.exe artifacts/release-evidence/local-release-evidence.md
```

위 명령은 로컬 스모크 확인이나 이미 빌드된 바이너리 점검에 사용할 수 있습니다. 공식 릴리즈 후보 바이너리와 게시용 증거 묶음은 허용된 `release/v*` 브랜치 또는 `v*` 태그에서
[`Release Candidate Verification`](../.github/workflows/release-candidate.yml)의
`workflow_dispatch`로 생성합니다. 기존 태그를 대상으로 하는
[`Release`](../.github/workflows/release.yml)는 검증된 RC 산출물을 가져와 게시합니다.

## One-commit candidate verification

[릴리스 절차](guides/RELEASE-BRANCHES.md)에 따라 검토한 main 커밋에서
`release/vX.Y.Z`를 만듭니다. 그 브랜치에서 버전과 변경 기록을 정하고 후보 SHA를 고정합니다.
그 뒤에는 출시를 막는 결함만 후보에서 고칩니다. main은 평소처럼 병합합니다.
릴리스 범위를 맞추려고 작업 PR을 Draft로 돌리거나 Ready 전환·리뷰·승인·병합을 미루지 않습니다.

후보를 고정하기 전에 포함 수리, 테스트 변경, 릴리스 노트와 본문을 대조합니다.
후보 원장은 source SHA·ref·포함 변경·소스 리뷰 범위·run ID/attempt·산출물 identity를
연결합니다. 후보를 교체하면 이전 run, 새 SHA, 변경 범위, 교체 이유와 재검증 범위를
같은 원장에 남깁니다. 취소 이유가 미확인이면 미확인으로 기록하며, 모든 취소를 낭비로
세거나 취소 금지·추가 승인 절차를 만들지 않습니다.

태그를 만들기 전 검증할 release 브랜치의 한 커밋을 선택합니다. 아래 이름은 실제
release 브랜치로 바꿉니다. 같은 버전의 `release/vX.Y.Z-rcN`도 쓸 수 있습니다.
검증을 시작할 때 브랜치의 버전과 프로젝트 파일을 한 번 대조합니다.
이름이나 버전이 맞지 않으면 빌드와 설치 검증을 시작하지 않습니다.

```bash
gh workflow run release-candidate.yml --ref release/vX.Y.Z
```

이 실행은 같은 커밋의 `Full Check(full-check.yml)`, 명시된 출시 필수 동작 검사, 지원 플랫폼 `release-build.yml` 설치
검증과 최종 배포 자산 조립을 함께 호출합니다. 부분 suite를 선택하는
입력은 없습니다. 별도의 수동 전체 회귀 Test 워크플로는 루트 `@runtest`를 한 번 실행하고 Dune의 종료 코드로
판정합니다. 실패를 허용하는 목록이나 별도 재컴파일 경로는 없습니다.

`candidate-verification-<sha>-attempt-<n>` artifact는 커밋과 세 결과를 기록합니다.
실패·취소·건너뜀은 성공으로 기록하지 않습니다. 재실행 시 해당 job의
중간 자산을 교체합니다. 배포 묶음은 run별로 보존해 실패한 job만 재실행해도
이전에 성공한 설치 산출물을 사용하며, receipt는 attempt별로 보존합니다. 공개 Release는 생성하지
않습니다. 공개 게시에는 기존 버전 태그를 대상으로 하는 명시적 `publish=true` dispatch와
해당 커밋의 최신 성공 Full RC를 지정하는 `rc_run_id`가 필요합니다.
게시 단계는 최신 RC attempt의 검증 receipt와 같은 run의 성공한 배포 묶음을 내려받아 SHA-256을 확인하고,
검증된 파일과 RC에서 길이·날짜를 검사한 릴리즈 본문을 그대로 게시합니다. 빌드와 테스트를 반복하지 않습니다. 새 커밋을 태그할 때는
그 커밋으로 다시 실행해야 합니다.

브랜치에서 검증했다면 발행 직전까지 브랜치 끝, 태그, RC의 커밋이 같아야 합니다.
검증 기록에 적힌 ref도 실행한 브랜치와 대조합니다.
같은 버전의 릴리스 브랜치에 병합한 PR에서 독립 승인과 필수 검사를 확인합니다.
직접 반영한 변경은 릴리스 브랜치에서 `main`으로 연 PR 하나로 검토할 수 있습니다.
이 PR은 Draft여도 됩니다. 발행 전에 병합할 필요가 없습니다.
`main` 밖의 모든 커밋을 검토 범위에 포함하고 변경 요청을 해소합니다.
발행 준비와 직전 확인에서 승인받은 커밋과 필수 검사 대상을 대조합니다.
타입 검사나 증명 검사를 건너뛰었다면 해당 입력이 바뀌지 않았는지 확인합니다.
선택 검사가 끝나길 기다리거나 PR 검사를 다시 실행하지 않습니다.
버전 태그에서 직접 RC를 실행한 경우에만 태그 커밋이 main에 들어 있어야 합니다.
발행한 뒤에는 최신 main에 버전과 변경 기록, 릴리스 전용 수정을 별도 PR로 가져옵니다.
그 사이 main에 새로 생긴 변경 기록 조각은 보존합니다.

## Workflow Contract

- [`Release build and installation`](../.github/workflows/release-build.yml)는 macOS ARM64 (macOS 26+)와 Linux x86_64/ARM64를 모두 빌드합니다. 각 job은 `release-evidence-<arch>.md`와 raw captures를 `masc-<arch>` Actions artifact에 업로드합니다.
- 같은 job은 `scripts/install-smoke.sh dist <arch>`로 checksum 기반 설치, 설정 seed, 설치된 서버의 health와 대시보드를 검증합니다. Linux는 새 Ubuntu 24.04 container에서도 반복합니다.
- [`Release`](../.github/workflows/release.yml)는 기존 `v*` 태그에서 `rc_run_id`와 `publish=true`를 받아 검증된 RC 자산과 `SHA256SUMS`를 게시합니다. `publish=false`는 같은 검증과 다운로드만 수행합니다. 태그 push 자체는 자동 게시를 시작하지 않습니다. 게시 직전에 자산마다 워크플로·태그·커밋을 적은 출처 기록에 서명해 GitHub에 남깁니다. 기록을 남기지 못하면 게시하지 않습니다. 확인하는 명령은 [설치 문서](INSTALL.md#check-where-a-release-came-from)에 있습니다.
- 실패한 RC, 다른 커밋, 더 최신 RC가 있는 경우, 만료 또는 누락된 artifact, 체크섬 불일치는 게시를 거부합니다. 배포 묶음이 만료됐다면 같은 커밋의 RC를 다시 검증해야 합니다.
- 실제 발행은 출시 담당이 현재 운영자 결정, workflow 활성 상태와 고정 SHA의 검증을 확인한 뒤 실행합니다. 이 문서의 후보 검증 명령은 활성화·태그·발행을 요청하거나 승인하지 않습니다.
- 일반 `CI`의 main push에서 release evidence artifact가 생성된다고 가정하지 않습니다. 증거는 검증할 커밋의 `Release Candidate Verification` 실행에서 가져옵니다.
- release evidence는 docs-only narrative가 아니라, 실제 build artifact에서 재생성 가능한 산출물이어야 합니다.

## What This Proves

- 현재 build artifact가 설치 가능한 모양인지
- 실제 binary가 부팅되고 `/health`를 제공하는지
- MCP public surface가 최소 handshake를 만족하는지
- dashboard read model이 최소 조회 경로에서 깨지지 않는지
- 운영 준비 검증 결과가 첨부된 경우, keeper turn evidence chain과 agent core pin/boundary가 정량 기준을 만족하는지

## What This Does Not Prove

- 외부 배포 환경의 auth/secret/network 설정
- env-specific deployment smoke
- operator bearer-token workflow의 현장 구성
- 첨부되지 않은 performance SLO 또는 keeper continuity scenario

이 부분은 별도 deploy/runbook evidence가 있어야 합니다. 즉 local release bundle은 baseline proof이고, environment proof를 대체하지 않습니다.
