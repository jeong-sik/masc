type choice =
  | Ollama
  | Llama_cpp
  | Vllm
  | Openai_compatible
  | Messages
  | Gemini
  | Vertex_gemini
  | Claude_code
  | Codex
  | Mistral_vibe
  | Kimi_acp
  | Antigravity_acp
type http_kind = Openai_compat | Anthropic | Kimi | Glm | Ollama_kind | Gemini_kind
type credential = Env_reference of string | File_reference of string
type transport =
  | Http of {endpoint:string; credential:credential option;
      kind:http_kind; request_path:string option}
  | Client of {command:string; oauth:string option; account_home:string option}
type named_origin = Existing_named_provider | New_named_provider
module Catalog_binding = Agent_core.Provider_runtime_binding
type named_provider = {declarations:Llm_provider.Catalog_snapshot.t; id:string; display_name:string; model_key:string; origin:named_origin;
  wizard_default:bool option}
type t = {choice:choice; model:string; context:int; tools:bool; streaming:bool;
  supports_image_input:bool option;
  reasoning_effort:Llm_provider.Reasoning_effort.t option;
  transport:transport; canonical_spec:string; declared_provider_id:string option; requested_provider_id:string option;
  named_provider:named_provider option}
type error = Invalid_spec of string
let error_message (Invalid_spec field) = "Invalid runtime setup specification: " ^ field
open Result.Syntax
let invalid field = Error (Invalid_spec field)
let choice_name = function Ollama -> "ollama" | Llama_cpp -> "llama_cpp" | Vllm -> "vllm"
  | Openai_compatible -> "openai_compatible" | Messages -> "messages" | Gemini -> "gemini"
  | Vertex_gemini -> "vertex_gemini" | Claude_code -> "claude_code"
  | Codex -> "codex" | Mistral_vibe -> "mistral_vibe"
  | Kimi_acp -> "kimi_acp" | Antigravity_acp -> "antigravity_acp"
let protocol = function Ollama -> "ollama-http" | Messages -> "messages-http"
  | Gemini -> "gemini-http" | Vertex_gemini -> "vertex-gemini"
  | Claude_code -> "claude-code" | Codex -> "codex-app-server"
  | Mistral_vibe | Kimi_acp | Antigravity_acp -> "acp"
  | Llama_cpp | Vllm | Openai_compatible -> "openai-compatible-http"
let http = function
  | Ollama | Llama_cpp | Vllm | Openai_compatible | Messages | Gemini | Vertex_gemini -> true
  | Claude_code | Codex | Mistral_vibe | Kimi_acp | Antigravity_acp -> false
(* Product choices currently supported by the installer. The runtime
   accepts additional ACP drivers edited directly in runtime.toml. *)
let acp_choices : (choice * Runtime_acp_client.driver) list =
  [ Mistral_vibe, Mistral_vibe; Kimi_acp, Kimi_code; Antigravity_acp, Antigravity ]

let official_client : choice -> Runtime_official_cli_install.client option = function
  | Claude_code -> Some Claude
  | Codex -> Some Codex
  | (Mistral_vibe | Kimi_acp | Antigravity_acp) as choice ->
    Option.map Runtime_acp_client.install_client_of_driver (List.assoc_opt choice acp_choices)
  | Ollama | Llama_cpp | Vllm | Openai_compatible | Messages | Gemini | Vertex_gemini -> None
let choice_of_provider (provider : Runtime_schema.provider) =
  let candidate =
    match provider.api_format with
    | Runtime_schema.Chat_completions_api -> Some Openai_compatible
    | Runtime_schema.Messages_api -> Some Messages
    | Runtime_schema.Ollama_api -> Some Ollama
    | Runtime_schema.Gemini_api -> Some Gemini
    | Runtime_schema.Vertex_gemini_api -> Some Vertex_gemini
    | Runtime_schema.Codex_app_server_runtime -> Some Codex
    | Runtime_schema.Claude_code_runtime -> Some Claude_code
    | Runtime_schema.Acp_runtime ->
      Option.bind provider.acp (fun acp ->
        List.find_map
          (fun (choice, driver) ->
             if Runtime_acp_client.equal_driver driver acp.Runtime_schema.driver
             then Some choice else None)
          acp_choices)
  in
  match candidate with
  | None -> None
  | Some choice ->
    (match provider.transport, http choice with
     | Runtime_schema.Http _, true | Runtime_schema.Cli _, false -> Some choice
     | Runtime_schema.Http _, false | Runtime_schema.Cli _, true -> None)
let safe_text value = value <> "" && String.trim value = value
  && not (String.exists (function '\000'..'\031' | '\127' -> true | _ -> false) value)
let required fields key = match List.assoc_opt key fields with
  | Some (`String value) when safe_text value -> Ok value | _ -> invalid key
let optional fields key = match List.assoc_opt key fields with
  | None | Some (`String "") -> Ok None
  | Some (`String value) when safe_text value -> Ok (Some value)
  | _ -> invalid key
let bool fields key = match List.assoc_opt key fields with Some (`Bool value) -> Ok value | _ -> invalid key
let env_name value =
  let first = function 'A'..'Z' | 'a'..'z' | '_' -> true | _ -> false in
  let rest c = first c || (c >= '0' && c <= '9') in
  String.length value > 0 && first value.[0] && String.for_all rest value
let valid_endpoint value =
  try
    let uri = Uri.of_string value in
    List.mem (Uri.scheme uri) [Some "http";Some "https"] && Uri.host uri <> None
    && Uri.userinfo uri = None && Uri.query uri = [] && Uri.fragment uri = None
    && (match Uri.port uri with None -> true | Some port -> port >= 1 && port <= 65535)
  with Invalid_argument _ -> false
(* A trailing slash, dot or parent requires a directory. Reject it before
   removing interior separators and dots. Keep a leading // and every
   interior parent component: no filesystem lookups or symlink guessing. *)
let reference_path path =
  if Filename.is_relative path || String.ends_with ~suffix:"/" path
     || List.mem (Filename.basename path) [ "."; ".." ]
  then None
  else
    let prefix =
      if String.starts_with ~prefix:"//" path && not (String.starts_with ~prefix:"///" path)
      then "//" else "/"
    in
    let parts = String.split_on_char '/' path |> List.filter (fun p -> p <> "" && p <> ".") in
    Some (prefix ^ String.concat "/" parts)

let same_reference left right =
  match reference_path left, reference_path right with
  | Some a, Some b -> String.equal a b
  | None, _ | Some _, None -> false

let supports_official_login ~credentials choice =
  match official_client choice, credentials with
  | None, _ -> false
  | Some _, None -> true
  | Some client, Some (Runtime_schema.File path) ->
    client = Runtime_official_cli_install.Antigravity
    && (match Sys.getenv_opt "HOME" with
        | None -> false
        | Some home -> same_reference path (Runtime_acp_profile.antigravity_host_credential ~home))
  | Some _, Some (Runtime_schema.Env _ | Runtime_schema.Inline _) -> false

(* The operator's endpoint is one AGENT_CORE has no provider row for, so the
   deployment has to name the dialect itself; [protocol] only names the request
   shape. Same spellings as the catalog's own [kind]. *)
let wire_kind_name = function
  | Openai_compat -> "openai_compat"
  | Anthropic -> "anthropic"
  | Kimi -> "kimi"
  | Glm -> "glm"
  | Ollama_kind -> "ollama"
  | Gemini_kind -> "gemini"

let schema_kind = function
  | Openai_compat -> Runtime_schema.OpenAI_compat | Anthropic -> Anthropic
  | Kimi -> Kimi | Glm -> Glm | Ollama_kind -> Ollama | Gemini_kind -> Gemini
let http_kind_of_catalog = function
  | Llm_provider.Provider_kind.OpenAI_compat -> Some Openai_compat
  | Anthropic -> Some Anthropic | Kimi -> Some Kimi
  | Glm -> Some Glm | Ollama -> Some Ollama_kind
  | Gemini -> Some Gemini_kind
let effective_path ~endpoint ~kind request_path =
  let kind = schema_kind kind in
  match request_path with
  | None -> Runtime_adapter.default_http_request_path ~kind ~base_url:endpoint
  | Some request_path -> Runtime_adapter.normalize_http_request_path ~kind ~base_url:endpoint ~request_path

(* Identity comes from the parsed connection, not from the text that produced
   it. Hashing the raw field bag made a field left out and the same field
   written with its default two different connections, and the inventory fills
   [provider_kind] on every round trip -- so adding an endpoint and
   reconfiguring it answered with two ids for one endpoint, and the second
   arrived as a duplicate row beside a stale one.

   Destructured exhaustively with warning 9 forced on, because the failure in
   the other direction is worse: a field added to [t] and forgotten here would
   give two different connections one id, and an overwritten row is invisible
   where a duplicate row is not. *)
let[@warning "+9"] transport_json transport =
  let credential_json = function
    | None -> `Null
    | Some (Env_reference name) -> `List [`String "env"; `String name]
    | Some (File_reference path) -> `List [`String "file"; `String path] in
  (* Destructured, not field-accessed: warning 9 fires on a record pattern and
     says nothing about [h.endpoint], so a fourth field on either constructor
     would drop out of the identity the same way a seventh on [t] would. *)
  match transport with
    | Http {endpoint; kind; credential; request_path} ->
      ["endpoint",`String endpoint; "kind",`String (wire_kind_name kind);
              "credential", credential_json credential]
      @ (match request_path with None -> [] | Some path -> ["request_path", `String path])
      |> fun fields -> `Assoc fields
    | Client {command; oauth; account_home} ->
      ["command",`String command;
              "oauth",(match oauth with None -> `Null | Some path -> `String path)]
      @ (match account_home with None -> [] | Some home -> ["account_home", `String home])
      |> fun fields -> `Assoc fields

let[@warning "+9"] canonical_spec_of
      ({ choice; model; context; tools; streaming; supports_image_input; reasoning_effort; transport;
         canonical_spec = _; declared_provider_id = _; requested_provider_id = _;
         named_provider } : t)
  =
  Yojson.Safe.to_string (`Assoc ([
    "choice",`String (choice_name choice); "model",`String model;
    "max_context",`Int context; "tools",`Bool tools; "streaming",`Bool streaming;
    "transport", transport_json transport]
    @ (match supports_image_input with None -> [] | Some value -> ["supports_image_input", `Bool value])
    @ (match named_provider with
       | Some named -> ["provider_id", `String named.id;
           "model_key", `String named.model_key;
           "reasoning_effort", (match reasoning_effort with None -> `Null
             | Some effort -> `String (Llm_provider.Reasoning_effort.to_string effort))]
       | None ->
           (match reasoning_effort with
            | None -> []
            | Some effort ->
              ["reasoning_effort", `String (Llm_provider.Reasoning_effort.to_string effort)]))))

let of_json ?home_dir ?declarations = function
  | `Assoc fields when List.length fields = List.length (List.sort_uniq String.compare (List.map fst fields)) ->
    let* name = required fields "choice" in
    let* choice = match name with
      | "ollama" -> Ok Ollama | "llama_cpp" -> Ok Llama_cpp | "vllm" -> Ok Vllm
      | "openai_compatible" -> Ok Openai_compatible | "messages" -> Ok Messages
      | "gemini" -> Ok Gemini | "vertex_gemini" -> Ok Vertex_gemini
      | "claude_code" -> Ok Claude_code | "codex" -> Ok Codex
      | "mistral_vibe" -> Ok Mistral_vibe | "kimi_acp" -> Ok Kimi_acp
      | "antigravity_acp" -> Ok Antigravity_acp
      | _ -> invalid "choice" in
    let named = List.mem_assoc "provider_id" fields in
    let allowed = ["choice";"model";"max_context";"tools";"streaming";"supports_image_input";"existing_provider_id"]
      @ (if named && http choice then ["provider_id";"provider_display_name";"model_key";
          "provider_declared";"reasoning_effort";"wizard_default"] else [])
      @ (if http choice then ["endpoint";"api_key_env";"credential_file";"provider_kind";"request_path"] else ["command"])
      @ (match choice with
        | Claude_code | Codex -> ["account_home"; "reasoning_effort"]
        | Ollama | Llama_cpp | Vllm | Openai_compatible | Messages | Gemini | Vertex_gemini
        | Mistral_vibe | Kimi_acp | Antigravity_acp -> [])
      @ (match choice with
        | Antigravity_acp -> ["credential_file"]
        | Mistral_vibe | Kimi_acp
        | Ollama | Llama_cpp | Vllm | Openai_compatible | Messages | Gemini | Vertex_gemini
        | Claude_code | Codex -> []) in
    let* () = if List.for_all (fun (key,_) -> List.mem key allowed) fields then Ok () else invalid "unexpected fields" in
    let* reasoning_effort = match List.assoc_opt "reasoning_effort" fields with
      | None | Some `Null -> Ok None
      | Some (`String value) -> (match Llm_provider.Reasoning_effort.of_string value with
          | Some effort -> Ok (Some effort) | None -> invalid "reasoning_effort")
      | Some _ -> invalid "reasoning_effort" in
    let* named_provider = if not named then Ok None else (
      let* () = if List.mem_assoc "existing_provider_id" fields then invalid "provider selection" else Ok () in
      let* id = required fields "provider_id" in
      (* Account matching is exact, while binding lookup is case-insensitive
         and alias-aware. Resolve the typed id to its canonical binding id so
         a differently-cased or aliased spelling cannot save a second
         [provider.model] section next to the existing account. *)
      let declarations = match declarations with
        | Some snapshot -> snapshot
        | None -> Llm_provider.Catalog_snapshot.current ()
      in
      let id = match Catalog_binding.find_in_declarations declarations id with
        | Some binding -> binding.id
        | None -> id in
      let* display_name = required fields "provider_display_name" in
      let* model_key = required fields "model_key" in
      let* declared = bool fields "provider_declared" in
      let* wizard_default = match List.assoc_opt "wizard_default" fields with
        | None -> Ok None | Some (`Bool value) -> Ok (Some value)
        | Some _ -> invalid "wizard_default" in
      Ok (Some {declarations;id;display_name;model_key;wizard_default;
        origin=(if declared then Existing_named_provider else New_named_provider)})) in
    let* requested_provider_id = optional fields "existing_provider_id" in
    let* model = required fields "model" in
    let* context = match List.assoc_opt "max_context" fields with Some (`Int value) when value > 0 -> Ok value | _ -> invalid "max_context" in
    let* tools = bool fields "tools" in let* streaming = bool fields "streaming" in
    let* supports_image_input = match List.assoc_opt "supports_image_input" fields with
      | None -> Ok None
      | Some (`Bool value) -> Ok (Some value)
      | _ -> invalid "supports_image_input" in
    let* transport = if http choice then (
      let* endpoint = required fields "endpoint" in
      let* () = if valid_endpoint endpoint then Ok () else invalid "endpoint" in
      let* env = optional fields "api_key_env" in
      let* file = if List.mem_assoc "credential_file" fields then required fields "credential_file" |> Result.map Option.some else Ok None in
      let* credential = match file,env with
        | Some path,None ->
          (match reference_path path with
           | Some path -> Ok (Some (File_reference path))
           | None -> invalid "credential reference")
        | None,Some name when env_name name -> Ok (Some (Env_reference name))
        | None,None -> Ok None | _ -> invalid "credential reference" in
      let* kind = optional fields "provider_kind" in
      let* kind = match kind,named_provider with
        | Some _,_ | None,None -> Ok kind
        | None,Some named ->
          (match Catalog_binding.find_in_declarations named.declarations named.id with
           | Some provider -> (match http_kind_of_catalog provider.kind with
               | Some kind -> Ok (Some (wire_kind_name kind))
               | None -> invalid "provider_kind")
           | None -> Ok None) in
      let* kind = match choice,kind with
        | Ollama,(None | Some "ollama") -> Ok Ollama_kind
        | (Gemini | Vertex_gemini),(None | Some "gemini") -> Ok Gemini_kind
        | Messages,Some "anthropic" -> Ok Anthropic | Messages,Some "kimi" -> Ok Kimi
        | (Llama_cpp | Vllm | Openai_compatible),(None | Some "openai_compat") -> Ok Openai_compat
        | (Llama_cpp | Vllm | Openai_compatible),Some "glm" -> Ok Glm
        | (Ollama | Llama_cpp | Vllm | Openai_compatible | Messages | Gemini | Vertex_gemini
          | Claude_code | Codex | Mistral_vibe | Kimi_acp | Antigravity_acp), _ ->
          invalid "provider_kind" in
      let* request_path = match List.assoc_opt "request_path" fields with
        | None -> Ok None
        | Some (`String value) when safe_text value ->
          let uri = Uri.of_string value in
          if value.[0] = '/' && Uri.scheme uri = None && Uri.host uri = None
             && Uri.query uri = [] && Uri.fragment uri = None
             && not (String.contains value ' ')
          then
            let path = effective_path ~endpoint ~kind (Some value) in
            if Llm_provider.Provider_config.request_path_targets_responses_api path
               && kind <> Openai_compat then invalid "request_path dialect"
            else Ok (if path = effective_path ~endpoint ~kind None then None else Some path)
          else invalid "request_path"
        | Some _ -> invalid "request_path" in
      Ok (Http {endpoint;credential;kind;request_path}))
    else (
      let* command = if List.mem_assoc "command" fields then required fields "command"
        else (match official_client choice with
          | Some client -> Ok (Runtime_official_cli_install.name client)
          | None -> invalid "command") in
      let* account_home =
        if List.mem_assoc "account_home" fields
        then required fields "account_home" |> Result.map Option.some
        else Ok None in
      let* account_home = match account_home,choice with
        | (None, Ollama) | (None, Llama_cpp) | (None, Vllm) | (None, Openai_compatible)
        | (None, Messages) | (None, Gemini) | (None, Vertex_gemini)
        | (None, Claude_code) | (None, Codex)
        | (None, Mistral_vibe) | (None, Kimi_acp) | (None, Antigravity_acp) -> Ok None
        | Some raw_home, (Claude_code | Codex) ->
          (match Runtime_account_home.of_string_under ~home:home_dir raw_home with
           | Ok expanded -> Ok (Some expanded)
           | Error _ -> invalid "account_home")
        | Some _, (Ollama | Llama_cpp | Vllm | Openai_compatible | Messages | Gemini | Vertex_gemini
                  | Mistral_vibe | Kimi_acp | Antigravity_acp) ->
          invalid "account_home" in
      let* oauth = match choice with
        | Antigravity_acp ->
          let* oauth =
            if List.mem_assoc "credential_file" fields then
              let* path = required fields "credential_file" in
              let path = match home_dir with
                | Some home when String.starts_with ~prefix:"~/" path -> Filename.concat home (String.sub path 2 (String.length path - 2))
                | Some _ | None -> path in
              (match reference_path path with
               | Some _ as path -> Ok path
               | None -> invalid "credential_file")
            else Ok None
          in
          Ok oauth
        | Mistral_vibe | Kimi_acp -> Ok None
        | Ollama | Llama_cpp | Vllm | Openai_compatible | Messages | Gemini | Vertex_gemini
        | Claude_code | Codex ->
          Ok None in
      Ok (Client {command;oauth;account_home})) in
    let parsed = {choice;model;context;tools;streaming;supports_image_input;reasoning_effort;transport;
      canonical_spec="";declared_provider_id=None;requested_provider_id;named_provider} in
    Ok {parsed with canonical_spec = canonical_spec_of parsed}
  | _ -> invalid "object or duplicate fields"
(* Mirrors the loader's rule: a protocol that already determines the dialect
   refuses a restated one rather than ignoring it, so the wizard writes [kind]
   only where it will be read. Listed per choice so a new transport has to
   decide rather than inherit a catch-all. *)
let protocol_fixes_dialect = function
  | Ollama | Gemini | Vertex_gemini -> true
  | Llama_cpp | Vllm | Openai_compatible | Messages -> false
  | Claude_code | Codex | Mistral_vibe | Kimi_acp | Antigravity_acp -> true

let quoted value = Yojson.Safe.to_string (`String value)
let table ?(array=false) path fields =
  "\n" ^ (if array then "[[" else "[") ^ String.concat "." (List.map quoted path)
  ^ (if array then "]]\n" else "]\n")
  ^ String.concat "" (List.map (fun (key,value) -> quoted key ^ " = " ^ Yojson.Safe.to_string value ^ "\n") fields)
type rendered = {runtime_id:string;model_key:string;runtime_toml:string}
(* [--setup-lanes] points the exact-output lanes at the connection set up here
   when it is an HTTP one. An exact slot whose provider declares no
   [exact-body-timeout-s] is left out at boot and cannot be added by a save
   (rule 3, #38779), so the connection declares one. The wizard has no
   measurement of the operator's endpoint to size it from, so it writes the
   value the seed runtime.toml gives its own exact-slot providers; the
   operator narrows it in the file. *)
let setup_exact_body_timeout_s = 1200.0
(* The provider identifies a connection/account; the model identifies a full
   declaration, including its context window. Adding a model or a window on
   the same account therefore adds a binding under the same provider. A model
   name keeps the characters a model id admits; any other character (a UTF-8
   sequence, not a byte) becomes one '-'. *)
let answers_hash_length = 8
let answers_hash answers =
  String.sub Agent_core_sha256.(to_hex (digest_string answers)) 0 answers_hash_length
let provider_id spec =
  match spec.declared_provider_id, spec.named_provider with
  | Some id,_ -> id
  | None,Some named -> named.id
  | None,None ->
    let identity = Yojson.Safe.to_string (`Assoc [
      "choice", `String (choice_name spec.choice);
      "transport", transport_json spec.transport]) in
    choice_name spec.choice ^ "_" ^ answers_hash identity
let account_home_matches choice left right =
  let effective = match choice with
    | Claude_code -> (fun declaration ->
      Runtime_official_account.resolve_home ~client:Claude_code ~declaration
      |> Result.to_option)
    | Codex -> (fun declaration ->
      Runtime_official_account.resolve_home ~client:Codex ~declaration
      |> Result.to_option)
    | Ollama | Llama_cpp | Vllm | Openai_compatible | Messages | Gemini | Vertex_gemini
    | Mistral_vibe | Kimi_acp | Antigravity_acp -> Fun.id in
  effective left = effective right
let same_connection left right =
  protocol left.choice=protocol right.choice
  && match left.transport,right.transport with
    | Http a,Http b -> a.endpoint=b.endpoint && a.kind=b.kind && a.credential=b.credential
      && effective_path ~endpoint:a.endpoint ~kind:a.kind a.request_path
         = effective_path ~endpoint:b.endpoint ~kind:b.kind b.request_path
    | Client a,Client b -> a.command=b.command && a.oauth=b.oauth
      && account_home_matches left.choice a.account_home b.account_home
    | Http _,Client _ | Client _,Http _ -> false
let same_selection left right =
  let same_named_selection left right =
    match left, right with
    | None, None -> true
    | Some a, Some b ->
      a.id=b.id && a.display_name=b.display_name && a.model_key=b.model_key
      && a.wizard_default=b.wizard_default
    | None, Some _ | Some _, None -> false
  in
  left.canonical_spec=right.canonical_spec
  && left.reasoning_effort=right.reasoning_effort
  && same_named_selection left.named_provider right.named_provider
let connection_matches spec (provider : Runtime_schema.provider) =
  let credential_matches expected = match expected, provider.credentials with
    | None, None -> true
    | Some (Env_reference name), Some (Runtime_schema.Env configured) -> name=configured
    | Some (File_reference path), Some (Runtime_schema.File configured) -> same_reference path configured
    | None, Some (Runtime_schema.Env _ | Runtime_schema.File _ | Runtime_schema.Inline _)
    | Some (Env_reference _), (None | Some (Runtime_schema.File _ | Runtime_schema.Inline _))
    | Some (File_reference _), (None | Some (Runtime_schema.Env _ | Runtime_schema.Inline _))
      -> false in
  let connection_matches = match spec.transport, provider.transport with
    | Client client, Runtime_schema.Cli command ->
      client.command=command && account_home_matches spec.choice client.account_home provider.account_home
      && credential_matches (Option.map (fun path -> File_reference path) client.oauth)
      && choice_of_provider provider = Some spec.choice
    | Http connection, Runtime_schema.Http endpoint ->
      let kind = schema_kind connection.kind in
      connection.endpoint=endpoint && credential_matches connection.credential
      && (match Runtime_adapter.http_protocol_metadata
                  ?declarations:(Option.map (fun named -> named.declarations) spec.named_provider)
                  provider with
          | Ok (configured, path) -> configured=kind
            && path=effective_path ~endpoint ~kind:connection.kind connection.request_path
          | Error _ -> false)
    | Client _, Runtime_schema.Http _ | Http _, Runtime_schema.Cli _ -> false in
  provider.protocol=protocol spec.choice && connection_matches
let reuse_refusal (provider : Runtime_schema.provider) =
  if provider.enabled then "provider connection changed" else "provider is disabled"
let for_provider spec (provider : Runtime_schema.provider) =
  if provider.enabled && connection_matches spec provider
  then
    let named_provider = match spec.named_provider with
      | Some named -> Some {named with origin=Existing_named_provider}
      | None -> None in
    Some {spec with declared_provider_id=Some provider.id; named_provider}
  else None
let resolve_provider spec providers =
  let* () = match spec.named_provider with
    | None -> Ok ()
    | Some named ->
      (match Llm_provider.Catalog_snapshot.model_catalog_for_provider
               named.declarations (Llm_provider.Model_catalog.Declared_provider named.id),
             Llm_provider.Model_identifiers.Model_id.of_string spec.model with
       | Some catalog,Ok model_id ->
         (match Llm_provider.Model_catalog.lookup_model_for_provider catalog
             ~provider:(Llm_provider.Model_catalog.Declared_provider named.id) ~model_id with
          | Some _ -> Ok () | None -> invalid "named model is not in the provider catalog")
       | None,_ | Some _,Error _ -> invalid "named model is not in the provider catalog") in
  let selected = match spec.declared_provider_id with
    | Some _ as selected -> selected
    | None -> (match spec.named_provider with Some named -> Some named.id
        | None -> spec.requested_provider_id) in
  match selected with
  | Some id ->
    (match List.find_opt (fun (p:Runtime_schema.provider) -> p.id=id) providers with
     | Some provider -> (match for_provider spec provider with
         | Some bound -> Ok bound | None -> invalid (reuse_refusal provider))
     | None ->
       (match spec.named_provider with
        | Some {origin=New_named_provider;id;declarations;_} ->
          (match spec.transport,Catalog_binding.find_in_declarations declarations id with
           | Http connection,Some provider ->
             let kind = schema_kind connection.kind in
             let expected_path = Runtime_adapter.normalize_http_request_path
               ~kind:provider.kind ~base_url:provider.base_url ~request_path:provider.request_path in
             if provider.kind=kind && provider.base_url=connection.endpoint
                && expected_path=effective_path ~endpoint:connection.endpoint ~kind:connection.kind connection.request_path
             then Ok spec else invalid "catalog provider connection changed"
           | Client _,_ | Http _,None -> invalid "named provider is not in the catalog")
        | Some {origin=Existing_named_provider;_} | None -> invalid "selected provider is absent"))
  | None ->
    let matches = List.filter (connection_matches spec) providers in
    let enabled = List.filter (fun (provider : Runtime_schema.provider) -> provider.enabled) matches in
    let generated = provider_id spec in
    let enabled = match List.find_opt (fun (p:Runtime_schema.provider) -> p.id=generated) enabled with
      | Some provider -> [provider] | None -> enabled in
    (match enabled, matches with
     | [provider], _ -> Ok {spec with declared_provider_id=Some provider.id}
     | [], provider :: _ -> invalid (reuse_refusal provider)
     | _ :: _ :: _, _ -> invalid "matching providers are ambiguous"
     | [], [] ->
       if List.exists (fun (p:Runtime_schema.provider) -> p.id=generated) providers
       then invalid "generated provider identity is already declared" else Ok spec)
let model_id_character decoded =
  let c = Uchar.utf_decode_uchar decoded in
  if Uchar.is_char c then
    match Uchar.to_char c with
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '.' | '_' | '-' as kept -> kept
    | _ -> '-'
  else '-'
let model_id_text model =
  let text = Buffer.create (String.length model) in
  let rec copy index =
    if index < String.length model then begin
      let decoded = String.get_utf_8_uchar model index in
      Buffer.add_char text (model_id_character decoded);
      copy (index + Uchar.utf_decode_length decoded)
    end in
  copy 0;
  Buffer.contents text
let[@warning "+9"] model_hash_input
    ({ choice = _
     ; model
     ; context
     ; tools
     ; streaming
     ; supports_image_input
     ; reasoning_effort
     ; transport = _
     ; canonical_spec = _
     ; declared_provider_id = _
     ; requested_provider_id = _
     ; named_provider = _
     } : t)
  =
  Yojson.Safe.to_string
    (`List
       [ `String "model-v1"
       ; `String model
       ; `Int context
       ; `Bool tools
       ; `Bool streaming
       ; Option.fold ~none:`Null
           ~some:(fun effort -> `String (Llm_provider.Reasoning_effort.to_string effort))
           reasoning_effort
       ; Option.fold ~none:`Null ~some:(fun value -> `Bool value) supports_image_input
       ])

let[@warning "+9"] same_model_declaration
    ({ choice = _
     ; model = model_a
     ; context = context_a
     ; tools = tools_a
     ; streaming = streaming_a
     ; supports_image_input = image_a
     ; reasoning_effort = effort_a
     ; transport = _
     ; canonical_spec = _
     ; declared_provider_id = _
     ; requested_provider_id = _
     ; named_provider = named_a
     } : t)
    ({ choice = _
     ; model = model_b
     ; context = context_b
     ; tools = tools_b
     ; streaming = streaming_b
     ; supports_image_input = image_b
     ; reasoning_effort = effort_b
     ; transport = _
     ; canonical_spec = _
     ; declared_provider_id = _
     ; requested_provider_id = _
     ; named_provider = named_b
     } : t)
  =
  let a_is_named = Option.is_some named_a in
  let b_is_named = Option.is_some named_b in
  String.equal model_a model_b
  && Bool.equal tools_a tools_b
  && Bool.equal streaming_a streaming_b
  && Option.equal Bool.equal image_a image_b
  && Option.equal Llm_provider.Reasoning_effort.equal effort_a effort_b
  && Bool.equal a_is_named b_is_named
  && (a_is_named || Int.equal context_a context_b)

let expected_capabilities spec =
  match spec.named_provider, spec.supports_image_input with
  | Some _, None -> None
  | Some _, Some _ ->
    Some
      { Runtime_schema.model_capabilities_default with
        supports_image_input = spec.supports_image_input
      }
  | None, _ ->
    Some
      { Runtime_schema.model_capabilities_default with
        reasoning_streaming_format = Some Runtime_schema.No_reasoning_streaming
      ; supports_image_input = spec.supports_image_input
      }

let[@warning "+9"] model_matches_spec
    ({ choice = _
     ; model = spec_model
     ; context
     ; tools
     ; streaming = spec_streaming
     ; supports_image_input = _
     ; reasoning_effort = spec_reasoning_effort
     ; transport = _
     ; canonical_spec = _
     ; declared_provider_id = _
     ; requested_provider_id = _
     ; named_provider
     } as spec : t)
    ({ Runtime_schema.id
     ; table_id
     ; api_name
     ; tools_support
     ; max_context
     ; thinking_support
     ; preserve_thinking
     ; streaming
     ; temperature
     ; top_p
     ; top_k
     ; min_p
     ; reasoning_uncontrolled
     ; reasoning_effort
     ; context_rollover_threshold
     ; tail_window_messages
     ; compaction_keep_ratio
     ; agent_compaction_threshold
     ; explicit_context_cache_ttl_s
     ; capabilities
     } : Runtime_schema.model_spec)
  =
  let expected_thinking =
    Option.map
      (fun effort -> not (Llm_provider.Reasoning_effort.equal effort None_))
      spec_reasoning_effort
  in
  let expected_max_context =
    match named_provider with
    | None -> Some context
    | Some _ -> None
  in
  String.equal table_id id
  && String.equal api_name spec_model
  && Bool.equal tools_support tools
  && Bool.equal streaming spec_streaming
  && Option.equal Int.equal max_context expected_max_context
  && Option.equal Bool.equal thinking_support expected_thinking
  && Option.equal Llm_provider.Reasoning_effort.equal reasoning_effort spec_reasoning_effort
  && Option.is_none preserve_thinking
  && Option.is_none temperature
  && Option.is_none top_p
  && Option.is_none top_k
  && Option.is_none min_p
  && not reasoning_uncontrolled
  && Option.is_none context_rollover_threshold
  && Option.is_none tail_window_messages
  && Option.is_none compaction_keep_ratio
  && Option.is_none agent_compaction_threshold
  && Option.is_none explicit_context_cache_ttl_s
  && Option.equal Runtime_schema.equal_model_capabilities capabilities (expected_capabilities spec)

let render ?include_provider ?(include_model=true) ?wizard_default spec =
  let include_provider = match include_provider,spec.named_provider with
    | Some value,_ -> value | None,Some {origin=Existing_named_provider;_} -> false
    | None,(None | Some {origin=New_named_provider;_}) -> true in
  let wizard_default = match wizard_default,spec.named_provider with
    | Some value,_ -> value | None,None -> true
    | None,Some named -> Option.value named.wizard_default ~default:false in
  let provider = provider_id spec in
  let model_stem = match spec.reasoning_effort with
    | None -> model_id_text spec.model
    | Some effort ->
      model_id_text spec.model ^ "-" ^ Llm_provider.Reasoning_effort.to_string effort in
  (* Content-address generated model tables by model declaration alone (never
     by provider/account_home) so multiple accounts running the same model
     share one [models.<model_key>] table instead of duplicating per account. *)
  let model_key = match spec.named_provider with
    | None -> model_stem ^ "_" ^ answers_hash (model_hash_input spec)
    | Some named -> provider ^ "-" ^ named.model_key in
  let runtime_id = Runtime_binding_key.make ~provider_id:provider ~model_id:model_key in
  let display_name = match spec.named_provider with None -> provider | Some named -> named.display_name in
  let fields = ["display-name",`String display_name;"protocol",`String (protocol spec.choice)] in
  let transport_fields,credential = match spec.transport with
    | Http h ->
      (if protocol_fixes_dialect spec.choice || Option.is_some spec.named_provider then [] else ["kind",`String (wire_kind_name h.kind)])
      @ (match h.request_path with None -> [] | Some path -> ["request-path", `String path])
      @ ["endpoint",`String h.endpoint;
         Runtime_schema.exact_body_timeout_s_key,`Float setup_exact_body_timeout_s],h.credential
    | Client c ->
      let acp_fields =
        match List.assoc_opt spec.choice acp_choices with
        | None -> []
        | Some driver ->
          let profile = Runtime_acp_client.profile_of_driver driver in
          let arguments = match profile.default_args with
            | [] -> []
            | args -> ["args", `List (List.map (fun arg -> `String arg) args)]
          in
          let credentials = match driver with
            | Runtime_acp_client.Mistral_vibe ->
              ["strip-env", `List [`String Runtime_acp_profile.mistral_key_env]]
            | Kimi_code | Antigravity | Muse_code | Grok_build -> []
          in
          ("driver", `String (Runtime_acp_client.driver_to_string driver))
          :: arguments @ credentials
      in
      ["command",`String c.command]
      @ acp_fields
      @ (match c.account_home with None -> [] | Some home -> ["account-home", `String home]),
      Option.map (fun path -> File_reference path) c.oauth in
  let runtime = table [Runtime_toml_namespace.(key Providers);provider] (fields @ transport_fields) in
  let runtime = runtime ^ (if http spec.choice then table [Runtime_toml_namespace.(key Providers);provider;"healthcheck"]
      ["path",`String (if spec.choice=Ollama then "/api/tags" else "/models")] else "") in
  let runtime = runtime ^ (match credential with
    | Some (File_reference path) -> table [Runtime_toml_namespace.(key Providers);provider;"credentials"] ["type",`String "file";"path",`String path]
    | Some (Env_reference name) -> table [Runtime_toml_namespace.(key Providers);provider;"credentials"] ["type",`String "env";"key",`String name]
    | None -> "") in
  let reasoning = match spec.reasoning_effort with
    | Some effort ->
      [ "thinking-support", `Bool (not (Llm_provider.Reasoning_effort.equal effort None_));
        "reasoning-effort",`String (Llm_provider.Reasoning_effort.to_string effort)]
    | None -> [] in
  let model_fields = ["api-name",`String spec.model;"tools-support",`Bool spec.tools;"streaming",`Bool spec.streaming]
    @ (match spec.named_provider with
       | None -> [Runtime_number_key.(name Max_context),`Int spec.context]
       | Some _ -> []) @ reasoning in
  let image_fields = match spec.supports_image_input with None -> [] | Some value -> ["supports-image-input", `Bool value] in
  let capabilities = (match spec.named_provider with None -> ["reasoning-streaming-format",`String "none"] | Some _ -> []) @ image_fields in
  let model_section =
    if not include_model then ""
    else
      table [Runtime_toml_namespace.(key Models);model_key] model_fields
      (* Setup declares model capabilities explicitly, including on connections
         with generated provider IDs that no catalog entry can name. Discovery
         has not verified a reasoning stream, so it is declared off. *)
      ^ (match capabilities with [] -> "" | _ :: _ -> table [Runtime_toml_namespace.(key Models);model_key;"capabilities"] capabilities)
  in
  let runtime = (if include_provider then runtime else "")
    ^ model_section
    ^ table [provider;model_key] ([Runtime_number_key.(name Max_context), `Int spec.context]
        @ (if wizard_default then ["wizard-default",`Bool true] else [])
        @ if spec.choice=Ollama then [Runtime_number_key.(name Num_ctx),`Int spec.context] else []) in
  {runtime_id;model_key;runtime_toml=runtime}
let matches_existing_selection spec (config:Runtime_schema.config) =
  match spec.named_provider, spec.transport with
  | None, Http _ -> true
  | Some _, _ | None, Client _ ->
    let runtime_id = (render spec).runtime_id in
    (match List.find_opt (fun (binding:Runtime_schema.binding) ->
        Runtime_schema.binding_key binding=runtime_id) config.bindings with
     | None -> true
     | Some binding ->
       let provider =
         List.find_opt (fun (p:Runtime_schema.provider) -> p.id=binding.provider_id)
           config.providers
       in
       (match List.find_opt (fun (model:Runtime_schema.model_spec) -> model.id=binding.model_id) config.models with
        | None -> false
        | Some model ->
          let identity_matches =
            binding.enabled && binding.provider_id=provider_id spec
            && model.api_name=spec.model && model.tools_support=spec.tools
          in
          let effort_matches resolve =
            match spec.reasoning_effort with
            | None -> true
            | Some _ as requested ->
              Option.equal Llm_provider.Reasoning_effort.equal (resolve binding model) requested
          in
          identity_matches &&
          match spec.named_provider with
          | None ->
            (* Official clients receive the declared effort directly. An
               operator can edit the binding without changing its generated ID. *)
            effort_matches Runtime_binding_effort.declared
          | Some named ->
            let snapshot = named.declarations in
            let provider_id_for_catalog =
              Option.fold provider ~none:binding.provider_id ~some:Runtime_schema.catalog_provider_id
            in
            let wire = match spec.transport with
              | Http connection -> Some (schema_kind connection.kind)
              | Client _ -> None
            in
            (* A model row may inherit its window from the selected base.
               A provider preset alone is no evidence about this model. *)
            let capabilities = Option.bind wire (fun wire ->
              let policy = Llm_provider.Capabilities.resolve_snapshot_request_policy
                ~snapshot ~wire ~provider_id:provider_id_for_catalog ~model_id:model.api_name in
              match Llm_provider.Capabilities.request_policy_catalog_answer policy with
              | Model_row caps -> Some caps
              | Provider_preset _ | No_catalog_answer -> None)
            in
            let matches_image_input =
              match spec.supports_image_input with
              | None -> true
              | Some _ as requested ->
                let effective_image_input =
                  match Option.bind model.capabilities (fun caps -> caps.Runtime_schema.supports_image_input) with
                  | Some _ as declared -> declared
                  | None ->
                    let provider = Llm_provider.Model_catalog.Declared_provider provider_id_for_catalog in
                    (match Llm_provider.Catalog_snapshot.model_catalog_for_provider snapshot provider,
                           Llm_provider.Model_identifiers.Model_id.of_string model.api_name with
                     | Some catalog, Ok model_id ->
                       Llm_provider.Capabilities.declared_image_input_for_provider_model
                         ~catalog ~wire ~provider ~model_id
                     | None, _ | Some _, Error _ -> None)
                in
                effective_image_input = requested
            in
            let selected =
              Runtime_context_laws.declared binding.max_context
                (Option.bind provider (fun p -> p.Runtime_schema.max_context)) model.max_context
            in
            let effective_context = Runtime_context_window.effective selected capabilities |> Option.map fst in
            effective_context=Some spec.context
            && (spec.choice<>Ollama || binding.num_ctx=Some spec.context)
            && model.streaming=spec.streaming
            && effort_matches Runtime_binding_effort.for_setup
            && matches_image_input))
let render_json value = `Assoc ["runtime_id",`String value.runtime_id;"runtime_toml",`String value.runtime_toml]

let model_id spec = spec.model
