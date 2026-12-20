(** Format a sandbox backend failure without loading or updating a Keeper
    registry. The operation that owns a failed attempt records its outcome. *)

val status_label : Unix.process_status -> string
(** Alias of {!Process_exit_text.label} for existing callers. *)

type docker_output =
  | Command_output of string
  | Read_text of string
  | Read_bytes of string

val docker_exec_error :
  head_program:string -> status:Unix.process_status -> output:docker_output -> string
(** Explain a failed command after the caller has applied its accepted exit
    codes. Binary data contributes only its byte length and digest. Command
    output keeps the mount-specific log allowance. *)

val payload_failure_message :
  prefix:string -> status:Unix.process_status -> stderr:string -> string
(** The error a maintenance payload that exited non-zero reports:
    ["<prefix> (<status label>): <stderr>"], with [stderr] trimmed, redacted
    and cut to the log length. The exit status alone does not say why a
    payload stopped; its traceback is on stderr. *)

val docker_run_failure_message :
  ?base_path_hash:string ->
  ?keeper_name:string ->
  ?container_kind:Keeper_sandbox_runtime.container_kind ->
  ?network_label:string ->
  ?container_state:(Keeper_sandbox_runtime.docker_container_state, string) result ->
  prefix:string ->
  image:string ->
  status:Unix.process_status ->
  output:string ->
  unit ->
  string
(** The error a failed [docker run] of a keeper container reports:
    ["<prefix>: status=exit=N [container_after_run=...] output=<output>"].

    It always carries the exit status and says [<no output>] when the run
    printed nothing, so a bare container id on stdout no longer stands for the
    whole failure. [container_state] is the probe a caller ran by container
    name after the failure; when given, [container_after_run] is [stopped] (a
    container of that name exists and is not running), [absent] (none exists),
    [running], or [unknown] (the probe failed). It is an observation by name,
    not a statement of which run created the container. A mount failure adds
    the same context suffix as {!docker_failure_message}. *)

val docker_failure_message :
  image:string -> status:Unix.process_status -> output:string -> string
