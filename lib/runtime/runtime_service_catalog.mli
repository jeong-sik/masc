(** What the model catalog says about a model, as one service runs it.

    The same model can take different amounts at different services, so every
    question here names the service. *)

val knows : Llm_provider.Catalog_snapshot.t -> Runtime_service.t -> bool
(** An official client is always known. An HTTP service is known when the
    catalog has a provider with that id; an alias of one is not a service. *)

val client_models : Runtime_service.t -> Runtime_model_services.client_model list
(** The models masc knows an ACP client by, which no catalog row lists. Empty
    for any other service. *)

val provider_of_account : Llm_provider.Catalog_snapshot.t -> Runtime_schema.provider -> string
(** The catalog provider whose rows describe the models of an HTTP account. It is
    the one the account speaks as, but for an account at Vertex that names no row
    and has none of its own id: the catalog lists those models under [gemini]. *)

val provider_of_service :
  Llm_provider.Catalog_snapshot.t -> accounts:Runtime_schema.provider list -> string -> string
(** {!provider_of_account} of the accounts that answer for the HTTP service of
    this name, among those of the file. *)

val max_context :
  Llm_provider.Catalog_snapshot.t ->
  accounts:Runtime_schema.provider list ->
  Runtime_service.t ->
  model:string ->
  int option
(** The tokens the catalog says the model takes there. [None] for a model it
    does not list. *)

val recommended_temperature :
  Llm_provider.Catalog_snapshot.t -> Runtime_schema.provider -> model:string -> float option
(** The temperature the catalog recommends for the model at the account. [None]
    when it does not say, and for an official client, which takes none. *)

val client_row :
  Runtime_service.t -> model:string -> Llm_provider.Capabilities.capabilities option
(** The published catalog row of a model an official client runs, looked up by
    the name the client gives it with its vendor prefix and effort suffix
    taken off. [None] for an HTTP service, whose own request reads its row. *)
