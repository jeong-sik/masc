### Fixed

- 브라우저의 `text`, `scene`, `regions` 읽기가 문서를 아직 받는 중이면 `documentLoading: true`를 함께 돌려줍니다. 전에는 앞부분만 읽고도 다 읽은 것처럼 답했습니다.
