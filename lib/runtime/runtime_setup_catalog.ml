module Catalog_binding = Agent_core.Provider_runtime_binding

let choice_of_catalog_kind :
    Llm_provider.Provider_config.provider_kind -> Runtime_setup_spec.choice = function
  | Llm_provider.Provider_config.Anthropic | Kimi -> Runtime_setup_spec.Messages
  | OpenAI_compat | Glm -> Runtime_setup_spec.Openai_compatible
  | Ollama -> Runtime_setup_spec.Ollama
  | Gemini -> Runtime_setup_spec.Gemini
;;

let catalog_entry_task (entry : Catalog_binding.t) =
  match entry.default_model with
  | None ->
    Option.bind entry.capabilities (fun capabilities ->
      capabilities.Llm_provider.Capabilities.task)
  | Some model_id ->
    (match
       Llm_provider.Capabilities.resolve_snapshot_request_policy
         ~snapshot:entry.declarations
         ~wire:entry.kind
         ~provider_id:entry.id
         ~model_id
       |> Llm_provider.Capabilities.request_policy_capabilities
     with
     | None ->
       Option.bind entry.capabilities (fun capabilities ->
         capabilities.Llm_provider.Capabilities.task)
     | Some capabilities -> capabilities.task)
;;

let supports_chat entry = Option.is_none (catalog_entry_task entry)

let accepts_api_key (entry : Catalog_binding.t) =
  entry.requires_api_key && supports_chat entry
;;

let matches_http (provider : Runtime_schema.provider)
    (binding : Catalog_binding.t) =
  if (not provider.enabled) || not (Runtime_setup_credentials.accepts_api_key provider)
  then false
  else (
    match Runtime_adapter.http_protocol_metadata ~declarations:binding.declarations provider with
    | Error _ -> false
    | Ok (configured_kind, configured_path) ->
      let endpoint =
        match provider.transport with
        | Runtime_schema.Http url -> url
        | Runtime_schema.Cli _ -> binding.base_url
      in
      let expected_path =
        Runtime_adapter.normalize_http_request_path
          ~kind:binding.kind
          ~base_url:endpoint
          ~request_path:binding.request_path
      in
      configured_kind = binding.kind && String.equal configured_path expected_path)
;;
