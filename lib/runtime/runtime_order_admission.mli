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

val knows_service : Runtime_schema.config -> Runtime_service.t -> bool
(** Whether a step may name the service: an official client, one the catalog
    lists, or one an account of the file answers for. *)

val unmatched : alike:('item -> 'known -> bool) list -> 'known list -> 'item list -> 'item list
(** [unmatched ~alike known items]: the items [known] does not account for.
    Each known one stands for one item, so a copy is one more. What the first
    of [alike] pairs is paired first, and the next one looks at what is left:
    of two that say the same, the one that stands where it stood is not the
    copy. *)

val beyond :
  Runtime_config_error.order_refusal list ->
  Runtime_config_error.order_refusal list ->
  Runtime_config_error.order_refusal list
(** [beyond known refusals]: the refusals [known] does not hold. It is the same
    fault of the same step wherever the step stands now, and whatever its order
    is called ({!unmatched}). *)

type passed =
  { refusals : Runtime_config_error.order_refusal list
  ; runtime_ids : string list  (** What the refused steps ask for. *)
  }

val nothing_passed : passed

val pass_over :
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (passed, (string * Runtime_config_error.order_refusal list) list) result
(** The same faults, for a server that comes up: its build can have a catalog
    that refuses a step the last one took, and the other steps still answer. An
    error only when an order is left with no step to call: each such order, with
    its refusals. *)

(** Why a save stops. *)
type stop =
  | More_faults of Runtime_config_error.order_refusal list
  | Orders_emptied of (string * Runtime_config_error.order_refusal list) list
    (** The file had these faults already. What the save takes away, an account
        say, was all the order had left to call. *)

val stop_refusals : stop -> Runtime_config_error.order_refusal list

val check_change :
  on_disk:(unit -> Runtime_config_error.order_refusal list) ->
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (passed, stop) result
(** The same faults, for a save: the ones {!beyond} those of the file on disk
    refuse it, all of them. The others are gone past like {!pass_over} does, so
    a step that no longer runs blocks neither a save about something else nor
    the repair of another step. *)
