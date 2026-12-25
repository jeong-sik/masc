(** The raw trace of one Keeper turn: the file its runs are written to.

    Every turn starts a file of its own under
    {!Keeper_types_support.keeper_raw_trace_dir}, so no earlier trace is read
    to start one, and a broken one cannot get in the way. A trace is for
    looking back at a turn. Trouble with it is logged and counted, and never
    stops the turn. *)

type t

val create :
  config:Workspace.config ->
  keeper_name:string ->
  trace_id:Keeper_id.Trace_id.t ->
  t
(** When the file cannot be made, the turn runs without a trace. *)

val sink : t -> Agent_core.Raw_trace.t option
(** Where the turn's runs are written. [None] without a trace. *)

val recorded_run :
  t ->
  reported:Agent_core.Raw_trace.run_ref option ->
  Turn_record.raw_trace_run_ref option
(** The run that the turn's record names. {!Keeper_raw_trace_retention} deletes
    every trace that no record names, and the original of a tool result is read
    from the named run.

    [reported] is what the turn's result says. A turn that failed or was cut
    has none, and names the last run that its file closed: after a change of
    model, the last attempt that closed. A turn that closed no run names none,
    and its file can go. *)

val reference :
  session_id:string ->
  Agent_core.Raw_trace.run_ref ->
  (Turn_record.raw_trace_run_ref, string) result
(** A run as a turn record keeps it. [Error] when the run is not of this
    session. [agent_name] is the runtime's name for itself and not the
    Keeper's, so it is kept as it is and not compared. *)

val prune : t -> unit
(** Deletes the Keeper's traces that no record names any more. Call it after
    the turn's own record is written, or this turn's trace goes too. *)
