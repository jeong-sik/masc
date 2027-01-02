### Added

- **강좌의 문제에 답을 직접 쓰는 칸을 둘 수 있다**: `.masc-quiz` 의 `<label>` 안에 `<input type="text" pattern="답" required placeholder="…">` 를 두고 `data-answer="yes"` 와 `"no"` 풀이를 차례로 적으면, 읽는 사람이 답을 쓰고 Enter 를 누르거나 칸을 떠날 때 맞는 풀이가 열린다. 스크립트 없이 브라우저가 견주므로 「움직이기」를 누르지 않아도 된다. Word·한글·PowerPoint·Markdown 으로 내보내면 칸이 밑줄로 바뀐다.
- **아무 답이나 맞다고 하는 칸을 `look` 이 알려 준다**: 브라우저는 읽지 못하는 `pattern` 을 말없이 버리고, 그러면 모든 답이 맞은 답이 된다. 그런 칸의 앞뒤 글과 `pattern` 이 `takes_any_answer` 에 나온다.
