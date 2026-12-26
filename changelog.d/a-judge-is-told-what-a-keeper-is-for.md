### Upgrade notes

- If you changed the text of `judge.effect` in the prompt settings, your text stays as it is and
  does not say what `keeper_instructions` is. Put `{{keeper_instructions}}` in it, on a line that
  was blank. For a question without the instructions, that line stays blank. Your text of
  `judge.effect` or `judge.tool_call` does not say either what the new `returned` of a finished
  call is. Both shipped prompts explain `returned`. The shipped `judge.effect` also explains
  `request_context.tool_description`.
- More of a turn now goes to the models of the `hitl_auto_judge` lane: the instructions of the
  Keeper and of its group, what the tools gave back in the turn, and, once the Keeper has read
  someone else's text, what the called tool says of itself if the host files the call as
  `writes_outside`. What the tools gave back also goes to the model of a patch's judge. These models
  can belong to another provider than the Keeper's. Stored secrets, texts that look like tokens and
  values behind the name of a secret (`DB_PASSWORD=x`, `password: x`, a field of JSON) are masked. A
  password in a sentence is not, nor one on another line or in another field than its name.
- What the tools gave back is also written to disk in two more places: the files of the approval
  queue, until they are written anew after the answer, and the records of the `hitl_auto_judge`
  lane, which keep the last 2,000 runs.
- If `skill_applicability` is on, the inputs of the calls to attached services, to the Skill reader
  and to the tool listing now go to that service too. What these calls gave back does not.

### Fixed

- The model that decides on an approval reads what the Keeper is there to do: the `instructions` in
  its `keepers/<name>.toml` and those of its group. It saw only Tasks and Goals. So it left a radio
  host's own programme, or a reply that the Keeper is told to write, to a person, and asked whether
  that was the Keeper's work. The text is read when the model is asked, so an edit counts from the
  next question on, and the record of the run keeps what the model read. If the Keeper's file or
  its group's cannot be read, the model is told neither text, and the server log says why.
- That model, and the judge of a patch, read what the finished calls of the turn gave back. They
  saw only which tools ran. So they could not check whether the shift is still the Keeper's or an
  offer is still open, and could not see that a text the Keeper had just read asked for the call. A
  question holds at most 64 KiB of it: the newest results, each with its first 12 KiB and its last
  4 KiB, and how many bytes are left out. Once the Keeper has read someone else's text, the model
  that decides on an approval reads the called tool's description too if the host files the call as
  `writes_outside`, because the host files a tool whose effect it does not know under that name.
- The calls of attached services, of the Skill reader and of the tool listing are in the list of
  finished calls that these judges read. They were missing.
- The question whether an attached reader may open a picture or a file lists the calls that ended
  before it. That list was always empty.

### Performance

- What the questions of one turn have in common comes first in a question to the model that decides
  on an approval: the instructions, the start of the turn, the calls that ended earlier. A provider
  whose cache goes by the start of a text reads that part from it when the next question follows
  soon. In 83 saved questions of one afternoon it is 39% of the text. It is 12% in the old order.
