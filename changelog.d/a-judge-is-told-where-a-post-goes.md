### Upgrade notes

- If you changed the text of `judge.effect` or `judge.tool_call` in the prompt settings, your text
  stays as it is and does not say what the places mean. Put `{{destination}}` in it, on a line that
  was blank. For a call whose place is not told, that line stays blank.
- To find out who can read a Slack conversation, a Keeper's Slack app needs `channels:read`,
  `groups:read`, `im:read` and `mpim:read`. The manifest in the Slack app guide asks for them. With
  an app that has fewer, the model decides as before, and the server log says why Slack refused.

### Fixed

- The model that decides on an approval is told where a message, a reaction, a new thread, a
  question, a published document or a text said aloud goes, and who can read or hear it there. The
  judge that a patch puts before tool calls is told the same of Slack, Discord and speech. The call
  itself names a channel by its ID or not at all, so they could not tell a message to the Keeper's
  owner from one that a whole workspace reads, and stopped messages that the owner had asked for.
  For Slack the server asks which kind of conversation it is, how many accounts are in it and
  whether another organization reads it. What Slack does not say is left out and is not told as a
  "no". If Slack does not answer or refuses, no place is told. MASC does not know who can read a
  Discord channel, so it tells only the names of the Discord server and the channel.
