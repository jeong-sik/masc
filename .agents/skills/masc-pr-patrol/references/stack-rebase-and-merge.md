# 스택을 다시 올리고 병합하기

스택의 작성자가 충돌을 풀 때, 다시 올린 스택을 다시 승인할 때, 사람이 손으로 병합할 때 읽는다.

## rebase 한다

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

## rebase 뒤에 다시 승인한다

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

## 아래층만 먼저 들어가지 않게

아래층만 먼저 병합되는 경로는 자동화에 없다. 워커(`scripts/review/approval-auto-merge.py`)는 아래층에 걸린 GitHub auto-merge 예약을 내리고 맨 위 PR 의 `merge-async` 한 요청으로 스택을 넣는다. 아래층의 auto-merge 를 직접 켜지 않는다. 켜 두면 필수 검사가 끝났을 때 그 층만 먼저 들어갈 수 있고, 워커는 다음 실행에 그 예약을 내린다.
