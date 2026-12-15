(** One public invocation. The pending input belongs to the continuation
    and is independent of the per-invocation lifecycle and trace. *)
val with_scope : Agent_types.t -> busy:(unit -> 'a) -> ((unit -> string option) -> 'a) -> 'a

(** The public invocation bound to this fiber, independent of agent names. *)
val calling : unit -> Agent_types.invocation option

(** Expose only collision-free delegates for this invocation. *)
val install_handoffs :
  Agent_types.t -> Handoff.handoff_target list ->
  delegate:(Handoff.handoff_target -> string -> Types.tool_result) -> (unit, Error.t) result

(** Associate a trace only after a successful start in this invocation. *)
val record_trace : Agent_types.t -> string -> unit

(** Pipeline observations made outside a public call may read the snapshot. *)
val trace_id : Agent_types.t -> string option

(** Apply an extracted settlement after any trace and completion callback. *)
val report : Agent_types.t -> string Agent_lifecycle_laws.Invocation.action -> unit

(** Record a single turn around its execution scope. This entry point
    never opens a raw trace or calls a full-run completion callback. *)
val single_turn :
  Agent_types.t ->
  (unit ->
   ([ `Complete of 'response | `TerminalToolCompleted of 'receipt | `ToolsExecuted ],
    Provider_failure_attribution.detailed_error) result) ->
  ([ `Complete of 'response | `TerminalToolCompleted of 'receipt | `ToolsExecuted ],
   Provider_failure_attribution.detailed_error) result
