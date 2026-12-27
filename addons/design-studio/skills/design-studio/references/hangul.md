# Korean on the page

The ground under every page already ends lines between words, balances headings and draws no false bold or
slant. `lang` is `ko` unless you say otherwise; give `ja` or `zh` for those, whose lines may end inside a word.
The rules are `word-break: keep-all` and `overflow-wrap: break-word`: a word is cut only where it would run out of its
box, and `width: min-content` is as wide as the longest word. A long address or a line of code can push its neighbours
out of a grid; give its column `minmax(0, 1fr)`.

## Setting

| What | Take | Room |
|---|---|---|
| Running text | 16 to 18px, line height 1.6, no letter spacing | 1.5 to 1.75 |
| Words in controls and tables | 13 to 15px, line height 1.4 to 1.5 | 12px is the smallest |
| Titles | line height 1.2 to 1.3, letter spacing 0 to -0.02em | One line at a very large size may be closer |
| Width of running text | `measure = 30em`, 30 to 40 letters | 24em to 32em. `ch` is the width of a 0 and misleads |

- Hangul fills its square, so lines need more air than Latin ones and letters need no tightening.
- Emphasis is weight, size, colour or ground. Hangul has no italics and no capitals, so a slanted word or a
  small label with spaced letters does not carry over.
- Left aligned. Centre a title or up to three lines.
- In a column of under ten letters, `word-break: normal` or a wider column; whole words would leave holes. The report
  tells lines that end inside a word, so say that you mean it: `data-meant="cut: a column of eight letters"`.
- A title breaks where its sense breaks. Wrap each phrase in `<span style="display:inline-block">`: the line then
  ends between phrases at every width, which `<br>` does at one width only.
- A number and its unit stay together: `<span style="white-space:nowrap">14일</span>`. In a narrow column keep such a
  phrase short, or it stands alone on its line.
- Digits that stand under each other: `font-variant-numeric: tabular-nums`.

## Faces

Take the face from how things are written in the place that you draw. These are all in Google Fonts, and any
other family there works as well.

| Written like | Families | |
|---|---|---|
| Plain print and screens | Noto Sans KR, IBM Plex Sans KR, Gothic A1 (100 to 900, Plex to 700), Asta Sans (300 to 800), Nanum Gothic (400 700 800), Gowun Dodum | every syllable |
| Books and letters | Noto Serif KR (200 to 900), Nanum Myeongjo (400 700 800), Gowun Batang (400 700) | every syllable |
| Old book titles, engraving | Song Myung, Diphylleia, Hahmlet (100 to 900) | titles |
| Signs cut from sheet or painted by brush | Do Hyeon, Jua, Yeon Sung, Kirang Haerang | titles |
| Posters, heavy print | Black Han Sans, Gasoek One, Bagel Fat One | titles |
| A machine or a meter | Orbit, Gugi, Nanum Gothic Coding (fixed width, 400 700) | Coding also for text |
| A hand | Nanum Pen Script, Nanum Brush Script, Gaegu (300 400 700), Hi Melody, Gamja Flower | short words |

- The faces for titles have about 2,400 to 2,800 syllables and mostly one weight. The report names a letter that a
  face does not have; then change the word or the face.
- The first family that has a letter draws it. `"Fraunces", "Noto Serif KR", serif` gives Latin letters and digits to the
  first and Hangul to the second. Start with the Latin letters that the Korean face brings along.
- Pretendard and SUIT are not in Google Fonts. To use them (or any other brand font), place `.woff2`, `.ttf`, or `.otf`
  files in the shared folder and pass them in `design_draw`'s `fonts` argument:
  `fonts: [{"family": "Pretendard", "file": "PretendardVariable.woff2"}]` (add `"weight"` such as `"400"` or `"45 920"`
  and `"italic": true` when sending static weights). Up to 16 faces per draft, at most 20 MB per file.
- Custom families resolve before Google Fonts. Valid `.woff2` files are preserved directly; `.ttf` and `.otf` files are
  subsetted to the page's letters and packed to WOFF2. The report records each custom family's load status and the
  browser-used family so you can tell `loaded`, `partial_fallback` (missing non-Hangul glyphs), `partial_hangul_fallback`
  (e.g. a Latin-only brand font falling back to a Korean font for Hangul), and `corrupt` (unreadable bytes falling back
  completely) apart. Without `fonts`, Pretendard and SUIT are not loaded and the next family in the CSS stack draws instead.

How wide letters come out at weight 400, in em of the size that you write. Seven syllables in Noto Sans KR at 48px
take 7 x 0.91 x 48 = 306px, so they stand on one line of a phone.

| | Syllable | Digit | | Syllable | Digit |
|---|---|---|---|---|---|
| Noto Sans KR | 0.91 | 0.55 | Gowun Batang | 0.92 | 0.53 |
| IBM Plex Sans KR | 0.90 | 0.60 | Song Myung | 0.93 | 0.52 |
| Gothic A1 | 0.97 | 0.56 | Diphylleia | 0.95 | 0.55 |
| Asta Sans | 0.89 | 0.60 | Hahmlet | 0.92 | 0.60 |
| Nanum Gothic | 0.91 | 0.59 | Do Hyeon | 0.87 | 0.58 |
| Gowun Dodum | 0.94 | 0.54 | Jua | 0.90 | 0.62 |
| Noto Serif KR | 0.92 | 0.52 | Yeon Sung | 0.75 | 0.47 |
| Nanum Myeongjo | 0.91 | 0.51 | | | |

## Words

- Write as somebody at that counter speaks. 「~습니다」 for facts, 「~세요」 for requests, verbs rather than strings of
  nouns: 「가져오시면 짜 드립니다」, not 「맞춤 착유 서비스 제공」.
- Things get no honorifics: 「주문이 나왔습니다」, not 「주문이 나오셨습니다」.
- Particles join the word before them, also after Latin letters and digits: `KTX를`, `7시부터`.
- `1,000원`, `오전 9시`, `1월 31일 토요일`. A middle dot between things of a kind: `참깨·들깨`. Quotation marks are `“ ”`, or
  `「 」` for names.
