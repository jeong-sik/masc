(** Steps: which model answers first, and which one next.

    A step names a service and a model, and this module makes one runtime of it
    for each account of the service ({!Runtime_toml_services}), so the file
    states a model once however many accounts answer it. An order
    ([\[runtime.orders.<id>\]]) and an internal job list steps, and a seat of
    [\[runtime.media\]] holds one ({!Runtime_schema.step_place}). Steps that ask
    for the same thing share their runtimes, wherever they are written.
    [\[runtime\].max-context] caps the window of all of them, and an order's own
    [max-context] stands in its place. *)

open Runtime_toml_base

val orders_key : string

val service_key : string
val model_key : string
val effort_key : string
val thinking_key : string
(** The keys of a step. *)

val request_keys : string list
(** The keys of a step that are values its request sends. An official client
    takes the few that say when MASC compacts a conversation and how much of it
    goes along. *)

val as_taken : key:string -> Runtime_schema.request_value -> Runtime_schema.request_value
(** The value as the key takes it. A whole number under a key of fractions is
    the fraction: runtime.toml may write [1] for [1.0], and a browser, which
    has one kind of number, sends [1.0] back as [1]. *)

val steps_key : string

val place_path : Runtime_schema.step_place -> string
(** The table that lists the steps, or the key of a media seat. *)

val step_path : Runtime_schema.step_place -> int -> string
(** A step as an error names it: the argument counts from 0 and the path from
    1, as in [runtime.orders.main.steps.2]. The one step of a media seat goes
    by the seat, as in [runtime.media.vision_reader]. *)

val row_of_step : Runtime_schema.order_step -> (string * Toml_line_editor.value) list
(** A step as its row of [steps] writes it. Reading the row gives the step
    back. *)

val max_context_key : string
(** The [\[runtime\]] key of the cap, and an order's key for its own. *)

val ask_account :
  orders:Runtime_schema.orders ->
  service:Runtime_service.t ->
  Runtime_schema.provider ->
  model:string ->
  effort:Llm_provider.Reasoning_effort.t option ->
  thinking:bool option ->
  (Runtime_schema.answered_step * Runtime_schema.binding, parse_error list) result
(** What a step comes to when it asks one account that runtime.toml does not
    name: the step, which calls that account alone, and the runtime of the call.
    The table of the service and the cap of [orders] hold as they do for a step
    of the file, and an error is one such a step would be refused for. *)

type expansion =
  { orders : Runtime_schema.orders
  ; jobs : Runtime_schema.exact_output_lane_decl list
  ; media : Runtime_schema.media_overrides
  ; bindings : Runtime_schema.binding list
      (** The runtimes the steps came to, each once, with the model in
          [spec]. The accounts of one step come as [\[providers\]] lists
          them; a walk goes by the calls of the step. *)
  }

val expand :
  providers:Runtime_schema.provider list ->
  declared_bindings:Runtime_schema.binding list ->
  default:string option ->
  jobs:Runtime_schema.exact_output_lane_decl list ->
  media:Runtime_schema.media_overrides ->
  Otoml.t ->
  (expansion, parse_error list) result
(** Read the steps of the document. [jobs] and [media] come back with the steps
    of each job and seat that lists them, and the rest as given. A step whose
    service has no account yet keeps its place with no runtime. An order or a
    media seat is refused when no account that is on answers any of its steps;
    a job is not ({!unanswered_jobs}). An error names the step by its number
    from 1, as in [runtime.orders.main.steps.2.effort].

    When [default] is an order, a job that names no model follows it, and so
    does every job of MASC missing from [jobs]
    ({!Runtime_schema.Follows_default}). One that has to state an output limit
    ({!Standalone_lane.states_output_limit}) stays missing. When [default] is
    something else, a job that is on and names no model is refused. *)

val unanswered_jobs : Runtime_schema.config -> Runtime_schema.exact_output_lane_decl list
(** The jobs that are on and list steps no account that is on answers. A save
    refuses them, and a server that comes up goes on without them. *)

val nobody_answers : Runtime_service.t list -> string
(** Why a place whose steps ask these services is refused when no account that
    is on answers any of them. *)
