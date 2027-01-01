### Added

- Keeper가 게시한 페이지를 큰 화면(1920×1080)에서도 그림으로 볼 수 있습니다.
  `look`에서 휴대폰, 노트북에 더해 `desktop`을 고릅니다.

### Upgrade notes

- 문서 변환 이미지를 새로 만들어야 합니다. 배포판으로 올렸다면
  `masc document-renderer-setup`을 한 번 실행하세요. 그 전에는 변환기가 없다는
  안내가 나오고 페이지 보기, 문서 내보내기, 올린 문서 보기와 글자 읽기,
  엑셀 비교가 되지 않습니다. `document_renderer_runtime`을 `apple_container`로
  바꾼 작업 공간은 그 폴더 밖에서 실행할 때 `--base-path <작업 공간>`을 붙입니다.
  `scripts/install-local-build.sh`로 설치하면 이미지까지 만듭니다.
