(** The catalog models an official client is offered with: the rows the
    catalog suggests for Codex or Claude Code. A row is a suggestion, not proof
    that an account may use the model; nothing here asks the client.

    [runtime-model-list], [runtime-model-info] and the setup routes that
    declare an account read the same rule from here. *)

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

val entries :
  client -> Llm_provider.Model_catalog.t -> Llm_provider.Model_catalog.model_entry list
(** The catalog rows that suggest [client]. *)

val context :
  ?prefer_bare:bool -> string -> Llm_provider.Model_catalog.model_entry list -> int option
(** The context of the rows of [entries] whose model or supported model is
    exactly the given id, when they declare one positive value. With
    [prefer_bare], rows without a provider are read first: they describe the
    native client, and a direct API row can declare another context for the
    same id. *)

val models : client -> Llm_provider.Model_catalog.t -> model list
(** The models the catalog suggests for [client], sorted by id, each once.
    Codex reads only the rows without a provider. A model whose context is
    not one positive value is left out. *)
