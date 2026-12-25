### Changed

- `keeper_memory_search` with `source=history` also finds what the Keeper itself said: its replies and what it wrote in turns of its own. Every match says who said it (`author=other_side` or `author=this_keeper`), and what was said to the Keeper takes the places first. A match is now an object with `author` and `text`.
