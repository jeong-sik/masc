(** The models a step may name at a service, for a screen to offer.

    The catalog lists the models of an HTTP service and those it suggests to
    Claude Code and Codex. {!Runtime_model_services} lists those of the clients
    spoken to over ACP. *)

type t =
  { model : string
  ; window : int option  (** [None]: whoever picks it has to say. *)
  ; efforts : Runtime_model_thinking.levels
  ; unverified_efforts : Llm_provider.Reasoning_effort.t list option
    (** The full local list when a person may add levels. [efforts] still
        describes the levels a step can request before editing. *)
  ; thinking_switch : bool
    (** As {!Runtime_model_thinking.t} says of the service. An ACP client's
        levels are those {!Runtime_model_services} lists. *)
  ; takes_tools : bool
  ; takes_images : bool option
  ; makes_images : bool option  (** [None]: the catalog does not say. *)
  ; described : bool  (** The service's own table has a row for it. *)
  }

type service =
  { models : t list
    (** In the order they are listed, then what only runtime.toml describes. *)
  ; unknown_model_efforts : Runtime_model_thinking.levels
    (** The levels to offer for a name that [models] does not have
        ({!Runtime_model_thinking.efforts_of_unknown_model}). *)
  }

val of_service :
  Llm_provider.Catalog_snapshot.t -> Runtime_schema.config -> Runtime_service.t -> service
(** The accounts of the config say what an HTTP model takes. *)
