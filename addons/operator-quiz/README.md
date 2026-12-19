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
