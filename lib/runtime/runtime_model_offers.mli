(** The models a step may name at a service, for a screen to offer.

    The catalog lists the models of an HTTP service and those it suggests to
    Claude Code and Codex. It says nothing of what the clients spoken to over
    ACP carry, so those offer what the file describes. *)

type t =
  { model : string
  ; window : int option  (** [None]: whoever picks it has to say. *)
  ; efforts : Llm_provider.Reasoning_effort.t list option
    (** [Some []] takes no level. [None]: nobody says which it takes. *)
  ; thinking_switch : bool  (** It turns on and off and has no levels. *)
  ; takes_tools : bool
  ; takes_images : bool option
  ; makes_images : bool option  (** [None]: the catalog does not say. *)
  ; described : bool  (** The service's own table has a row for it. *)
  }

val of_service : Llm_provider.Catalog_snapshot.t -> Runtime_schema.service -> t list
(** In the catalog's order, then what only the file describes. *)
