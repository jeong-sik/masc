(** The catalog models an official client is offered with: the rows the
    catalog suggests for Codex or Claude Code. A row is a suggestion, not proof
    that an account may use the model; nothing here asks the client.

    The list of a service on the models screens and the setup routes that
    declare an account read the rule from here. *)

type client =
  | Claude_code
  | Codex

type model =
  { id : string
  ; api_name : string
  ; reasoning_effort : Llm_provider.Reasoning_effort.t option
  ; max_context : int  (** The one positive context the catalog declares. *)
  ; supports_image_input : bool option
      (** An explicit catalog declaration, or the base preset's. [None] when
          the rows disagree or none declares it. *)
  }

val model_fields : model -> (string * Yojson.Safe.t) list
(** The client model metadata shared by setup commands and account routes. *)

val context_in_snapshot :
  ?client:client -> ?provider:string -> Llm_provider.Catalog_snapshot.t -> string -> int option
(** One agreed positive context for the exact model or explicitly supported
    model name. A provider sees its own rows and its permitted bare models.
    Client suggestions, when requested, further narrow that same selection. *)

val efforts_in_snapshot :
  ?client:client ->
  ?provider:string ->
  Llm_provider.Catalog_snapshot.t ->
  string ->
  Llm_provider.Reasoning_effort.t list option
(** The efforts the same rows accept. [None] when they disagree or do not
    say. *)

val recommended_temperature_in_snapshot :
  provider:string -> Llm_provider.Catalog_snapshot.t -> string -> float option
(** The temperature the same rows recommend. [None] when they disagree or do
    not say. *)

val models_for_snapshot :
  client -> Llm_provider.Catalog_snapshot.t -> (model list, string) result
(** Read only the selected model catalog. Missing declarations are an error. *)

val models : client -> Llm_provider.Model_catalog.t -> model list
(** The models the catalog suggests for [client], sorted by id, each once.
    Codex reads only the rows without a provider. A model whose context is
    not one positive value is left out. If distinct choices expand to the same
    selection id, the ambiguous id is omitted altogether. *)
