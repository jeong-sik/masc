open Result.Syntax
module Catalog = Llm_provider.Model_catalog
module Snapshot = Llm_provider.Catalog_snapshot
module Capabilities = Llm_provider.Capabilities
module Catalog_binding = Agent_core.Provider_runtime_binding

type row =
  { id : string
  ; max_context : int
  ; accepted_efforts : string list option
  ; supports_tools : bool
  ; supports_image_input : bool option
  ; supports_image_output : bool
  ; supports_streaming : bool
  ; thinking_control_format : Capabilities.thinking_control_format
  }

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

let project (provider : Catalog_binding.t) =
  let snapshot = provider.declarations in
  let reference = Catalog.Declared_provider provider.id in
  let* catalog =
    match Snapshot.model_catalog_for_provider snapshot reference with
    | Some catalog -> Ok catalog
    | None -> Error (Printf.sprintf "No model catalog was admitted for %S." provider.id)
  in
  let project (entry : Catalog.model_entry) =
    match entry.max_context_tokens with
    | None -> None
    | Some max_context when max_context <= 0 -> None
    | Some max_context ->
      let id = Llm_provider.Model_identifiers.Model_id.to_string entry.model_id in
      Capabilities.resolve_snapshot_request_policy
        ~snapshot ~wire:provider.kind ~provider_id:provider.id ~model_id:id
      |> Capabilities.request_policy_capabilities
      |> Option.map (fun (caps : Capabilities.capabilities) ->
           { id; max_context
           ; accepted_efforts = entry.accepted_reasoning_efforts
           ; supports_tools = caps.supports_tools
           ; supports_image_input = Capabilities.declared_image_input_for_provider_model
               ~catalog ~wire:(Some provider.kind) ~provider:reference ~model_id:entry.model_id
           ; supports_image_output = Capabilities.supports_image_output caps
           ; supports_streaming = caps.supports_native_streaming
           ; thinking_control_format = caps.thinking_control_format })
  in
  Ok (List.filter_map project (Catalog.model_entries_for_provider catalog ~provider:reference))
;;

let rows_for provider = project provider

let rows ~declarations provider_id =
  Catalog_binding.all_from_declarations declarations
  |> List.find_opt (fun (provider : Catalog_binding.t) -> String.equal provider.id provider_id)
  |> Option.to_result ~none:(Printf.sprintf "the catalog lists no provider %S" provider_id)
  |> Fun.flip Result.bind project
;;
