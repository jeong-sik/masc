### Fixed

- A Wiki page larger than 512 KiB is listed with the reason why it does not open. A Keeper's list and search, the dashboard and the MCP resources left it out, as if there were no such page.
- While the server's access records cannot be trusted, a Keeper that asks for the schedules, for what the Keepers wait for or for what its Lane is subscribed to is told so. It got an empty list. Wakes that wait for a subscriber stay; the server withdrew them.
- Dropping a Goal card on a patch says when the Goals cannot be read. It offered an empty list of Goals.
- What changed in a Keeper's memory is listed also when the Keeper's memory file cannot be read. The dashboard and the terminal client showed an error in place of the whole list. Only how many facts were kept is unknown then.

### Upgrade notes

- In GraphQL, `KeeperMemoryJournalChange.retained` is `null` when the Keeper's memory file cannot be read or does not match its journal. A program that takes it for a number has to allow for that.
