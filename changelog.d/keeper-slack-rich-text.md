### Fixed

- Slack messages preserve styled text, link labels, code languages, task
  sources and legacy attachment fields. Keepers validate nested rich text,
  image sources and plan tasks before posting. Notifications in blocks
  are included in the approved recipients. Templates and authored tables
  share the same text budget.
- Direct Slack charts and generated charts share the same limits and label
  checks. Video, button and data table fallback fields are checked before
  posting and on approval replay.
- File comments and notifications use one recipient list. A group named
  in the text is no longer mentioned a second time in a prefix. Questions
  treat group tokens as ordinary text.
- Context actions accept feedback or icon buttons only. Malformed controls
  and unknown message blocks fail before a post. On receipt a malformed
  layout fallback leaves its primary rows visible.
- A pending task can appear in a plan. Empty paragraphs in received
  messages keep their spacing. Slack preview text carries an unknown
  writer alongside the author of the original message.
- Local history and live Slack reads keep the sender label separate from
  preview authorship. An older row without a preview marker retains its
  sender and adds an unknown writer. A reaction carries only its sender.
- Slack controls must fit their position in a section, action row or
  input. Invalid menu options, numeric inputs and workflow triggers
  are refused before posting or replaying an approval.
