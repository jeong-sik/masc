(** Shared read-only projection helpers for Fusion runs and their Board
    evidence, used by both REST ({!Server_dashboard_fusion_run_projection})
    and GraphQL ({!Graphql_fusion_runs}) so filtering, origin matching, and
    RFC [keeper-events-reach-their-readers] D6 non-leakage cannot drift. *)

type evidence_status =
  | Recorded
  | Pending
  | Absent

type evidence =
  { status : evidence_status
  ; post : Board.post option
  }

type detail =
  { run : Fusion_run_registry.run
  ; evidence : evidence
  }

type lookup =
  | Found of detail
  | Run_absent
      (** The registry holds no run of this id. *)
  | Run_hidden
      (** The registry holds the run, and the caller does not read its Keeper
          (RFC keeper-events-reach-their-readers D6). Callers must answer it as
          an absent run without a Board reference. *)

type historical_reference =
  { run_id : string
  ; post_id : string
  ; title : string
  ; created_at : float
  }

val has_exact_fusion_origin : run_id:string -> Board.post -> bool
(** [true] iff [post.origin] has [source = Some "fusion"] and
    [fusion_run_id = Some run_id]. *)

val historical_reference_of_post :
  run_id:string -> Board.post -> historical_reference

val evidence_of_run :
  post:Board.post option -> Fusion_run_registry.run -> evidence
(** Classify [post] against [run.status]:
    [Some _] -> {!Recorded}; [None, Running] -> {!Pending};
    [None, Completed _] -> {!Absent}. *)

val readable_runs :
  reads_keeper:(string -> bool) ->
  Fusion_run_registry.run list ->
  Fusion_run_registry.run list
(** Keep only runs whose Keeper [reads_keeper] admits (RFC D6). *)

val historical_evidence_from_posts :
  runs:Fusion_run_registry.run list ->
  posts:Board.post list ->
  historical_reference list
(** Project Board posts carrying an exact fusion origin whose [run_id] is NOT
    among [runs]. Callers must pass every retained run (not only readable runs)
    so retained runs of hidden Keepers are never leaked as historical evidence. *)

val lookup_run :
  reads_keeper:(string -> bool) ->
  find_run:(run_id:string -> Fusion_run_registry.run option) ->
  find_post:(run_id:string -> Board.post option) ->
  run_id:string ->
  lookup
(** Look up [run_id] enforcing RFC D6: [find_post] is only invoked when the run
    exists and [reads_keeper run.keeper] is [true]. *)

val find_historical_reference :
  find_post:(run_id:string -> Board.post option) ->
  run_id:string ->
  historical_reference option
(** Look up an exact fusion-origin historical Board reference for an absent run.
    Never call on {!Run_hidden}. *)
