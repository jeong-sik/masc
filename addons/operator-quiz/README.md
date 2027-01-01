# Operator quiz

Choose the sources the operator wants to study. The host can read Board,
Wiki, published text Artifacts, Task and Goal snapshots, active shared
World Memory claims with retained change evidence, registered repository
paths and GitHub pull requests. Only selected grants supply the author and
grader. The operator sees new questions in the Dashboard and TUI without
having to visit the installation. The Inbox links to each installation and
question together. Scores, explanations and review cards come from its rows.

A Schedule calls `compose` with a positive `questions` count. Choose `mixed`,
`quick` (one choice), `explain` (written) or `review`. An optional positive
`initial_window_hours` selects a lookback on the first read. Omit it for
`review`, which reuses eligible misses and skips with their saved notes
without asking the author or moving record cursors. A written response
still needs the grader.

## Open book

New rounds in 0.10.0 use the existing `author` job twice. The first request
(`prepare_notes`) supplies the selected material and eligible review items.
The worker checks each note's topic, summary, review reference and verbatim
quotes against that request. The second request (`write_questions`) carries
the accepted notes. Each draft names one `note_id` from that request. The
worker supplies its topic, evidence and review identity. A size retry can
drop notes but cannot add records. With no usable notes the round ends as
`no_note_passed` and does not advance the reading cursor.

The session shows which phase is running. Its `rejected_drafts` entries
link each rejected note or question to the phase and request that produced
it. `author_refusals` counts size refusals, including a final refusal when
the input cannot shrink further. A successful two-step round counts zero.

The operator's ask carries `study_notes` in question order, with topic,
summary and excerpts. The Dashboard and TUI read the saved version during
the quiz. Keys, rubrics and explanations stay with the worker until the
operator answers. Checking the exact quotations does not certify the model's
interpretation. The operator can compare the excerpts and dispute a grade.

Since 0.10.1, an answered `quiz/questions` row and its `quiz/review` card
include `study_note` with the saved topic and summary when present. Both
carry the citations of that attempt. The item's original topic still groups
review cards. `quiz/items` retains the citations across attempts. Older
questions without a note keep their previous representation.

In 0.11.0 each installation can set `repository_file_versions = "last_read"`
in `[binding]`. By default (`"all"`) every version remains eligible. The
opt-in setting keeps only the last file read per source ID and path in
that round, before fitting the note request. A missing or binary last file
contributes no earlier text. Commit messages, other records, retained reads,
cursors and the evidence of earlier attempts are unchanged. Both manual and
scheduled rounds keep the policy they opened with. A reading round with a
repository grant reports it in `quiz/sessions`. Back up before opting in.
An older worker cannot replay a round opened with `"last_read"`.

Update the host, worker, package and clients together. Already posed
questions retain their original ask. A question without a note can still
be answered and graded. A new direct review requires a saved note.

Every fact lives in one strict log in the installation's state folder,
`operator-quiz/log.jsonl`, with the request bodies and read results it names
under `requests/` and `pages/`. What the package lists and what it does with
each result is a function of that log, so a restarted worker lists the same
request with the same body. A result is answered `accepted` only after the
event that consumes it is on disk.

When a worker restarts under a smaller reply limit, a retained grade may
no longer fit a host request listing. Other requests can still go through.
On a direct observation, the question keeps `grading.state = "waiting"` and
can also show `grading.delivery`.

- `exceeds_frame` reports `required_bytes` for that one retained request
  with the host's widest integer ID and trailing newline, and the current
  `max_reply_bytes`. A limit at least that large lets the grade be listed.
- `grants_changed` withholds a request whose original sources can no longer
  be authorized. Its answers remain available to the operator.
- `body_unavailable` means the worker could not read the retained body.

The worker measures the saved request, including its original prompt. Reading
a diagnostic never dispatches a grade or changes the log. Action receipts
and exports remain independent of these live checks.

## Long study histories

Starting with package 0.9.0, when either the RPC reply or the namespaced
observation would exceed `max_reply_bytes`, `quiz/measures` includes
`study_pages.revision`. Period scores and the latest session accompany it
when space permits. Patchbay and downstream installations see this summary.
Update the worker and the clients together to read the remaining rows.

The Dashboard and TUI use the operator-only `lane_operator` tool. Send
`{"kind":"study_page","revision":"…","offset":0,"ask_id":"…"}` for one
round and its review cards. Omit `ask_id` to read all revealed rows. Only
the current revision is available. Decode `data_base64` on each reply, advance
`offset` by the decoded byte count and parse UTF-8 JSON after reaching
`bytes`. The array uses package-relative lane names. Discard incomplete
records on `study_changed`, `study_unavailable` or a change of operator or
worker. These reads never change the log or invoke a model.

The worker holds the current encoded history and at most one selected round
in memory. Opening the full archive requires enough client memory for it.
The `export` action still needs one reply for its complete log and receipt.
It refuses oversized backups before creating an artifact.

A grade or author request with a missing or mismatched body stays pending.
The worker checks the canonical digest, request ID and output before listing
or accepting its result. It continues to list readable requests and returns
an error if only broken bodies remain. A result for a broken request is
refused explicitly so the host can retry after the original body is restored.
A retry never overwrites a different body found at the same key. A missing
page needed for the next record cursor blocks that read. The other requests
keep their original priority and a pending grade can still be delivered.

The first read of a logged page checks its canonical digest and request ID
before classifying it. This can require reading a whole file page on a cold
start. Subsequent cursor lookups reuse the verified request kind and check
the current bytes of the selected record pages and pieces. The active session
can retain verified summaries. Fetching material for an author rechecks the
bodies it actually uses.

Author history scope is retained as domain context alongside its request, rather
than reconstructed from the request message wire. Missing recorded context is
reported as unavailable; original questions, answers and request blobs stay intact.

The package reads no other installation's output: `binding.sources` is always
empty. A record source is read from the cursor a session that asked left on
it, or, before there is one, from the requested starting time. Each
source resumes within its own grant scope.

The masc server carries this package, and the host runs it as
`masc-addon-worker operator-quiz --state-dir {state_dir}`. The server places
`lane.toml` and `schemas/`; the worker carries `lane.toml` and `prompts/`
inside itself. The quiz is the OCaml library `masc.operator_quiz`
(`lib/operator_quiz/`): the log and its events, the listing and the quote
check of every draft, grading, and the rows of the seven lanes. The MCP
worker is `masc.operator_quiz_worker` (`lib/operator_quiz_worker/`).

Turning it on, binding the `author` slot, setting the times and reading the
results: [operator quiz guide](../../docs/guides/operator-quiz.md).
