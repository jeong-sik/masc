<p align="center">
  <img src="../assets/candle.svg" width="88" alt="MASC Keeper">
</p>

# 저장소 전략과 기여 절차

[English](CONTRIBUTOR-WORKFLOW.md) · [기여 안내](../../CONTRIBUTING.md)

문제 제기부터 검증과 인계까지, MASC에 변경을 기여하는 순서입니다.

| 지금 하려는 일 | 시작점 |
|---|---|
| **첫 기여** | [문서 수정 · fork · 첫 PR](#1-처음-기여하기) |
| **AI와 개발** | [세션 준비 · 책임 · 실행 경계](#2-ai-개발-세션-시작하기) |
| **팀 작업** | [Issue · Goal · Task · Board](#3-작업-조율하기) |
| **변경 검증** | [CI](#4-검증하고-ci-요청하기) · [리뷰와 통합](#5-리뷰하고-통합하기) · [증거와 재개](#6-증거-제출과-재개) |

> [!NOTE]
> 개발 계약의 기준은 [헌법](../constitution.xml)의 `execution_protocol`입니다.
> 이 문서는 적용 방법을 설명하며, 실제 검사 동작은 workflow와 스크립트에서 확인합니다.

```mermaid
flowchart LR
    A["문제와 이슈"] --> B["별도 브랜치에서 수정"]
    B --> C["Draft PR"]
    C --> D["독립 소스 리뷰"]
    D --> E["Main 통합"]
```

## 기본 저장소 전략

- `main`에 직접 뿌리를 두고 `gh stack`으로 유지하는 짧은 Stacked PR로 작업합니다. 맨 아래 PR은 `main`을, 이후 PR은 직전 브랜치를 대상으로 합니다.
  `main`은 **squash 병합 전용**입니다(저장소 설정과 `main` ruleset 강제). 피처·스택 브랜치에 다른 PR이나 `main`을 merge로 끌어들이지 않고, 장기 피처 브랜치 위에 여러 독립 스택이나 비-네이티브 체인을 매달지 않습니다. PR 하나에는 구체적인 결과 하나를 담습니다.
- **Native Stack은 맨 위 PR 하나로 스택 전체를 한 번에 병합합니다. 아래부터 한 층씩 병합하지 않습니다.**
  아래쪽 PR로 `merge-async`를 부르는 것도 같습니다. 한 층씩 넣으면 `main`이 움직일 때마다
  남은 층과 다른 스택이 다시 충돌합니다.
- 스택이 `main`과 충돌하면 `gh stack rebase`로 스택 전체를 다시 올리고 모든 층을 한 번에 push합니다(`gh stack push` 또는 `--force-with-lease`).
  자기 피처·스택 브랜치에서 rebase 후 `--force-with-lease`로 push하는 것은 표준 충돌 해소 경로이며, force-push를 피하려고 `git merge main`으로 우회하지 않습니다(`main`·`release/*` 및 타인 브랜치 보호는 유지).
  아래층만 고쳐 따로 push하지 않습니다. 충돌은 맨 아래 PR이 아니라 스택 단위로 보고합니다.
- 동시 작업은 별도 worktree로 격리합니다. Task claim은 담당을 조율하며 파일을 잠그거나
  다른 체크아웃을 수정할 권한을 주지는 않습니다.
- 생성한 증거와 소스 사본은 `artifacts/` 아래에 둡니다. 루트 Dune 설정은 이 디렉터리를
  소스 탐색에서 빼므로, 안에 복사된 빌드 설정과 링크를 읽지 않습니다.
  `.gitignore`만으로는 Dune의 소스 탐색을 막을 수 없습니다.
- GitHub Native Stack은 REST `stack`을 먼저 읽고 [전용 절차](NATIVE-GITHUB-STACKS.md)를 따릅니다.
  맨 위 PR을 병합하여 스택 전체를 한 번에 반영하며, non-main 직접 base만으로 부모 선행 병합이나 수동 retarget을 요구하지 않습니다. 스택의 모든 PR을 검토합니다.
- README는 제품 소개, CONTRIBUTING은 개발 시작, 매뉴얼은 사용법, 명세는 인터페이스,
  RFC는 설계 제안을 담습니다. 사실 주장은 소스와 측정한 동작으로 뒷받침합니다.
- 지침은 기준이 되는 곳에 둡니다. `AGENTS.md`는 진입 안내, 헌법은 코딩 에이전트 규칙을
  맡습니다. 런타임 프롬프트는 별도 파일입니다.
- 변경 범위, 실제 효과, 증거와 남은 한계를 함께 제출합니다. 컴파일 성공, 설치된 바이너리,
  실제 동작 관측은 각각 다른 것을 증명합니다.

## 1. 처음 기여하기

[CONTRIBUTING](../../CONTRIBUTING.md)에서 시작합니다. 문서 수정에는 OCaml 개발 환경이
필요하지 않습니다. 사실을 설명하는 문장을 바꾸기 전에 관련 소스와 매뉴얼을 읽으세요.
코드를 변경한다면 [README 소스 설치](../../README.md#from-source)의 준비물을 확인합니다.

### 문제와 중복 확인

기존 이슈를 고르거나 문제, 기대 결과, 확인 방법을 적습니다. 이슈, 열린·닫힌 PR과
현재 소스를 검색한 뒤 시작하세요.

```bash
gh issue list --repo jeong-sik/masc --state all --search "your topic"
gh pr list --repo jeong-sik/masc --state all --search "your topic"
rg "relevant_symbol" lib bin dashboard config docs
```

위 명령에는 GitHub CLI 인증과 ripgrep이 필요합니다. GitHub의 이슈·PR 검색과 에디터
검색을 사용해도 됩니다. 작은 수정은 연결된 이슈에 재현 방법을 적습니다. 공개 계약이나
넓은 구조를 바꾸려면 구현 전에 해당 이슈에서 논의하세요. 이미 해결하는 PR이 있으면
그 변경의 리뷰를 도울 수 있습니다.

### 브랜치 준비

쓰기 권한이 있다면 기존 clone에서 시작합니다.

```bash
git fetch origin main
git worktree add -b docs/your-topic ../masc-your-topic origin/main
cd ../masc-your-topic
```

쓰기 권한이 없다면 GitHub에서 fork를 먼저 만듭니다. `YOUR-LOGIN`을 자신의 GitHub
계정으로 바꾸세요. 다음은 새 clone에서 시작하는 순서입니다.

```bash
git clone https://github.com/YOUR-LOGIN/masc.git
cd masc
git remote add upstream https://github.com/jeong-sik/masc.git
git fetch upstream main
git worktree add -b docs/your-topic ../masc-your-topic upstream/main
cd ../masc-your-topic
```

기존 clone에서는 `git remote -v`로 확인하여 같은 remote를 중복 추가하지 않습니다.
아직 사용하지 않은 경로를 고르세요. 실행 테스트는 별도 base path와 빈 포트를 사용합니다.
소스 체크아웃과 `.masc`가 들어 있는 작업 공간은 다릅니다.

### 첫 문서 PR

첫 문서 수정은 사실을 설명하는 문장 하나부터 고쳐보세요. 번역이 있다면 함께 고칩니다.
변경한 주장과 링크를 소스로 확인하고 `git diff --check`로 공백 오류를 확인합니다.
Commit 후 `git push -u origin docs/your-topic`으로 올리고 템플릿을 사용하여
`jeong-sik/masc:main`으로 draft PR을 엽니다.
[CONTRIBUTING](../../CONTRIBUTING.md#pull-requests)의 설명대로
`changelog.d/<PR number>.md`를 추가하여 push한 뒤 ready로 전환합니다. 요약에는 잘못된
안내, 수정 내용, 확인한 것을 적습니다. CI는 4절, fork 통합은 maintainer가 담당합니다.

### 수정 전에 소스 찾기

| 변경 | 먼저 읽을 내용 | 소스 / 검증 진입점 |
|---|---|---|
| 제품 문서 | [README](../../README.md), 연결된 매뉴얼 | `docs/`, 변경한 주장과 링크의 소스 |
| Keeper 동작·지침 | [Keeper 매뉴얼](../KEEPER-USER-MANUAL.md), 헌법 | `lib/keeper/`, `config/prompts/keeper.md`, `test/` |
| Goal·Task·Board·완료 | 헌법의 도메인 규칙 | `lib/workspace/`, `config/tools/`, `test/` |
| Provider·레인 동작 | 관련 인터페이스와 설정 | `lib/runtime/`, `lib/runtime_model/`, `test/` |
| TUI·브라우저 UI | 기존 상호작용과 payload 계약 | `bin/masc_tui.ml`, `lib/masc_tui/`, `dashboard/`, `test/masc_tui_v2/` |
| CI·개발 정책 | 헌법의 execution protocol | `.github/workflows/`, `scripts/ci/`, `scripts/review/` |

시작 위치를 안내하는 표이며 영향받는 파일 전체 목록은 아닙니다. 호출 경로와 테스트를
따라가고 해당 영역에 적용되는 지침도 읽으세요. 계약 변경과 Keeper 런타임 프롬프트 변경은
각각의 이유와 증거가 필요합니다.

## 2. AI 개발 세션 시작하기

계획하거나 수정하기 전에 [AGENTS.md](../../AGENTS.md)와 [헌법](../constitution.xml)
전체를 읽습니다. 그다음 다음 순서로 진행합니다.

1. 체크아웃, 브랜치, 기존 변경, 최신 main을 확인합니다. 사용 중인 공유 체크아웃에는
   별도 worktree를 사용하고 기존 작업을 보존합니다.
2. 요청한 결과, 범위와 증거 조건을 적습니다. 실제 소스, 현재 리뷰와 실패 로그를 읽습니다.
3. 범위를 정한 변경을 구현합니다. 외부 코딩 세션은 로컬 Dune 빌드를 하지 않습니다.
   일반 스택은 소스 리뷰로 판단합니다. 구체적인 필요가 있을 때만 범위를 좁힌 개발 검사를
   요청하고 전체 CI는 Release/Tag 경계에서 실행합니다. CI를 기다리거나 반복 조회하지 않습니다.
4. 다음 작업 단위로 넘어갈 때 이전 작업에 적대적 리뷰 에이전트를 붙입니다. 발견한 내용을
   직접 판단하고 대응합니다. 서브에이전트 리뷰가 곧 다른 모델의 리뷰나 GitHub 승인은 아닙니다.
5. 인계할 때는 다음 행동과 그 근거를 남깁니다.

AI를 활용한 기여도 환영합니다. 제출한 작성자는 diff를 이해하고 인증 정보와 비공개
런타임 데이터를 보호하며 리뷰에 대응하고 증거를 정확하게 설명할 책임을 가집니다.
무엇을 누가 또는 어떤 에이전트가 확인했고 무엇은 확인하지 못했는지 적으세요.
생성된 결과와 셀프 리뷰만으로 런타임 동작이나 독립 승인을 증명할 수는 없습니다.

Keeper 메시지와 위임 요청은 운영자의 채팅 화면에도 보입니다. 사용자에게 답할 때처럼
자연스러운 띄어쓰기, 문장 부호와 문단 구분을 지키세요. 요청을 줄일 때는 반복을 덜거나
문장을 다시 쓰고, 단어 사이의 공백을 없애지 마세요. 인용한 원문, 코드, 경로와 식별자는
그대로 보존합니다.

**Commit 경계.** `.githooks`가 활성화되어 있으면 pre-commit은 `main`·`master`·`develop`에
하는 commit을 거절하고, pre-push는 일반 피처·스택 브랜치에 merge 커밋을 도입하는
push를 거절합니다(로컬은 `release/*` 예외, GitHub 필수 `changes` 검사는 동일 저장소 `release/v*`만 예외).
pre-push는 같은 저장소에 병합되거나 닫힌 PR만 있고 열린 PR은 없는 브랜치로 가는 push도 거절합니다.
인증된 `gh`로 GitHub에 묻고, 답을 받지 못하면 거절합니다.
두 hook 모두 빌드를 하지 않으므로 worktree 브랜치에서 hook을 켠 채로
commit합니다. 독립 소스 리뷰는 그대로 받으세요.

Keeper 레인은 도구 체인이 있으면 로컬에서 빌드·테스트할 수 있습니다. 해당 결과가 독립
소스 리뷰나 Release/Tag 전체 CI를 대신하지는 않습니다. 세션 권한, MCP 인증의
에이전트 이름, Keeper 이름은 별개입니다. 공용 Task 소유자 이름으로 다른 세션의 작업을 해제하지 마세요.

## 3. 작업 조율하기

GitHub Issue·PR은 공개 변경을 추적합니다. MASC는 공유 목표와 실행 기록을 더합니다.

| 기록 | 용도 |
|---|---|
| Issue | 문제, 기대 결과, 재현 증거와 논의 |
| Goal | 측정 지표, 읽을 수 있는 측정 출처와 목표값을 가진 공동 목표 |
| Task | 범위가 정해진 구현·리뷰 작업, 담당과 완료 조건 |
| Board | 팀이 볼 결정, 질문, 의존성과 진행 상황 |
| PR | 실제 diff, 검증, 리뷰와 main 통합 |

외부 기여자에게 MASC 참여는 선택 사항입니다. 공개 이슈와 PR은 운영자의 비공개 작업
공간에 접근하지 않아도 이해할 수 있어야 합니다. Goal에 속하는 작업은 Goal을 먼저
만들고 Task 생성 시 `goal_id`로 연결합니다. 독립 Task도 정상이며 나중에 Goal에 연결할 수 있습니다.
구현 전에 `claim`, 이어서 `start`를 사용합니다. 다른 사람이 맡았다면 논의하거나 다른 작업을
고릅니다. 자신의 `Claimed`·`InProgress` Task를 인계할 때는 요약, 증거와 다음 행동을 적어
`release`합니다. `AwaitingVerification`은 release할 수 없으므로 검증을 유지하고 인계
기록을 남깁니다. 자신의 Task를 포기한다면 검증 대기 중에도 사유와 함께 `cancel`할 수
있습니다. 취소는 완료로 계산하지 않습니다.

현재 세션이 제공하는 `masc_goal_upsert`, `masc_add_task`, `masc_transition`,
`masc_board_post` 스키마를 사용하세요. 이 문서는 변하는 도구 payload를 다시 정의하지
않습니다. 공개·비공개 진행 글에 관련 ID를 남기세요. Board 계획은 증거가 있을 때까지 계획입니다.

일상적인 작업 결과는 `masc_transition(action="submit_for_verification")`으로 한 번 제출하고
Task에 요약을 남기세요. 공개 PR 링크를 `handoff_context.evidence_refs`에 넣을 때는
`note:<URL>` 형식을 씁니다. 다시 제출하기 전에 검증 상태를 확인합니다.
후속 작업이 필요하면 담당 Keeper에게 Task ID와 다음 행동을 직접 보냅니다.
외부에서 `masc_broadcast`에 수신자를 쓰지 않으면 공개 기록과 스트림에만 남습니다.
공용 빌드 장애처럼 전원이 알아야 하는 소식에만 `@@all`을 쓰세요.

## 4. 검증하고 CI 요청하기

기존 셸·대시보드 fixture 검증은 [수동 검증 안내](FOCUSED-MANUAL-CHECKS.md)를 따릅니다. 바뀐 경계에 맞는 검사를 선택하고 각 검사가 증명하는 범위를 구분합니다.

변경한 동작과 구체적인 위험에 맞는 증거를 고릅니다. 문서는 변경한 주장의 소스를 읽고
링크·앵커·명령을 확인합니다. `git diff --check`는 공백 오류를 찾지만 동작을 증명하지
않습니다. 사람은 로컬 focused 검사를 사용할 수 있고 외부 코딩 세션은 2절을 따릅니다.
문구, 과거 개수와 소스 스타일 목록은 승인 조건이 아닙니다.

[scripts/pr-open.sh](../../scripts/pr-open.sh) 또는 GitHub fork PR 흐름으로 초안을 엽니다.
[PR 템플릿](../../.github/pull_request_template.md)을 채우고 이슈를 연결합니다.
diff와 증거가 준비되면 ready for review로 바꿉니다. PR을 열거나 PR에 push하면
필수 검사 `changes`, `type-check`, `rocq-proofs`가 돕니다
([pr-type-check.yml](../../.github/workflows/pr-type-check.yml)). `type-check`는
`docs/`, `changelog.d/`, `dashboard/` 밖 파일이 바뀌었을 때 `dune build @check`를 실행합니다.
`dashboard/` 안 파일이나 `schema.graphql`이 바뀌면 `dashboard` 작업이 Relay 검증(`relay:check`),
대시보드 type-check, 미도달 모듈 검사(`check:unreached`), lint(`oxlint`), 바뀐 `dashboard/` 파일을 가져다 쓰는
vitest(`vitest related`)를 돌립니다. 이 작업은 필수 검사가 아닙니다.

상태나 사건의 종류가 바뀌면 [Rocq 목록](../../proofs/suites.tsv)에서 관련 결정을 찾고
추출한 모듈이 제품에서 어디에 쓰이는지 확인하세요. 바뀐 생성자와 정리, OCaml의 분기
처리를 함께 검토합니다. 증명, 추출 파일, 검증기 시험, 워크플로나 그 결정 스크립트가 바뀌면
[pr-type-check.yml](../../.github/workflows/pr-type-check.yml)의 `rocq-proofs` 작업이 실행됩니다.
다른 PR에서는 건너뜀으로 표시됩니다. 호출부만 바뀌면
검증 입력은 그대로일 수 있으므로 실제 호출부도 시험하세요. [결과 확인 안내](ROCQ-VERIFICATION.md)에
따라 검증한 입력과 리뷰한 PR 커밋, 배포한 프로그램을 구분해 기록합니다.

[pr-check.yml](../../.github/workflows/pr-check.yml)은 소스·설정 문법과 credential 검사를
명시적 요청으로 실행합니다. 선택한 정확한 소스의 native TUI 검사에는 같은 소스의
서버·TUI와 파일 읽기 검사를 함께 만드는 `workspace-files` 시나리오도 있습니다.
[native TUI 검증 안내](NATIVE-TUI-PROOF.md)를 따르며, artifact만으로 설치나 실제
화면 검증을 주장하지 않습니다. [ci.yml](../../.github/workflows/ci.yml)은 스택
맨 아래 PR의 Core만 빌드합니다. 필요할 때만 짧고 가벼운 검사를 요청하세요.
헌법의 "2분 정도"는 검사 규모의 예시이며 강제 종료 시간이나 성공·실패 기준이 아닙니다.
의존성 캐시가 준비되지 않으면 더 오래 걸릴 수 있습니다. 실제로 성공한 완료 결과만
빌드 증거로 사용합니다.

main이 아닌 가지에 push하면 CI가 돌지 않습니다. 운영자가 요청한
`main-minimal-build.yml`은 main에 push될 때와 30분마다 main을 확인합니다.
문서·changelog 외 입력에 성공한 빌드 기록이 없을 때만 운영 실행 파일 3개를 빌드하고
전체 type-check와 대시보드 검증·번들 빌드(`relay:check`, `typecheck`, `check:unreached`, `vite build`)를 실행합니다. opam/Dune 캐시를
재사용하고 실제 빌드 SHA와 생략을 구분합니다. 일반 리뷰와 Release/Tag 요구사항은 같습니다.
`release/vX.Y.Z`에서는 먼저 [릴리즈 freeze](RELEASE-FREEZE.md)에 따라 포함 범위와
후보 SHA를 고정합니다. 이후에는 검토된 출시 차단 수리만 반영하며, main의 새 변경은
다음 버전에서 처리합니다. 고정된 후보에 main을 병합하거나 rebase하지 않습니다.
그다음 [release-candidate.yml](../../.github/workflows/release-candidate.yml)을 명시적으로 요청하여
같은 head의 전체 빌드·타입 검사·동작 테스트·설치 검증을 실행합니다. 태그 발행에도 전체
검사와 테스트가 필요합니다. 정확한 절차는 [CI와 리뷰 안내](../CI-REVIEW-WORKFLOW.md)를 따릅니다.

Dispatch에는 저장소 권한이 필요하며 fork 기여자는 maintainer에게 필요한 실행을 요청할 수
있습니다. CI를 기다리거나 반복 조회하지 않고 다음 작업을 진행합니다. 작업 경계에서 실제
결과를 확인하고 diff, base와 환경 실패를 구분하세요. 무관한 수정은 별도 스택에서 처리합니다.

필요한 focused 검사는 변경 파일에서 바뀐 인터페이스와 직접 소비자를 따라 선정합니다.
기록에는 `파일 → 변경 인터페이스 → 직접 소비자 → 실제 검증 타깃 → 명령과 결과`를
연결합니다. 해당 소비자를 검사하지 않은 초록 결과로 대신하지 않습니다. 이 기록은
위험별 검사 선택을 돕는 것이며 모든 일반 PR에 Core 빌드나 전체 CI를 추가하는 승인
조건이 아닙니다.

압축·재개·스트리밍·trace를 바꿀 때는
[런타임 연속성 판정 지도](runtime-continuity-authority.md)에서 기존 판정 소유자와
관련 수리 이력을 확인한 뒤 새 분류나 복구 경로를 추가합니다.

## 5. 리뷰하고 통합하기

main으로 들어가는 일반 PR은 squash 전용으로 [운영자가 요청한 자동 병합](NATIVE-GITHUB-STACKS.md#operator-requested-automatic-merge)을 적용합니다.
Ready가 되면 기본으로 켭니다. 일반 PR은 GitHub의 Auto-merge 예약으로 표시하고, Native Stack은 전체를 함께 병합하는 작업을 실행합니다.
단일 PR의 유효 승인은 GitHub가 판정합니다. 스택은 미병합 PR마다 `main` ruleset의 필수 비작성자 승인 수(현재 1계정, 고위험 변경은 서로 다른 2계정 권고)가 현재 커밋에 모이면 전체를 squash 병합합니다.
병합을 막아야 하는 지적은 CHANGES_REQUESTED로 남깁니다. COMMENTED 본문만으로는 자동 병합을 막지 않습니다.
리뷰어는 승인 전에 소스와 남은 지적을 확인합니다. Release/Tag는 전체 검증 후 수동으로 병합합니다.

작업 선택은 [PR 순찰 스킬](../../.agents/skills/masc-pr-patrol/SKILL.md)을 따릅니다.
리뷰를 맡길 Keeper의 이름과 역할을 확인합니다. 권한이 있으면 지정한 대상에게 직접
요청합니다. Keeper는 `masc_keeper_delegate`의 `target`과 `prompt`, 운영자와 외부
클라이언트는 `masc_keeper_msg`의 `name`과 `message`를 사용합니다. 원래 대상과
operation ID로 `masc_keeper_delegate_status`를 확인하세요. 권한이 거절된 요청을
워크스페이스에 옮겨 게시하지 않습니다.

PR 링크, 현재 head/base와 Native Stack 범위, 각자 맡을 관점, 검증 근거와 미검증
범위를 적습니다. 리뷰어끼리만 함께 논의할 때는 `masc_board_post`에
`visibility="direct"`와 각 대상이 받는 `@이름`을 명시합니다. 응답의 `audience`와
`unresolved`를 확인하고 글을 다시 읽습니다. 대상과 접수 결과를 기록하고 재시도
전에 기존 효과를 확인하세요. 글 등록과 `queued`는 제출만 뜻합니다. 실제 리뷰 결과는
GitHub에서 확인합니다.

Broadcast는 워크스페이스에 공개할 공지에 씁니다. 기록과 스트림은 모두에게 공개됩니다.
외부 MCP·HTTP 요청에 주소를 생략하면 `workspace_only=true`로 저장하고
Keeper 대화와 MCP 세션 수신함에는 복사하지 않습니다. 전원 공지에는 `@@all`을 씁니다.
Keeper가 보낸 공지와 브라우저 관리자가 직접 확인한 공지는 주소를 생략해도 전원에게 전달됩니다.
`@alpha @beta`로 쓰면 첫 대상만
깨움과 `mention_delivery` 접수 결과를 갖습니다. 나머지 등록된 대상은 다음 관찰에서
미처리 멘션으로 읽습니다. 대시보드 받은편지함에서 `primary_mention`은 그 접수 결과가
어느 주소에 해당하는지 보여 줍니다. 세션 이름이 정확히 일치하면 MCP 수신함에 한 번만 복사됩니다.
`@alpha @@all`에서는 `@@all`이 우선하므로 개별 호출과 멘션 접수 결과가 없습니다.
주소는 공백으로 구분합니다. 영문자, 숫자, `_`, `-`로 된 이름이나 `@리뷰어`처럼
공백 없는 한글 별칭을 쓰세요. 등록되지 않은 이름은 워크스페이스에 기록되며
전원에게 전달되지 않습니다. `@@리뷰어`처럼 지원하지 않는 선택자를 쓰거나
`@alpha/path`처럼 사용할 수 없는 주소만 쓰면 글 전체가 게시되지 않습니다.
문자 그대로인 `@이름`은 백틱으로 감싸세요. `request_id`, `seq`, `workspace_only`, `mention`,
`mention_delivery`, `fanout_state`를 기록하세요. 정확한 대상의 `accepted` 또는
`already_accepted`만 접수로 셉니다. passive·pending·deferred·rejected는 구분하고
`fanout_state=finished`만으로 개별 접수를 확정하지 않습니다.

GitHub 사용자·팀 리뷰 요청도 계정 배정 기록으로 쓰지만 Keeper 내부 전달이나 실행·리뷰·승인
완료를 대신하지 않습니다. 직접 메시지로 받은 PR도 아직 열려 있는지 먼저 확인합니다. head가 바뀐 CR은 실제 작성 Keeper가 확인되면
그 Keeper에게 재검토를 요청합니다. 공유 계정에서 작성 세션을 확인하지 못하면 미확인으로 남깁니다.

리뷰어는 계약과 현재 head의 diff를 기능·논리·코드 청결도 관점에서 독립적으로 검토합니다.
P0/P1/P2가 없으면 승인하고 P3는 모아서 나중에 처리합니다. 일반 리뷰에는 CI run이 필요하지
않습니다. 실행하지 않은 검사를 실행했다고 쓰지 않고 미확인 동작을 명시합니다. 지적마다
수정하거나 소스로 설명하고 문제가 해결된 스레드만 닫습니다. 범위·증거·남은 위험이 바뀌면
PR 본문도 갱신합니다.

Push하면 head가 바뀌므로 이전 리뷰가 새 변경을 증명하지 않습니다. 재검토 후 같은 GitHub
계정이 이후에 정식 승인을 제출하면 그 계정의 이전 변경 요청은 대체됩니다. 다른 계정의
변경 요청은 남으며, 다른 계정의 승인이나 CI 통과만으로 지적이 해결되지는 않습니다.
제출 순서는 리뷰 ID가 아닌 제출 시각으로 확인합니다. 최신 시각이 같거나 누락되면 순서는
미확인입니다. 같은 계정의 이후 승인은 원래 지적이 실제로 해결됐다는 증거가 아닙니다.
병합 담당자는 변경 요청과 댓글 원문, 수정 내용과 해결 근거를 다시 확인합니다.

GitHub는 PR 작성자 계정의 자기 승인을 허용하지 않습니다.
커밋의 author·committer 계정은 독립된 Keeper 세션들이 공유할 수 있으므로 계정 일치만으로
리뷰어를 배제하지 않습니다. 계정 일치 여부만으로 실제 리뷰 세션의 독립성을 증명할 수도 없습니다.

소스 리뷰 전에 현재 head와 base, 전체 diff를 읽습니다. 인증된 `gh`와 `jq`가 있으면
리뷰 결과를 GitHub에 바로 게시할 수 있습니다.

```bash
# Set repo and pr to the pull request being reviewed.
snapshot=$(gh api "repos/$repo/pulls/$pr")
head=$(printf '%s' "$snapshot" | jq -r '.head.sha')
gh pr diff "$pr" --repo "$repo"
# diff와 소스 문맥을 검토한 뒤 검토한 head를 지정합니다.
gh api --method POST "repos/$repo/pulls/$pr/reviews" \
  -f event=APPROVE -f commit_id="$head"
```

변경 내용이 달라지면 다시 리뷰하세요.
소스 검토를 마치면 CI 완료를 기다리지 않고 승인합니다. Release 병합·게시 때 전체 CI를 따로
확인합니다. 게시 후 리뷰 ID,
상태와 commit ID를 다시 확인합니다. 게시나 재조회 결과가 불확실하면 재시도 전에 기존 효과를
확인하세요. GitHub 승인만으로 실제 검토 세션, 당시 base·전체 diff 또는 Release run을 증명할 수
없으므로 실제로 검토한 범위와 미확인 사실을 구분해 설명합니다.

작성하거나 push한 세션은 그 PR을 독립 승인할 수 없습니다. Release에는 같은 head의 완료된
전체 검증 run을 별도로 기록합니다.

병합 전에 현재 리뷰와 댓글을 다시 읽습니다. 미해결 차단 리뷰나 이후의 FAIL/HOLD 판정이
있으면 통합하지 않습니다. GitHub 승인 상태만으로 비정형 댓글의 지적이 해결됐는지 자동으로
알 수 없으므로 원문과 해결 근거를 직접 확인합니다. Native Stack은 맨 위 PR 하나로 스택 전체를 한 번에 병합하며
아래부터 한 층씩 넣지 않습니다. base와 head의 변경을 검토한 뒤 진행합니다.
Native Stack이 아님이 확인된 일반 브랜치 체인만 부모부터 처리합니다.
통합할 때는 현재 [CI·리뷰 안내](../CI-REVIEW-WORKFLOW.md)를 참고합니다. 일반 스택은 소스 리뷰를 기준으로 하며 merge-compile 기록은 참고 사항입니다.
Release head는 완료된 전체 CI가 필요합니다. Fork 기여자는 maintainer에게 통합을 맡깁니다.
소스 승인을 관측하지 않은 빌드·런타임 동작의 성공으로 기록하지 않습니다.

정리 전에 병합된 커밋과 PR 상태를 확인합니다. 제출하지 않은 작업이 없는지 확인한 뒤
끝난 worktree와 브랜치만 정리합니다. 병합된 PR 브랜치에는 다시 push하지 않고 새 PR을 엽니다.

리뷰 재사용은 검토한 head·base·전체 diff identity와 변경 범위에 묶습니다. 코드 파일이
같더라도 base의 인터페이스나 소비자가 달라졌으면 그 영향을 다시 확인합니다. 판정은
기존 일반/Release 정책을 따르며 새 실행 결과를 읽지 않은 범위의 성공으로 확대하지 않습니다.

## 6. 증거 제출과 재개

[저장 위치 안내](WORKSPACE-STORAGE.ko.md)를 따른다. 새 실행 산출물은 저장소의
`artifacts/`에 쓴다. 증거는 PR 본문과 CI artifact에 두고 저장소에 커밋하지 않는다.

MASC Task는 요약과 증거를 담아 `submit_for_verification`으로 제출합니다. `done`은
스스로 완료하는 방법이 아닙니다. 현재 도구 스키마와
[증거 캡처 계약](../../lib/workspace/workspace_verification_store.mli)을 따르세요.
문장에 적은 경로·커밋·PR이 곧 파일 snapshot은 아닙니다. 변하는 테스트 출력은 크기가
정해진 artifact로 저장하고, 검증자가 읽어야 하는 공개 URL이나 고정된 Board/Fusion 참조를 제공합니다.

Goal의 측정 출처는 완료 판정자가 읽을 수 있어야 하며 목표값은 측정값과 비교할 수 있어야
합니다. 끝난 Task나 완료를 알리는 글만으로 Goal을 증명하지 않습니다. 증거와 함께 완료를
요청하고 검증과 사람의 최종 확인을 별도 단계로 둡니다.

인계에는 Goal·Task·Issue·PR ID, 브랜치와 worktree, 현재 SHA, 실행한 검사, 미해결 리뷰,
막힌 조건과 다음 행동을 적습니다. 재개하면 변경을 반복하기 전에 현재 상태부터 읽으세요.
중단된 명령이 이미 적용됐을 수 있습니다. 저장된 기록에서 이어가고 런타임 소유 파일을 직접 바꾸지 않습니다.

계약과 현 정책이 충돌하면 원계약·정책 조항·과거 판정·권한 있는 변경 결정의 좌표를
함께 남기고 유지/개정/종결을 결정합니다. 결정 전에는 새 정책의 증거를 옛 계약 충족으로
제출하지 않습니다.

상태 전이 기록은 실행 종료, 결과 수신 확인, 원장 현재 요약 갱신을 구분합니다. 각 시각과
원문 좌표를 남기고 기록이 없으면 미확인으로 표시합니다. 이전 실패·결정은 역사로 보존하며
현재 대기 목록에는 남은 항목만 둡니다. 재개 시 예약·인계 문구보다 대상의 현재 Task·PR·run
상태를 먼저 읽습니다. ready→리뷰, 수정→재심, 후보고정→검증, 종료→원장반영은 서로 다른
구간으로 측정하고, 전후 비교에는 같은 정의·표본 범위·미완료 표본 수를 사용합니다.

## 절차 문서 유지하기

Workflow, 스크립트, 도구 계약이나 실행 경계가 바뀌면 관련 절차도 같은 변경에서 고칩니다.
명령 예시는 실행 가능하게 쓰고 준비물을 표시합니다. 번역 문서도 함께 검토하세요.
정책 충돌은 헌법, 구현 주장은 소스를 기준으로 판단합니다. 빠진 구현은 빠졌다고 기록합니다.
