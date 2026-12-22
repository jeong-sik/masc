type 'status execution = {
  status : 'status;
  stdout : string;
  stderr : string;
  output_files : Process_output_capture.files option;
}
(** File sources survive only when they describe the returned streams.
    A dispatch that combines or redirects streams without producing matching
    files returns [None], never a file belonging to only one input stream. *)

type completion =
  | Host_process of Process_eio.completion
  | Spawn_refused of Process_eio.spawn_refusal
  | Target_status of Unix.process_status
  | Transport_failure of Sandbox_target.transport_failure
  | Budget_exhausted
  | Dispatch_failure of int

type dispatch_result = Unix.process_status execution
type observed_result = completion execution

val command_status : completion -> (Unix.process_status, string) result
(** Only a completed host or target command has a status for shell control
    flow. An interruption ends the dispatch and supplies a diagnostic
    for a caller that has no other visible explanation. The error text
    carries no command output and is for display only. *)

val process_status : completion -> Unix.process_status
(** Status projection for callers that consume the Unix convention. *)

val timed_out : completion -> bool
(** True only for a deadline observed by this dispatcher, the host runner
    or the target transport. A numeric status alone has no such meaning. *)

val with_process_status : observed_result -> dispatch_result
(** Project only the status. All output and file references are retained. *)

val resolve_arg : Shell_ir.arg -> string
(** Resolve literal pieces without reading the server environment.
    Raises [Invalid_argument] for unresolved variables and unevaluated
    substitutions. Public dispatch rejects or evaluates such IR before
    executing any command or opening a redirect. *)


val max_sandbox_stdin_bytes : int
(** The most standard input a sandboxed command is given: a runner holds it as
    one string. A larger file named by a [<] redirect is refused, and a caller
    that passes [stdin_content] checks its own bytes against this. *)

val monotonic_now : unit -> float
(** Monotonic seconds elapsed since process start ([Mtime_clock.elapsed_ns]),
    used as the default [?started] epoch for invocation timeout budgets so
    wall-clock adjustments do not shrink or extend a running command's budget. *)

val dispatch_simple :
  ?base_host_env:string array ->
  ?timeout_sec:float ->
  ?stdin_content:string ->
  ?on_output_chunk:([ `Stdout of string | `Stderr of string ] -> unit) ->
  ?started:float ->
  Shell_ir.simple ->
  dispatch_result
(** Execute a simple command via argv-based spawn.  [stdin_content] is
    used by pipeline dispatch when a previous stage's stdout must be
    forwarded without dropping the stage's sandbox target.
    [?on_output_chunk] is invoked for every chunk read from
    stdout/stderr while the process is running on the host sandbox path,
    including host commands that receive typed stdin. Guest and SSH runner
    targets receive the same callback contract.

    [?timeout_sec] is the original invocation budget; omission is unlimited.
    [?started] is its monotonic epoch in seconds ({!monotonic_now}), defaulting
    to now. Every substitution
    child and every stage retains that same budget and epoch; elapsed time is
    subtracted once when deriving a process duration, not from an already
    reduced child budget.

    A [Shell_ir.Subst] in the stage's args or env is evaluated first, by
    dispatching the child IR under the stage's own sandbox target and,
    when the child declares no cwd of its own, the stage's cwd; the
    child's stdout — trailing newlines stripped — becomes exactly one argv
    element, with no word splitting or glob. The child reads the same
    [stdin_content] as the parent, and its stderr is streamed through
    [?on_output_chunk] before the parent's own. *)

val dispatch_observed :
  ?base_host_env:string array ->
  ?timeout_sec:float ->
  ?stdin_content:string ->
  ?on_output_chunk:([ `Stdout of string | `Stderr of string ] -> unit) ->
  ?started:float ->
  Shell_ir.t ->
  observed_result
(** Like {!dispatch}, with the cause of completion still available.
    [Target_status] is a status reported by the injected runner.
    [Transport_failure] retains a failure reported by the transport.
    Pipelines retain the rightmost failing completion. A command interrupted
    without a status cannot supply an argument, input or branch decision to
    another command. Earlier commands may already have run. *)

val dispatch :
  ?base_host_env:string array ->
  ?timeout_sec:float ->
  ?stdin_content:string ->
  ?on_output_chunk:([ `Stdout of string | `Stderr of string ] -> unit) ->
  ?started:float ->
  Shell_ir.t ->
  dispatch_result
(** General dispatch over any [Shell_ir.t] variant.  [Simple] routes
    to [dispatch_simple]; [Pipeline] routes to internal pipeline
    logic.  [?stdin_content] reaches a substitution child — in bash the
    child and the parent share one stdin descriptor and race for it; the
    deterministic reading hands each the same bytes. The original
    [?timeout_sec] and [?started] stay together through every stage and
    substitution child, exactly as in {!dispatch_simple}. Callers are
    responsible for structural and path validation at their boundary;
    this module only executes the supplied typed IR.

    Ordering contract: the validated path (gate, then
    [Exec_policy.validate_shell_ir_paths]) runs before any dispatch, so no
    substitution is evaluated before validation.  A caller that bypasses
    validation and calls {!dispatch} directly runs the child effects of a
    [Shell_ir.Subst] before any check could refuse them. *)

val dispatch_pipeline :
  ?base_host_env:string array ->
  ?timeout_sec:float ->
  ?stdin_content:string ->
  ?on_output_chunk:([ `Stdout of string | `Stderr of string ] -> unit) ->
  ?started:float ->
  Shell_ir.t list ->
  dispatch_result
(** Execute a pipeline of commands, streaming stdout between stages.
    Accepts two or more simple stages. A nested pipeline or sequence
    is rejected before any stage substitutions run.  [?on_output_chunk] is invoked for chunks read
    from the host native pipeline's final stdout and per-stage stderr pipes
    while the pipeline is still running. Guest and SSH pipeline runners
    receive the same callback contract. Decomposed fallback pipeline paths
    stream each stage's stderr and the final stage's stdout through the same
    callback contract while preserving intermediate stdout as stdin for the
    next stage.

    A stage carrying a [Shell_ir.Subst] has its substitution evaluated
    here, before the runners are chosen, so the pipeline stays on the
    streaming runners — the buffered chain has no backpressure and a
    producer like [yes | head -1] would never stop under it. The children's
    stderr is streamed ahead of the pipeline's own and prepended to the
    returned stderr. *)
