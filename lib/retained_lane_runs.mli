(** The runs the exact output, Task verification and Goal verification
    registries retain, read as one list.

    The Lanes overview joins three durable registries into all declared lanes.
    A run list must read the same set: serving only [Exact_lane_run_registry]
    made the Verifier row open an empty list even while its task and Goal
    registries held reviews, tool observations and verdicts. {!t} keeps which
    registry owns a run, so a reader that opens one cannot flatten that away. *)

type t =
  | Exact_run of Exact_lane_run_registry.run
  | Task_verification_run of Verification_run_registry.run
  | Goal_verification_run of Goal_verification_run_registry.run

val page_default : int
(** The run list's page size when none is asked for. *)

val page_max : int
(** The most runs one page serves. A retained exact output run carries its
    whole prompt, so the page is bounded. *)

type run_kind = Exact_output | Task_verification | Goal_verification

val all_of_run_kind : run_kind list

val run_kind_label : run_kind -> string
(** The [run_kind] token of the HTTP summaries and of the [run_kind] query. *)

val run_kind_of_string : string -> (run_kind, string) result
(** The closed [run_kind] HTTP query vocabulary. An omitted query selects all
    retained kinds; an unknown or empty value is a request error. *)

type status_filter = Running_only

val all_of_status_filter : status_filter list
val status_filter_label : status_filter -> string

val status_filter_of_string : string -> (status_filter, string) result
(** The closed [status] HTTP query vocabulary: [running] only. An omitted
    query selects every status; any other value is a request error. *)

val kind_of : t -> run_kind
val id_of : t -> string
val lane_of : t -> string
val started_at_of : t -> float

val is_running : t -> bool
(** Registered and not yet finished. A completion that failed to persist has
    finished, so it is not running. *)

val goal_reviews : unit -> Goal_verification_run_registry.run list
(** The Goal reviews the registry retains. A skipped verifier scan is retained
    beside them but is not a lane run: no lane admitted it and no model ran.
    GraphQL [Query.goalVerificationRuns] serves the skipped scans. *)

val registered :
  unit ->
  Exact_lane_run_registry.run list
  * Verification_run_registry.run list
  * Goal_verification_run_registry.run list
(** What each registry retains now. *)

val of_registries :
  exact_runs:Exact_lane_run_registry.run list ->
  verification_runs:Verification_run_registry.run list ->
  goal_verification_runs:Goal_verification_run_registry.run list ->
  t list

type page = { runs : t list; total : int; has_more : bool }

val select_page :
  limit:int ->
  before:(float * string) option ->
  lane:string option ->
  run_kind:run_kind option ->
  status:status_filter option ->
  exact_runs:Exact_lane_run_registry.run list ->
  verification_runs:Verification_run_registry.run list ->
  goal_verification_runs:Goal_verification_run_registry.run list ->
  page
(** The filters apply before the page is cut, so [total] counts every run the
    filters let through and a quiet lane is not hidden behind a busier one.
    [runs] is newest first, older than [before] when it is given. [limit] below
    one yields no runs. *)

type intended_status =
  | Intended_succeeded
  | Intended_cancelled
  | Intended_failed

val all_of_intended_status : intended_status list
val intended_status_label : intended_status -> string

type persistence_failure =
  { intended_status : intended_status
  ; intended_failure : Lane_run_status.failure option
  ; error : string
  ; state : Exact_lane_run_registry.persistence_state
  }

type row =
  { run_id : string
  ; run_kind : run_kind
  ; lane : string
  ; subject_id : string option
        (** The task or Goal a verification reviews; none for an exact output. *)
  ; status : Lane_run_status.t
  ; failure : Lane_run_status.failure option
        (** Present exactly when an exact output run [Failed]. *)
  ; started_at : float
  ; actor : string
  ; elapsed_s : float option
  ; selected_slot : string option
  ; completion_origin : Exact_lane_run_registry.completion_origin option
  ; usage : Exact_lane_run_registry.usage option
  ; persistence_failure : persistence_failure option
  ; slot_observations :
      (Exact_lane_slot_observation.t list, string) result option option
        (** [None] for verification runs; [Some obs] for exact-output runs. *)
  }

val row : t -> row

type lookup_result =
  | Lookup_found of t
  | Lookup_not_found
  | Lookup_ambiguous

val lookup_with :
  run_id:string ->
  exact_runs:Exact_lane_run_registry.run list ->
  verification_runs:Verification_run_registry.run list ->
  goal_verification_runs:Goal_verification_run_registry.run list ->
  lookup_result

val lookup : run_id:string -> lookup_result
(** Looks up one retained run across all three registries, loading exact-output
    payloads through {!Exact_lane_run_registry.get}. *)

type payload =
  { input_json : Yojson.Safe.t
  ; output_json : Yojson.Safe.t option
  ; input_availability : Exact_lane_run_registry.payload_availability
  ; output_availability : Exact_lane_run_registry.payload_availability option
  }

val payload_of : t -> payload

val rows_with :
  limit:int ->
  exact_runs:Exact_lane_run_registry.run list ->
  verification_runs:Verification_run_registry.run list ->
  goal_verification_runs:Goal_verification_run_registry.run list ->
  row list
(** The newest [limit] runs over the given registries' runs, newest first. *)

val rows : limit:int -> row list
(** {!rows_with} over what the registries retain now. *)
