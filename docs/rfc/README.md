# RFCs — masc

이 디렉터리는 아직 구현되지 않았거나 진행 중인 MASC 설계 제안을 보관한다. 개발 규칙은
[헌장](../constitution.xml)과 [소스 리뷰 및 CI](../CI-REVIEW-WORKFLOW.md)에서 확인한다.

## 정책

- **파일명**: 신규 RFC는 `RFC-<slug>.md`(예: `RFC-keeper-background-wait-tool.md`)로 작성한다. slug는 소문자·숫자·하이픈만 사용한다.
- **수명**: RFC는 진행 중인 제안만 둔다. 구현이 끝났거나, 다른 RFC로 대체됐거나, 하지 않기로 한 RFC는 지운다. 결정은 코드와 명세(`docs/spec/`)에, 경위는 git 기록에 남는다.
- **삭제 정합성**: RFC 파일을 삭제할 때는 다른 문서와 남은 RFC의 링크 및 `related:` 참조를 같은 변경에서 함께 정리한다.
- **Multi-phase RFC**: 한 설계를 여러 문서로 나눌 때는 같은 slug prefix를 사용하고 본문에서 현재 명세를 직접 참조한다.

## Frontmatter 표준

새 RFC는 본문 첫 번째 `#` 헤더 위에 다음 YAML frontmatter를 둔다.

```yaml
---
rfc: "keeper-background-wait-tool" # 파일명의 slug와 일치
title: "Short Imperative Title"
status: Draft                      # Draft | Active
created: 2026-05-12                # ISO date
updated: 2026-05-12                # 본문 의미 변경 시 갱신
author: <github-handle>
related: []                        # 직접 참조하는 현재 RFC slug 목록
---
```

### Status 정의

| 값 | 의미 |
|---|---|
| `Draft` | 작성 중 또는 구현 시작 전 설계 제안 |
| `Active` | 설계 합의 후 구현이 진행 중이며 아직 완료되지 않은 RFC |

## 검색

- 단일 RFC 읽기: `cat docs/rfc/RFC-<slug>.md`
- 키워드 검색: `rg <keyword> docs/rfc/`
- 최근 활동 확인: `git log -n 5 -- docs/rfc/RFC-<slug>.md`
- 정리 이전(구현 완료·대체) RFC 조회: 코드 주석이 예전 RFC를 가리킬 때는 정리 직전 커밋 `ee008aca0f3`에서 원문을 읽을 수 있다(`git show ee008aca0f3:docs/rfc/RFC-<slug>.md`, `git show ee008aca0f3:packages/agent_core/docs/rfc/<filename>`).
