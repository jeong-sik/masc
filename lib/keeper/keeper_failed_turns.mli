(** The failed turns behind a Pulse chip: the [outcome = "error"] rows of a
    Keeper's decision logs inside the chip's window, with the cause each row
    wrote when the turn ended.

    The reading shares the seed's tail read ({!Keeper_turn_pulse.read_decision_logs}),
    so it reaches as far back as the chip's counts do. It decides nothing: a
    row without a cause is counted, not given one. *)

type row =
  { keeper_name : string
  ; at : float  (** The row's [ts_unix]. *)
  ; trace_id : string option
  ; turn_id : int option
  ; cause : Keeper_turn_failure_cause.t
  ; executed_runtime_id : string option
      (** [provider_context.executed_runtime_id]: the runtime the walk last
          dispatched, when it reported one. *)
  ; error : string option  (** The error sentence the row kept, for people. *)
  }

type reading =
  { known_since : float
      (** As the seed's [known_since]: every row at or after this time was
          read. Later than the window start when the tail read stopped first. *)
  ; rows : row list  (** Newest first. *)
  ; unreadable_rows : int
      (** Lines that are not JSON objects, and turn rows without a time or
          whose [outcome] or [execution_path] could not be read. The chip
          does not count them either. *)
  ; failed_rows_without_cause : int
      (** Failed turn rows the chip counts whose [failure_cause] is missing
          (written before causes were) or is not one this build knows. *)
  }

val window_start : now:float -> float
(** The start of the chip's window: {!Keeper_turn_pulse.window_first_slot}. *)

val read :
  config:Workspace.config ->
  now:float ->
  keeper_name:string ->
  (reading, Keeper_memory_recall_exn_class.t) result
(** [Error] is a decision log that exists but could not be read. *)
