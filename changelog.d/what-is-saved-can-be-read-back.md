### Upgrade notes

- A wiki page takes at most 524,288 bytes (512 KiB) with its header. The dashboard, `masc_wiki_create` and `masc_wiki_update` refuse a larger one. Shorten it, or split it into several pages.
- A larger page that was saved before the update is still on disk and still missing from the wiki. In the workspace folder, `find .masc/wiki -name '*.md' ! -name index.md ! -name log.md -size +524288c` names such files. Shorten the file in a text editor, leave its header as it is, and the page is back.
- A Task that was submitted before the update with a Board post as its evidence has to be submitted again if that post holds a broken character. Its reviewer still cannot read that evidence.
- `operator_operation_id` is refused when it holds control characters or bytes that are not UTF-8. The dashboard, the terminal client and the server do not make such ids. A script that makes its own has to use plain text, such as a UUID.
- Of what was stuck before the update, only approvals come back by themselves. The rest is repaired by hand in the `.masc` folder. Stop the server and copy the file first.
- Schedules that masc cannot read: in `schedules.json`, put a text where the `reason` of a `cancellation`, a `timezone` or a cron field holds only blanks.
- Goals that masc cannot read: in `goals.json`, put a text where a `title` or a `procedure` holds only blanks. When every measurement is refused, take the blank away from the end of `evidence` in the `payload` of a row in `pending_events`.
- Goal proofs that masc cannot read: in `goal_verifications.json`, the `sha256` of a `collaboration` item in `submitted_evidence` has to be the SHA-256 of the `content` next to it.
- A Keeper queue that masc cannot read keeps the server from starting. In `keepers/<name>/event-queue-v19.json`, put a text where a `reason` holds only blanks. `--accept-store-quarantine` moves the queue aside instead, and the work that waited in it is not carried over.

### Fixed

- One waiting request that edits a file that is not UTF-8 no longer closes the approvals of every Keeper after a restart. Approvals that were closed for this reason come back with the update, together with the requests that waited.
- A Board post that was cut inside a character can be used as evidence. For a Goal it made the proofs of all Goals unreadable, and for a Task the reviewer could not read it. The broken character is stored as `U+FFFD`.
- A text of nothing but control characters counts as blank and is refused, and the file stays as it was. It was answered as saved. As the reason of a cancelled schedule it made every schedule unreadable, as the procedure of a Goal every Goal. As a measurement it stopped the measurements of all Goals, and as the reason of a cancelled queue entry it closed the queue of that Keeper.
- A wiki page over the size limit is refused, and the page stays at its last revision. It was answered as saved, and the page was gone from the lists, the search and the reads.
- An operator note that is saved while a Keeper's request is being built goes with the next request. It was shown as delivered although no request carried it.
- A review whose reason quotes coloured terminal output ends with its verdict. The verdict was saved, but the review of a Goal ended with "the Goal changed while its proof was reviewed", and a review that sent a Task back was listed as not saved and tried again and again.
- Saving a Goal again under the same title does not reopen it when the title holds a control character. A finished Goal went back to work, and a proof review that was running was dropped.
- A measurement whose evidence ends in a control character is recorded without that character. It was answered as saved, and after it no measurement of any Goal was taken.
- Sending a queue cancellation again after a lost answer says that it is already applied, also when its reason quotes terminal output. It was refused as the cancellation of another request.
- A server that stops while it saves a cancellation whose reason holds a control character opens that Keeper's queue again. The journal and the snapshot held different words, and the queue stayed closed.
- An `operator_operation_id` that masc cannot store as it is gets refused before anything is saved. Such an id closed the queue of the Keeper, or left a receipt that no retry could finish.
