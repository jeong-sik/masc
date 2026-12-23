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
val walked_past :
  dropped_bindings:(string * Runtime_config_error.drop_reason) list -> string -> bool
(** Whether a lane walks on without this id: the operator turned its binding or
    provider off ([Binding_disabled], [Provider_disabled]), or this server came
    up past the step that asks for it ([Passed_over]) or past its account
    ([Account_unread]). *)

val validate_runtime_references :
  dropped_bindings:(string * Runtime_config_error.drop_reason) list ->
  Runtime_instance.t list -> Runtime_lane.t list -> runtime_reference list ->
  (unit, Runtime_config_error.load_failure) result
val assignment_references : (string * string) list -> runtime_reference list
val media_override_references :
  dropped_bindings:(string * Runtime_config_error.drop_reason) list ->
  Runtime_schema.media_overrides ->
  runtime_reference list
(** Not the runtime of a step or an account the server came up past: the seat
    stays with that model, which nobody can call, and the others work. *)
val validate_lanes :
  dropped_bindings:(string * Runtime_config_error.drop_reason) list ->
  Runtime_instance.t list -> Runtime_schema.lane_decl list ->
  (unit, Runtime_config_error.load_failure) result
val lanes_of_decls :
  dropped_bindings:(string * Runtime_config_error.drop_reason) list ->
  Runtime_instance.t list -> Runtime_schema.lane_decl list ->
  (Runtime_lane.t list, Runtime_config_error.load_failure) result
(** Each lane keeps the candidates that run, in their order. A candidate that
    is {!walked_past} is left out. Any other unresolved candidate, or a lane
    left with none, is [Lane_candidate_unresolved]. *)

val candidates_walked_past :
  dropped_bindings:(string * Runtime_config_error.drop_reason) list ->
  Runtime_schema.lane_decl list ->
  (string * (string * Runtime_config_error.drop_reason) list) list
(** For each lane that names one, the candidates it walks on without, and why. *)

val steps_nobody_answers : Runtime_schema.config -> (string * Runtime_service.t) list
(** The steps no account is there to answer, each by its place in the file and
    the service it names. A job that is off walks none. *)

type way =
  | Over_http of
      { model : Runtime_schema.model_spec
      ; request : Runtime_adapter.http_request
      }
  | By_claude_code  (** This client counts its own window. *)
  | By_another_client

(** How a runtime calls its model. The file and the catalog decide it, so it is
    known before an account has a home or a key. *)
type call =
  { window : int option
    (** {!Runtime_instance.resolve_max_context_of_runtime}, without its source. *)
  ; way : way
  }

val call_of_runtime : Runtime_instance.t -> call

val call_of_binding :
  Llm_provider.Catalog_snapshot.t ->
  Runtime_schema.provider ->
  Runtime_schema.binding ->
  Runtime_schema.model_spec ->
  (call, string) result
(** {!call_of_runtime} of the runtime the binding makes on an account of the
    provider. An error is a declaration that no such call carries. *)

val validate_runtime_max_context : Runtime_instance.t list -> (unit, Runtime_config_error.load_failure) result
(** Refuse a runtime with no resolvable window, then a Claude Code runtime
    whose resolved window is below
    {!Runtime_claude_command.autocompact_window_floor_tokens}: that client takes
    no such window. *)
val window_below_client_floor : call -> int option
(** The window of a call by Claude Code when that client takes no such window. *)

(** Admission's own reason, by what the row would have to state. *)
type request_refusal =
  | Levels_unsaid of string
      (** The efforts the model takes, or among them the one the request asks. *)
  | Control_unsaid of string  (** How the service is told to reason or to stop. *)
  | Reasoning_unsaid
      (** Whether the model reasons: the row turns it on or off, and the request
          would go out without the switch. *)
  | Not_taken of string
      (** Nothing. Anthropic's and Gemini's wires take their switch from the
          catalog alone. *)

val thinking_refusal :
  Runtime_schema.model_spec -> Runtime_adapter.http_request -> request_refusal option
(** Why the request a model row comes to cannot go out, with the row's thinking
    applied as a turn applies it. *)

val request_refusal : call -> request_refusal option
(** {!thinking_refusal} of a call over HTTP. [None] for an official client, which
    builds its own request. *)

val validate_runtime_thinking_requests :
  Runtime_instance.t list -> (unit, Runtime_config_error.load_failure) result
(** Refuse every [Agent_core] runtime whose model row decides its own thinking
    request ({!Runtime_schema.thinking_request} is [Some _]) when the request it
    builds, with {!Runtime_thinking_seed} applied as a turn applies it, is one
    {!Llm_provider.Complete_common.request_admission} refuses. A row that
    decides nothing leaves [enable_thinking] to the turn's caller, so it is not
    judged here. *)
