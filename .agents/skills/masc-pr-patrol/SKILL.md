---
name: masc-pr-patrol
description: "jeong-sik/masc PR의 리뷰를 요청하거나 배정하고 직접 판정할 때 쓴다. 요청의 출처와 범위, 현재 변경의 독립 검토, 스택과 Release/Tag 검증 절차를 다룬다."
---

# MASC PR 순찰

먼저 `docs/constitution.xml` 전체를 읽는다. 헌법과 운영자의 지시가 이 문서보다 우선한다.

승인이 모이면 자동화가 병합할 수 있다. 그 영향을 확인하고 판정한다.

## 무엇을 위주로 보나

네 가지를 모두 살피고 맡은 관점을 더 깊게 본다.

### 1. 한다고 한 일을 실제로 하는가

- PR 본문과 작업이 말한 동작을 호출 경로에서 확인한다.
- 값이 만들어지는 곳 → 저장하는 곳 → 읽는 곳 → 부르는 진입점을 따라간다.
- 부르는 곳이 없는 코드는 아직 동작하지 않는 코드다.
- 사용자가 보는 화면, 응답, 오류 문구가 본문 설명과 같은지 본다.

### 2. 순서가 어긋나도 맞는가

- 실패, 재시도, 취소, 재시작, 동시 실행을 대입해 본다.
- 늦게 온 응답, A → B → A처럼 빨리 되돌아오는 조작을 대입해 본다.
- 상태가 바뀌는 코드는 상태와 사건의 짝을 빠짐없이 따진다.
- 실패한 뒤에 무엇이 남는지 본다. 반쯤 쓴 파일, 풀리지 않은 lock, 계속 "진행 중"인 표시가 대표적이다.

### 3. 코드가 깨끗한가

아래는 지금 맞게 돌아가 보여도 P2 다.

- 실패를 조용히 넘긴다. 모르는 입력을 기본값으로 바꾸거나 `_ ->` 로 삼킨다.
- 닫힌 variant 를 쓸 수 있는 자리에서 문자열 모양으로 뜻을 가른다.
- 같은 사실을 두 곳에 저장한다.
- stub 이 있거나, PR 과 스택 어디에서도 부르지 않는 새 코드가 있다.
- 포트, 주소, 한도 같은 운영 값을 코드에 박는다.
- 원인은 두고 증상만 가린다. cap, cooldown, 로그 숨기기, 읽을 때 고쳐 주기가 그렇다.

### 4. 시험이 고장을 잡는가

시험마다 "무엇이 고장 나면 이 시험이 실패하는가"를 댄다. 답이 없으면 빼라고 한다.
아래 시험을 더한 PR 은 P2 다.

- 화면 문구, 배치, 행 순서, snapshot 을 확인한다. TUI 시험은 보낸 요청, 저장한 상태, 결정만 본다.
- 근거 없는 숫자나 휴리스틱을 확인한다. 실제 API, 프로토콜, 보안, 자원 경계의 제한값은 확인할 값이다.
- 구현을 그대로 옮겨 적어서 코드가 틀려도 같이 틀린다.
- 검사기 자체를 시험하거나, 변경과 무관한 무거운 fixture 를 매 PR 에 돌린다.
- 시험만을 위해 production 코드에 함수를 연다(`set_X_for_test`, `reset_for_test`).

리뷰어도 시험을 위한 시험을 요구하지 않는다. 시험을 더하라고 할 때는 그 시험이 잡을 고장을 적는다.

## 심각도

| 등급 | 뜻 | 판정 |
|---|---|---|
| P0 | 데이터를 잃거나 망가뜨린다. 비밀 값이 새거나 권한이 뚫린다. 서버가 뜨지 않거나 멈춘다 | 변경 요청 |
| P1 | PR 이 한다고 한 일이나 쓰던 기능이 보통의 사용에서 깨진다 | 변경 요청 |
| P2 | 특정 순서·실패·재시작·동시 실행에서 틀린 결과나 유실이 생긴다. 위 3번·4번 목록도 여기다 | 변경 요청 |
| P3 | 동작은 맞다. 이름, 주석, 정리, 시험 보강 | 승인하고 판정문에 모아 적는다. 고치는 것은 나중에 모아서 한다 |

## 리뷰를 요청하거나 이어받을 때

PR마다 커밋, 확인할 동작과 근거를 전한다. 도구는 사실을 읽고 원문을 전달한다.
옵션이나 특정 단어로 지시나 판정을 정하지 않는다. 리뷰어가 누가 누구에게 무엇을 부탁했는지 판단한다.

- 작성자가 Draft 제출까지만 맡았어도 독립 리뷰는 이어간다.
- 의견만 요청받으면 그 질문에 답한다. 이후 정식 리뷰를 맡으면 현재 변경을 다시 본다.
- 운영자가 특정 PR의 병합을 미뤘다면 그 대상과 조건을 지킨다. 승인으로 병합될 수도 있다.

Board 요약, 기억, 공유 계정 댓글은 단서다. 원래 질문과 답, 뒤이은 정정을 대조한다.
전언만 확인했다면 전한 사람의 말로 기록한다. 다른 PR이나 다음 순회로 확대하지 않는다.
결정이 엇갈리면 그 쟁점만 묻고 나머지 검토는 계속한다.

한 턴에 여러 검토 Wake가 들어오면 각 `webhook_context`의 이벤트 ID, 저장소·PR 번호·요청 커밋을 구분한다.
행이 없거나 정보가 부족하면 해당 이벤트 ID로 `masc_lane_evidence`를 읽는다. 조회 실패 시 현재 상태를 추정하지 않는다.
같은 커밋에 새로 들어온 검토 요청도 확인하고, 판정 직전 GitHub에서 현재 커밋과 요청 상태를 다시 확인한다.
전달 경로가 불분명하면 운영자는 [검토 Wake 조회 안내](../../../docs/guides/keeper-review-wake.md)에 따라
수신 턴과 실제로 게시된 GitHub 검토를 따로 대조할 수 있다.

## 어떻게 리뷰하나

### 1. 대상을 고른다

직접 받은 요청과 맡은 Task 의 PR, `requested_reviewers` 에 내 계정이 있는 Ready PR, 나머지 열린 PR(오래된 것부터) 순서로 본다.
Draft 도 리뷰하고 판정한다. Draft 에 낸 판정은 남고, head 가 그대로면 Ready 로 바꿀 때 승인으로 센다.
병합됐거나 닫힌 PR 은 더 리뷰하지 않는다.
맡은 릴리스 작업에 후보 검증이 남아 있으면 `references/release-tag.md` 를 따른다.

```sh
gh api graphql --paginate -f query='
query($endCursor: String) {
  repository(owner: "jeong-sik", name: "masc") {
    pullRequests(states: OPEN, first: 50, after: $endCursor, orderBy: {field: CREATED_AT, direction: ASC}) {
      pageInfo { hasNextPage endCursor }
      nodes {
        number title isDraft headRefOid author { login } stack { number }
        reviewRequests(first: 10) { nodes { requestedReviewer { ... on User { login } ... on Team { slug } } } }
        reviews(last: 30) { nodes { state author { login } commit { oid } } }
      }
    }
  }
}' --jq '.data.repository.pullRequests.nodes[] | .headRefOid as $h
  | "#\(.number) \(if .isDraft then "Draft" else "Ready" end) stack=\(.stack.number // "-") by=\(.author.login)"
    + " asked=\([.reviewRequests.nodes[].requestedReviewer | .login // .slug] | join(","))"
    + " head=\([.reviews.nodes[] | select(.commit.oid == $h) | "\(.state):\(.author.login)"] | join(","))"
    + " | \(.title[0:40])"'
```

한 줄이 PR 하나다. `asked` 는 리뷰를 요청받은 계정이고 `head` 는 GitHub가 현재 head에 연결한 리뷰다.
재검토 요청이 있으면 이 목록만으로 검토를 끝내지 않는다. 아래 ‘다시 리뷰한다’를 따른다.
승인이 없어도 `head` 에 `COMMENTED` 가 있으면 누가 보고 있을 수 있으니 본문을 연다.
조회가 실패하면 전체 목록을 본 것이 아니다. GitHub 사용자·팀의 기존 리뷰 요청은 지우지 않는다.

### 2. 읽는다

```sh
gh api repos/jeong-sik/masc/contents/scripts/review/pr-bundle.py -H 'Accept: application/vnd.github.raw' \
  | python3 - jeong-sik/masc <N>
```

큰 응답은 `keeper_artifact_read`의 `filter`로 읽는다. `totalCount`보다 적게 온 목록은 나머지도 확인한다.

1. 검토할 head SHA와 직접 base를 적는다.
2. PR 본문에서 달라질 동작을 한 문장으로 적는다.
3. 앞선 리뷰와 댓글에서 남은 지적을 찾는다. 공유 계정이면 서명을 본다. 리뷰 본문이 가리키는 커밋과 GitHub가 연결한 `commit.oid`를 대조한다. 원문 링크와 편집 시각을 `reviewEvents`의 Draft·Ready 전환 및 리뷰 요청 내역과 함께 본다.
4. 전체 diff 를 읽는다.
5. 바뀐 함수와 타입을 부르는 곳을 같은 head 에서 읽는다.
6. 바뀐 시험이 2번 문장을 실제로 확인하는지 본다. 고치기 전 코드에서도 통과할 시험은 증거가 아니다.
7. diff의 `-`/`+` 줄이 같아 보이면 가림 처리를 의심하고 `references/misleading-output.md`대로 다시 읽는다.

이전 리뷰, 지난 녹색 CI, 남의 요약은 지금 변경의 증거가 아니다.

### 3. 지적하기 전에 스스로 반박한다

- 지적이 틀렸다면 있어야 할 코드를 찾아 읽는다. "fallback 이 없다"면 그 분기의 호출과 뒤처리를 읽는다. alias·`open`·`include` 는 실제 대상의 구현과 인터페이스를 읽는다.
- 검색 결과와 이름은 내용이 아니다. 검색 실패, 시간 초과, 잘린 출력은 "없다"가 아니라 "못 봤다"다.
- 확인하지 못한 외부 구현이나 동시 실행을 가정해야 성립하는 우려는 결함이 아니라 관찰로 적는다.
- 부분 복제 저장소에서 옛 head 에 넓은 `git grep` 을 돌리면 빠진 blob 을 하나씩 받느라 오래 걸린다. 경로를 좁히거나 GitHub 원문을 읽는다.

### 4. 검사는 한 번만 읽는다

판정은 소스를 읽고 낸다. CI run 을 걸거나 기다리지 않는다. 안 돌아간 시험은 이름을 "안 본 것"에 적는다.

- CI 가 없다는 이유로 PR 을 Draft 로 되돌리거나 승인을 미루지 않는다.
- 필수 검사 `changes`·`type-check`·`rocq-proofs` 는 병합할 때 GitHub 이 확인한다.
- `type-check` 실패는 main과 원인을 대조한다. 검사한 커밋은 `references/misleading-output.md`대로 확인한다.
- 바꾼 모듈을 쓰는 시험이 60개를 넘는 PR 은 직접 고친 시험만 돈다. 나머지는 main 에서 하루 네 번 돌고, 실패하면 `main-health` 이슈에 남는다. 꼭 먼저 봐야 할 시험이 있으면 그 이름을 리뷰에 적는다.
- `dashboard/` 변경은 `gh pr checks <N> --repo jeong-sik/masc`로 확인한다. 필수 검사가 아니므로 결과 전에 병합될 수 있다. 진행 중이면 미확인으로 적고, 실패가 드러낸 결함은 변경 요청에 담는다.

## 판정을 남긴다

| 판정 | `event` | 일어나는 일 |
|---|---|---|
| 승인 | `APPROVE` | 필요한 승인이 모이면 자동 병합된다 |
| 변경 요청 | `REQUEST_CHANGES` | 병합이 막힌다. 지적이 풀린 뒤 그 계정이 승인해야 풀린다 |
| 의견 | `COMMENT` | 아무것도 막지 않는다. 자동화는 읽지 않는다 |

독립 검토에서 확인한 P0~P2 결함에 변경을 요청하고, 없으면 승인한다. `COMMENT`는 앞선 판정을 바꾸지 않는다.

판정문은 이 모양으로 쓴다.

```markdown
**변경 요청** · <리뷰어 이름> · head `<40자 SHA>` · stack #<번호> 2/2

본 것: <확인한 질문과 읽은 파일>
안 본 것: <읽지 않은 파일, 안 돌아간 시험, 다른 층>

## P2 — <무엇이 틀리는지 한 문장>
- 위치: `path:line`
- 언제: <재현 순서>
- 결과: <사용자나 데이터에 생기는 일>
- 고칠 방향: <한두 줄>
- 근거: <읽은 코드, 돌린 시험. 확인 못 했으면 그렇게 적는다>

## P3
- <한 줄씩>
```

승인에도 리뷰어 이름, 검토한 커밋, 본 것과 안 본 것을 적는다.

게시 직전에 상태와 head, base, 리뷰를 다시 읽는다. 전체 조회에 성공한 뒤 센다.
`gh api … | grep -c … || true`는 실패도 0건으로 보이게 한다.

```sh
gh api "repos/jeong-sik/masc/pulls/$pr" --jq '[.state,.draft,.head.sha,.base.sha]'
gh api --paginate "repos/jeong-sik/masc/pulls/$pr/reviews" \
  --jq '.[] | "\(.submitted_at) \(.state) \(.user.login) \(.commit_id[0:11]) \(.body | split("\n")[0])"'
```

- 닫혔으면 게시하지 않는다. 비교 대상이 바뀌면 달라진 내용을 다시 본다.
- 내 계정의 변경 요청이 새로 올라와 있으면, 그 지적이 풀린 것을 확인하기 전에는 승인하지 않는다. 내 승인이 그 변경 요청을 덮는다.

```sh
# head 는 리뷰를 시작할 때 적어 둔 SHA 다. 게시할 때 다시 읽어 넣지 않는다.
# 판정문은 쓰기가 되는 작업 폴더의 파일로 쓰고 -F 로 보낸다.
# -f 와 --raw-field 는 파일을 읽지 않고 "@경로" 글자를 그대로 본문으로 보낸다.
gh api --method POST "repos/jeong-sik/masc/pulls/$pr/reviews" \
  -f event=APPROVE -f commit_id="$head" -F body=@review.md
```

`event` 만 바꾸면 변경 요청과 의견도 같은 명령이다. 게시한 뒤 리뷰 ID, 상태, `commit_id` 를 다시 읽는다.
결과가 불분명하면 이미 올라갔는지 확인한 뒤에만 다시 보낸다.

### 누가 승인하나

- PR 을 연 GitHub 계정은 승인하지 못한다. 그 계정의 리뷰는 의견으로 남기고 사정을 적는다. 커밋 author·committer 계정은 상관없다.
- 그 PR 의 내용(코드, 시험, 워크플로, 문서)을 고친 커밋을 넣은 세션은 승인하지 않는다. 바꾼 내용과 새 head 를 댓글로 남기고 다른 세션에 맡긴다.
- 같은 계정의 새 승인은 그 계정의 이전 변경 요청을 지운다. 다른 리뷰어가 남긴 지적도 풀린 것을 확인한 뒤 승인한다.
- 계정 하나를 같이 쓰는 리뷰어 여럿의 승인은 하나로 센다.

### 다시 리뷰한다

리베이스 뒤 옛 승인이 새 head에 연결될 수 있다. `headForcePush.eventId`로 `reviewEvents`에서 전후 커밋을 찾는다.
`earlierReviewIds`는 push 전, `sameTimeReviewIds`는 선후 미상이다. `reviews.nodes[].id`로 본문과 제출 시각을 대조한다.
기록이 없거나 본문의 SHA가 다르면 기존 링크만으로 새 head 검토를 단정하지 않는다.

1. 이전 지적마다 현재 head 에서 풀렸는지 확인한다.
2. 이전 head 와 새 head 의 차이를 읽는다.
3. 고친 코드를 "순서가 어긋나도 맞는가"에 다시 넣어 본다.

## 스택

GitHub에 등록한 Native Stack은 **맨 위 PR로 전체를 한 번에** main에 병합한다.
등록 없이 base만 연결한 브랜치 체인은 부모부터 병합한다.

### GitHub API 로 확인한다

```sh
gh api 'repos/jeong-sik/masc/stacks?pull_request=<N>'
gh api repos/jeong-sik/masc/stacks/<stack.number>    # 맨 아래층부터 나온다
```

열린 PR 목록의 `stack`과 대조한다. 개별 조회에서 값이 빠지거나 API가 실패하면 소속을 단정하지 않는다.
스택의 직접 base는 아래층일 수 있다. `docs/guides/NATIVE-GITHUB-STACKS.md`를 따른다.

### 읽는다

1. 맨 아래층부터 위로 읽는다. 층마다 그 PR 의 diff 만 본다. base 는 바로 아래층이다.
2. 아래층을 승인하기 전에 위층이 그 코드를 어떻게 부르는지 읽는다.
3. 맨 위 head 에서 전체 동작을 한 번 따라간다. 아래층이 만든 것을 위층이 실제로 부르는지, 위층이 아래층의 일을 다시 하거나 덮어쓰지 않는지 본다.
4. `type-check`·`rocq-proofs`·`dashboard` 는 맨 위 PR 에서 돈다. 아래층의 `skipped` 는 실패가 아니다. 대시보드를 바꾼 스택은 맨 위 PR 의 `dashboard` 검사를 읽는다.

### 판정한다

- 층마다 따로 판정한다. 승인은 그 PR 의 현재 head 에 단다.
- 어느 층의 변경 요청이든 스택 전체를 막는다. 지적은 고쳐야 할 층에 남긴다.
- 모든 층이 Ready 이고, 층마다 현재 head 에 승인이 있고, 열린 변경 요청이 없으면 자동화가 스택 전체를 병합한다. 맨 위 PR 의 `type-check` 가 통과하고 맨 위 head 가 아래층들의 현재 head 를 담고 있어야 한다.
- 아래층의 auto-merge 를 직접 켜지 않는다. 스택은 자동화가 맨 위 PR 하나로 넣는다.

승인하기 전에 모든 층의 상태를 읽는다.

```sh
for pr in $(gh api repos/jeong-sik/masc/stacks/<stack.number> --jq '.pull_requests[].number'); do
  gh pr view "$pr" --repo jeong-sik/masc --json number,state,isDraft,headRefOid,reviewDecision,reviews \
    --jq '.headRefOid as $h | "#\(.number) \(.state) draft=\(.isDraft) \(.reviewDecision) head=\([.reviews[] | select(.commit.oid == $h) | "\(.state):\(.author.login)"] | join(","))"'
done
```

- 내 승인으로 위 조건이 다 차면 그 승인이 곧 스택 병합이다. "읽는다" 3번을 끝낸 뒤에만 승인한다.
- 다른 층의 검토가 남아 있어도 맡은 층은 그 층의 변경과 근거로 판정한다.

## 필요할 때 읽는 파일

`keeper_skill` 을 이 스킬과 같은 `identity` 에 `file` 을 더해 부르면 온다.

| 언제 | `file` |
|---|---|
| 스택을 다시 올린다, 다시 올린 스택을 다시 승인한다, 손으로 병합한다 | `references/stack-rebase-and-merge.md` |
| Release/Tag 후보를 검증한다 | `references/release-tag.md` |
| diff 줄이 똑같아 보인다, `type-check` 가 main 때문에 빨간 것 같다 | `references/misleading-output.md` |

병합은 자동화가 한다. `release/*` 와 `.github/workflows` 를 바꾼 PR 은 사람이 병합한다.

## 반복된 리뷰 지적의 후속 작업

반복된 수정을 재현하고 기존 도구에서 원인을 찾는다. 관련 이슈·Task에 재현 근거와 수정 뒤 같은 사례의 결과를 남긴다.
