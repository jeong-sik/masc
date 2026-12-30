### Added

- Keeper가 게시한 HTML 산출물을 그림으로 보고 다음 판에서 고칠 수 있습니다. `keeper_artifact_draft`의 `look`이 휴대폰이나 노트북 화면을 위에서부터 한 화면씩, 한 번에 네 장까지 돌려줍니다. 페이지가 화면보다 얼마나 넓은지도 알려 줍니다.

### Upgrade notes

- `keeper_artifact_draft`의 설명과 인자, `keeper_artifact_publish`의 설명이 바뀌어 Keeper 도구 목록의 해시(`tool_surface_sha256`)가 달라집니다. 업그레이드하기 전에 이 도구를 쓰는 Codex·ACP Keeper의 대기 중인 도구 승인을 처리하세요. 도구 설명이 바뀌면 기존 승인 대화를 재개할 수 없습니다.
- Keeper가 페이지를 보거나 산출물을 내보내는 서버에서는 MASC를 갱신한 뒤 `masc document-renderer-setup`을 다시 실행합니다.
