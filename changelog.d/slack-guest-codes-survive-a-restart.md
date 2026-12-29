### Fixed

- A Slack guest code that nobody has used yet still works after the server restarts, until its
  24 hours are over. Before, a restart ended every such code, and the person who then sent one
  was told only that the invitation could not be checked. The server keeps a digest of each code
  in `.masc/auth/slack-guest-codes.json`, not the code.
