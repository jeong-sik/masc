(** What the model catalog says about a model, as one service runs it.

    The same model can take different amounts at different services, so every
    question here names the service. *)

val knows : Llm_provider.Catalog_snapshot.t -> Runtime_service.t -> bool
(** An official client is always known. An HTTP service is known when the
    catalog has a provider with that id; an alias of one is not a service. *)

val client_models : Runtime_service.t -> Runtime_model_services.client_model list
(** The models masc knows an ACP client by, which no catalog row lists. Empty
    for any other service. *)

val max_context :
  Llm_provider.Catalog_snapshot.t -> Runtime_service.t -> model:string -> int option
(** The tokens the catalog says the model takes there. [None] for a model it
    does not list. *)

val recommended_temperature :
  Llm_provider.Catalog_snapshot.t -> Runtime_service.t -> model:string -> float option
(** The temperature the catalog recommends for the model there. [None] when it
    does not say, and for an official client, which takes none. *)

val efforts :
  Llm_provider.Catalog_snapshot.t ->
  Runtime_service.t ->
  model:string ->
  stated:Llm_provider.Reasoning_effort.t list option ->
  Llm_provider.Reasoning_effort.t list option
(** The efforts the model takes there. [stated] is the list of the service's
    own table, which stands in for the catalog's. [None] when nobody says:
    neither has one, or an ACP client offers its own when a session starts. *)

val client_row :
  Runtime_service.t -> model:string -> Llm_provider.Capabilities.capabilities option
(** The published catalog row of a model an official client runs, looked up by
    the name the client gives it with its vendor prefix and effort suffix
    taken off. [None] for an HTTP service, whose own request reads its row. *)
