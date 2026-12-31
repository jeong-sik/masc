(** What this process knows about its own start: whether it is ready, the last
    error of a start task, and the path and config resolution it reports.

    One process-wide atomic holds an immutable record, so concurrent updates
    are not lost and {!to_yojson} renders one coherent snapshot. *)

type t = {
  state_ready : bool;
  last_error : string option;
  path_diagnostics : Yojson.Safe.t option;
  config_resolution : Yojson.Safe.t option;
  started_at : float;
}

(** Return the current immutable state snapshot. *)
val snapshot : unit -> t

(** What a snapshot says in one word. *)
type phase =
  | Blocking  (** Not ready yet. *)
  | Ready
  | Degraded  (** Ready, and a start task failed: [last_error] says how. *)

val phase : t -> phase

(** Wire string: ["blocking" | "ready" | "degraded"]. *)
val phase_to_string : phase -> string

(** Seconds elapsed since startup began. *)
val elapsed_since_start : unit -> float

(** Seconds without boot progress ({!Startup_progress}) that the startup
    watchdog allows, from env, clamped to [[30, 600]]. *)
val stall_timeout_sec : unit -> float

(** Current snapshot as JSON:
    [{phase, state_ready, last_error, path_diagnostics, config_resolution,
      elapsed_sec, step, idle_sec, stall_timeout_sec, model_runtime}]. [step]
    is the current {!Startup_progress.step}; [idle_sec] is the time since the
    last progress. *)
val to_yojson : unit -> Yojson.Safe.t

(** Back to not ready with no error, and start the boot progress over
    ({!Startup_progress.reset}). *)
val reset : unit -> unit

(** The transport has installed every surface that it serves. *)
val mark_state_ready : unit -> unit

(** Return once {!mark_state_ready} was called; at once if it was. A start
    that fails before readiness ends the process, and the wait with it. *)
val await_state_ready : unit -> unit

(** A start task failed. The server goes on; before readiness the phase stays
    [Blocking]. *)
val mark_degraded : error:string -> unit

(** The workspace path as the operator gave it to this server, before
    normalization; [None] before bootstrap records it. The health path
    diagnostics report it as [input_base_path]. *)
val note_input_base_path : string option -> unit

val input_base_path : unit -> string option

(** Persist path-diagnostics and config-resolution JSON snapshots
    for the next {!to_yojson} call. *)
val note_runtime_resolution :
  path_diagnostics:Yojson.Safe.t ->
  config_resolution:Yojson.Safe.t ->
  unit

module For_testing : sig
  val restore : t -> unit
  (** Restore an exact prior snapshot. Test isolation only. *)
end
