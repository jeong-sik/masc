### Internal

- `tools/design/`, `addons/design-studio/`, `scripts/build-design-studio.sh`, `.github/actions/check-design-engine/` 변경을 PR 단계에서 검사하는 `design-engine` CI 작업을 추가했습니다. `pnpm --dir tools/design typecheck`, 번들 검증, Chromium 샌드박스 기동 확인, `pnpm --dir tools/design test`를 실행합니다.
