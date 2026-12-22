(** What the loader can say about the steps of the file once the catalog and
    their runtimes are at hand: whether each step names a service that exists,
    a model whose window somebody states, thinking the model takes, and a model
    that does the work of the place ({!Runtime_step_fitness}). Every step at
    fault is named, not the first, and one of a job that is off is judged like
    any other. A job that is on also needs an account that is on for one of its
    steps.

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

val pair :
  alike:('item -> 'known -> bool) -> 'known list -> 'item list -> 'known list * 'item list
(** Pairs each item with one known item like it, and gives what is left of
    both. *)

val unmatched :
  here:('item -> 'known -> bool) ->
  alike:('item -> 'known -> bool) ->
  'known list ->
  'item list ->
  'item list
(** The items [known] does not account for. Each known one stands for one item,
    so a copy is one more. One in the same place ([here]) is matched first, so
    that what is left is the copy and not the item it was made from. *)

val beyond :
  Runtime_config_error.order_refusal list ->
  Runtime_config_error.order_refusal list ->
  Runtime_config_error.order_refusal list
(** [beyond known refusals]: the refusals [known] does not hold. It is the same
    fault of the same step wherever the step stands now, and whatever its order
    is called ({!unmatched}). A job nobody answered is the same fault whichever
    steps it lists now. *)

type passed =
  { refusals : Runtime_config_error.order_refusal list
    (** What this build's catalog refuses. A job nobody answers is not here:
        its accounts are off in the file, whichever build reads it. *)
  ; runtime_ids : string list
    (** What the steps ask for that no place can call. What is only wrong for
        the work of its own place is not here, since another may call it. *)
  ; jobs : Runtime_schema.exact_output_lane_decl list
    (** The jobs of the file, each without the calls that do not do its work: a
        step of its own with a refusal, and what the default order it follows
        has for others. *)
  }

val nothing_passed : Runtime_schema.config -> Runtime_instance.t list -> passed

val pass_over :
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (passed, (string * Runtime_config_error.order_refusal list) list) result
(** The same faults, for a server that comes up: its build can have a catalog
    that refuses a step the last one took, and the other steps still answer. An
    error only when an order is left with no step to call: each such order, with
    its refusals. A job or a media seat left with none is unavailable by
    itself. *)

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
