### Upgrade notes

- The dashboard page is sent without an `ETag`. A script that asks for it with `If-None-Match` gets the whole page and no longer a 304. Browsers are not affected, because the page tells them to keep no copy.

### Fixed

- When a Keeper's turn stops at a checkpoint and has written no text, the conversation says that the turn stopped and goes on later. Before, it showed a notice without words.
- A piece of a Keeper's answer that the dashboard cannot read is shown in the answer as a stream error (`스트림 오류`) that names the piece and the field. Before, most of these disappeared without a word. Some were filled in: a call without a name was shown as `tool`, and a tool that the provider runs itself as completed when its end could not be read.
- The answer to an approval of a tool call without an id settles the card of that approval. Before, it settled the latest card that was waiting.
- In the list of files that Keepers wrote, a refused write to the repository's own folder is named `./`. Before, the list said that the path was not reported.
- The Add-on screens name a kind of package or a state of an image that they do not know. Before, such a package was left out of the list, or offered as ready to attach.
