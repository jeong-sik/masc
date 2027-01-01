(** Changes to the model settings of runtime.toml: which model answers first,
    the accounts of each service, which Keeper walks which order, and the
    models of the internal jobs and the media seats (RFC
    models-are-accounts-and-orders, D8).

    A request is a list of changes, each made on what the ones before it left.
    All of them come to one text or none does. *)

(** What the file says of an internal job. *)
type job =
  { owner : Runtime_schema.exact_lane_owner
  ; enabled : bool
  ; max_output_tokens : int option
  ; steps : Runtime_schema.order_step list option
    (** [None] follows the default order. *)
  }

val equal_job : job -> job -> bool

val stated_jobs : Runtime_schema.config -> job list
(** The jobs the file says something of. A job of MASC that is not here follows
    the default order, or does not run when it has to state an output limit. *)

type order =
  { id : string
  ; steps : Runtime_schema.order_step list
  ; max_context : int option
  }

(** The step a model gives way to. A field left out keeps what the step says,
    except that a step's accounts and request values do not follow it to
    another service. *)
type replacement =
  { service : Runtime_service.t
  ; model : string
  ; effort : Llm_provider.Reasoning_effort.t option option
  ; thinking : bool option option
  ; request : (string * Runtime_schema.request_value) list option
  }

type change =
  | Set_order of order
      (** Make the order, or replace its steps and its window. Whether it goes on
          in the spare one stays as it was ({!Set_takes_spare}). *)
  | Rename_order of
      { order : string
      ; name : string
      }  (** The assignments, default and spare in this file follow the name. *)
  | Remove_order of string
      (** Refused while an assignment, the default or the spare names it. *)
  | Set_default of string
  | Set_spare of string option
  | Set_takes_spare of
      { order : string
      ; takes_spare : bool
      }
      (** Whether a turn that nobody of the order answers goes on in the spare
          one. An order that is made does. *)
  | Assign of
      { keepers : Keeper_id.Keeper_name.t list
      ; order : string
      }
  | Unassign of string list
      (** The Keepers of these rows walk the default. A row is named as the
          file has it: one whose name no Keeper can have assigns nobody, and
          this takes it out like the others. *)
  | Replace_model of
      { service : Runtime_service.t
      ; model : string
      ; effort : Llm_provider.Reasoning_effort.t option
        (** Only the steps that ask for this effort. [None] takes every step
            that calls the model. *)
      ; by : replacement
      }
  | Set_service of
      { service : Runtime_service.t
      ; accounts : string list option
        (** [None] takes the statement out of the file. *)
      ; start : Runtime_lane.order
      }
  | Describe_model of
      { service : Runtime_service.t
      ; model : string
      ; max_context : int option
      ; tools_support : bool option
      ; efforts : Llm_provider.Reasoning_effort.t list option option
        (** The levels of thinking the model takes, with what a request needs
            to carry them. An empty list says it does not think, and
            [Some None] that nobody knows. [None] leaves the file as it is. A
            model that only turns on and off is offered without levels too
            ({!Runtime_model_thinking.t}): [None] keeps its switch, and an empty
            list takes it away. Levels are refused while the table says that the
            model thinks and no request could carry one beside that. Only for an
            HTTP service. *)
      ; images_support : bool option option
        (** Whether it reads images. [Some None] takes the word out of the file,
            and [None] leaves it. Only for an HTTP service. *)
      }  (** What the catalog does not say of a model. *)
  | Forget_model of
      { service : Runtime_service.t
      ; model : string
      }  (** Refused while a step calls it. *)
  | Set_account of
      { account : string
      ; enabled : bool option
      ; label : string option
      ; max_concurrent : int option option
      }  (** Only the fields stated. *)
  | Set_job of
      { job : Runtime_schema.exact_lane_owner
      ; steps : Runtime_schema.order_step list option option
        (** [Some None] takes the steps out of the file, and the job follows
            the default order. *)
      ; enabled : bool option
      ; max_output_tokens : int option option
      }
      (** Only the fields stated. The table of the job stays, with nothing in
          it too: a job of an add-on is there by its table alone. A change that
          states a field gives the add-on its table when the file has none. *)
  | Forget_job of Runtime_schema.exact_lane_owner
    (** Takes the table of the job out of the file. *)
  | Set_media of
      { seat : Runtime_schema.media_seat
      ; step : Runtime_schema.order_step option
        (** [None] leaves the seat to the runtimes that can fill it. *)
      }
  | Disconnect_account of
      { account : string
      ; with_steps : (Runtime_schema.step_place * int) list
        (** The steps somebody agreed to lose with it, each by its place and
            its number there, counted from 0. A job left without one follows
            the default order, and MASC fills such a seat. *)
      }
    (** Out of the file, the account lists and the steps nobody else answers.
        Refused unless these steps are the ones of [with_steps], in any order,
        and the refusal names each of them. Refused when an order would be left
        without a step. No change writes an account back: its login or key is
        not something a request holds. *)
  | Set_context_cap of int option

val stating : job -> change
(** The [Set_job] that makes the file say this of the job. *)

(** A step for the end of an order that is to call the new account. *)
type call =
  { order : string
  ; model : string
  ; effort : Llm_provider.Reasoning_effort.t option
  }

type connection =
  { account : Runtime_new_account.t
  ; call : call option
  }

type refusal =
  | Already_connected of string
    (** The account of the file that gets in the same way. *)
  | Order_absent of
      { order : string
      ; named_by : Runtime_config_text.route_reference list
        (** What this request was to route by it. *)
      }
  | Order_exists of string
    (** The name is taken. *)
  | Order_in_use of
      { order : string
      ; references : Runtime_config_text.route_reference list
      }
  | Model_in_use of
      { service : Runtime_service.t
      ; model : string
      ; places : Runtime_schema.step_place list
      }
  | Accounts_undecided of
      { service : Runtime_service.t
      ; accounts : string list
      }  (** Several accounts are on and the file does not say which answer. *)
  | Nobody_answers of
      { place : Runtime_schema.step_place
      ; step : int option
        (** A step this request writes, from 0. [None] when the place has no
            step left to call. A {!Step_at_fault} follows for each step that
            has an account and still cannot be called. *)
      }  (** A job that is off may have nobody. *)
  | Count_missing of Runtime_config_error.exact_lane_cli_slot_seats_undeclared
    (** A job starts a client of an account that does not say how many of them
        may run at once. *)
  | Deadline_missing of Runtime_config_error.exact_slot_body_deadline_gap
    (** A job calls an account that does not say when to give up on an answer. *)
  | Limit_missing of Standalone_lane.t
    (** The job is on and has to state how long its answers may be
        ({!Standalone_lane.states_output_limit}). *)
  | Differs_only_in_case of Runtime_name_case.t
  | Step_at_fault of Runtime_config_error.order_refusal
  | Invalid of
      { path : string
      ; message : string
      }

type plan =
  { text : string
  ; config : Runtime_schema.config  (** The text as the loader reads it. *)
  ; undo : change list option
    (** The changes that take these back. [None] when the file loses a setting
        no change can write. Whether they pass is only known once these are
        saved: a step no account answers may stand, and may not be written. *)
  ; comments_lost : bool
    (** A comment stood inside a value or a table these replace. [undo] does
        not bring it back. *)
  ; order_names : (string * string) list
    (** Each order the content had and that is still there: its name before and
        its name now. *)
  }

val plan : content:string -> Runtime_schema.config -> change list -> (plan, refusal list) result
(** [config] is [content] as the loader reads it. The new text parses and says
    what the changes come to. What the catalog says of its steps is not looked
    at here. *)

val trial :
  content:string ->
  Runtime_schema.config ->
  Runtime_schema.order_step ->
  (string * Runtime_schema.config, refusal list) result
(** What a step the file need not hold comes to: the account it calls first,
    and the settings of that call alone, with the step in an order of its own.
    A refusal names that order. *)

val connect :
  content:string ->
  Runtime_schema.config ->
  (Runtime_schema.config -> (connection, refusal list) result) list ->
  change list ->
  (plan * Runtime_schema.provider list, refusal list) result
(** {!plan} with accounts to connect first, one after another. Each is made
    from the settings as the one before it left them, and answers last for its
    service, so every order that calls the service calls it too. [undo]
    disconnects them. *)
