(** Bind an official client's dynamic-tool block to its exact host
    invocation, and report the committed execution id for that block.

    Every official client (Codex, Claude Code, Antigravity, ACP) opens one
    stream block per MASC tool call, runs the call through
    {!Keeper_official_client_host.dynamic_tools}, then closes the block. Calls
    are keyed by the producer's call id, so concurrent calls with distinct ids
    each keep their own block. Native tools have no host execution receipt. *)

type t

val create : notify:(Keeper_client_event.t -> unit) -> t
(** [notify] gets one {!Keeper_client_event.Tool_result} for each call, when
    its log row commits. *)

val start : t -> call_id:string -> block_index:int -> unit
(** The producer opened [block_index] for [call_id]. A second open of a call
    id that is still active is a producer protocol violation and raises. *)

val finish : t -> call_id:string -> unit
(** The producer closed the block of [call_id]. Raises when that call id has
    no open block. *)

val hooks : t -> Agent_core.Hooks.hooks -> Agent_core.Hooks.hooks
(** The pre-hook binds the invocation before execution. The post-hook reports
    only a committed receipt, before the event bus consumes its join, including
    when the original hook is cancelled after committing the log row. *)

val attach :
  notify:(Keeper_client_event.t -> unit) option ->
  Agent_core.Hooks.hooks option ->
  t option * Agent_core.Hooks.hooks
(** The hooks a turn runs with: its own if it has any, with the receipts bound
    to them when somebody wants to be told. *)
