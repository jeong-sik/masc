(** The Fusion run list a reader sees: the retained runs, the startup replay
    diagnostics, and the Board posts of runs the registry no longer holds.

    One observation feeds both the HTTP list payload ({!view_to_json}) and the
    GraphQL [Query.fusionRuns]. Board publication time is never used as a run
    completion time. *)

type replay_counts =
  { lines_read : int
  ; malformed_lines : int
  ; dropped_running : int
  }

type replay =
  | Not_replayed
  | Log_absent
  | Complete of replay_counts  (** The replay reached the end of the log. *)
  | Incomplete of replay_counts  (** The replay stopped before the end. *)

type historical_reference =
  { run_id : string
  ; post_id : string
  ; title : string
  ; created_at : float  (** The Board post's time, not the run's. *)
  }

type view =
  { replay : replay
  ; historical_evidence : historical_reference list
        (** Board posts whose exact fusion origin names a run the registry no
            longer retains. *)
  ; runs : Fusion_run_registry.run list
        (** Only the runs whose Keeper the caller reads (RFC
            keeper-events-reach-their-readers D6). *)
  }

val observe :
  reader:Masc_board_handlers.Board_access.reader ->
  reads_keeper:(string -> bool) ->
  registry:Fusion_run_registry.t ->
  view
(** [reads_keeper] filters [runs] only. [historical_evidence] reads the Board
    by [reader]'s rule and covers every retained run: a run the registry still
    holds is not historical, whoever may read its Keeper. *)

val historical_reference_of_post : Board.post -> run_id:string -> historical_reference

val historical_reference_to_json : historical_reference -> Yojson.Safe.t

val view_to_json : generated_at:string -> view -> Yojson.Safe.t
