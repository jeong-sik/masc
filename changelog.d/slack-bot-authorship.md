### Fixed

- Patchbay can ask before an outward action based on a Slack bot's words.
  Newly received bot mentions carry their bot identity into the turn and
  stored conversation. The channel cables still treat a listed caller as a
  guest. A conflicting original or unreadable admission stops input assembly.

### Upgrade notes

- Include **Bot** in outside-text rules that cover messages from other apps.
  Keep the existing writer selections for older messages. The new bot ID
  sits on the Slack message envelope. Readers that only know the location
  still see the conversation but cannot apply the bot rule to the new fact.
