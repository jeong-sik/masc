# Shell Gate Baseline Corpus

Each row in `baseline.jsonl` is one fixture used by
`test_exec_shell_command_gate.ml` to pin the
`Masc_exec_command_gate.Shell_command_gate.decide_raw` verdict
(`expected_ir_verdict`, `ir_detail`) of one command string.

## JSONL schema

Each line is a single object:

```
{
  "raw_cmd": "<the input string>",
  "category": "<corpus category>",
  "expected_ir_verdict": "<allow | reject | cannot_parse | too_complex>",
  "ir_detail": "<optional tag — reject_reason, parse_reason, or too_complex_reason>",
  "note": "<one-line rationale>"
}
```

`category` is one of:

- `successful` — the gate allows the command.
- `rejected` — the text is not a command the parser can read.
- `too_complex` — the command holds a construct the subset leaves out
  (heredoc, cmd_subst, proc_subst, …).
- `quoted_pipe`, `regex_alternation`, `literal_pipe`, `real_pipeline`,
  `redirection`, `glob`, `path_traversal` — feature buckets.

## IR verdict tags

`Shell_command_gate.verdict_tag` produces these:

- `allow`, `reject`, `cannot_parse`, `too_complex`.

`ir_detail` carries the sub-reason tag:

- For `reject`: see `reject_reason_tag` —
  `pipes_not_allowed` / `redirect_disallowed_in_caller`.
- For `cannot_parse`: see `parse_reason_tag` — `parse_error` /
  `timeout` / `depth_limit` / `token_limit`.
- For `too_complex`: see `too_complex_reason_tag` —
  `unsupported_nested_pipeline` / `heredoc` / `cmd_subst` /
  `proc_subst` / `subshell` / `logic_op` / `redirect` / `glob_brace`
  / `background` / etc.

## Updating the corpus

If a fixture's expectation changes intentionally, update the JSONL and
reference the PR/RFC in the commit. Mechanical drift is what this corpus is built to detect —
do not "fix" rows without an explicit reason.

IR verdicts now use structural syntax policy only. Executable-name admission
and positional-argv path inference are not part of this corpus.
