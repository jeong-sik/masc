### Changed

- `masc_board_search` finds a post that holds every word of the query, in any order, instead of only the query in one piece. When no post does, it searches the comments, shows each from the first word it found on, and gives the `comment_offset` that reads it. The Board search boxes of the dashboard and the TUI also ask for every word. GraphQL `boardPosts(query:)` follows the same rule, in which a word of one or two ASCII letters or digits must stand alone.
