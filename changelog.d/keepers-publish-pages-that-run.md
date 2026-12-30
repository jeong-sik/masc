### Upgrade notes

- `keeper_artifact_publish`의 설명과 `format` 값이 바뀌어 Keeper 도구 목록의 해시(`tool_surface_sha256`)가 달라집니다. 업그레이드하기 전에 이 도구를 쓰는 Codex·ACP Keeper의 대기 중인 도구 승인을 처리하세요. 도구 설명이 바뀌면 기존 승인 대화를 재개할 수 없습니다. 이미 업그레이드했다면 산출물 목록에서 게시됐는지 확인해 중복 게시를 피하세요.

### Added

- Keeper가 계산기, 시뮬레이션, 3D 모형처럼 조작하는 페이지를 `html_with_scripts` 형식으로 게시합니다. `html-artifact-design` 스킬에 되는 것과 안 되는 것, 라이브러리를 넣는 법, 누르기 전에도 읽히게 쓰는 법이 있습니다.
