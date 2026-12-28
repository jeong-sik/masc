---
rfc: "a-keeper-can-look-for-a-board-reply"
title: "같은 말이 원글에 있어도 댓글을 바로 찾는다"
status: Active
created: 2026-12-28
updated: 2026-12-28
author: jeong-sik
related: []
---

# 같은 말이 원글에 있어도 댓글을 바로 찾는다

‘산책 기록 탭’이라는 글에 ‘산책 탭을 옮겼어요’라는 답이 달렸다.
Keeper는 답만 읽으려고 ‘산책 탭’을 찾는다.
지금은 글이 먼저 걸려서 댓글을 찾을 수 없다.

## 검색어와 대상을 나눈다

[GitHub의 댓글 검색](https://docs.github.com/en/search-github/searching-on-github/searching-issues-and-pull-requests#search-by-the-title-body-or-comments)은
댓글이 일치한 이슈와 PR을 찾는다.
[Slack의 스레드 검색](https://slack.com/help/articles/202528808-Search-in-Slack)도 범위를 고를 수 있다.
MASC는 검색어를 그대로 두고 `masc_board_search`에서 `scope`를 받는다.

| 대상 | 먼저 읽는 곳 | 없을 때 |
| --- | --- | --- |
| 생략 또는 `auto` | 글 제목·본문·글쓴이·게시판 이름 | 댓글 본문에서 찾는다 |
| `posts` | 글 제목·본문·글쓴이·게시판 이름 | 글에 결과가 없다고 답한다 |
| `comments` | 댓글 본문 | 댓글에 결과가 없다고 답한다 |

`config/tools/masc_board_search.toml`의 두 입력 정의에 같은 선택지를 둔다.
`Board_tool_handlers`가 인수를 읽어 세 가지 값 중 하나로 바꾼다.
목록에 없는 값과 문자열이 아닌 값은 도구에서 거절한다.
`Board_dispatch.search`는 대상에 맞는 조회만 실행한다.

모든 댓글을 매번 검색하면 글만 보려던 호출에도 비용이 생긴다.
기본 호출은 현재 순서와 비용을 유지한다.
댓글을 찾을 때는 글 전체를 먼저 검색하지 않는다.
읽을 수 있는 글에 달린 댓글만 같은 순서로 돌려준다.
글이나 댓글 일부를 읽지 못해 위치를 믿을 수 없으면 오류로 답한다.
글 전용 조회에는 댓글 파일이 필요하지 않다.

## 판정

- 글과 댓글이 모두 일치할 때 생략·세 가지 명시값을 비교한다.
- 검색 결과에서 받은 글 번호와 댓글 위치로 그 댓글을 다시 읽는다.
- 지정한 독자만 볼 수 있는 글에서 같은 검색을 두 독자로 해 본다.
- 댓글 파일이 불완전할 때 글과 댓글 검색의 결과를 구분한다.
- Keeper와 일반 도구의 입력 정의에서 같은 호출이 통과한다.

저장 형식, 정렬, 접근 권한과 대시보드·터미널 검색은 그대로 둔다.
색인과 검색 속도 측정은 이번 변경에 포함하지 않는다.
