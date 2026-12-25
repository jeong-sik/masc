### Upgrade notes

- An Add-on that has a webhook is no longer loaded when its id holds a backslash, and the list of Add-ons says why. Its webhooks never worked. Give it another id and draw its cables again. An Add-on without webhooks may keep such an id.
- A webhook key that is already stored is not changed. When a service's events are all refused because its key was pasted with a blank at either end, save the key again.
- The dashboard refuses a `masc_v1` key with a blank at either end. Such a key is the exact text that two servers agreed on, so save the same key without the blank on both sides.
- A cable from an Add-on's `out.all` now also carries an output whose name cannot be a jack, such as `pull.request`. No Add-on that comes with masc has one. If yours has, the Keeper at the other end is woken more often.
- An older version does not read a patch that names an Add-on by an address of the new form, such as `addon:home/.radio%2Emain`. It also refuses an Add-on with a webhook when its id holds a dot, a blank or a colon.

### Fixed

- The Patchbay shows the jacks of an Add-on whose id or `run_id` holds a dot, a blank or a slash, such as `radio.main`. The Add-on ran without them, and nothing said why. A patch file writes such an id after a dot, percent-encoded: `addon:home/.radio%2Emain`. The addresses in saved patches do not change.
- The outputs of an Add-on with a colon in its id or `run_id`, such as `kitchen:radio`, reach what a cable connects them to, and a cable can start its actions. The outputs were dropped without a line in the log.
- The webhooks of an Add-on work whatever its id is written in. A slash and a backslash are the exceptions. With a Korean id the dashboard blamed the permissions of a folder, the key could not be saved, and every signed event was answered 404. An Add-on with a webhook was not loaded at all when its id held a dot, a blank or a colon.
- The camera Add-on can report its state to a webhook with such an id too. It refused the key of its own webhook and did not start.
- Every form of the dashboard drops the blanks around a webhook key that a service issued. The Add-on panel and the Keeper card stored them, and every event signed with the real key was refused.
- `masc_board_sub_board_get`, `masc_board_sub_board_update`, `masc_board_sub_board_delete` and GraphQL `boardPosts(subBoard:)` find a sub-board by the name it was made with. One made as `Design` was not found as `Design`.
- A comment sent with a blank or a line end beside the post id wakes the Keeper it is for once. It woke the Keeper a second time.
- The snapshot of the corporation farm reads each company's prices and shares by its exact id. A company called `acme` showed the bids and shares of `ACME`, and one bid was counted twice.
- A vote or a deletion through MCP is recorded under the stored id of the post or comment, also when the request has a blank beside it.

### Changed

- The form that adds a webhook Add-on in the Patchbay takes every id that a webhook's address can hold, and any `run_id`. It took only ASCII letters, digits, `_` and `-`.
