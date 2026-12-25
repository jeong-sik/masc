### Changed

- The system prompt that every Keeper shares is 2.6 KB shorter. Sentences that a tool text, a Skill or a check in the code already carries are gone. What a fork result means is now said in `keeper_fork` and in the radio Skill.

- On HTTP models, Claude Code and Codex, the emoji reaction tool `keeper_surface_react` is loaded when a Keeper asks for it, like the other Slack and Discord tools, instead of riding in every request.

### Fixed

- Shared Keeper texts no longer tell every model to load tools with `keeper_tool_search`, which only the two HTTP lanes have.
