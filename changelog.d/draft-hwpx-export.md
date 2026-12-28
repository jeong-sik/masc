### Upgrade notes

- 한글 문서 내보내기를 쓰는 서버에서는 MASC를 갱신한 뒤 `masc document-renderer-setup`을 실행해 Docker 변환 이미지를 다시 만듭니다. 이미 내려받은 파일은 바뀌지 않습니다.

### Added

- [공동 편집한 초안을 HWPX로 내보내면](docs/guides/draft-hwpx-export.ko.md) 제목, 본문, 표와 그림 설명의 굵은 글씨, 기울임과 웹 링크가 남습니다. (#64303)

### Fixed

- 표 앞뒤에 같은 설명을 쓴 그림이 있어도 각 그림이 원래 설명에 붙습니다. (#64288)
