---
name: masc-pr-patrol
description: "jeong-sik/masc PR을 리뷰하거나 리뷰를 맡길 때 쓴다. 읽는 순서, 심각도, 판정을 올리는 방법, 다시 리뷰할 때와 스택에서 볼 것을 다룬다."
---

# MASC PR 순찰

헌법(`docs/constitution.xml`)과 운영자의 지시가 이 문서보다 앞선다. 헌법을 아직 안 읽었으면 먼저 읽는다.

## 1. 고른다

맡은 PR, 내 계정에 리뷰를 요청한 PR, 나머지 열린 PR(오래된 것부터) 순서로 본다.
Draft 도 리뷰하고 판정을 낸다. head 가 그대로면 Ready 로 바뀔 때 그 승인으로 병합될 수 있다.

```sh
gh pr list --repo jeong-sik/masc --limit 200 \
  --json number,title,isDraft,baseRefName,headRefName,headRefOid,author,reviewRequests,reviews \
  --jq '[.[].baseRefName] as $bases | sort_by(.number)[] | .headRefOid as $h | .headRefName as $name
    | "#\(.number) \(if .isDraft then "Draft" else "Ready" end) by=\(.author.login)"
    + (if .baseRefName != "main" or any($bases[]; . == $name) then " stacked" else "" end)
    + " asked=\([.reviewRequests[] | .login // .slug] | join(","))"
    + " head=\([.reviews[] | select(.commit.oid == $h) | "\(.state):\(.author.login)"] | join(","))"
    + " | \(.title[0:40])"'
```

`asked` 는 리뷰를 요청받은 계정, `head` 는 GitHub 가 지금 head 에 붙인 리뷰다. `stacked` 는 위나 아래에 다른 PR 이 붙어 있다는 뜻이니 6번을 같이 본다.

- 리뷰를 맡길 때는 PR, head, 확인할 동작을 넘긴다. 특별한 지시가 있으면 원문 링크도 넘긴다.
- 전해 들은 지시는 전한 사람의 말로 적는다. 작성자가 Draft 까지만 맡았다는 말은 리뷰를 멈추라는 지시가 아니다.
- 운영자가 병합을 미룬 PR 은 그 조건부터 본다. 이미 있는 리뷰 요청은 지우지 않는다.

## 2. 읽는다

1. head SHA 와 직접 base 를 적고 전체 diff 를 읽는다.
2. PR 이 바꾼다고 한 동작을 한 문장으로 적는다. 값이 만들어지는 곳 → 저장하는 곳 → 읽는 곳 → 부르는 곳을 같은 head 에서 따라간다. 부르는 곳이 없는 코드는 아직 동작하지 않는다.
3. 실패, 재시도, 취소, 재시작, 동시 실행, 늦게 온 응답, A → B → A 를 넣어 본다. 실패한 뒤에 남는 것도 본다. 반쯤 쓴 파일, 안 풀린 lock, 계속 "진행 중"인 표시가 그렇다.
4. 앞선 리뷰와 댓글의 지적이 지금 head 에서 풀렸는지 본다.
5. Keeper 는 턴에 적힌 위키 쪽 이름에서 이번 변경이 닿는 주제를 골라 `keeper_wiki_read`(`topic`)로 연다. 이름만으로 못 고르면 바뀐 동작을 `keeper_wiki_search` 로 찾는다. 전에 놓친 결함과 확인 방법이 주제별로 있다.

지적하기 전에 스스로 반박한다.

- 지적이 틀렸다면 있어야 할 코드를 찾아 읽는다. 검색 실패, 시간 초과, 잘린 출력은 "없다"가 아니라 "못 봤다"다.
- 확인하지 못한 우려는 결함이 아니라 관찰로 적는다.
- diff 의 `-`/`+` 줄이 똑같아 보이면 도구가 값을 `[REDACTED]` 로 가린 것일 수 있다.

CI 는 기다리지 않는다. 판정은 소스를 읽고 낸다.

- 안 돌아간 시험은 "안 본 것"에 적는다. 바꾼 모듈을 쓰는 시험이 60개를 넘으면 PR 에서는 직접 고친 시험만 돈다.
- `type-check` 가 main 의 깨진 빌드와 같은 곳에서 실패했으면 이 PR 의 결함이 아니다. 검사한 커밋은 job 로그의 `HEAD is now at` 줄에 있다.
- `dashboard` 는 필수 검사가 아니다. 실패가 드러낸 결함은 변경 요청에 담는다.

## 3. 심각도를 정한다

| 등급 | 뜻 |
|---|---|
| P0 | 데이터를 잃거나 망가뜨린다. 비밀 값이 새거나 권한이 뚫린다. 서버가 뜨지 않거나 멈춘다 |
| P1 | PR 이 한다고 한 일이나 쓰던 기능이 보통의 사용에서 깨진다 |
| P2 | 특정 순서·실패·재시작·동시 실행에서 결과가 틀리거나 사라진다. 아래 코드와 시험도 P2 다 |
| P3 | 동작은 맞다. 이름, 주석, 정리, 시험 보강 |

지금 맞게 돌아가도 P2 인 코드:

- 실패를 조용히 넘기거나 모르는 입력을 기본값으로 바꾼다.
- variant 를 쓸 수 있는 자리에서 문자열로 뜻을 가른다.
- 같은 사실을 두 곳에 저장한다.
- stub 이거나, PR 과 스택 어디에서도 부르지 않는다.
- 포트, 주소, 한도 같은 운영 값을 코드에 박는다.
- 원인은 두고 증상만 가린다. cap, cooldown, 로그 숨기기, 읽을 때 고쳐 주기가 그렇다.

P2 인 시험은 "무엇이 고장 나면 실패하는가"에 답이 없는 시험이다.

- 화면 문구, 배치, 행 순서, 개수, snapshot, 근거 없는 숫자를 본다. 실제 API, 프로토콜, 보안, 자원 한도의 제한값은 확인할 값이다.
- 구현을 그대로 옮겨 적었거나 검사기 자체를 시험한다. 고치기 전 코드에서도 통과한다.
- 시험만을 위해 production 함수를 연다(`set_X_for_test`).

시험을 더 달라고 할 때는 그 시험이 잡을 고장을 적는다.

## 4. 판정한다

P0~P2 가 있으면 `REQUEST_CHANGES`, 없으면 `APPROVE` 다. P3 는 승인하면서 한 줄씩 적는다.
승인이 모이면 자동으로 병합된다. 변경 요청은 병합을 막고, 지적이 풀린 뒤 같은 계정이 승인해야 풀린다.
`COMMENT` 는 아무것도 막지 않고 앞선 판정도 바꾸지 않는다.

- PR 을 연 계정과, 그 PR 의 내용을 고친 커밋을 넣은 세션은 승인하지 않는다. 바꾼 내용과 새 head 를 댓글로 남기고 다른 세션에 맡긴다. 커밋 author·committer 계정은 상관없다.
- 한 계정을 여러 리뷰어가 쓴다. 승인은 같은 계정의 앞선 변경 요청을 지우니, 그 지적이 풀린 것을 확인하고 승인한다. 같은 계정의 승인은 여럿이 내도 하나로 센다.

```markdown
**변경 요청** · <리뷰어 이름> · head `<40자 SHA>`

본 것: <확인한 질문과 읽은 파일>
안 본 것: <읽지 않은 파일, 안 돌아간 시험, 다른 층>

## P2 — <무엇이 틀리는지 한 문장>
- 위치: `path:line`
- 언제: <재현 순서>
- 결과: <사용자나 데이터에 생기는 일>
- 고칠 방향: <한두 줄>
- 근거: <읽은 코드, 돌린 시험>
```

승인에도 이름, head, 본 것과 안 본 것을 적는다. 올리기 직전에 상태와 리뷰를 다시 읽는다.

```sh
gh api "repos/jeong-sik/masc/pulls/$pr" --jq '[.state,.draft,.head.sha,.base.sha]'
gh api --paginate "repos/jeong-sik/masc/pulls/$pr/reviews" \
  --jq '.[] | "\(.submitted_at) \(.state) \(.user.login) \(.commit_id[0:11]) \((.body // "") | split("\n")[0] // "")"'
gh api --method POST "repos/jeong-sik/masc/pulls/$pr/reviews" \
  -f event=APPROVE -f commit_id="$head" -F body=@review.md
```

- `$head` 는 리뷰를 시작할 때 적은 SHA 다. head 나 base 가 바뀌었으면 달라진 것을 읽고 낸다. 닫힌 PR 에는 내지 않는다.
- 본문은 `-F` 로 보낸다. `-f` 는 `@review.md` 라는 글자를 보낸다.
- 조회 실패는 0건이 아니다. 보낸 뒤 리뷰 ID, 판정, `commit_id` 를 다시 읽는다. 결과가 불분명하면 올라갔는지 본 뒤에만 다시 보낸다.

## 5. 다시 리뷰한다

- 앞선 지적마다 지금 head 에서 풀렸는지 보고, 옛 head 와 새 head 의 차이를 읽는다. 고친 코드에도 2번의 순서를 넣어 본다.
- 리베이스하면 옛 리뷰가 새 head 에 붙어 보일 수 있다. 리뷰 본문의 SHA 로 가린다.
- 이미 승인한 PR 을 리베이스만 했으면 `git range-diff <옛 base>..<옛 head> <새 base>..<새 head>` 로 견준다. 내용이 같고, 그사이 바뀐 base 가 이 PR 이 부르거나 고치는 코드를 건드리지 않았으면 그렇게 적고 새 head 를 승인한다.

## 6. 스택

스택의 한 층을 승인하기 전에 모든 층을 맨 아래부터 읽는다.

```sh
for n in $(gh api 'repos/jeong-sik/masc/stacks?pull_request=<N>' --jq '.[].pull_requests[].number'); do
  gh pr view "$n" --repo jeong-sik/masc --json number,state,isDraft,headRefOid,reviewDecision,reviews \
    --jq '.headRefOid as $h | "#\(.number) \(.state) draft=\(.isDraft) \(.reviewDecision) head=\([.reviews[] | select(.commit.oid == $h) | "\(.state):\(.author.login)"] | join(","))"'
done
```

- 조회가 실패했으면 스택인지 모르는 것이다. 성공했는데 비었고 base 만 이어진 체인이면 부모부터 병합한다.
- Native Stack 은 맨 위 PR 하나로 전체가 한 번에 병합된다. 모든 층이 Ready 이고, 층마다 지금 head 에 승인이 있고, 열린 변경 요청이 없고, 맨 위 PR 의 검사가 통과하면 자동으로 들어간다. 아래층의 auto-merge 를 직접 켜지 않는다.
- 내 승인이 그 마지막 조건이면 승인이 곧 전체 병합이다. 맨 위 head 에서 전체 동작을 따라가 본 뒤에 낸다.
- 맨 아래층부터 층마다 그 층의 diff 를 읽고 따로 판정한다. 아래층을 승인하기 전에 위층이 그 코드를 어떻게 부르는지 본다.
- 한 층의 변경 요청이 스택 전체를 막는다. 지적은 고칠 층에 남긴다.
- `type-check`, `rocq-proofs`, `dashboard` 는 맨 위 PR 에서 돈다. 아래층의 `skipped` 는 실패가 아니다.

## 필요할 때 읽는 문서

- Release/Tag 후보 검증: `references/release-tag.md`. Keeper 는 `keeper_skill` 에 같은 `identity` 와 이 `file` 을 넣는다.
- 스택 리베이스와 손 병합: `docs/guides/NATIVE-GITHUB-STACKS.md`
- `release/*` 와 `.github/workflows` 를 바꾼 PR 은 사람이 병합한다.
