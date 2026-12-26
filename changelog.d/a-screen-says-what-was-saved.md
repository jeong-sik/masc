### Upgrade notes

- Reload open dashboard tabs after the server is replaced: an older one asks for the removed field `GateConnectorImessageStatus.selfChatGuid` and cannot read the connector list. It is replaced by `selfChat { state reason }`, where `state` is `KNOWN`, `ABSENT`, `UNREADABLE` or `NOT_LOOKED_UP`.
- `GET /api/v1/gate/connector/status?name=imessage` answers `self_chat` in place of `self_chat_guid`, with the same four states in lower case.

### Fixed

- Deleting a Skill (`DELETE /api/v1/skills/editor`) says in `audit_status` when its audit row may be missing, as creating and saving do. It answered as if the row had been written.
- The dashboard says when a Skill was saved but is not live yet, with the server's reason and what to do. The notice stays until that Skill opens again or a later save of it goes live. It said "saved" in green, while Keepers went on without the new text. When another writer had changed the file in between, the next save there also replaced that text without a word.
- The iMessage card tells apart that Messages.app holds no chat with yourself, that looking for it failed and that nobody has looked yet, and says what to do. It said "not found" for all three. A refused reply gives the same reason. When the chat that was found is gone from Messages.app, replies stop with that reason; they went on to the old chat.
- An iMessage reply goes to the chat set in `[imessage] self_chat_guid` also while chat.db cannot be read. After a restart it was refused, with the advice to set the very setting that was set.
