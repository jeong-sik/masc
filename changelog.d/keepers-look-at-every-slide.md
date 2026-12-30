### Fixed

- Keeper가 `look`으로 페이지를 볼 때 옆으로 넘기는 슬라이드(`scroll-snap-type: x`)를 한 장씩 끝까지 봅니다. 전에는 아래로만 내려가서 발표 페이지의 첫 장만 보였습니다. 슬라이드 안에 또 든 슬라이드는 첫 장만 보입니다.
- `look`의 그림에 이미 끝난 등장 효과가 남아 있을 수 있던 문제를 고쳤습니다. 화면을 가렸다가 사라지는 막이 그대로 찍힐 수 있었습니다.

### Upgrade notes

- `keeper_artifact_draft`의 설명이 바뀌어 Keeper 도구 목록의 해시(`tool_surface_sha256`)가 달라집니다. 업그레이드하기 전에 이 도구를 쓰는 Codex·ACP Keeper의 대기 중인 도구 승인을 처리하세요.
- Keeper가 페이지를 보는 서버에서는 문서 변환 이미지를 새로 만들어야 합니다. `scripts/install-local-build.sh`로 설치하면 함께 만들어지고, 다른 방법으로 설치했으면 `masc document-renderer-setup`을 실행합니다.
