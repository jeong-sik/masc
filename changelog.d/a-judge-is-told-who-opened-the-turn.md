### Upgrade notes

- 0.91.0 and earlier do not know the `owner_account` mark that messages of a Keeper's owner get from
  Slack, nor the `request_sent_again` mark of a request that went on after an approval. After going
  back to one of them, a Keeper with such a message still runs its turns, but without the turns in its
  turn store (`canonical turn store hydration skipped` in the log), so what was said on another model
  can be missing from what the model reads. Upgrading again does not bring all of it back. To keep
  it, stop the server before you go back, and copy
  `<base-path>/.masc/config/keepers/<keeper>.canonical-turns.db` with its `-wal` and `-shm` files. A
  build with #63175 but without this change keeps those turns and takes such a message for one of an
  unknown sender.
- If you changed the text of `judge.effect` or `judge.tool_call` in the prompt settings, your text
  stays as it is and does not say what the marks mean. Put `{{input_speaker}}` in it where the judge
  should read that.

### Fixed

- The model that decides on an approval and the judge that a patch puts before tool calls are told
  who sent the message that opened the turn, as they already were for the earlier messages, and what
  each kind of sender means. A request made in this very turn no longer reads as a message of an
  unknown sender.
- A message that a Keeper's owner sends from their registered Slack account is marked as the owner's
  (`owner_account`), and so is their answer to the Keeper's question there. It had the same mark as
  an account that nobody checked (`external`), so a judge, and the Keeper itself, could not tell that
  the owner had asked.
- A request that goes on after an approval is stored as the host's text (`request_sent_again`) with
  who had asked, because the host sends it again with the outcome of the approval after it. It was
  stored as the message of the person who had asked, so a judge of a later turn could take the outcome
  for their words. The judges now see the original request and the host's outcome separately.
  Compaction uses only the verified request. If its boundary is absent or the text has changed,
  the replay supplies no user intent.
