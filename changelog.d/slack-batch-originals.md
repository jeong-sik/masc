### Fixed

- When a turn combines Slack messages, MASC checks the whole batch against
  one read of the originals before writing the conversation. An inconsistent
  sender is an input error. An unreadable log or a batch input that could
  not be written to the conversation is a storage error.

### Upgrade notes

- The built-in `connector-path-reviewed` and `outside-text-guard` templates
  already cover **Bot**. Check custom rules for this source and retain the
  existing sources for older messages.
- After Slack receives its acknowledgement, a queued request from a person
  or bot that fails because its original cannot be read will not run again
  automatically. Once storage recovers, check the timeline and resend only
  the failed requests. A bot must start a new thread.
