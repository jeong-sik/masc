(** The runtime state the Runtime screen reads, as typed values: each
    runtime's credential, admission and standing, and the lanes dispatch can
    walk. [Query.runtimeResolved] renders {!load}. *)

(** How an exact lane calls this runtime when one of its [slots] names it:
    the runtime table's api format decides it
    ({!Runtime_schema.exact_slot_kind_of_api_format}). *)
type exact_slot_kind = Runtime_schema.exact_slot_kind =
  | Exact_http
  | Exact_cli
[@@deriving enumerate]

type runtime =
  { runtime_id : string
  ; provider : string
  ; provider_id : string
  ; model : string
  ; declared_reasoning_effort : string option
  ; exact_slot_kind : exact_slot_kind
  ; is_local : bool
  ; credential_state : Runtime_credential_state.t
  ; supports_image_input : bool
  ; supports_image_output : bool
  ; standing : Runtime_standing.standing
  ; last_answered : Runtime_candidate_backpressure.answered option
  ; admission : Runtime_admission.t option
  ; effective_max_context : int
  ; max_output_tokens : int option
  ; quota_rest : Runtime_quota_window.spent option
  ; account_fact_noted_at : float option
  ; failed_attempt : Runtime_candidate_backpressure.failed_attempt option
  }

(** How a lane walks its candidates. [Fixed] walks [runtime_ids] head
    first for every Keeper. [Spread_by_keeper] starts each Keeper at a
    different candidate, so [runtime_ids] is the candidate set, not the order
    any one Keeper walks. *)
type lane_order = Runtime_lane.order =
  | Fixed
  | Spread_by_keeper
[@@deriving enumerate]

type lane =
  { lane_id : string
  ; runtime_ids : string list
  ; order : lane_order
  }

type exact_lane =
  { exact_lane_id : string
  ; exact_runtime_ids : string list
  }

type exact_lanes =
  | Exact_lanes_read of exact_lane list
  | Exact_lanes_unavailable of string

type assignment_resolution =
  | Assignment_lane of string
  | Assignment_missing

type assignment =
  { keeper : string
  ; resolved : assignment_resolution
  }

type 'registry projection =
  { runtimes : runtime list
  ; lanes : lane list
  ; exact_lanes : 'registry
  ; assignments : assignment list
  }

type t = exact_lanes projection

val runtime_of : now:float -> Runtime_instance.t -> runtime
(** One read of a runtime: its credential state is read once and the standing
    is proved from it, with the Keeper walk's rate-limit rest. *)

val load : now:float -> config:Workspace.config -> t
(** One read of the loaded runtime state. Siblings share quota and credential
    refusal observations. *)

val load_standings : now:float -> config:Workspace.config -> unit projection
(** What a reader is told has moved when it changes: {!load} without what
    changes while every standing stays. The Exact registry is not read, and
    each runtime's [admission], [last_answered] and [account_fact_noted_at]
    are [None]. Two of these compare with [=]. *)

val next_standing_change_at : now:float -> float option
(** The earliest future time {!load_standings} can change with no write: the
    end of a runtime's quota rest (a stated window, or an observation without
    a reset at its fallback cap) or of its rate limit's rest (the provider's
    wait, or the throttle floor without one). *)
