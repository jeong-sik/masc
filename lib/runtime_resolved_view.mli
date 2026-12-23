(** The runtime state the Runtime screen reads, as typed values: each
    runtime's credential, admission and standing, the lanes dispatch can walk
    and the media overrides. [Query.runtimeResolved] renders {!load}. *)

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

(** Whether a runtime's model and effort declaration can be assigned to an
    add-on review panel, derived from the server model catalog
    ([packages/agent_core/models.toml]) and service declarations
    ([config/model-services.toml]). *)
type review_model_status =
  | Review_eligible
  | Review_model_unspecified
  | Review_model_unsupported
  | Review_effort_invalid
[@@deriving enumerate]

type review_model =
  { model_identity : string
        (** Canonical base model ID for single-vote deduplication across
            effort variants, derived from the model catalog and
            {!Llm_provider.Reasoning_effort}. *)
  ; display_label : string
        (** Server-projected display label for this runtime's model and
            effective effort. *)
  ; effective_effort : string option
        (** Effective reasoning effort resolved from any catalog effort suffix
            on the model ID, the model binding's effort, or the ACP provider's
            default effort ({!Runtime_acp_client.resolve_effective_effort}). *)
  ; is_antigravity : bool
        (** Whether this runtime uses the Antigravity ACP driver. *)
  ; status : review_model_status
  }

(** A catalog model family whose effort-suffixed model IDs (including
    historical or retired effort levels) map to one canonical
    [family_model_identity] for review-panel single-vote checks. *)
type review_model_family =
  { family_model_identity : string
  ; family_variant_model_ids : string list
  }

type review_model_catalog =
  { families : review_model_family list
  ; unspecified_models : string list
  }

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
  ; credential_ready : bool
        (** Whether an operator lane can call this runtime without a person's
            per-turn credential ({!Runtime_credential_state.is_operator_ready}). *)
  ; review_model : review_model
  ; supports_image_input : bool
  ; supports_image_output : bool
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
  ; review_model_catalog : review_model_catalog
  }

type t = exact_lanes projection

val runtime_of : now:float -> Runtime_instance.t -> runtime
(** One read of a runtime: its credential state is read once and the standing
    is proved from it, with the Keeper walk's rate-limit rest. *)

val load : now:float -> config:Workspace.config -> t
(** One read of the loaded runtime state. The default reuses its list
    row. Siblings share quota and credential refusal observations. *)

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
