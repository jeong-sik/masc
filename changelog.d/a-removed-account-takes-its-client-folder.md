### Fixed

- Removing a model account that was connected with an API key removes the folder Claude Code used for it, with the transcripts Claude Code wrote there, also when the service was changed from Claude Code to an HTTP API after the account was connected. The account was shown as removed, but that folder stayed on the server. Folders that stayed behind this way are removed when the server starts, for everyone who is still a member. The conversations MASC keeps itself stay, as before.
