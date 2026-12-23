(** Parse-once SSOT facade for shell command validation.

    Phase 1 of the Shell IR Promotion Goal Plan (2026-05-18). Lives
    in [lib/exec/command_gate/] as the [masc_exec_command_gate]
    sub-library so it can depend on both [masc_exec] (Shell_ir /
    Parsed / Exec_program / Sandbox_target) and [masc_exec_bash_parser]
    (the bash subset parser) without introducing a cycle through
    [masc_exec].

    This module is the canonical bridge between raw shell strings and
    the Shell IR. The Plan's design goal is that one parse produces
    one [verdict], which validation, telemetry, native dispatch, path
    validation, and exit classification all share.

    Callers that hold Shell IR use {!gate_typed}. {!decide_raw} parses a
    string and gives the same verdict without a log line.

    Output verdict separates the four operational classes the Plan's
    Goal Tree distinguishes:

    - [Allow] — parsed, every stage passes policy, dispatch eligible.
    - [Reject] — parsed, but policy denied a stage.
    - [Cannot_parse] — the bash subset parser rejected or aborted on
      the input.
    - [Too_complex] — parsed grammar but contains a construct the
      subset deliberately excludes (heredoc, backtick substitution, ...)
      or yields a nested pipeline that Phase 1 declines to flatten.

    Pipelines are first-class. [a | b | c] is preserved as a
    non-nested ordered stage list of length three. Nested pipelines
    (a pipeline stage whose AST is itself a [Pipeline]) surface as
    [Too_complex Unsupported_nested_pipeline] so the Plan's
    composition contract (G2.2) is enforced at the facade boundary
    rather than emerging as a silent behavior in dispatch. *)

(** Parsed-but-rejected reasons. *)
type reject_reason =
  | Pipes_not_allowed of { stages : int }
  | Redirect_disallowed_in_caller of { stage : int }

(** Parser failure modes that prevent any IR being formed. *)
type parse_reason =
  | Parse_error
  | Parse_aborted of Masc_exec.Parsed.reason_aborted

(** Constructs that parsed but the Phase 1 subset declines to handle.
    [Unsupported_nested_pipeline] is a Phase 1 invariant, not a
    parser limitation — a typed caller can hand {!gate_typed} a pipeline
    whose stages are pipelines; the facade rejects them
    here so callers do not need a flatten policy in their own code.

    [Unsupported_construct] mirrors
    {!Masc_exec.Parsed.reason_too_complex} for every subset-excluded
    construct the parser already classifies. *)
type too_complex_reason =
  | Unsupported_nested_pipeline
  | Unsupported_construct of Masc_exec.Parsed.reason_too_complex

(** Reusable parse context. [stages] is the ordered Simple list as
    parsed; [stage_bins] is the binary name of each stage in order.
    Invariants:

    - [stages <> []] always — empty input yields {!Cannot_parse},
      never an [Allow] context.
    - [List.length stages = List.length stage_bins].
    - No element of [stages] is itself a
      {!Masc_exec.Shell_ir.Pipeline} — nested pipelines surface as
      {!Too_complex Unsupported_nested_pipeline}. *)
type parsed_context = {
  ast : Masc_exec.Shell_ir.t;
  stages : Masc_exec.Shell_ir.simple list;
  stage_bins : string list;
}

(** Phase 1 verdict surface — four arms matching the Plan's typed
    output. [Allow] carries the [parsed_context] callers reuse for
    telemetry and dispatch. *)
type verdict =
  | Allow of parsed_context
  | Reject of {
      context : parsed_context;
      reason : reject_reason;
      diagnostic : string;
    }
  | Cannot_parse of { reason : parse_reason }
  | Too_complex of { reason : too_complex_reason }

(** Syntax policy. [allow_pipes = true] keeps the existing legacy
    behavior; [false] yields {!Pipes_not_allowed} for any pipeline with
    two or more stages. Redirects are controlled by [redirect_allowed],
    including fd-to-fd redirects such as [2>&1]. *)
type syntax_policy = {
  redirect_allowed : bool;
  allow_pipes : bool;
}

(** Sandbox context. Phase 1 uses this purely for evidence (echoed
    back through every stage's
    [Masc_exec.Shell_ir.simple.sandbox] field). Native dispatch
    wiring is Phase 4. *)
type sandbox_context = {
  target : Masc_exec.Sandbox_target.t;
}

val host_sandbox : sandbox_context
(** Convenience: the default {!Masc_exec.Sandbox_target.host}
    sandbox. *)

val gate_typed
  :  ir:Masc_exec.Shell_ir.t
  -> syntax_policy:syntax_policy
  -> sandbox:sandbox_context
  -> unit
  -> verdict
(** Policy-aware typed entrypoint for callers that already have a
    {!Masc_exec.Shell_ir.t}. This bypasses raw Bash parsing but shares
    the same syntax, sandbox, and nested
    pipeline handling as {!decide_raw}. *)

val decide_raw
  :  text:string
  -> syntax_policy:syntax_policy
  -> sandbox:sandbox_context
  -> verdict
(** Parse [text] and give the verdict, without a log line.  For a caller
    that is classifying text it is not about to run: a shadow classification
    must not emit a line indistinguishable from a real raw dispatch, or the
    signal it exists to measure is the signal it pollutes. *)

(** {1 Tags for telemetry} *)

val verdict_tag : verdict -> string
val reject_reason_tag : reject_reason -> string
val parse_reason_tag : parse_reason -> string
val too_complex_reason_tag : too_complex_reason -> string
