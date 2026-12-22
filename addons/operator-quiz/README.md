# Operator quiz

This package asks the operator multiple-choice and written questions from
the workspace's own records: Board posts and comments, and files under a
`repository` grant's paths. A Schedule sends `compose`; the package then asks
the host for what it needs, one host request at a time (`read_records`,
`read_file`, `read_result`, `exact_output author`, `ask`), and the question
appears in Approvals. A chosen answer is graded by its key on arrival; a
written answer is graded by the `grade` output.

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
- `body_unavailable` means the worker could not read the retained body.

The worker measures the saved request, including its original prompt. Reading
a diagnostic never dispatches a grade or changes the log. If the extra detail
would overflow the observation, the worker returns the original rows. Action
receipts and exports remain independent of these live checks.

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
it, or, before there is one, from the time the first session opened. The
cursor goes by `source_id`.

The masc server carries this package, and the host runs it as
`masc-addon-worker operator-quiz --state-dir {state_dir}`. The server places
`lane.toml` and `schemas/`; the worker carries `lane.toml` and `prompts/`
inside itself. The quiz is the OCaml library `masc.operator_quiz`
(`lib/operator_quiz/`): the log and its events, the listing and the quote
check of every draft, grading, and the rows of the seven lanes. The MCP
worker is `masc.operator_quiz_worker` (`lib/operator_quiz_worker/`).

Turning it on, binding the `author` slot, setting the times and reading the
results: [operator quiz guide](../../docs/guides/operator-quiz.md).
Design: [RFC](../../docs/rfc/RFC-operator-quiz-lane.md).
