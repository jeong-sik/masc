---
rfc: "main-carries-one-release-pr-kept-current"
title: "main 에는 늘 최신인 릴리즈 PR 하나가 있고, 그 PR 을 병합하면 릴리즈가 잘린다"
status: Draft
created: 2026-11-27
updated: 2026-12-26
author: claude
supersedes: []
superseded_by: null
related: []
---

# main 에는 늘 최신인 릴리즈 PR 하나가 있고, 그 PR 을 병합하면 릴리즈가 잘린다

> **2026-12-26 결정 변경 안내:** 이 초안은 `check_tag_ancestor`를 유지하고 늘 최신인 릴리스 PR을 `main`에 병합해 릴리스를 자르는 안을 다룬다. 현재 저장소는 이 안을 채택하지 않고 `release/v*` 브랜치에서 검증·발행한 뒤 별도 PR로 `main`에 되가져오는 절차를 쓴다. `scripts/ci/prepare-release-publication.py`의 `check_tag_ancestor`는 `check_candidate`로 바뀌었다. 버전 태그 단독 RC만 `main` 포함을 요구하고, `release/v*` 브랜치 RC는 `main` 밖에 있는 커밋마다 독립 승인된 PR이 있어야 발행을 허용한다. 최신 절차는 [릴리스 안내서](../guides/RELEASE-FREEZE.md)와 [릴리스 증거 문서](../RELEASE-EVIDENCE.md)를 본다.

## 0. 요약

릴리즈를 자를 때마다 main 이 멈춘다. 버전 올림 PR 이 만든 시점의 changelog 조각만 모으기 때문이다.
그 PR 이 들어가기 전에 다른 PR 이 하나라도 병합되면 조각이 빠진다. 그래서 리더가 `MASC_RELEASE_FREEZE=1` 로 main 을 세운다.

이 RFC 는 버전 올림 PR 을 워크플로가 늘 최신으로 유지하게 한다. main 에 push 가 있을 때마다 그 PR 을 다시 만든다.
PR 이 낡지 않으니 main 을 세울 일이 없다. 릴리즈를 자를 때는 그 PR 만 잠깐 고정(hold)하고, 검사와 승인을 받아 병합한다.
고정하는 동안에도 main 은 병합을 받는다. 그 사이 들어온 PR 은 병합 직전의 rebase 와 re-bump 로 이번 버전에 접는다.

- D1: 워크플로가 main 의 최신 커밋에서 `scripts/bump-version.sh` 를 돌려, 릴리즈 PR 하나를 열거나 갱신한다.
- D2: 컷은 릴리즈 PR 을 hold 하고, main tip 으로 rebase·re-bump 한 head 로 검사·승인을 받은 뒤 손으로 병합하는 일이다. 병합 커밋에 태그를 달고 RC 를 돌린다. (이 초안 작성 당시에는 `check_tag_ancestor`를 그대로 두는 전제였으나, 2026-12-26 이후 현재 절차는 [릴리스 안내서](../guides/RELEASE-FREEZE.md)의 브랜치 발행 규칙을 따른다.)
- D3: 릴리즈 흐름은 `MASC_RELEASE_FREEZE` 를 읽지도 쓰지도 않는다. 이 변수는 운영자의 장애 브레이크로만 남는다.
- D4: 릴리즈 범위는 언제 병합하느냐와 feature flag 로 정한다. 태그 트리에 접지 않은 조각이 남으면 RC 가 실패하고, 다시 접어 태그를 옮긴다. 같은 버전을 다시 내지 않기로 하면 다음 버전이 조각을 접을 때 실패가 끝난다(D2).

## 1. 지금 일어나는 일

### 1.1 2026-11-27 v0.83.6 컷

| 시각(UTC) | 일 |
|---|---|
| 04:58 | 리더가 컷을 시작하며 `MASC_RELEASE_FREEZE=1` |
| 06:35 | 버전 올림 PR #55142 Ready(base `a8a00684`, 파일 32개: `changelog.d` 29, `CHANGELOG.md`, `dune-project`, `masc.opam`) |
| 07:20 | 운영자가 동결을 끔. 그때까지 #55142 리뷰 0건 |
| 07:24 | sweep 이 스택 #55045 를 병합. 조각 4개가 #55142 밖에 생김 |
| 07:43 | 리더가 동결을 다시 켬. 이유: "#55142 가 다시 낡지 않게" |
| 08:03 | 운영자가 다시 끔 |

- 동결된 약 2시간 20분 동안 병합 0건, 새 PR 50건이었다. 그 전 6시간은 34건 열리고 31건 병합됐다.
- 리더 세션 기록은 규칙(「`MASC_RELEASE_FREEZE` 는 운영자 비상 브레이크 전용」)을 읽고도 "지난 6번의 릴리즈가 모두 동결을 썼다"를 따랐다.
- 지시문이나 규칙을 고쳐도 같은 압력이 남는다. 버전 올림 PR 이 낡는 구조가 그대로이기 때문이다.

### 1.2 릴리즈 브랜치로 돌아가지 않는 이유

이 저장소는 릴리즈 브랜치를 이미 써 봤다.

- v0.49.0·v0.50.0: 릴리즈 브랜치가 main 에 squash 커밋으로 돌아왔다. 태그가 main 의 조상이 아니게 됐고, `git describe` 가 v0.48.0 을 골랐다(#42169, `scripts/bump-version.sh` 주석).
- v0.70.0: 릴리즈 브랜치에서 조각을 모았고, 그 모음이 main 에 닿은 건 PR 95개가 지난 뒤였다.
- v0.77.0: 태그를 단 bump 커밋이 main 에 닿지 않았다. 같은 bump 가 다른 커밋으로 들어왔다(#54183). 그래서 `check_tag_ancestor` 가 생겼다(#54262).

main 이 squash 병합만 받는 한, 브랜치에 단 태그는 main 에 같은 커밋으로 들어오지 않는다.

## 2. 결정

### D1. 릴리즈 PR 은 워크플로가 만든다

- 새 워크플로 `.github/workflows/release-pr.yml` 이 main push, 매일 00:05Z 예약, `workflow_dispatch` 에서 돈다. 00:05Z 실행은 절 제목의 날짜를 새 날짜로 바꾼다(D2 의 날짜 검사).
- 릴리즈 PR 에 `release-hold` 라벨이 있으면 갱신하지 않고 끝난다(D2).
- 한 번 돌 때 하는 일
  1. main 최신 커밋을 받는다.
  2. 다음 버전 번호를 정한다(D1.1).
  3. `scripts/bump-version.sh <버전>` 을 돌린다. 지금 리더가 손으로 하는 것과 같은 스크립트다. 조각 검사(`check`, `folded`)와 조각 모음(`assemble`)이 그 안에서 돈다. 이어서 `scripts/check-version-truth.sh` 를 돌린다.
  4. 결과를 고정 브랜치 `release/next` 에 force-push 한다.
  5. 열린 릴리즈 PR 이 없으면 연다. 있으면 제목(`chore(release): vX.Y.Z`)과 본문만 고친다.
- 갱신 job 은 `concurrency` 그룹 하나로 한 번에 하나만 돌고, 기다리던 실행은 가장 새것만 남긴다. 태그 job(D2)은 이 그룹에 넣지 않는다.
- 스크립트가 실패하면(조각 형식 오류 등) PR 을 고치지 않고 실패로 끝난다. 실패한 이유는 run 로그와 PR 댓글에 남긴다.

#### D1.1 다음 버전 번호

- 기본값은 마지막 태그의 patch 를 하나 올린 번호다.
- minor 이상은 `workflow_dispatch` 의 `version` 입력으로 운영자나 리더가 정한다. 그 번호는 컷이 끝날 때까지 쓴다.
- 조각 분류로 정하지 않는 이유: `CHANGELOG.md` 의 0.83.1~0.83.6 여섯 절에는 모두 `Added` 와 `Changed` 가 있었지만, 여섯 번 모두 patch 였다(2026-11-27 대조).

#### D1.2 토큰

- `GITHUB_TOKEN` 으로 연 PR 에서는 필수 검사(`changes`·`type-check`)가 바로 돌지 않는다. GitHub 문서: "events triggered by the `GITHUB_TOKEN` will not create a new workflow run". `pull_request` 의 opened·synchronize 는 예외지만, 쓰기 권한자가 "Approve workflows to run" 을 눌러야 돈다.
- 그래서 GitHub App 설치 토큰이나 PAT 로 push 하고 PR 을 연다. 어느 계정을 쓸지는 운영자가 정한다(Q1).

### D2. 컷은 hold 한 릴리즈 PR 을 손으로 병합하는 일이다

- 릴리즈 PR 은 자동 병합되지 않는다. 병합기는 head 가 `release/` 로 시작하는 PR 을 건너뛴다(`scripts/review/approval-auto-merge.py:226`·`:414`, `scripts/review/approval-merge-sweep.py:481`). Release/Tag 후보는 그 head 의 full CI 가 끝나야 받는다. 이 동작은 바꾸지 않는다.
- 컷 순서
  1. 리더가 릴리즈 PR 에 `release-hold` 라벨을 단다. 워크플로가 갱신을 멈추고, head 가 고정된다.
     - 고정하는 이유: ruleset 의 `dismiss_stale_reviews_on_push` 때문에 갱신마다 승인이 지워진다. 11-26 09:04Z~11-27 08:48Z 의 main push 는 108번이고 간격 중앙값은 3.7분이었다.
  2. 병합 직전에 `release/next` 를 main tip 으로 rebase 하고 `scripts/bump-version.sh <버전>` 을 다시 돌려, 그 시점의 모든 조각을 접어 force-push 한다.
  3. 그 head 로 full CI 와 작성자 외 1계정 승인을 받는다. push 하면 이전 승인은 지워지므로 rebase 할 때마다 다시 받는다.
  4. 리더가 새 스크립트 `scripts/release/merge-release-pr.sh` 로 병합한다. 스크립트는 다음을 확인한 뒤 `gh pr merge --squash --match-head-commit <head>` 를 부른다.
     - `release-hold` 라벨이 있다.
     - `## [X.Y.Z]` 절 제목의 날짜가 오늘(UTC)이다. `release-build.yml` 은 태그 커밋의 committer 날짜를 `--expect-date` 로 요구하기 때문이다. 날짜가 다르면 라벨을 떼고 다시 만든다.
     - main tip 이 head 의 조상이다. 그사이 main 이 움직였으면 거절하고, 2번부터 다시 한다.
- 태그는 그 병합 커밋에 건다.
- 릴리즈 PR 이 병합되면 main 에 squash 커밋이 하나 생긴다. 이 커밋이 `dune-project` 의 버전을 바꾸고, 같은 번호의 태그는 아직 없다.
- `release-pr.yml` 의 태그 job 이 main push 마다 돈다. 취소 그룹 밖에서 돌고, HEAD 가 아니라 "버전을 바꿨고 태그가 없는 가장 새 main 커밋"을 찾는다. 다음 push 가 바로 따라와도 태그가 빠지지 않는다. 찾으면 세 가지를 한다.
  1. 그 커밋에 `vX.Y.Z` 태그를 단다.
  2. 그 태그로 `release-candidate.yml` 을 dispatch 한다.
  3. `release-hold` 라벨을 뗀다.
- 발행(`release.yml`)은 지금처럼 운영자 승인 뒤에 돌린다. RC run id 를 넘기는 방식도 그대로다.
- 이 초안은 태그 커밋이 main 의 조상이라 `check_tag_ancestor` 를 바꾸지 않는 전제였으나, 2026-12-26 이후 현재 발행 경로는 `check_candidate`를 쓴다([릴리스 안내서](../guides/RELEASE-FREEZE.md)).
- `changelog-fragments.py unfolded` 가 아닌 이유로 RC 가 실패하면 지금처럼 앞으로 간다. main 에서 고치고, 릴리즈 PR 이 다음 patch 로 다시 만들어지고, 그걸 병합한다.
- `changelog-fragments.py unfolded` 가 실패하면 같은 버전을 다시 접는다(re-fold). 이때 태그는 이미 있다.
  1. main tip 에서 re-fold 브랜치를 만들고(이미 만든 것이 있으면 main tip 으로 rebase 하고) `scripts/bump-version.sh <같은 버전>` 을 다시 돌린다. 절 제목 날짜는 새 커밋의 UTC 날짜로 맞춘다.
  2. re-fold PR 을 force-push 해, CI 와 승인을 받아 병합한다.
  3. 태그를 그 병합 커밋으로 옮기고 RC 를 다시 돌린다. 발행하지 않은 버전의 태그만 옮긴다. 이미 발행했으면 다음 patch 로 간다.
  - re-fold 병합은 `dune-project` 버전을 바꾸지 않으므로 태그 job 은 태그를 옮기지 않는다. 리더가 손으로 옮긴다. 그동안 `release-pr.yml` 이 만든 다음 버전 PR 은 병합하지 않는다.
  - 선례: `v0.83.6`(`faa6484d`)와 `v0.83.8`(`60f56a28`) 태그는 컷 뒤에 병합한 exempt·접기 커밋을 가리킨다.
- 반복 실패의 끝: re-fold 로 같은 버전을 다시 내지 않으면, 남겨진 조각은 다음 버전 릴리스 PR 에서 접는다(또는 그 전에 전용 접기 PR 을 낸다). 그 시점부터 검사가 통과한다. 그때까지 `changelog-fragments.py unfolded` 의 실패는 "아직 다음 버전으로 안 접힌 조각이 있다"는 신호다.

### D3. 릴리즈 흐름에는 동결이 없다

- `release-pr.yml`·`release-candidate.yml`·`release.yml` 은 `MASC_RELEASE_FREEZE` 를 읽지도 쓰지도 않는다.
- 이 변수와 `freeze-exempt` 라벨은 운영자가 장애 때 자동 병합을 세우는 브레이크로만 남는다. 지금 코드(`scripts/review/release-freeze.py`)는 바뀌지 않는다.
- 릴리즈 PR 을 기다리는 동안에도 main 은 병합을 받는다. hold 전에는 그 PR 이 다음 갱신에서 릴리즈 PR 에 모이고, hold 뒤에는 D2 의 rebase·re-bump 로 접는다.

### D4. 범위는 시점과 flag 로 정한다

- 릴리즈에 무엇이 들어가는지는 "언제 릴리즈 PR 을 병합하느냐"로 정한다.
- 코드는 병합 시점의 main 전체가 들어간다. 노트(`## [X.Y.Z]`)는 릴리즈 PR 의 base 까지만 담는다.
  - hold 뒤에 main 에 들어온 PR 도 병합 직전 rebase 와 re-bump 로 이번 절에 접는다(D2).
  - 태그 트리의 `changelog.d` 에는 `README.md` 와 옛 `### Exempt` 조각만 남을 수 있다. 다른 조각이 남으면 `changelog-fragments.py unfolded` 가 실패하고 RC 는 실패다. 해소는 D2 의 re-fold(같은 버전을 다시 내는 길)이고, 다시 내지 않으면 다음 버전이 조각을 접을 때 실패가 끝난다(D2).
  - main ruleset 은 `strict_required_status_checks_policy=false` 라 GitHub 은 낡은 base 의 병합을 막지 않는다. 병합 스크립트의 확인과 `gh pr merge` 사이에 들어온 PR 은 이 확인으로 막지 못하고, RC 가 잡는다.
- 아직 내보낼 수 없는 기능은 feature flag 나 opt-in 설정 뒤에 둔다. 지금 `docs/guides/RELEASE-FREEZE.md` 에 이미 있는 방침이다.
- 리더는 릴리즈 시점을 정한다. PO(`masc-productor-owner`)는 기능 단위나 마일스톤 단위로 무엇이 다음 릴리즈 전에 main 에 닿아야 하는지 나눈다.

## 3. 바뀌지 않는 것

- main 은 squash 병합만 받는다. (초안 작성 당시에는 `check_tag_ancestor`로 모든 태그가 main 조상이어야 했으나, 2026-12-26 결정으로 `release/v*` 브랜치 발행 경로가 추가됐다. 자세한 조건은 [릴리스 안내서](../guides/RELEASE-FREEZE.md)를 본다.)
- 조각 형식과 `check`·`folded` 검사는 그대로다. `changelog-fragments.py unfolded` 는 태그 트리에 접히지 않은 조각이 남으면 실패한다(D4).
- RC 세 축(compile·behavior·installation)과 발행 절차, 운영자의 발행 승인은 그대로다.
- 릴리즈 PR 도 다른 PR 처럼 작성자 외 1계정 승인 뒤 병합된다.

## 4. 위험과 대응

| 위험 | 일어나는 일 | 대응 |
|---|---|---|
| 갱신이 승인을 지운다 | `dismiss_stale_reviews_on_push` 라서 갱신마다 승인이 사라진다. main push 간격 중앙값은 3.7분이다 | 컷할 때 `release-hold` 로 head 를 고정한다(D2) |
| 리뷰어가 볼 게 많다 | 파일 30개 남짓, 대부분 조각 삭제 | 새 검사 `release-pr` 가 "이 PR 의 diff 는 base 에서 `bump-version.sh` 를 돌린 결과와 같다"를 확인한다. 리뷰어는 버전 번호와 `CHANGELOG.md` 문장만 본다 |
| hold 중 main 이 움직인다 | 접지 않은 조각이 태그 트리에 남으면 RC 가 실패한다 | 병합 직전에 rebase·re-bump 하고 병합 스크립트가 main tip 을 확인한다. 남은 틈은 `changelog-fragments.py unfolded` 가 잡고 re-fold 한다(D2) |
| 컷이 자정(UTC)을 넘긴다 | 절 날짜와 태그 committer 날짜가 달라 RC 가 실패한다(`--expect-date`) | 병합 스크립트가 날짜를 확인하고 거절한다. 00:05Z 예약 갱신이 hold 아닌 PR 의 날짜를 바꾼다 |
| 다음 push 가 태그 job 을 밀어낸다 | 버전 커밋의 실행이 취소되면 태그가 빠진다 | 태그 job 은 취소 그룹 밖에서 돌고, 태그 없는 가장 새 버전 커밋을 찾는다 |
| 토큰이 새면 | 그 계정으로 push·PR 이 가능하다 | 토큰 권한을 `contents`·`pull-requests` 두 가지로 좁히고, `release/next` 브랜치 하나만 쓴다 |

## 5. 확인 방법

- 구현 PR 의 시험
  - 버전 번호: 입력이 없으면 patch, `version` 입력이면 그 번호.
  - `release-hold` 라벨이 있으면 갱신하지 않는다.
  - 병합 스크립트는 라벨이 없거나, 절 날짜가 오늘(UTC)이 아니거나, main tip 이 head 의 조상이 아니면 거절한다.
  - `changelog-fragments.py unfolded` 는 트리에 접히지 않은 조각이 남거나 조각 형식이 틀리면 실패한다.
  - 태그 job 은 버전 커밋 뒤에 다른 커밋이 와도 그 버전 커밋에 태그를 단다.
  - 같은 main 커밋에서 두 번 돌면 브랜치 내용이 같다.
  - 조각 형식 오류면 PR 을 고치지 않고 실패한다.
- 배포 뒤 실측(다음 릴리즈 두 번)
  - Keeper 가 `MASC_RELEASE_FREEZE` 를 켠 횟수: 0 이 목표다(기준선: v0.83.6 컷에서 리더가 2번).
  - 릴리즈 기간(릴리즈 PR 병합 결정 → 발행) 중 main 병합 수: 0 보다 크다(기준선: 동결된 약 2시간 20분 동안 0건).
  - 릴리즈 PR 을 손으로 rebase·re-bump 한 횟수와 re-fold 횟수: 목표를 정하기 전에 기록한다.

## 6. 다른 방법

| 방법 | main 동결 | 릴리즈마다 손이 가는 일 | 저장소 규칙 변경 | 판단 |
|---|---|---|---|---|
| 지금(손으로 만든 버전 올림 PR) | 리더가 건다 | 컷, rebase, 재생성, 동결 관리 | 없음 | 동결 압력이 남는다 |
| 이 RFC(늘 최신인 릴리즈 PR) | 없음 | hold 라벨, rebase·re-bump, full CI·승인, 병합 스크립트 | 워크플로·스크립트 추가, 토큰 | 채택 제안 |
| 릴리즈 브랜치 + 백포트 | 없음 | 브랜치 자르기, 백포트, main 으로 되돌리기 | `check_tag_ancestor`를 `check_candidate`로 교체(브랜치 전용 커밋별 승인 PR 검증 포함), 노트 범위 계산 변경 | 2026-12-26 채택([릴리스 안내서](../guides/RELEASE-FREEZE.md)) |

참고한 제품: release-please 는 "Rather than continuously releasing what's landed to your default branch, release-please maintains Release PRs"이고 "These Release PRs are kept up-to-date as additional work is merged" 다. 병합하면 changelog 를 고치고, 커밋에 태그를 달고, GitHub Release 를 만든다(https://github.com/googleapis/release-please). 이 RFC 는 태그·RC 까지만 자동으로 하고 발행은 운영자 승인으로 남긴다.

## 7. 열린 질문

- Q1. 릴리즈 PR 을 여는 계정: GitHub App 을 새로 둘지, 기존 Keeper 계정의 PAT 를 쓸지.
- Q3. 릴리즈 PR 승인을 누가 하는지: 코드 리뷰 Keeper 가 할지, 운영자가 할지.
- Q4. 태그와 RC dispatch 를 워크플로가 할지, 지금처럼 리더가 할지. 이 RFC 는 병합을 사람이 하므로 그 뒤는 워크플로에 맡기는 쪽을 제안한다.
- Q5. rebase 뒤 CI 와 승인을 기다리는 동안 main 이 움직이면 병합 스크립트가 거절한다. 동결 없이(D3) 병합이 성립하는지는 재지 않았다. 11-26~27 의 main push 간격 중앙값은 3.7분이었다(D2).

## 8. 이 RFC 가 채택되면 같이 고칠 것

- `docs/guides/RELEASE-FREEZE.md`: 절차를 D1~D4 로 바꾼다. 비상 브레이크 절은 남긴다.
- 리더(`e-masc-the-leader`) 지시문: 릴리즈를 자르는 일이 릴리즈 PR 병합이라는 사실을 덧붙인다.
