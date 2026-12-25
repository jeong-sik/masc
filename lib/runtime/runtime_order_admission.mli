(** What the loader can say about the steps of the file once the catalog and
    their runtimes are at hand: whether each step names a service that exists,
    a model whose window somebody states, thinking the model takes, and a model
    that does the work of the place ({!Runtime_step_fitness}). Every step at
    fault is named, not the first, and one of a job that is off is judged like
    any other. A job that is on also needs an account that is on for one of its
    steps.

    [runtimes] are the ones that are on, and [dropped] the bindings that came to
    none: {!Runtime_instance.partition_bindings} gives both. An account that is on
    and of which no call can be made ([Execution_unbuildable]) is a fault of the
    step that calls it. It is one of the whole step where no other account
    answers, and of the account alone where another does. A media seat calls one
    account, the first that is on, and a job those that take jobs: what is wrong
    with the others is no fault there, and what they answer elsewhere is nothing
    to the seat or the job.

    A step whose service has no account yet is still judged on its service, its
    window and the levels an account of it would take ({!Runtime_model_thinking});
    one with a level is refused where no account has a request for its model.
    Whether the rest of its request can go out is known once an account makes
    one. *)

type judgement
(** Whether each step of a file answers where it stands, which jobs are on with
    steps and none that does, and which service tables nobody reads. *)

val nothing : judgement
(** Where there is no file to judge. *)

val under_names : (string * string) list -> judgement -> judgement
(** The same steps by the names a change gives the orders they stand in: each
    order it keeps, with its name before and after. An order that is not listed
    is gone, and its steps with it. *)

val judge :
  dropped:(string * Runtime_config_error.drop_reason) list ->
  Runtime_schema.config ->
  Runtime_instance.t list ->
  judgement

val check :
  dropped:(string * Runtime_config_error.drop_reason) list ->
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (unit, Runtime_config_error.order_refusal list) result

val faults_at_account :
  Runtime_schema.config ->
  Runtime_schema.provider ->
  Runtime_config_validation.call ->
  Runtime_schema.order_step ->
  Runtime_config_error.step_fault list
(** What a load would refuse of a step that no file holds and this account alone
    answers with this call. *)

val knows_service : Runtime_schema.config -> Runtime_service.t -> bool
(** Whether a step may name the service: an official client, one the catalog
    lists, or one an account of the file answers for. *)

val pair :
  alike:('item -> 'known -> bool) ->
  'known list ->
  'item list ->
  ('item * 'known) list * 'known list * 'item list
(** Pairs each item with one known item like it, and gives the pairs and what is
    left of both. *)

val unmatched :
  here:('item -> 'known -> bool) ->
  alike:('item -> 'known -> bool) ->
  'known list ->
  'item list ->
  'item list
(** The items [known] does not account for. Each known one stands for one item,
    so a copy is one more. One in the same place ([here]) is matched first, so
    that what is left is the copy and not the item it was made from. *)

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
  dropped:(string * Runtime_config_error.drop_reason) list ->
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
  on_disk:(unit -> judgement) ->
  dropped:(string * Runtime_config_error.drop_reason) list ->
  Runtime_schema.config ->
  Runtime_instance.t list ->
  (passed, stop) result
(** The same faults, for a save. It is refused for each step it writes that
    cannot run, for each one that answered in the file on disk and that it
    breaks, and for each job that is on, has steps of its own, and has nobody
    left to call. What did not answer on disk either is gone past like
    {!pass_over} does, even when the save brings out something else that is wrong
    with it: a window somebody states now, or an account that is turned on, may
    be all that kept the rest from being seen. A step that was silent because the
    one before it asks the same did not wait: it is broken when that question has
    no answer left there. An account that cannot be called for a step is refused
    too, unless the step went without it on disk. [on_disk] calls the orders by
    the names they have in the new file ({!under_names}). A copy is a step
    more. *)
