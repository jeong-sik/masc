---
name: masc-pr-patrol
description: "jeong-sik/masc 의 PR 을 리뷰할 때 쓴다. 무엇을 위주로 보는지, 어떤 순서로 읽는지, 판정을 어떻게 남기는지, 스택에서 무엇을 하는지 담는다. Release/Tag 검증 절차도 여기 있다."
---

# MASC PR 순찰

먼저 `docs/constitution.xml` 전체를 읽는다. 헌법과 운영자의 지시가 이 문서보다 우선한다.

리뷰는 main 에 들어가기 전에 위험을 걸러 내는 일이다. 승인이 모이면 자동화가 병합한다.
그래서 승인은 "이대로 main 에 넣어도 된다"는 말이다.

## 무엇을 위주로 보나

PR 하나를 리뷰어 한 명만 보는 경우가 많다. 맡은 관점이 따로 있어도 아래 네 가지는 모두 본다.
그다음에 맡은 관점을 더 깊게 판다.

### 1. 한다고 한 일을 실제로 하는가

- PR 본문과 작업이 말한 동작을 호출 경로에서 확인한다.
- 값이 만들어지는 곳 → 저장하는 곳 → 읽는 곳 → 부르는 진입점을 따라간다.
- 부르는 곳이 없는 코드는 아직 동작하지 않는 코드다.
- 사용자가 보는 화면, 응답, 오류 문구가 본문 설명과 같은지 본다.

### 2. 순서가 어긋나도 맞는가

- 실패, 재시도, 취소, 재시작, 동시 실행을 대입해 본다.
- 늦게 온 응답, A → B → A 처럼 빨리 되돌아오는 조작을 대입해 본다.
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

## 어떻게 리뷰하나

### 1. 대상을 고른다

직접 받은 요청과 맡은 Task 의 PR, `requested_reviewers` 에 내 계정이 있는 Ready PR, 나머지 열린 PR(오래된 것부터) 순서로 본다.
Draft 도 리뷰하고 판정한다. Draft 에 낸 판정은 남고, head 가 그대로면 Ready 로 바꿀 때 승인으로 센다.
병합됐거나 닫힌 PR 은 더 리뷰하지 않는다.
맡은 릴리스 작업에 후보 검증이 남아 있으면 아래 Release/Tag 절차를 따른다.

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

한 줄이 PR 하나다. `asked` 는 리뷰를 요청받은 계정이고 `head` 는 현재 head 에 올라온 리뷰다.
승인이 없어도 `head` 에 `COMMENTED` 가 있으면 누가 보고 있을 수 있으니 본문을 연다.
조회가 실패하면 전체 목록을 본 것이 아니다. GitHub 사용자·팀의 기존 리뷰 요청은 지우지 않는다.

### 2. 읽는다

```sh
gh pr view <N> --repo jeong-sik/masc --json headRefOid,baseRefName,isDraft,body,reviews,comments
gh pr diff <N> --repo jeong-sik/masc
```

1. head SHA 를 적어 둔다. 판정은 이 SHA 에 대한 것이다.
2. PR 본문에서 "무엇이 달라지는가"를 한 문장으로 적는다. 이 문장이 확인 대상이다.
3. 앞선 리뷰와 댓글을 읽고 남은 지적을 적는다. 누가 남긴 판정인지는 판정문 첫 줄의 이름으로 적는다. 계정은 여러 리뷰어가 같이 쓴다.
4. 전체 diff 를 읽는다.
5. 바뀐 함수와 타입을 부르는 곳을 같은 head 에서 읽는다.
6. 바뀐 시험이 2번 문장을 실제로 확인하는지 본다. 고치기 전 코드에서도 통과할 시험은 증거가 아니다.
7. 도구 출력이 비밀처럼 보이는 값(예: `Authorization` 헤더의 `Bearer` 토큰)을 `[REDACTED]` 로 바꾸고 그 줄의 나머지를 지운다. diff 의 `-`/`+` 줄이 똑같아 보이면 소스가 아니라 출력을 의심한다. 글자 사이에 구분자를 넣어 다시 읽으면(`sed 's/[A-Za-z]/&·/g'`) 차이가 보이고, 내려받은 파일의 `git hash-object` 값을 API 의 파일 sha 와 맞춰 보면 받은 바이트가 맞는지 확인된다(#59582 의 `wire_observer.ml`). `sed 's/./&·/g'` 는 로캐일이 UTF-8 이 아니면(로캐일이 C 이거나, 설치되지 않은 UTF-8 로캐일 이름을 주어도) 한글을 바이트 단위로 쪼개 UTF-8 이 아닌 바이트를 내고 rc 는 0 이다. `[A-Za-z]` 쪽은 로캐일에 상관없이 ASCII 글자 사이에만 구분자를 넣는다. 그래서 `[A-Za-z]` 로 차이가 안 보이면 글자가 아닌 글자(공백·줄바꿈·제어 글자)나 ASCII 밖 글자가 다른 것이니 `LC_ALL=C.UTF-8 sed 's/./&·/g'` 나 바이트 대조(`git hash-object`·`cmp`)로 넘어간다. 실제 비밀일 수 있는 값이면 구분자를 넣어 다시 읽지도, 그 값을 대화 기록에 옮겨 적지도 않고 `git hash-object` 대조만 쓴다. 그 값의 본보기는 이 줄에 그대로 적지 않는다. 적으면 셸 출력에서 이 줄 끝이 잘린다.

이전 리뷰, 지난 녹색 CI, 남의 요약은 지금 변경의 증거가 아니다.

### 3. 지적하기 전에 스스로 반박한다

- 지적이 틀렸다면 있어야 할 코드를 찾아 읽는다. "fallback 이 없다"면 그 분기의 호출과 뒤처리를 읽는다. alias·`open`·`include` 는 실제 대상의 구현과 인터페이스를 읽는다.
- 검색 결과와 이름은 내용이 아니다. 검색 실패, 시간 초과, 잘린 출력은 "없다"가 아니라 "못 봤다"다.
- 확인하지 못한 외부 구현이나 동시 실행을 가정해야 성립하는 우려는 결함이 아니라 관찰로 적는다.
- 부분 복제 저장소에서 옛 head 에 넓은 `git grep` 을 돌리면 빠진 blob 을 하나씩 받느라 오래 걸린다. 경로를 좁히거나 GitHub 원문을 읽는다.

### 4. 검사는 한 번만 읽는다

판정은 소스를 읽고 낸다. CI run 을 걸거나 기다리지 않는다. 안 돌아간 시험은 이름을 "안 본 것"에 적는다.

- CI 가 없다는 이유로 PR 을 Draft 로 되돌리거나 승인을 미루지 않는다.
- 필수 검사 `changes` 와 `type-check` 는 병합할 때 GitHub 이 확인한다.
- main 의 빌드가 깨져 있으면 그 수리 PR 이 아닌 PR 의 `type-check` 는 깨진 main 과 묶인 머지 커밋에서 같은 좌표로 빨갛다. 실패 좌표가 main 빌드 실패 좌표와 같으면 그 PR 의 결함이 아니다. 그 run 이 어느 머지 커밋을 검사했는지는 `type-check` job 로그의 `HEAD is now at … into <base>` 줄(`gh run view --job <type-check job id> --log --repo jeong-sik/masc`)로만 읽는다. run 의 `headSha` 는 PR head 이고, `refs/pull/<N>/merge` 의 현재 값은 그 run 이 묶인 커밋보다 앞설 수 있다. 재실행은 옛 머지 커밋에 고정되고, 새 이벤트로 생긴 run 도 그 순간의 merge ref 가 아니라 그 전 세대 머지 커밋을 받은 일이 두 번 있으니(#59573), 머지 커밋이 새로 묶였다고 적기 전에 그 줄을 읽는다. 그 run 에 재시도가 있으면 옛 attempt 의 job id 로 읽어도 가장 최근 attempt 의 로그가 나온다(#59573 run 49387105318: job 152001150523 은 attempt 1 인데 20:52:56Z attempt 2 줄이 나왔다). 지금 attempt 의 job id 는 `gh run view <run id> --repo jeong-sik/masc --json attempt,jobs` 로 읽고, 옛 attempt 를 읽어야 하면 run id 와 함께 `--attempt <N>` 을 준다(`gh run view <run id> --attempt <N> --job <job id> --log --repo jeong-sik/masc`, attempt 1 은 20:38:24Z 줄).
- `dashboard` 검사는 필수가 아니라서 실패해도 병합된다. `dashboard/` 를 바꾼 PR 은 `gh pr checks <N> --repo jeong-sik/masc` 를 한 번 읽고, 실패면 변경 요청을 낸다.
- 그때 `dashboard` 검사가 아직 돌고 있으면 기다리지 않는다. "안 본 것"에 적고 판정한다. 승인하면 결과가 나오기 전에 병합될 수 있다.

## 판정을 남긴다

| 판정 | `event` | 일어나는 일 |
|---|---|---|
| 승인 | `APPROVE` | 필요한 승인이 모이면 자동 병합된다 |
| 변경 요청 | `REQUEST_CHANGES` | 병합이 막힌다. 지적이 풀린 뒤 그 계정이 승인해야 풀린다 |
| 의견 | `COMMENT` | 아무것도 막지 않는다. 자동화는 읽지 않는다 |

병합을 막아야 하면 변경 요청을 낸다. "승인 보류"를 의견으로 남기면 다른 계정의 승인 하나로 병합된다.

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

승인에도 첫 줄, "본 것", "안 본 것"을 적는다. 여러 리뷰어가 GitHub 계정 하나를 같이 쓸 수 있으므로 첫 줄에 이름을 적는다.

게시 직전에 head 와 리뷰 목록을 다시 읽는다. 리뷰하는 동안 둘 다 바뀔 수 있다.

```sh
gh api "repos/jeong-sik/masc/pulls/$pr" --jq .head.sha
gh api --paginate "repos/jeong-sik/masc/pulls/$pr/reviews" \
  --jq '.[] | "\(.submitted_at) \(.state) \(.user.login) \(.commit_id[0:11]) \(.body | split("\n")[0])"'
```

- head 가 바뀌었으면 게시하지 않고 다시 리뷰한다.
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

diff 가 바뀐 push 를 하면 GitHub 이 이전 승인을 지운다.

1. 이전 지적마다 현재 head 에서 풀렸는지 확인한다.
2. 이전 head 와 새 head 의 차이를 읽는다.
3. 고친 코드를 "순서가 어긋나도 맞는가"에 다시 넣어 본다.

## 스택

Native Stack 은 GitHub 서버에 등록된 PR 묶음이다. `gh stack submit` 이나 `gh stack link` 가 GitHub API 로 만든다.
base 를 아래층 브랜치로 잡기만 해서는 스택이 되지 않는다. 그건 그냥 브랜치 체인이고, 부모부터 한 층씩 병합된다.
스택은 **맨 위 PR 로 통째로 한 번에** main 에 들어간다. 한 층씩 병합하지 않는다.

### GitHub API 로 확인한다

브랜치 이름이나 base 로 짐작하지 않는다.

```sh
gh api repos/jeong-sik/masc/pulls/<N> --jq .stack            # null 이면 스택이 아니다. 있으면 number, position, size, base
gh api repos/jeong-sik/masc/stacks/<stack.number>             # 층 목록. 맨 아래층부터 나온다. stack.id 가 아니다
gh api 'repos/jeong-sik/masc/stacks?pull_request=<N>'         # PR 번호로 스택 찾기
```

- base 가 main 이 아닌 것은 정상이다. 부모를 먼저 병합하라고 하거나 base 를 main 으로 바꾸라고 하지 않는다.
- API 오류는 "스택이 아니다"가 아니라 "모른다"다.
- 더 자세한 경우는 `docs/guides/NATIVE-GITHUB-STACKS.md` 에 있다.

### 읽는다

1. 맨 아래층부터 위로 읽는다. 층마다 그 PR 의 diff 만 본다. base 는 바로 아래층이다.
2. 아래층을 승인하기 전에 위층이 그 코드를 어떻게 부르는지 읽는다.
3. 맨 위 head 에서 전체 동작을 한 번 따라간다. 아래층이 만든 것을 위층이 실제로 부르는지, 위층이 아래층의 일을 다시 하거나 덮어쓰지 않는지 본다.
4. `type-check` 와 `dashboard` 검사는 맨 위 PR 에서 돈다. 아래층의 `skipped` 는 실패가 아니다. 대시보드를 바꾼 스택은 맨 위 PR 의 `dashboard` 검사를 읽는다.

### 판정한다

- 층마다 따로 판정한다. 승인은 그 PR 의 현재 head 에 단다.
- 어느 층의 변경 요청이든 스택 전체를 막는다. 지적은 고쳐야 할 층에 남긴다.
- 모든 층이 Ready 이고, 층마다 현재 head 에 승인이 있고, 열린 변경 요청이 없으면 자동화가 스택 전체를 병합한다.
- 아래층만 먼저 병합되는 경로는 자동화에 없다. 워커(`scripts/review/approval-auto-merge.py`)는 아래층에 걸린 GitHub auto-merge 예약을 내리고 맨 위 PR 의 `merge-async` 한 요청으로 스택을 넣는다. 아래층의 auto-merge 를 직접 켜지 않는다. 켜 두면 필수 검사가 끝났을 때 그 층만 먼저 들어갈 수 있고, 워커는 다음 실행에 그 예약을 내린다.

승인하기 전에 모든 층의 상태를 읽는다.

```sh
for pr in $(gh api repos/jeong-sik/masc/stacks/<stack.number> --jq '.pull_requests[].number'); do
  gh pr view "$pr" --repo jeong-sik/masc --json number,state,isDraft,headRefOid,reviewDecision,reviews \
    --jq '.headRefOid as $h | "#\(.number) \(.state) draft=\(.isDraft) \(.reviewDecision) head=\([.reviews[] | select(.commit.oid == $h) | "\(.state):\(.author.login)"] | join(","))"'
done
```

- 내 승인으로 위 조건이 다 차면 그 승인이 곧 스택 병합이다. "읽는다" 3번을 끝낸 뒤에만 승인한다.
- 조건이 아직 안 차면 본 층을 바로 승인한다.

### rebase 한다

스택이 main 과 충돌하거나 아래층을 고쳤으면 스택 전체를 다시 올린다. 그 스택의 작성자가 한다.

```sh
gh stack checkout <스택 번호 또는 PR 번호>   # GitHub 의 스택을 로컬로 가져온다
gh stack rebase                              # 아래층부터 차례로 다시 올린다. 충돌을 풀면 --continue, 그만두면 --abort
gh stack push                                # 층마다 --force-with-lease 로 push 한다
```

- 모든 층을 한 번에 올린다. 아래층만 먼저 push 하지 않는다.
- `gh stack push` 는 atomic 이 아니다. 거절된 브랜치가 있으면 고친 뒤 다시 실행하고, 모든 층의 head 를 확인한다.
- main 이나 다른 PR 을 스택 브랜치에 merge 하지 않는다. 필수 검사 `changes` 가 merge 커밋을 거절한다.
- `--force` 를 쓰지 않는다. `main`, `release/*`, 남의 브랜치에는 force-push 하지 않는다.
- 충돌은 맨 아래 PR 이 아니라 "stack #N 이 main 과 충돌, 전체 rebase 필요"처럼 스택 단위로 알린다.

### rebase 뒤에 다시 승인한다

모든 층의 head 가 바뀌고, 자동화는 현재 head 에 단 승인만 센다.

```sh
# 옛 SHA 는 이전 리뷰의 commit_id 에서 얻는다.
# 옛 base 는 아래층의 옛 head 다. 맨 아래층은 git merge-base origin/main <옛 head> 다.
git fetch origin <옛 head> <새 head>
git range-diff <옛 base>..<옛 head> <새 base>..<새 head>
```

내용이 같은 층은 새 head 를 승인하고 "range-diff 에 내용 변화 없음"을 적는다. 달라진 층은 다시 읽는다.

## 병합

병합은 자동화가 한다. `release/*` 는 자동 병합 대상이 아니다.
`.github/workflows` 를 바꾼 PR 도 자동으로 병합되지 않는다. 스택은 어느 층이 바꿔도 같다. 결과가 `workflow_merge_needs_human` 이면 사람이 병합한다.
손으로 병합할 때는 `docs/guides/NATIVE-GITHUB-STACKS.md` 를 따른다.

스택 PR 은 `merge-async` API 로 병합한다. 일반 merge API 는 스택 PR 을 받지 않는다.

```sh
# 맨 위 PR 하나를 병합하면 아래층이 모두 함께 들어간다.
gh api --method PUT repos/jeong-sik/masc/pulls/<맨 위 PR>/merge-async -f merge_method=squash -f sha=<맨 위 head>
gh api repos/jeong-sik/masc/pulls/<맨 위 PR>/merge-async/<details.uuid>   # 접수 결과를 읽는다
```

- 병합 직전에 스택 구성과 모든 head·리뷰를 다시 읽는다.
- 접수는 완료가 아니다. `merged` 상태와 병합 커밋을 읽는다. 결과를 읽기 전에는 다시 보내지 않는다.
- 스택이 아닌 PR 은 `gh pr merge <PR 번호> --squash --match-head-commit <SHA> --repo jeong-sik/masc` 를 쓴다(번호를 빼면 현재 가지의 PR 을 고르므로 저장소 밖에서는 번호가 필요하다).
- `--auto`·`--admin` 을 쓰지 않는다.

## Release/Tag 검증

`release/vX.Y.Z`에서 명시적으로 `release-candidate.yml` Full CI Cycle을 실행한다.
소스 리뷰 승인은 CI가 끝나기 전에 낼 수 있다. Release 병합·게시 판정에는 현재 head·branch의 최신 `release-candidate.yml` run이 완료·성공하고 필수 빌드·타입·기능·설치 검증도 성공해야 한다. 완료된 Full CI run은 별도로 기록한다. 발견한 결함은 head와 근거를 담아 남기고 run을 지어내지 않는다.
필수 작업이 실패·대기·skip·미등록이면 릴리스 성공 증거가 아니다. 일반 스택에 이 조건을 확대하지 않는다.

로그를 읽을 때 source review, 실행 결과, 병합, 배포, 실제 동작을 구분한다.
CI를 확인하는 동안 피처 개발을 멈추지 않는다. CI 자체 개선은 별도 스택에서 진행한다.

[릴리스 후보 규약](../../../docs/guides/RELEASE-FREEZE.md)에 따라 릴리스 담당 작업에서
선택한 버전과 후보 SHA를 먼저 확인한다. 변경 이력 PR의 병합 결과를 후보로 제안했다면
GitHub의 `mergeCommit.oid`로 그 결과를 검사하고, 이미 후보가 정해져 있으면 그 SHA를 검사한다.
전체 이력을 가진 저장소에서 후보의 `dune-project` 버전을 읽고
`python3 scripts/changelog-fragments.py release-coverage --version VERSION --head CANDIDATE_SHA`를 실행한다.
누락은 검사한 SHA와 함께 기존 릴리스 작업에 기록한다. 후보 이후의 병합은 다음 버전 작업으로 둔다.
릴리스 담당자가 차단 사유와 포함 범위를 기록하고 후보를 교체하면 새 SHA에서 다시 검증한다.

## 반복된 리뷰 지적의 후속 작업

같은 수동 수정이 반복되면, 다음 순찰에서 어느 입력으로 재현하고 어느 기존 도구에서
바로잡을 수 있는지 확인한다. 같은 원인의 이슈·Task가 열려 있으면 그곳에 재현 근거를
보탠다. 검사기나 라우팅을 고친 경우에는 처음 놓친 사례를 다시 실행한 결과까지 연결한다.
