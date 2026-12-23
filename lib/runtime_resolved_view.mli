(** The runtime state the Runtime screen reads, as typed values: each
    runtime's credential, admission and standing, the lanes dispatch can walk
    and the media overrides. Both [Query.runtimeResolved] and
    [/api/v1/runtime/resolved] render {!load}. *)

type transport =
  | Http
  | Cli
[@@deriving enumerate]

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
  ; model_table_id : string
        (** The [[models.<id>]] table this runtime's model comes from,
            before [efforts] expand it. A settings screen puts the runtime
            under that model by this. *)
  ; binding_table_key : string option
        (** The editable binding under this provider, before effort expansion.
            Order and model-set bindings have no individual table. *)
  ; declared_reasoning_effort : string option
  ; transport : transport
  ; exact_slot_kind : exact_slot_kind
  ; is_local : bool
  ; credential_state : Runtime_credential_state.t
  ; supports_image_input : bool
  ; supports_image_output : bool
  ; image_output_contract : Llm_provider.Capabilities.image_output_contract
  ; declared_image_input : bool option
  ; declared_image_output : bool option
  ; api_max_concurrent : int option
  ; exact_body_deadline_missing : bool
  ; standing : Runtime_standing.standing
  ; last_answered : Runtime_candidate_backpressure.answered option
  ; admission : Runtime_admission.t option
  ; effective_max_context : int
  ; max_context_source : Runtime_instance.max_context_source
  ; max_output_tokens : int option
  ; is_default : bool
  ; quota_rest : Runtime_quota_window.spent option
  ; account_fact_noted_at : float option
  ; rate_limit : Runtime_candidate_backpressure.rate_limit option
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
  ; origin : Runtime_dispatch_lanes.origin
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
  | Assignment_unavailable of Runtime.missing_catalog_model
  | Assignment_missing

type assignment =
  { keeper : string
  ; assignment_source : Runtime_dispatch_lanes.assignment_source
  ; resolved : assignment_resolution
  }

type 'registry projection =
  { config_path : string option
  ; default_route : string option
  ; spare_lane : string option
      (** [\[runtime\].spare]: the lane an operator Keeper's walk goes on
          into after its own candidates. *)
  ; default_runtime : runtime option
  ; runtimes : runtime list
  ; lanes : lane list
  ; media : Runtime_schema.media_overrides
  ; exact_lanes : 'registry
  ; assignments : assignment list
  }

type t = exact_lanes projection

val runtime_of : now:float -> Runtime_instance.t -> runtime
(** One read of a runtime: its credential state is read once and the standing
    is proved from it, with the Keeper walk's rate-limit rest. *)

val load : now:float -> config:Workspace.config -> t
(** One read of the loaded runtime state. The default reuses its list
    row. Siblings share quota and credential refusal observations. *)

val load_for_comparison : now:float -> config:Workspace.config -> unit projection
(** Same runtime and assignment facts, without reading the Exact registry
    or sampling admission counters. Used to decide standing broadcasts. *)
