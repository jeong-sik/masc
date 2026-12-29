(** What a model takes of thinking at a service: the levels a step may state,
    and whether a step may turn it on and off.

    A screen offers this, and a save refuses a level that is not in it. What an
    official client takes is what its catalog rows and the table of the service
    say. For an HTTP service it is asked of the requests its accounts would
    send, by the rules the loader has for a step of the file: two services can
    call one model over wires that do not carry the same. *)

type levels =
  | Takes of Llm_provider.Reasoning_effort.t list
    (** These, and none where the list is empty. *)
  | Unsaid  (** Nobody says which. *)
  | Unasked of string
    (** No account of the service has a request for the model that this could be
        asked of, and this is why. *)

val levels_of_list : Llm_provider.Reasoning_effort.t list option -> levels
(** [None] is a list nobody wrote. *)

val offered : levels -> Llm_provider.Reasoning_effort.t list option
(** What a screen lists. [None] is {!Unsaid}. For {!Unasked} there is no level
    to pick: a save refuses each of them, and says why. *)

type t =
  { efforts : levels
  ; switch : bool  (** It turns on and off and has no levels. *)
  }

val at_service :
  ?accounts:Runtime_schema.provider list ->
  Llm_provider.Catalog_snapshot.t ->
  Runtime_schema.config ->
  Runtime_service.t ->
  model:string ->
  t
(** What every account of an HTTP service takes: those of [accounts], or else
    the ones that are on, the ones that are off where none is, and the one a
    connection would make where there is none. An account without a request for
    the model is left out, unless all of them are. Without [model] it has looked
    the accounts up, once for many models. *)

val levels_of_step :
  Llm_provider.Catalog_snapshot.t ->
  Runtime_schema.config ->
  Runtime_schema.order_step ->
  answered_by:Runtime_schema.provider list ->
  levels
(** The levels the step may state: those that every account in [answered_by]
    takes. While nobody answers it, those that any account of its service does,
    on or off, so that turning an account off leaves its steps as they were. *)

type support =
  | Needed
  | Allowed
  | Refused  (** With it there, a step that asks for a level is refused. *)

type beside_levels =
  { support : support  (** [thinking-support = true]. *)
  ; control : bool
    (** [thinking-control-format = "reasoning-effort"]. [false] where a level
        goes out without it. *)
  }
(** What the table of a model has to say beside its levels for a request to
    carry one. *)

val beside_levels :
  Llm_provider.Catalog_snapshot.t ->
  Runtime_schema.config ->
  Runtime_service.t ->
  model:string ->
  (beside_levels, string) result
(** The table as it stands is not read. An error says why the table cannot list
    levels: the service is an official client, an account of it calls an API that
    has no field for every level, or no account has a request for the model. *)

val unverified_efforts :
  Llm_provider.Catalog_snapshot.t ->
  Runtime_schema.config ->
  Runtime_service.t ->
  model:string ->
  Llm_provider.Reasoning_effort.t list option
(** The local allowance a person can extend. Only HTTP models with a declared
    list for which every participating account has a level field and no
    independent set of permitted levels can return [Some]. *)

val efforts_of_unknown_model :
  Llm_provider.Catalog_snapshot.t ->
  Runtime_schema.config ->
  Runtime_service.t ->
  levels
(** The levels to offer for a name that somebody types and no list has. An API
    of which only the switch is known comes to {!Unsaid} here: that says nothing
    of the levels of this model, and its table can list them. *)
