### Upgrade notes

- If you changed the text of `judge.effect` in the prompt settings, your text stays as it is and
  does not say what `keeper_instructions` is. Put `{{keeper_instructions}}` in it, on a line that
  was blank. For a question without the instructions, that line stays blank.
- The instructions of a Keeper and of its group now also go to the models of the `hitl_auto_judge`
  lane. They can belong to another provider than the Keeper's. Stored secrets and texts that look
  like tokens are masked. A password written out in a sentence is not.

### Fixed

- The model that decides on an approval reads what the Keeper is there to do: the `instructions` in
  its `keepers/<name>.toml` and those of its group. It saw only Tasks and Goals. So it left a radio
  host's own programme, or a reply that the Keeper is told to write, to a person, and asked whether
  that was the Keeper's work. The text is read when the model is asked, so an edit counts from the
  next question on, and the record of the run keeps what the model read. If the Keeper's file or
  its group's cannot be read, the model is told neither text, and the server log says why.
