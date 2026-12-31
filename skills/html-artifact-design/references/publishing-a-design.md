# Design Studio에서 마친 시안 게시하기

Design Studio에서 마친 시안은 HTML을 다시 쓰지 않고 게시한다.

1. `design_release`에 시안을 `draft`로 준다(`slow-bread/4`). 답에 발행한 판의 주소가 있다(`slow-bread@1.0.0`).
2. `design_read`에 `"of": "slow-bread@1.0.0", "file": "page.html"`을 준다. 답에 저장된 파일의 `sha256`이 있다. 12,000바이트까지의 페이지는 파일 없이 글로 온다.
3. `keeper_artifact_publish`에 `format="html"`과 함께 그 값을 `artifact`로 준다. 글로 온 페이지는 `content`로 준다.

이 페이지는 글꼴과 그림을 안에 담고 있고 파운데이션을 끈 채 나간다. 그래서 대시보드와 공유 링크에서 그린 모습 그대로 보이고, 대시보드 테마를 따라가지 않는다. `SKILL.md` 1절의 차단·금지 규칙은 이 페이지에도 해당한다.
