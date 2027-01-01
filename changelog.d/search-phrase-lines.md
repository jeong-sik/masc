### Changed

- The workspace memory curator requests one search phrase per line.
  Clients that enforce string patterns can apply the word limit across
  the whole row. Custom `workspace_memory_search` prompts should request
  `alternative_lines` as a string with LF between phrases, or an empty
  string to search only the original statement.
