(** What a direct turn goes on from.

    An operation that was cut keeps one thing to go on from, so the ways are
    the cases of one type. The first that {!load} finds is the turn's. *)

type t =
  | Admitted_input
      (** Nothing: the turn answers the operation's own input, for the first
          time or again after a restart took the run away. *)
  | Native_call of Keeper_direct_native_continuation.resumed
      (** An Agent Core call that a server stop cut. *)
  | Checkpoint of Keeper_direct_checkpoint_continuation.admission
      (** A turn that stopped at a checkpoint for newer work. *)
  | Runtime_retry of Keeper_direct_runtime_continuation.admission
      (** A turn that waited for another runtime. *)
  | Gate_decision of Keeper_direct_gate_continuation.admission
      (** A turn that waited for an approval, now decided. *)

type not_loaded =
  | Unloadable of string  (** The operation fails, with this for the person. *)
  | Handed_to_next_turn of Keeper_direct_gate_continuation.left_to_next_turn
      (** {!Keeper_direct_gate_continuation.Next_turn_goes_on}, with its reason:
          the operation ends without a failure. *)

val load :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  binding:Keeper_direct_native_continuation.binding ->
  (t * Keeper_direct_gate_continuation.admission option, not_loaded) result
(** The operation of [binding] and the approval it takes along: the one that
    was decided, or one an earlier run read and did not use
    ({!Keeper_direct_gate_continuation.reload}). *)

val goes_on : t -> bool
(** Whether the turn goes on from what an earlier run left: every case but
    {!Admitted_input}. *)

val admitted : t -> Keeper_turn_start.admitted option
(** The history the turn goes on from, with the System a native call recorded.
    An official client keeps its own, so its continuation has none. The turn's
    start may read more of it ({!Keeper_turn_start.of_admitted}), so what the
    turn holds is its {!Keeper_run_context.run_context}'s. *)

val official_client :
  t -> Keeper_semantic_execution.official_client_checkpoint option
(** The client session a checkpoint or a decided approval goes on with. *)

val official_original_turn :
  t -> Keeper_semantic_execution.official_client_checkpoint option
(** {!official_client} as the operation saved it, before the session went on to
    a later turn of the client. *)

val goes_on_in_client : t -> bool
(** Whether a {!Checkpoint} goes on in an official client's own session. The
    client has the person's words there, so the turn sends a cue in their place. *)

val runtime_lane : t -> Keeper_walk_order.deferred_runtime_lane option
(** The lane of a turn that waited for a runtime, or that asked for its approval
    on one. *)

val runtime_id : t -> string option
(** The runtime the turn has to go on with. [None]: the Keeper's assignment
    decides. *)

val consume :
  t -> Keeper_direct_native_continuation.binding -> (unit, string) result
(** Take up what needs no runtime for it: a runtime retry, and an official
    client's checkpoint. An Agent Core checkpoint stays saved until
    {!on_checkpoint_prepared}. *)

val resume_scope :
  t -> Keeper_repetition_scope.Execution.t option -> (unit, string) result
(** Put the repetition frame of {!official_client} back into the operation's
    execution. *)

val accepted_receipt_waits : t -> string list
(** {!Keeper_direct_native_continuation.accepted_receipt_waits} of a native
    call; no other way leaves a wait open. *)

val on_checkpoint_prepared :
  t ->
  Keeper_direct_native_continuation.binding option ->
  (unit -> (unit, Agent_core.Error.t) result) option
(** For a {!Checkpoint}: take it up once the runtime is ready to be entered.
    Runtimes the turn falls back to call it again, which does nothing after
    the first success. *)
