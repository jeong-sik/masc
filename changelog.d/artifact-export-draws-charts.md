### Upgrade notes

- 산출물이나 한글 문서를 내보내는 서버에서는 MASC를 갱신한 뒤 `masc document-renderer-setup`을 실행해 Docker 변환 이미지를 다시 만듭니다. 새 이미지에는 브라우저가 들어 있어 더 큽니다.

### Added

- 게시한 산출물을 [PDF, HWPX, HWP, DOCX, PPTX, XLSX, Markdown, HTML 파일로 내보냅니다](docs/guides/artifact-export.ko.md). `data-masc-chart` 차트는 PDF에 그대로 그려지고, 문서와 Markdown에는 그림과 원본 표로 들어갑니다.

### Fixed

- PPTX로 내보낸 산출물과 초안에서 목록, 인용, 글 중간에 있던 표와 그림이 빠지지 않습니다. 있던 자리 바로 뒤에 들어갑니다.
