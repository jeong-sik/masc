### Added

- Keeper settings: whether a Keeper asks in its chat before it uses a tool is chosen under Approval in the chat (대화 중 승인). The dashboard only showed the choice, and the terminal was the one place to change it. A Keeper whose client may use its own tools without limits is told before the choice that not asking also lets those tools run commands and change files unasked.

### Fixed

- Keeper settings: "Without limits" for the tools Claude Code or Codex come with says that it is held at "Read only" while the Keeper asks in its chat, and what to change. It was saved and did nothing.
- Keeper settings: skipping tool approvals says which tools it covers: running commands, changing files and writing to outside services. It said every tool. Skipping the approval of voice says what else can skip it.
