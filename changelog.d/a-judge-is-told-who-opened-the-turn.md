### Upgrade notes

- An earlier build does not know the `owner_account` mark that messages of a Keeper's owner get from
  Slack. After going back to one, that Keeper's turns still run, but without the turns in its turn
  store (`canonical turn store hydration skipped` in the log), so what was said on another model can
  be missing from what the model reads. Upgrading again does not bring all of it back.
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
  for their words. The message they sent stays theirs.
