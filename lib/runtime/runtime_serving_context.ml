module Discovery = Runtime_model_discovery
type props_problem = Http_status of int | No_response | Unexpected_page
type source = Running_model | Configured_model | Serving_endpoint | Not_reported | Props_unavailable of props_problem
type observation = {
  model : string;
  context : int option;
  listed_window : int option;
  source : source;
  tools : bool option;
  supports_image_input : bool option;
}
open Result.Syntax
let fields_of_object = function
  | `Assoc fields when not (List.mem_assoc "error" fields) ->
    let names = List.map fst fields in
    if List.length names = List.length (List.sort_uniq String.compare names)
    then Ok fields else Error Discovery.Invalid_response
  | _ -> Error Discovery.Invalid_response
let object_fields body =
  try fields_of_object (Yojson.Safe.from_string body)
  with Yojson.Json_error _ -> Error Discovery.Invalid_response
let optional_context = function
  | None -> Ok None
  | Some (`Int value) when value > 0 -> Ok (Some value)
  | Some _ -> Error Discovery.Invalid_response
let one_context = function
  | [] -> Ok None | [value] -> Ok (Some value) | _ -> Error Discovery.Invalid_response
let running_context ~model models =
  let* selected = List.fold_left (fun result row ->
    let* selected = result in
    let* fields = fields_of_object row in
    let* name = match List.assoc_opt "name" fields, List.assoc_opt "model" fields with
      | Some (`String name), None | None, Some (`String name) when name <> "" -> Ok name
      | Some (`String name), Some (`String same) when name <> "" && name = same -> Ok name
      | _ -> Error Discovery.Invalid_response in
    if name <> model then Ok selected else
    let* context = optional_context (List.assoc_opt "context_length" fields) in
    Ok (context :: selected)) (Ok []) models in
  match selected with
  | [] -> Ok None | [context] -> Ok context | _ -> Error Discovery.Invalid_response
let configured_context = function
  | None -> Ok None
  | Some (`String parameters) ->
    let lines = String.split_on_char '\n' parameters in
    let* contexts = List.fold_left (fun result line ->
      let* contexts = result in
      let fields = String.map (function '\t' -> ' ' | c -> c) line
        |> String.split_on_char ' ' |> List.filter (fun value -> value <> "") in
      match fields with
      | ["num_ctx"; value] when value <> "" && String.for_all (function '0' .. '9' -> true | _ -> false) value -> (match int_of_string_opt value with
        | Some value when value > 0 -> Ok (value :: contexts) | _ -> Error Discovery.Invalid_response)
      | "num_ctx" :: _ -> Error Discovery.Invalid_response
      | _ -> Ok contexts) (Ok []) lines in
    one_context contexts
  | _ -> Error Discovery.Invalid_response
(* Template capabilities describe how the server prepares a request. They
   can rule out tools, but cannot prove that the model can call one. *)
let tools_with_template ~declared props =
  match List.assoc_opt "chat_template_caps" props with
  | None -> Ok declared
  | Some caps ->
    let* fields = fields_of_object caps in
    match List.assoc_opt "supports_tools" fields with
    | Some (`Bool false) -> Ok (Some false)
    | None | Some (`Bool true) -> Ok declared
    | Some _ -> Error Discovery.Invalid_response

(* /props is optional. Keep the reason when it cannot be read, without
   confusing the model's advertised window with a measured serving window.
   Malformed or conflicting fields on an actual properties object are errors. *)
let properties (served : Discovery.model) response =
  let unavailable problem error =
    match served.context with
    | Some _ -> Ok (None, served.tools, Props_unavailable problem)
    | None -> Error error
  in
  match response with
  | Error (Discovery.Http_error 404) -> Ok (None, served.tools, Not_reported)
  | Error (Discovery.Http_error status as error) -> unavailable (Http_status status) error
  | Error (Discovery.Request_failed as error) -> unavailable No_response error
  | Error (Discovery.(Invalid_connection | Credential_unavailable | Invalid_response
                     | Repeated_page) as error) -> Error error
  | Ok body ->
    match Yojson.Safe.from_string body with
    | `Assoc fields as props when not (List.mem_assoc "error" fields) ->
      let* props = fields_of_object props in
      let* tools = tools_with_template ~declared:served.tools props in
      let* context = match List.assoc_opt "default_generation_settings" props with
      | None -> Ok None
      | Some settings ->
        let* settings = fields_of_object settings in
        optional_context (List.assoc_opt "n_ctx" settings) in
      Ok (context, tools, if context = None then Not_reported else Serving_endpoint)
    | `Assoc _ | `List _ | `Null | `Bool _ | `Float _ | `Int _ | `Intlit _ | `String _ ->
      unavailable Unexpected_page Discovery.Invalid_response
    | exception Yojson.Json_error _ -> unavailable Unexpected_page Discovery.Invalid_response

let observe_with ~get ~post (connection : Discovery.connection) ~model ~load =
  let base = Uri.of_string connection.endpoint in
  let valid = model <> "" && model = String.trim model
    && not (String.exists (function '\000' .. '\031' | '\127' -> true | _ -> false) model)
    && List.mem (Uri.scheme base) [Some "http"; Some "https"]
    && Uri.host base <> None && Uri.userinfo base = None && Uri.query base = [] && Uri.fragment base = None in
  if not valid then Error Discovery.Invalid_connection else
  let base_path = Host_address.trim_trailing_slashes (Uri.path base) in
  let at path = Uri.to_string (Uri.with_path base (base_path ^ path)) in
  match connection.protocol with
  | Discovery.Anthropic | Kimi -> Error Discovery.Invalid_connection
  | Ollama ->
    let body = Yojson.Safe.to_string (`Assoc ["model", `String model]) in
    let* shown = post ~url:(at "/api/show") ~body in
    let* shown = object_fields shown in
    let* tools, supports_image_input = match List.assoc_opt "capabilities" shown with
      | None -> Ok (None, None)
      | Some (`List values) when List.for_all (function `String _ -> true | _ -> false) values ->
        Ok (Some (List.mem (`String "tools") values), Some (List.mem (`String "vision") values))
      | _ -> Error Discovery.Invalid_response in
    let* configured = configured_context (List.assoc_opt "parameters" shown) in
    let* () = if load && tools <> Some false then
      let* loaded = post ~url:(at "/api/generate")
        ~body:(Yojson.Safe.to_string (`Assoc ["model", `String model; "stream", `Bool false])) in
      let* _ = object_fields loaded in Ok () else Ok () in
    let* running = get ~url:(at "/api/ps") in
    let* running = object_fields running in
    let* models = match List.assoc_opt "models" running with
      | Some (`List models) -> Ok models | _ -> Error Discovery.Invalid_response in
    let* running = running_context ~model models in
    let context, source = match running, configured with
      | Some value, _ -> Some value, Running_model
      | None, Some value -> Some value, Configured_model
      | None, None -> None, Not_reported in
    Ok {model; context; listed_window=None; source; tools; supports_image_input}
  | Openai ->
    let* models = Discovery.discover_with ~get connection in
    let selected = List.filter (fun (served : Discovery.model) -> served.id = model) models in
    match models, selected with
    | _, ([] | _ :: _ :: _) -> Error Discovery.Invalid_response
    | ([] | _ :: _ :: _), [served] ->
      (* A router's /props cannot identify which model the settings belong to. *)
      Ok { model; context=None; listed_window=served.context; source=Not_reported; tools=served.tools;
           supports_image_input=served.supports_image_input }
    | [_], [served] ->
      let root = if String.ends_with ~suffix:"/v1" base_path then
        String.sub base_path 0 (String.length base_path - 3) else base_path in
      let* context, tools, source =
        properties served (get ~url:(Uri.to_string (Uri.with_path base (root ^ "/props")))) in
      Ok {model; context; listed_window=served.context; source; tools;
          supports_image_input=served.supports_image_input}
let to_json ~protocol observation =
  let optional f = function None -> `Null | Some value -> f value in
  let source, status = match observation.source with
    | Running_model -> "running_model", []
    | Configured_model -> "configured_model", []
    | Serving_endpoint -> "serving_endpoint", []
    | Not_reported -> "not_reported", []
    | Props_unavailable (Http_status code) -> "props_unavailable", ["props_http_status", `Int code]
    | Props_unavailable No_response -> "props_unavailable", ["props_problem", `String "no_response"]
    | Props_unavailable Unexpected_page -> "props_unavailable", ["props_problem", `String "unexpected_page"] in
  `Assoc (["model", `String observation.model; "protocol", `String protocol;
    "context", optional (fun value -> `Int value) observation.context;
    "listed_window", optional (fun value -> `Int value) observation.listed_window;
    "tools", optional (fun value -> `Bool value) observation.tools;
    "supports_image_input", optional (fun value -> `Bool value) observation.supports_image_input;
    "context_source", `String source] @ status)
let observe ~sw ~net connection ~model ~load =
  let* key = Discovery.resolve_credential connection in
  let* kind, protocol = match connection.protocol with
    | Discovery.Ollama -> Ok (Llm_provider.Provider_config.Ollama, "ollama")
    | Openai -> Ok (Llm_provider.Provider_config.OpenAI_compat, "openai_compatible")
    | Anthropic | Kimi -> Error Discovery.Invalid_connection in
  let headers = Llm_provider.Provider_config.auth_headers_for_kind_and_key
    ~kind ~api_key:(Llm_provider.Secret.header_value key) in
  let result = function
    | Error _ -> Error Discovery.Request_failed
    | Ok (response : Llm_provider.Http_client.raw_sync_response)
        when response.status >= 200 && response.status < 300 -> Ok response.body
    | Ok response -> Error (Discovery.Http_error response.status) in
  let clock = Eio_context.get_clock_opt () in
  let get_timeout_s = Option.map (fun _ -> 15.0) clock in
  let post_timeout_s = Option.map (fun _ -> if load then 60.0 else 15.0) clock in
  let get ~url = Llm_provider.Http_client.get_sync ?clock ?timeout_s:get_timeout_s ~sw ~net ~url ~headers () |> result in
  let post ~url ~body = Llm_provider.Http_client.post_sync ?clock ?timeout_s:post_timeout_s ~sw ~net ~url
    ~headers:(("Content-Type", "application/json") :: headers) ~body () |> result in
  observe_with ~get ~post connection ~model ~load |> Result.map (to_json ~protocol)
