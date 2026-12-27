### Added

- 터미널의 Board에서 댓글 작성자가 받은 추천 수(Karma)를 확인할 수 있습니다.
  내가 읽을 수 있는 글과 그 댓글에서 받은 추천만 합산합니다.
  글·댓글·투표 기록을 다 읽지 못하면 점수를 표시하지 않습니다.
  GraphQL에서는 `authorKarma`와 함께 `unreadableKarmaSources`를 조회하세요.
  이 목록이 비어 있을 때 합계를 표시할 수 있습니다.
