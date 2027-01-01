### Added

- Keeper가 게시한 페이지를 `look`으로 볼 때, 바탕에 묻혀 읽기 어려운 글자를 함께 알려 줍니다.
  밝은 화면과 어두운 화면에서 그려진 글자를 재고, WCAG 2.2 AA 기준보다 대비가 낮은 글자의 색과
  바탕색, 대비, 처음 나오는 화면, 글 몇 개를 적습니다.

### Upgrade notes

- 문서 변환 이미지를 새로 만들어야 합니다. 배포판으로 올렸다면
  `masc document-renderer-setup`을 한 번 실행하세요. `scripts/install-local-build.sh`로 설치하면
  이미지까지 만듭니다.
