(** Pure validation of declared references and materialized runtime capacity. *)

type reference_domain = Runtime_only | Lane_then_runtime

type runtime_reference =
  { site : string
  ; shape : Runtime_config_error.reference_shape
  ; id : string
  ; domain : reference_domain
  }

val find_declared_lane : Runtime_lane.t list -> string -> Runtime_lane.t option
(** [None] means no declared lane has this exact id. *)

val validate_no_dangling_bindings :
  dropped_bindings:(string * Runtime_config_error.drop_reason) list ->
  (unit, Runtime_config_error.load_failure) result
val turned_off :
  dropped_bindings:(string * Runtime_config_error.drop_reason) list -> string -> bool
(** Whether the operator turned this id's binding or provider off
    ([Binding_disabled], [Provider_disabled]): a choice written down in
    runtime.toml, so a lane walks on without it. *)

val validate_runtime_references :
  dropped_bindings:(string * Runtime_config_error.drop_reason) list ->
  Runtime_instance.t list -> Runtime_lane.t list -> runtime_reference list ->
  (unit, Runtime_config_error.load_failure) result
val assignment_references : (string * string) list -> runtime_reference list
val media_override_references : Runtime_schema.media_overrides -> runtime_reference list
val validate_lanes :
  dropped_bindings:(string * Runtime_config_error.drop_reason) list ->
  Runtime_instance.t list -> Runtime_schema.lane_decl list ->
  (unit, Runtime_config_error.load_failure) result
val lanes_of_decls :
  dropped_bindings:(string * Runtime_config_error.drop_reason) list ->
  Runtime_instance.t list -> Runtime_schema.lane_decl list ->
  (Runtime_lane.t list, Runtime_config_error.load_failure) result
(** Each lane keeps the candidates that run, in their order. A candidate whose
    binding or provider the operator turned off ([Binding_disabled],
    [Provider_disabled]) is left out. Any other unresolved candidate, or a lane
    left with none, is [Lane_candidate_unresolved]. *)

val turned_off_lane_candidates :
  dropped_bindings:(string * Runtime_config_error.drop_reason) list ->
  Runtime_schema.lane_decl list -> (string * string list) list
(** For each lane that names one, the candidates the operator turned off. *)

val steps_nobody_answers : Runtime_schema.config -> (string * Runtime_service.t) list
(** The steps no account is there to answer, each by its place in the file and
    the service it names. A job that is off walks none. *)

val validate_runtime_max_context : Runtime_instance.t list -> (unit, Runtime_config_error.load_failure) result
(** Refuse a runtime with no resolvable window, then a Claude Code runtime
    whose resolved window is below
    {!Runtime_claude_code.autocompact_window_floor_tokens}: that client takes
    no such window. *)
val window_below_client_floor : Runtime_instance.t -> int option
(** The resolved window of a Claude Code runtime when its client takes no such
    window. *)

type request_refusal =
  | Inadmissible of string  (** Admission refuses the request, and says why. *)
  | Reasoning_unsaid
    (** The row turns the reasoning of the model on or off, and neither the row
        nor the catalog says that the model reasons. The request would go out
        without the switch. *)

val request_refusal : Runtime_instance.t -> request_refusal option
(** Why the request an [Agent_core] runtime sends cannot go out, with its row's
    thinking applied as a turn applies it. [None] for an official client, which
    builds its own request. *)

val validate_runtime_thinking_requests :
  Runtime_instance.t list -> (unit, Runtime_config_error.load_failure) result
(** Refuse every [Agent_core] runtime whose model row decides its own thinking
    request ({!Runtime_schema.thinking_request} is [Some _]) when the request it
    builds, with {!Runtime_thinking_seed} applied as a turn applies it, is one
    {!Llm_provider.Complete_common.request_admission} refuses. A row that
    decides nothing leaves [enable_thinking] to the turn's caller, so it is not
    judged here. *)
