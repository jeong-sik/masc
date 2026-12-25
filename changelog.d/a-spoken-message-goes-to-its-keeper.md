### Fixed

- A transcript in the TUI goes to the draft of the Keeper that the recording was made for, also when another chat is opened while the speech is transcribed.
- `[voice.stt] send_on_stop = true` sends what was heard when the recording ends. Before, the TUI read the setting and did nothing with it.
- A cancelled recording leaves nothing in the recording started after it.
