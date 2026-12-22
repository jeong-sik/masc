(** What the loader can say about [\[runtime.orders\]] once the catalog and
    the runtimes of the steps are at hand: whether each step names a service
    that exists, a model whose window somebody states, and thinking the model
    takes. Every step at fault is named, not the first. *)

val check :
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (unit, Runtime_config_error.order_refusal list) result
(** [runtimes] are the ones that are on. A step whose service has no account
    yet is still judged on its service, window and effort. *)
