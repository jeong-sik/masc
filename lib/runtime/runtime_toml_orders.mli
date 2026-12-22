(** Orders: which model answers first, and which one next.

    [\[runtime.orders.<id>\]] lists steps. A step names a service and a model,
    and this module makes one runtime of it for each account of the service
    ({!Runtime_toml_services}), so the file states a model once however many
    accounts answer it. [\[runtime\].max-context] caps the window of every
    order, and an order's own [max-context] stands in its place. *)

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

val order_path : string -> string
(** The table of an order. *)

val row_of_step : Runtime_schema.order_step -> (string * Toml_line_editor.value) list
(** A step as its row of [steps] writes it. Reading the row gives the step
    back. *)

val step_path : order:string -> int -> string
(** A step of an order as an error names it: the argument counts from 0 and
    the path from 1, as in [runtime.orders.main.steps.2]. *)

val max_context_key : string
(** The [\[runtime\]] key of the cap, and an order's key for its own. *)

type expansion =
  { orders : Runtime_schema.orders
  ; bindings : Runtime_schema.binding list
      (** The runtimes the steps came to, each once, with the model in
          [spec]. The accounts of one step come as [\[providers\]] lists
          them; a walk goes by [orders]. *)
  }

val expand :
  providers:Runtime_schema.provider list ->
  declared_bindings:Runtime_schema.binding list ->
  Otoml.t ->
  (expansion, parse_error list) result
(** Read the orders of the document. A step whose service has no account yet
    keeps its place with no runtime; an order left with none at all is
    refused. An error names the step by its number from 1, as in
    [runtime.orders.main.steps.2.effort]. *)
