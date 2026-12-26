### Upgrade notes

- If you turned on the TypeSafe AI Skill question before, it now sends
  requests. The Skill a Keeper reads goes to the configured service together
  with the conversation of its turn and the input of the tool calls it already
  made. Secret values are masked. Turn the setting off if you do not want that.

### Changed

- The evidence drawer in the dashboard now opens the files a Keeper submitted:
  a PNG or JPEG is shown, any other file is downloaded.

### Fixed

- With the TypeSafe AI Skill question turned on, a Keeper that reads a Skill
  now asks the configured destination once and puts the answer in front of the
  Skill's text. The setting was saved before but never used.
