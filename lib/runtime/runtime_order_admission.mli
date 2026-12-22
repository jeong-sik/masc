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

val knows_service : Runtime_schema.config -> Runtime_service.t -> bool
(** Whether a step may name the service: an official client, one the catalog
    lists, or one an account of the file answers for. *)

val beyond :
  Runtime_config_error.order_refusal list ->
  Runtime_config_error.order_refusal list ->
  Runtime_config_error.order_refusal list
(** [beyond known refusals]: the refusals [known] does not hold. It is the same
    fault of the same step wherever the step stands now, and whatever its order
    is called. A copy of the step is one more. A job nobody answered is the same
    fault whichever steps it lists now. *)

type passed =
  { refusals : Runtime_config_error.order_refusal list
    (** What this build's catalog refuses. A job nobody answers is not here:
        its accounts are off in the file, whichever build reads it. *)
  ; runtime_ids : string list  (** What the refused steps ask for. *)
  }

val nothing_passed : passed

val pass_over :
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (passed, Runtime_config_error.order_refusal list) result
(** The same faults, for a server that comes up: its build can have a catalog
    that refuses a step the last one took, and the other steps still answer. An
    error only when an order or a media seat is left with no step to call, with
    the refusals of that place. A job left with none is unavailable by itself. *)

val check_change :
  on_disk:(unit -> Runtime_config_error.order_refusal list) ->
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (passed, Runtime_config_error.order_refusal list) result
(** The same faults, for a save: the ones {!beyond} those of the file on disk
    refuse it, all of them. The others are gone past like {!pass_over} does, so
    a step that no longer runs blocks neither a save about something else nor
    the repair of another step. *)
