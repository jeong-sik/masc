### Upgrade notes

- Resolve pending approvals for Keepers using Codex or an ACP client (Kimi
  Code, Mistral Vibe, Grok Build, Antigravity or Muse Code) before upgrading.
  The arguments of `keeper_code_query` changed, so those approvals cannot
  resume in the original client conversation.
- A Keeper's `keeper_code_query` no longer takes `question = "symbols"`. Giving
  `path` alone answers a file's outline.

### Changed

- `keeper_code_query` takes a name alone and answers where it is defined, the
  comment on it, and the other places it appears. A file alone gives its
  outline. Neither needs a language server, a project or a line number, neither
  asks for approval, and both work for Docker Keepers. Telling definitions apart
  needs Universal Ctags in the Keeper's sandbox image; without it a name still
  answers the places it appears. A question to the language server still takes
  `question` with a file, a line and a name.
