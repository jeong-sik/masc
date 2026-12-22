type protocol = Openai | Anthropic | Kimi | Ollama
type provider = Anonymous_endpoint | Named_provider of string
type connection = { protocol : protocol; provider : provider; endpoint : string;
                    credential : Runtime_schema.credential option }
type model = { id : string; label : string; context : int option; tools : bool option;
               supports_image_input : bool option; listed_at : Yojson.Safe.t option }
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
let image_input_metadata fields =
  let* explicit = match List.assoc_opt "supports_image_input" fields with
    | None | Some `Null -> Ok None
    | Some (`Bool value) -> Ok (Some value)
    | Some _ -> Error Invalid_response in
  let* modalities = match List.assoc_opt "architecture" fields with
    | None | Some `Null -> Ok None
    | Some (`Assoc architecture) ->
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
    let keys = List.map fst fields in
    let* () = if List.length keys = List.length (List.sort_uniq String.compare keys)
      then Ok () else Error Invalid_connection in
    let* credential_file = optional_reference fields "credential_file" in
    let* api_key_env = optional_reference fields "api_key_env" in
    let* provider_id = optional_reference fields "provider_id" in
    let* raw_kind = optional_reference fields "provider_kind" in
    let* raw_kind = match raw_kind, provider_id with
      | Some _, _ | None, None -> Ok raw_kind
      | None, Some id ->
        (match Agent_core.Provider_runtime_binding.find id with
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
       let credential = match credential_file, api_key_env with
         | Some path, None when not (Filename.is_relative path) -> Ok (Some (Runtime_schema.File path))
         | None, Some name -> Ok (Some (Runtime_schema.Env name))
         | None, None -> Ok None
         | _ -> Error Invalid_connection in
       let* credential = credential in
       Ok { protocol; endpoint; credential;
            provider = (match provider_id with Some id -> Named_provider id | None -> Anonymous_endpoint) }
     | _ -> Error Invalid_connection)
  | _ -> Error Invalid_connection
let model protocol = function
  | `Assoc fields ->
    let id = string fields (match protocol with Ollama -> "name" | Openai | Anthropic | Kimi -> "id") in
    (match id with
     | None -> Error Invalid_response
     | Some id ->
       (* sound-partial: display_name, then name, then the id itself *)
       let label = match string fields "display_name" with
         | Some label -> label
         | None -> (match string fields "name" with
             | Some label -> label
             | None -> id) in
       (* Only explicit window fields count. Creation/listing timestamps do not
          become release dates, and parameter counts do not become windows. *)
       let contexts = ["context_length"; "max_model_len"] |> List.filter_map (fun key ->
         match List.assoc_opt key fields with Some (`Int value) when value > 0 -> Some value | _ -> None)
         |> List.sort_uniq Int.compare in
       let context = match contexts with [value] -> Some value | _ -> None in
       let tools = match List.assoc_opt "supported_parameters" fields with
         | Some (`List values) when List.for_all (function `String _ -> true | _ -> false) values ->
           Some (List.mem (`String "tools") values)
         | _ -> None in
       let listed_at = match List.assoc_opt "created" fields with
         | Some ((`Int _ | `String _) as date) -> Some date | _ -> None in
       let* supports_image_input = image_input_metadata fields in
       Ok {id; label; context; tools; supports_image_input; listed_at})
  | _ -> Error Invalid_response
let parse_page protocol body =
  try match Yojson.Safe.from_string body with
  | `Assoc fields ->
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
    (match Agent_core.Provider_runtime_binding.find provider_id with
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
          ~catalog ~wire:(Some wire) ~provider ~model_id
      | None, _ | Some _, Error _ -> None
    in
    {model with supports_image_input = catalog_capability}
let model_list_base_path base =
  let path = Uri.path base in
  if String.ends_with ~suffix:"/" path then String.sub path 0 (String.length path - 1)
  else path

let messages_model_list_uri base =
  let path = Uri.path base |> Host_address.trim_trailing_slashes in
  let path =
    if String.ends_with ~suffix:"/models" path then path
    else if String.ends_with ~suffix:"/v1" path then path ^ "/models"
    else path ^ "/v1/models" in
  Uri.with_path base path

let discover_with ~get connection =
  if not (endpoint_valid connection.endpoint) then Error Invalid_connection else
  let base = Uri.of_string connection.endpoint in
  let base = match connection.protocol with
    | Ollama -> Uri.with_path base (model_list_base_path base ^ "/api/tags")
    | Openai -> Uri.with_path base (model_list_base_path base ^ "/models")
    | Anthropic | Kimi -> messages_model_list_uri base in
  let max_pages = 50 in
  let rec pages page_count seen cursor all =
    if page_count >= max_pages then Error Invalid_response else
    let url = match cursor with None -> base | Some id -> Uri.add_query_param' base ("after_id", id) in
    let* body = get ~url:(Uri.to_string url) in
    let* models, next = parse_page connection.protocol body in
    let all = List.rev_append models all in
    match next with
    | None -> Ok (List.rev all |> List.map (with_catalog_image_input connection))
    | Some cursor when List.mem cursor seen -> Error Repeated_page
    | Some cursor -> pages (page_count + 1) (cursor :: seen) (Some cursor) all in
  pages 0 [] None []
let to_json models =
  let optional convert = function None -> `Null | Some value -> convert value in
  `Assoc ["source", `String "account_or_server_model_list";
    "account_availability_verified", `Bool false;
    "models", `List (List.map (fun model -> `Assoc [
      "id", `String model.id; "label", `String model.label;
      "context", optional (fun value -> `Int value) model.context;
      "tools", optional (fun value -> `Bool value) model.tools;
      "supports_image_input", optional (fun value -> `Bool value) model.supports_image_input;
      "provider_listed_at", optional Fun.id model.listed_at;
      "release_date", `Null]) models)]
let resolve_credential connection =
  let selected = match connection.provider, connection.credential with
    | Anonymous_endpoint, None -> Ok (Llm_provider.Secret.of_string "")
    | Anonymous_endpoint, Some credential -> Runtime_credential_selection.resolve_explicit credential
    | Named_provider provider_id, credential ->
      Result.bind (Runtime_adapter.materialize_credentials ~provider_id ~credential)
        Runtime_credential_selection.require_key in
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
     provider = (match Agent_core.Provider_runtime_binding.find name with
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
    | Ok response when response.status >= 200 && response.status < 300 -> Ok response.body
    | Ok response -> Error (Http_error response.status) in
  discover_with ~get connection

let discover ~sw ~net connection = list_models ~sw ~net connection |> Result.map to_json
