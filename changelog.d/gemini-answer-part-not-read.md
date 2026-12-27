### Fixed

- A Gemini answer that does not arrive as a stream now fails when it holds a part MASC cannot read, and the failure names the part. Before, some of these parts were dropped without a word, and others were reported as HTTP 400 although Gemini had answered.
