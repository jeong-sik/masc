type protocol = Openai | Anthropic | Kimi | Ollama
type provider = Anonymous_endpoint | Named_provider of string
type connection = { protocol : protocol; provider : provider; endpoint : string;
                    credential : Runtime_schema.credential option }
type model = { id : string; context : int option; tools : bool option;
               supports_image_input : bool option }
type error = Invalid_connection | Credential_unavailable | Request_failed
  | Http_error of int | Invalid_response | Repeated_page
let error_message = function
  | Invalid_connection -> "Choose a supported HTTP connection without credentials embedded in its URL."
  | Credential_unavailable -> "The connection's credential is unavailable. Sign in or save an API key, then refresh."
  | Request_failed -> "The model-list request failed. Check the connection and try again."
  | Http_error status -> Printf.sprintf "The model-list endpoint returned HTTP %d. Check account access and API credit." status
  | Invalid_response -> "The model-list endpoint returned an unsupported response."
  | Repeated_page -> "The model-list endpoint repeated its pagination cursor."
open Result.Syntax
let safe_text value = value <> "" && value = String.trim value
  && not (String.exists (function '\000' .. '\031' | '\127' -> true | _ -> false) value)
let string fields key = match List.assoc_opt key fields with
  | Some (`String value) when safe_text value -> Some value | _ -> None
let endpoint_valid endpoint =
  let uri = Uri.of_string endpoint in
  List.mem (Uri.scheme uri) [Some "http"; Some "https"]
  && Option.is_some (Uri.host uri) && Uri.userinfo uri = None
  && Uri.query uri = [] && Uri.fragment uri = None
let optional_reference fields key =
  match List.assoc_opt key fields with
  | None -> Ok None
  | Some (`String value) when safe_text value -> Ok (Some value)
  | Some _ -> Error Invalid_connection
let response_body ~status ~body =
  if status = 200 then Ok body
  else if status >= 200 && status < 300 then Error Invalid_response
  else Error (Http_error status)

let distinct fields =
  let keys = List.map fst fields in
  List.length keys = List.length (List.sort_uniq String.compare keys)

let valid_result fields =
  let affirmative key = match List.assoc_opt key fields with
    | None | Some (`Bool true) -> true
    | Some _ -> false in
  let no_error = match List.assoc_opt "error" fields with
    | None | Some `Null -> true
    | Some _ -> false in
  let no_errors = match List.assoc_opt "errors" fields with
    | None | Some `Null | Some (`List []) -> true
    | Some _ -> false in
  distinct fields && affirmative "ok" && affirmative "success" && no_error && no_errors

let optional_size fields name =
  match List.assoc_opt name fields with
  | None | Some `Null -> Ok None
  | Some (`Int n) when n > 0 -> Ok (Some n)
  | Some _ -> Error Invalid_response

let declared_tools fields =
  match List.assoc_opt "supported_parameters" fields with
  | None | Some `Null -> Ok None
  | Some (`List values) when List.for_all (function `String v -> safe_text v | _ -> false) values ->
    Ok (Some (List.mem (`String "tools") values))
  | Some _ -> Error Invalid_response

let image_input_metadata fields =
  let* explicit = match List.assoc_opt "supports_image_input" fields with
    | None | Some `Null -> Ok None
    | Some (`Bool value) -> Ok (Some value)
    | Some _ -> Error Invalid_response in
  let* modalities = match List.assoc_opt "architecture" fields with
    | None | Some `Null -> Ok None
    | Some (`Assoc architecture) when distinct architecture ->
      (match List.assoc_opt "input_modalities" architecture with
       | None | Some `Null -> Ok None
       | Some (`List values) when List.for_all (function `String _ -> true | _ -> false) values ->
         Ok (Some (List.mem (`String "image") values))
       | Some _ -> Error Invalid_response)
    | Some _ -> Error Invalid_response in
  match explicit, modalities with
  | Some a, Some b when a <> b -> Error Invalid_response
  | Some value, _ | None, Some value -> Ok (Some value)
  | None, None -> Ok None
let connection_of_json = function
  | `Assoc fields ->
    let* () = if distinct fields
      then Ok () else Error Invalid_connection in
    let* key = optional_reference fields "key" in
    let* api_key_env = optional_reference fields "api_key_env" in
    let* provider_id = optional_reference fields "provider_id" in
    let* raw_kind = optional_reference fields "provider_kind" in
    let* raw_kind = match raw_kind, provider_id with
      | Some _, _ | None, None -> Ok raw_kind
      | None, Some id ->
        (match Llm_provider.Catalog_snapshot.(find (current ()) id) with
         | Some provider ->
           (match provider.kind with
            | Llm_provider.Provider_kind.OpenAI_compat -> Ok (Some "openai_compat")
            | Anthropic -> Ok (Some "anthropic")
            | Kimi -> Ok (Some "kimi")
            | Glm -> Ok (Some "glm")
            | Ollama -> Ok (Some "ollama")
            | Gemini -> Error Invalid_connection)
         | None -> Ok None) in
    let protocol = match string fields "choice", raw_kind with
      | Some ("openai_compatible" | "vllm" | "llama_cpp"), (None | Some ("openai_compat" | "glm")) -> Some Openai
      | Some "ollama", (None | Some "ollama") -> Some Ollama
      | Some "messages", Some "anthropic" -> Some Anthropic
      | Some "messages", Some "kimi" -> Some Kimi
      | _ -> None in
    (match protocol, string fields "endpoint" with
     | Some protocol, Some endpoint when endpoint_valid endpoint ->
       let credential = match key, api_key_env with
         | Some key, None -> Ok (Some (Runtime_schema.Inline key))
         | None, Some name -> Ok (Some (Runtime_schema.Env name))
         | None, None -> Ok None
         | Some _, Some _ -> Error Invalid_connection in
       let* credential = credential in
       Ok { protocol; endpoint; credential;
            provider = (match provider_id with Some id -> Named_provider id | None -> Anonymous_endpoint) }
     | _ -> Error Invalid_connection)
  | _ -> Error Invalid_connection
let model protocol = function
  | `Assoc fields when valid_result fields ->
    let id = string fields (match protocol with Ollama -> "name" | Openai | Anthropic | Kimi -> "id") in
    (match id with
     | None -> Error Invalid_response
     | Some id ->
       (* Only explicit window fields count. Parameter counts do not become
          windows. *)
       let* context = optional_size fields "context_length" in
       let* limit = optional_size fields "max_model_len" in
       let context = match context, limit with
         | Some a, Some b when a <> b -> None
         | Some value, _ | None, Some value -> Some value
         | None, None -> None in
       let* tools = declared_tools fields in
       let* supports_image_input = image_input_metadata fields in
       Ok {id; context; tools; supports_image_input})
  | _ -> Error Invalid_response
let parse_page protocol body =
  try match Yojson.Safe.from_string body with
  | `Assoc fields when valid_result fields ->
    let* rows = match List.assoc_opt (match protocol with Ollama -> "models" | Openai | Anthropic | Kimi -> "data") fields with
      | Some (`List rows) -> Ok rows | _ -> Error Invalid_response in
    let* reversed = List.fold_left (fun result row ->
      let* models = result in let* row = model protocol row in Ok (row :: models)) (Ok []) rows in
    let* next = match protocol, List.assoc_opt "has_more" fields with
      | (Anthropic | Kimi), Some (`Bool true) ->
        (match string fields "last_id" with Some id -> Ok (Some id) | None -> Error Invalid_response)
      | _, (None | Some (`Bool false)) -> Ok None
      | (Anthropic, Some (`Assoc _ | (`Null | (`List _ | (`Float _ | (`Int _ | (`Intlit _ | `String _)))))))
      | (Kimi, Some (`Assoc _ | (`Null | (`List _ | (`Float _ | (`Int _ | (`Intlit _ | `String _)))))))
      | ((Openai | Ollama), Some (`Bool true))
      | ((Openai | Ollama), Some (`Assoc _ | (`Null | (`List _ | (`Float _ | (`Int _ | (`Intlit _ | `String _))))))) -> Error Invalid_response in
    Ok (List.rev reversed, next)
  | _ -> Error Invalid_response
  with Yojson.Json_error _ -> Error Invalid_response
let wire_of_connection (connection : connection) =
  let fallback = match connection.protocol with
    | Openai -> Llm_provider.Provider_kind.OpenAI_compat
    | Anthropic -> Anthropic | Kimi -> Kimi | Ollama -> Ollama in
  match connection.provider with
  | Anonymous_endpoint -> fallback
  | Named_provider provider_id ->
    (match Llm_provider.Catalog_snapshot.(find (current ()) provider_id) with
     | Some {kind; _}
       when kind = Llm_provider.Provider_kind.Glm && connection.protocol = Openai ->
       Llm_provider.Provider_kind.Glm
     | Some _ | None -> fallback)
let with_catalog_image_input (connection : connection) (model : model) =
  match model.supports_image_input, connection.provider with
  | Some _, _ | None, Anonymous_endpoint -> model
  | None, Named_provider provider_id ->
    let catalog_capability =
      let provider = Llm_provider.Model_catalog.Declared_provider provider_id in
      match Llm_provider.Catalog_snapshot.model_catalog_for_provider
              (Llm_provider.Catalog_snapshot.current ()) provider,
            Llm_provider.Model_identifiers.Model_id.of_string model.id with
      | Some catalog, Ok model_id ->
        let wire = wire_of_connection connection in
        Llm_provider.Capabilities.declared_image_input_for_provider_model
          ~catalog ~wire ~provider ~model_id
      | None, _ | Some _, Error _ -> None
    in
    {model with supports_image_input = catalog_capability}
let model_list_base_path base = Host_address.trim_trailing_slashes (Uri.path base)

(* Keeps the provider's path prefix and adds no second [v1] or [models]. *)
let messages_model_list_uri base =
  let path = model_list_base_path base in
  let path =
    if String.ends_with ~suffix:"/models" path then path
    else if String.ends_with ~suffix:"/v1" path then path ^ "/models"
    else path ^ "/v1/models" in
  Uri.with_path base path

module Model_ids = Set.Make (String)

let add_model ids (model : model) =
  let* ids = ids in
  if Model_ids.mem model.id ids then Error Invalid_response
  else Ok (Model_ids.add model.id ids)

let discover_with ~get connection =
  if not (endpoint_valid connection.endpoint) then Error Invalid_connection else
  let base = Uri.of_string connection.endpoint in
  let base = match connection.protocol with
    | Ollama -> Uri.with_path base (model_list_base_path base ^ "/api/tags")
    | Openai -> Uri.with_path base (model_list_base_path base ^ "/models")
    | Anthropic | Kimi -> messages_model_list_uri base in
  let max_pages = 50 in
  let rec pages page_count seen cursor ids all =
    if page_count >= max_pages then Error Invalid_response else
    let url = match cursor with None -> base | Some id -> Uri.add_query_param' base ("after_id", id) in
    let* body = get ~url:(Uri.to_string url) in
    let* models, next = parse_page connection.protocol body in
    let* ids = List.fold_left add_model (Ok ids) models in
    let all = List.rev_append models all in
    match next with
    | None -> Ok (List.rev all |> List.map (with_catalog_image_input connection))
    | Some cursor when List.mem cursor seen -> Error Repeated_page
    | Some cursor -> pages (page_count + 1) (cursor :: seen) (Some cursor) ids all in
  pages 0 [] None Model_ids.empty []
let resolve_credential connection =
  let selected = match connection.provider, connection.credential with
    | Anonymous_endpoint, None -> Ok (Llm_provider.Secret.of_string "")
    | Anonymous_endpoint, Some credential -> Runtime_credential_selection.resolve_explicit credential
    | Named_provider provider_id, credential ->
      Runtime_adapter.materialize_credentials ~provider_id ~credential
      |> Runtime_credential_selection.require_key in
  selected |> Result.map_error (fun _ -> Credential_unavailable)

let connection_of_provider (provider : Runtime_schema.provider) =
  match provider.transport, Runtime_adapter.http_protocol_metadata provider with
  | Cli _, (Ok _ | Error _) | Http _, Error _ -> Error Invalid_connection
  | Http endpoint, Ok (kind, (_ : string)) ->
    let+ protocol = match kind with
      | Llm_provider.Provider_kind.OpenAI_compat | Glm -> Ok Openai
      | Anthropic -> Ok Anthropic
      | Kimi -> Ok Kimi
      | Ollama -> Ok Ollama
      | Gemini -> Error Invalid_connection in
    let name = Runtime_schema.catalog_provider_id provider in
    {protocol; endpoint; credential = provider.credentials;
     provider = (match Llm_provider.Catalog_snapshot.(find (current ()) name) with
       | Some _ -> Named_provider name
       | None -> Anonymous_endpoint)}

let list_models ~sw ~net connection =
  let* api_key = resolve_credential connection in
  let kind = wire_of_connection connection in
  let headers = Llm_provider.Provider_config.auth_headers_for_kind_and_key
    ~kind ~api_key:(Llm_provider.Secret.header_value api_key) in
  let headers = match connection.protocol with
    | Anthropic | Kimi -> ("anthropic-version", Llm_provider.Api_common.api_version) :: headers
    | Openai | Ollama -> headers in
  let probe_timeout_s = 15.0 in
  let clock = Eio_context.get_clock_opt () in
  let timeout_s = Option.map (fun _ -> probe_timeout_s) clock in
  let get ~url = match Llm_provider.Http_client.get_sync ?clock ?timeout_s ~sw ~net ~url ~headers () with
    | Error _ -> Error Request_failed
    | Ok response -> response_body ~status:response.status ~body:response.body in
  discover_with ~get connection
