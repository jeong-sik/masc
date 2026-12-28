### Fixed

- The dashboard's first screen lists a Keeper that the server could not start, with the reason. Only the Keepers screen did.
- When the connection breaks while an attachment is read, the dashboard says whether the server was not reached or the file was cut short. It showed the browser's own words, such as `Failed to fetch`.
- The terminal client shows the whole reason why a broken `candle.toml` stops Candles. It was cut at the width of the card. On a narrow screen the card also says whether Candles are on and how fast they decay.
- `start-masc.sh` no longer prints a part of a value when a line of `.env.local` cannot be read. It names the file and, where it can, the line. Under launchd the old message went to a log.
- An `Edit` on a microVM or an SSH host answers `patch_source_changed` when the file was deleted after it was read. It said only that the write had failed.
- The error of a saved prompt file that cannot be read says to repair the file and restart the server.
- The server log names a preset that could not be captured, with the reason.

### Removed

- `runtime_canonical`, `selected_runtime_canonical` and `next_model_hint` of a Keeper in `masc_operator_snapshot`, and `next_model_hint` in `masc_keeper_status`. The first two repeated `runtime_id` and the last was always `null`.
