(** What the loader can say about [\[runtime.orders\]] once the catalog and
    the runtimes of the steps are at hand: whether each step names a service
    that exists, a model whose window somebody states, and thinking the model
    takes. Every step at fault is named, not the first.

    [runtimes] are the ones that are on. A step whose service has no account yet
    is still judged on its service, its window and the efforts somebody lists.
    Whether its request can go out is known once an account makes one. *)

val check :
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (unit, Runtime_config_error.order_refusal list) result

type passed =
  { refusals : Runtime_config_error.order_refusal list
  ; runtime_ids : string list  (** What the refused steps ask for. *)
  }

val nothing_passed : passed

val pass_over :
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (passed, Runtime_config_error.order_refusal list) result
(** The same faults, for a server that comes up: its build can have a catalog
    that refuses a step the last one took, and the other steps still answer. An
    error only when an order is left with no step to call, with the refusals of
    that order. *)

val check_change :
  on_disk:(unit -> Runtime_config_error.order_refusal list) ->
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (passed, Runtime_config_error.order_refusal list) result
(** The same faults, for a save: the ones it adds refuse it, all of them. A
    fault the file on disk has already, on the same step of the same order, is
    gone past like {!pass_over} does, so it blocks neither a save about
    something else nor the repair of another step. *)
