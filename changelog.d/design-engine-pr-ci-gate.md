### Internal

- `tools/design/`, `addons/design-studio/`, `scripts/build-design-studio.sh`, `.github/actions/check-design-engine/` 변경을 PR 단계에서 검사하는 `design-engine` CI 작업을 추가했습니다. `pnpm --dir tools/design typecheck`, 번들 검증, Chromium 샌드박스 기동 확인, `pnpm --dir tools/design test`를 실행합니다.

### Fixed

- 디자인 스튜디오 시편(`.colophon`)의 `.facet p` 항목 배치를 `display: flex; flex-wrap: wrap`으로 바꿔 Linux에서 영문·한글 대체 글꼴의 줄 높이 차이 때문에 같은 행 항목 아래에 3px 불균등 간격이 생기던 문제를 고쳤습니다.
