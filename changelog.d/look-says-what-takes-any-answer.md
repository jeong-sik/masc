### Fixed

- **`takes_any_answer` 가 무엇인지 Keeper 가 도구 설명에서 읽는다**: 강좌 스킬을 읽지 않은 Keeper 도 그 칸이 틀린 답을 맞다고 한다는 것과 고쳐야 한다는 것을 안다. `<textarea>` 도 찾고, 숫자만 받거나 숫자만 거절하는 칸은 넣지 않는다. 올린 뒤에는 `masc document-renderer-setup` 으로 변환 이미지를 다시 만들어야 `look` 과 문서 내보내기가 된다.
- **긴 길의 인쇄 안내가 한 쪽을 지킨다**: `pages-with-motion.md` 에 띠가 두 쪽에 걸치지 않게 하는 속성과, 감추는 말에만 거리를 적지 말라는 것을 적었다.
