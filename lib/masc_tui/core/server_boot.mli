(** The boot step a starting server names.

    The server answers a request it cannot take yet with the [server_booting]
    refusal and the step of its boot ([step] in the body). The words are the
    closed list of the server's [Startup_progress.step_to_string]. *)

type step =
  | Initializing
  | Restoring_records
  | Creating_server_state
  | Installing_keeper_owners
  | Restoring_shutdown_fences
  | Reconciling_keeper_stores
  | Recovering_transcript_tails
  | Closing_open_turns
  | Starting_executors
  | Settling_restarts
  | Activating_owner_state
  | Starting_keeper_loops

val of_wire : string -> step option
(** [None] for a word this build does not know. The caller then names no step:
    it does not guess one. *)

val position : step -> int
(** 1 for the first step in boot order. *)

val total : int
(** The number of steps: the position of the last one. *)

val say : step -> Say.t
(** What the server is doing in this step. *)

val progress : step -> Say.t
(** {!say} followed by the position, for example ["... (9/12)"]. *)
