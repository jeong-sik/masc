### Fixed

- The model that decides on an approval is told who sent the message that opened the turn, as it
  already was for the earlier messages, and what each kind of sender means. A request made in this
  very turn no longer reads as a message of an unknown sender, and one that came through a chat
  account no longer has to be guessed to be a stranger's or not.
