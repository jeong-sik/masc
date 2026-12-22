(** What the loader can say about the steps of the file once the catalog and
    their runtimes are at hand: whether each step names a service that exists,
    a model whose window somebody states, and thinking the model takes. Every
    step at fault is named, not the first, and one of a job that is off is
    judged like any other. *)

val check :
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (unit, Runtime_config_error.order_refusal list) result
(** [runtimes] are the ones that are on. A step whose service has no account
    yet is still judged on its service, window and effort. *)
