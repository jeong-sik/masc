# GP3·4·5의 한글 읽기

2026-12-27에 alphaTab 1.9.0과 Music Studio의 읽기 경로를 대조했다.

| 확인한 내용 | 근거 |
| --- | --- |
| GP3·4·5의 문자열은 작성자 시스템의 문자셋을 따른다. 전용 기본값은 Windows-1252다. 전역 설정이 UTF-8과 다르면 전역 설정이 먼저다. | [1.9 변경 기록의 importer 항목](https://alphatab.net/docs/releases/release1_9)과 [전용 설정](https://alphatab.net/docs/reference/settings/importer/gp3to5encoding), 배포본 `alphaTab.core.mjs` 18731–18732행과 30310–30321행이 일치한다. |
| 브라우저의 EUC-KR 디코더는 Windows-949 한글도 읽는다. | [WHATWG의 문자셋 이름](https://encoding.spec.whatwg.org/#names-and-labels)과 [EUC-KR 인덱스](https://encoding.spec.whatwg.org/#index-euc-kr). 엔진은 10741–10745행에서 `TextDecoder`를 쓴다. |
| 제목과 트랙명은 같은 문자셋을 쓴다. | `Gp3To5Importer.readScoreInformation`과 `readTrack`이 18809행과 18959행에서 같은 `_stringEncoding`을 넘긴다. |

Studio의 `studio-import.mjs`는 원본에서 연주 데이터를 만든다.
웹과 TUI는 프로젝트를 열 때 원본을 따로 읽는다.
`gp-archive.mjs`는 GP 사본을 만들고 그 결과를 다시 읽는다.
처음에만 문자셋을 바꾸면 세 경로에서 제목과 트랙명이 달라진다.
GP7·8은 UTF-8로 읽으므로 전체 판독기의 설정을 바꾸면 안 된다.

잘못 선택한 문자셋으로도 읽을 수 있는 바이트열이 있다.
자동으로 알아냈다고 표시하지 않고 사용자가 미리 보고 고르게 한다.

## 제목에 한글이 없을 때

2026-12-28에 같은 판독기의 소스와 대조했다.
트랙과 제목이 영문이어도 다음 항목으로 문자셋을 구별할 수 있다.

- [가사](https://github.com/CoderLine/alphaTab/blob/9f1aa10460df1b326123d28a2222f7b20d081e61/packages/alphatab/src/importer/Gp3To5Importer.ts#L335-L348)와 [구간 이름](https://github.com/CoderLine/alphaTab/blob/9f1aa10460df1b326123d28a2222f7b20d081e61/packages/alphatab/src/importer/Gp3To5Importer.ts#L534-L545)도 파일의 문자셋을 쓴다.
- [박에 적은 글](https://github.com/CoderLine/alphaTab/blob/9f1aa10460df1b326123d28a2222f7b20d081e61/packages/alphatab/src/importer/Gp3To5Importer.ts#L977-L998)은 기본 설정에서 `beat.text`로 읽는다.
  [beatTextAsLyrics](https://alphatab.net/docs/reference/settings/importer/beattextaslyrics)를 켜면 가사로 읽을 수 있다.

파일에서 글자를 따로 추출하면 가사와 박에 적은 글을 구별하는 로직이 중복된다.
가져올 때 쓰는 판독기가 악보에 남긴 값을 확인한다.
