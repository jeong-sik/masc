### Upgrade notes

- 산출물을 내보내는 서버에서는 MASC를 갱신한 뒤 `masc document-renderer-setup`을 다시 실행합니다. 새 차트가 내보낸 파일에도 그려집니다.
- `keeper_artifact_publish` 도구의 설명이 바뀝니다. 갱신하기 전에 Codex나 ACP 세션에서 기다리던 승인은 이어지지 않으므로 다시 요청합니다.

### Added

- 산출물의 `data-masc-chart` 표를 누적 막대(`stacked`), 영역(`area`), 히트맵(`heatmap`)으로도 그립니다.
