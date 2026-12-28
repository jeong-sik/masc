### Upgrade notes

- `POST /api/v1/prompts` is gone. A program that saves shared prompts itself sends `Mutation.savePromptOverride` or `Mutation.deletePromptOverride`, with the `revision` it read. What an operator saved for a prompt is one object in GraphQL now, `PromptItem.override`. The terminal client of 0.92 cannot read the prompts of a 0.93 server: install both. `docs/guides/upgrade-0.92-to-0.93.ko.md` has the details.

### Fixed

- Saving a shared prompt no longer replaces what somebody else saved after you had opened it. Nothing is written, and the dashboard shows the text that is there now beside yours before you save again. The terminal client keeps the form open with what you typed and says that the prompt has changed.
