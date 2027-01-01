(** Account/server model-list observations, independent of active runtimes. *)
type protocol = Openai | Anthropic | Kimi | Ollama
type provider = Anonymous_endpoint | Named_provider of string
type connection = {
  protocol : protocol;
  provider : provider;
  endpoint : string;
  credential : Runtime_schema.credential option;
}
type model = {
  id : string;
  context : int option;
  tools : bool option;
  supports_image_input : bool option;
  (** Explicit model-list metadata, otherwise the exact named provider/model's
      declared catalog capability, including an explicit inherited base field.
      Effective defaults are not declarations. Anonymous endpoints borrow no catalog facts.
      [None] means unreported, not unsupported. *)
}
type error = Invalid_connection | Credential_unavailable | Request_failed
  | Http_error of int | Invalid_response | Repeated_page
val error_message : error -> string
val connection_of_json : Yojson.Safe.t -> (connection, error) result
val connection_of_provider : Runtime_schema.provider -> (connection, error) result
(** Where an account of runtime.toml lists its models. An official client and a
    Gemini server have no list that is read here. *)
val response_body : status:int -> body:string -> (string, error) result
(** Only a completed HTTP 200 answers a model list or serving observation.
    Accepted and partial responses are not complete results. *)

val discover_with : get:(url:string -> (string, error) result) -> connection ->
  (model list, error) result
(** Pages are returned in provider order. Fail the whole read on ambiguous
    capabilities, error envelopes or a repeated model ID, even across pages. *)
val resolve_credential : connection -> (Llm_provider.Secret.t, error) result
(** An unnamed custom endpoint without a credential requests anonymous access;
    a named provider retains its catalog credential requirement. *)
val list_models : sw:Eio.Switch.t -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  connection -> (model list, error) result
(** Ask the server itself. No model is called. *)
