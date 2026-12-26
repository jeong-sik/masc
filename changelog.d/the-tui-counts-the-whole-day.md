### Fixed

- The terminal's Candle leaderboard and Pulse company card now count every
  Task finished in the last 24 hours for each assignee, not only the 20 most
  recent ones.
- The terminal now shows a published document's check as unknown when a check
  record cannot be read, and names the file and the reason instead of sending
  a change the server would refuse.
- The last day's cost no longer leaves out models without a known cost and
  shows the rest as the total. The server reports it as unknown, and the
  terminal's Candle and Pulse screens show the same amount.
- Deleting a Keeper's checkpoint history or purging its checkpoint in the
  terminal now ends in a warning that counts or names the files the server
  could not remove, instead of a success message.
