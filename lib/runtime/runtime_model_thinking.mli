(** What a model takes of thinking at a service: the levels a step may state,
    and whether a step may turn it on and off.

    A screen offers this, and a save refuses a level that is not in it. What an
    official client takes is what its catalog rows and the table of the service
    say. For an HTTP service it is asked of the requests its accounts would
    send, by the rules the loader has for a step of the file: two services can
    call one model over wires that do not carry the same. *)

type t =
  { efforts : Llm_provider.Reasoning_effort.t list option
    (** [Some []] takes no level. [None]: nobody says which it takes. *)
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
    connection would make where there is none. Without [model] it has looked the
    accounts up, once for many models. *)

type beside_levels =
  { support : bool  (** [thinking-support = true]. *)
  ; control : bool
    (** [thinking-control-format = "reasoning-effort"]. [false] where the
        catalog says how a request of the model speaks of thinking. *)
  }
(** What the table of a model has to say beside its levels for a request to
    carry one. *)

val beside_levels :
  Llm_provider.Catalog_snapshot.t ->
  Runtime_schema.config ->
  Runtime_service.t ->
  model:string ->
  beside_levels option
(** The table as it stands is not read. [None] for an official client, and where
    an account calls an API that has no field for every level. *)
