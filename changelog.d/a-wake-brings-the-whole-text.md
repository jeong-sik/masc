### Changed

- A Keeper woken by a Board post or comment gets its whole text with the wake, so it does not have to fetch the post first. The texts of one turn share 16 KiB; one that does not fit is named by its ids and its length. Connector messages and delegated answers arrive whole, once.

### Removed

- The prompt text `keeper.world.event_rows.delegate_reply_lookup`. A saved edit of it is refused with a log line at each start until it is deleted.
