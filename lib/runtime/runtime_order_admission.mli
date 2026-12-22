(** What the loader can say about the steps of the file once the catalog and
    their runtimes are at hand: whether each step names a service that exists,
    a model whose window somebody states, and thinking the model takes. Every
    step at fault is named, not the first, and one of a job that is off is
    judged like any other. A job that is on also needs an account that is on for
    one of its steps.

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

val pass_over :
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (passed, Runtime_config_error.order_refusal list) result
(** The same faults, for a server that comes up: its build can have a catalog
    that refuses a step the last one took, and the other steps still answer. An
    error only when an order or a media seat is left with no step to call, with
    the refusals of that place. A job left with none is unavailable by itself. *)
