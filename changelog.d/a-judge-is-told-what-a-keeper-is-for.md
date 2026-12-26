### Upgrade notes

- If you changed the text of `judge.effect` or `judge.tool_call` in the prompt settings, your text
  stays as it is. It does not say what a judge reads once `judge_reads_instructions_and_results` is
  on (see Added). Before you turn that on, put `{{keeper_instructions}}`, `{{results}}` and
  `{{read_text}}` in `judge.effect`, and `{{results}}` in `judge.tool_call`, where the shipped texts
  have them.
- If `skill_applicability` is on, the inputs of the calls to attached services, to the Skill reader
  and to the tool listing now go to that service too. What these calls gave back does not.

### Added

- `judge_reads_instructions_and_results` in `[approval]`, off as shipped, lets the judges read more
  of a turn: the instructions of the Keeper and of its group, what the finished calls gave back, and
  the description of a tool whose effect the host does not know. While it is off, none of these
  texts goes to a judge's model.
- They go to the provider of the judge's model, which can be another than the Keeper's. Stored
  secrets, texts that look like tokens and values behind the name of a secret (`DB_PASSWORD=x`,
  `password: x`, a field of JSON) are masked. A password in a sentence is not, nor one on another
  line or in another field than its name.
- With it on, the model that decides on an approval reads the `instructions` in the Keeper's
  `keepers/<name>.toml` and those of its group. Without them it leaves a radio host's own programme,
  or a reply that the Keeper is told to write, to a person. The text is read when the model is
  asked, so an edit counts from the next question on, and the record of the run keeps what the model
  read. If the Keeper's file or its group's cannot be read, the model is told neither text, and the
  server log says why.
- With it on, that model and the judge of a patch read what the finished calls of the turn gave
  back. Without it they cannot check whether the shift is still the Keeper's or an offer is still
  open, and cannot see that a text the Keeper has just read asked for the call. A question holds at
  most 64 KiB of it: the newest results, each with its first 12 KiB and its last 4 KiB, and how many
  bytes are left out. Once the Keeper has read someone else's text, the model that decides on an
  approval reads the called tool's description too if the host files the call as `writes_outside`,
  because the host files a tool whose effect it does not know under that name.
- With it on, what the tools gave back is also written to disk in two more places: the files of the
  approval queue, until they are written anew after the answer, and the records of the
  `hitl_auto_judge` lane, which keep the last 2,000 runs.
- With it on, a question to the model that decides on an approval begins with what the questions of
  one turn have in common: the instructions, the start of the turn, the calls that ended earlier. A
  provider whose cache goes by the start of a text reads that part from it when the next question
  follows soon. In 83 saved questions of one afternoon it is 39% of the text. It is 12% in the old
  order.

### Fixed

- The calls of attached services, of the Skill reader and of the tool listing are in the list of
  finished calls that the judges read, each with its name, its input and how it ended. They were
  missing.
- The question whether an attached reader may open a picture or a file lists the calls that ended
  before it. That list was always empty.
