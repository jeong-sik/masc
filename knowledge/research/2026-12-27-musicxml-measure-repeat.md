# MusicXML에서 같은 마디를 되풀이할 때

2026-12-27에 공식 문서와 Studio가 쓰는 alphaTab 1.8.4를 대조했다.

- [Guitar Pro 8의 MusicXML 내보내기](https://www.guitar-pro.com/docs/gp8/import-export/export/export-musicxml)는 다른 편집기에서 음표와 리듬을 다시 읽는 용도를 설명한다.
- [MusicXML 4.0의 measure-repeat](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/measure-repeat/)은 반복 기호와 실제 음표를 함께 쓰도록 한다. start의 본문은 반복 길이다. stop은 기호가 끝난 다음 마디에 쓴다. 파트 끝에서는 생략할 수 있다.
- [measure-style의 number](https://www.w3.org/2021/06/musicxml40/musicxml-reference/elements/measure-style/)는 한 파트 안에서 기호가 적용되는 보표를 가리킨다. 번호는 1에서 시작한다.

Studio는 GP의 SimileMark가 있는 마디에서 빈 성부를 온쉼표로 썼다. 다시 읽은 두 빈 마디를 비교하면 실제로 되풀이할 음이 사라져도 통과한다.
alphaTab의 MusicXML 읽기 경로에서 _parseMeasureStyle은 slashes로 한 마디와 두 마디를 가른다. _applySimileMarks가 부르는 _clearBar는 각 성부에 빈 박을 덧붙인다. 원래 음표도 남는다. 기호를 해석하는 독자와 음표만 보는 독자를 나눠 시험해야 한다.
