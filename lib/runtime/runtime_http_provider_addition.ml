open Result.Syntax

module Catalog_binding = Agent_core.Provider_runtime_binding
module String_set = Set.Make (String)
module String_map = Map.Make (String)

type model =
  { id : string
  ; label : string
  ; max_context : int
  ; default_reasoning_effort : string option
  ; supports_tools : bool
  ; supports_image_input : bool option
  ; supports_streaming : bool
  }

type error =
  | Unknown_provider of string
  | Provider_takes_no_api_key of string
  | Catalog_unavailable of string
  | No_models
  | Repeated_model of string
  | Unknown_model of string
  | Model_slug_collision of string * string
  | Invalid_selection of string
  | Unparsable_configuration of Runtime_toml.parse_error list
  | Provider_already_declared of string
  | Provider_not_declared of string
  | Provider_disabled of string
  | Provider_not_http of string
  | Provider_surface_mismatch of string
  | Model_already_declared of string
  | Binding_already_declared of string

let error_message = function
  | Unknown_provider id ->
    Printf.sprintf "The provider %s is not in the installed catalog." id
  | Provider_takes_no_api_key id ->
    Printf.sprintf "The provider %s does not accept an HTTP API key connection here." id
  | Catalog_unavailable detail ->
    Printf.sprintf "The model catalog could not be read: %s" detail
  | No_models -> "Choose at least one model."
  | Repeated_model id -> Printf.sprintf "The model %s is named twice." id
  | Unknown_model id ->
    Printf.sprintf "The catalog does not offer the tool-capable model %s for this provider." id
  | Model_slug_collision (first_id, second_id) ->
    Printf.sprintf
      "The models %s and %s map to the same runtime model key; select only one."
      first_id
      second_id
  | Invalid_selection detail -> detail
  | Unparsable_configuration errors ->
    "runtime.toml does not parse: "
    ^ String.concat
        "; "
        (List.map
           (fun (error : Runtime_toml.parse_error) -> error.path ^ ": " ^ error.message)
           errors)
  | Provider_already_declared id ->
    Printf.sprintf "The provider %s is already declared in runtime.toml." id
  | Provider_not_declared id ->
    Printf.sprintf "The provider %s is not declared in runtime.toml." id
  | Provider_disabled id ->
    Printf.sprintf "The provider %s is disabled in runtime.toml." id
  | Provider_not_http id ->
    Printf.sprintf "The provider %s is not an HTTP provider." id
  | Provider_surface_mismatch id ->
    Printf.sprintf
      "The declared provider %s does not match the catalog wire kind or request surface."
      id
  | Model_already_declared model_key ->
    Printf.sprintf
      "runtime.toml already declares the model table %s. Remove that table or pick another model."
      model_key
  | Binding_already_declared runtime_id ->
    Printf.sprintf "runtime.toml already declares the runtime %s." runtime_id
;;

let display_name_of_catalog_id = function
  | "openai" -> "OpenAI"
  | "claude" | "anthropic" -> "Anthropic"
  | "gemini" -> "Google Gemini"
  | "xai" -> "xAI"
  | "deepseek" -> "DeepSeek API"
  | "deepseek-anthropic" -> "DeepSeek (Anthropic Messages)"
  | "openrouter" -> "OpenRouter"
  | "glm-coding" -> "GLM Coding Plan"
  | "zai" -> "Z.AI"
  | "mistral" -> "Mistral"
  | "groq" -> "Groq"
  | "fireworks" -> "Fireworks AI"
  | "together" -> "Together AI"
  | "perplexity" -> "Perplexity"
  | "kimi" -> "Kimi"
  | "qwen" -> "Qwen"
  | id -> id
;;

let model_slug model_id =
  let len = String.length model_id in
  let buf = Buffer.create len in
  let pending_dash = ref false in
  for i = 0 to len - 1 do
    match model_id.[i] with
    | ('a' .. 'z' | '0' .. '9') as c ->
      if !pending_dash && Buffer.length buf > 0 then Buffer.add_char buf '-';
      pending_dash := false;
      Buffer.add_char buf c
    | 'A' .. 'Z' as c ->
      if !pending_dash && Buffer.length buf > 0 then Buffer.add_char buf '-';
      pending_dash := false;
      Buffer.add_char buf (Char.lowercase_ascii c)
    | '-' ->
      if Buffer.length buf > 0 then pending_dash := true
    | _ ->
      if Buffer.length buf > 0 then pending_dash := true
  done;
  Buffer.contents buf
;;

let choice_of_catalog_kind :
    Llm_provider.Provider_config.provider_kind -> Runtime_setup_spec.choice = function
  | Llm_provider.Provider_config.Anthropic | Kimi -> Runtime_setup_spec.Messages
  | OpenAI_compat | Glm -> Runtime_setup_spec.Openai_compatible
  | Ollama -> Runtime_setup_spec.Ollama
  | Gemini -> Runtime_setup_spec.Gemini
;;

let lookup_api_key_binding provider_id =
  match Catalog_binding.find provider_id with
  | None -> Error (Unknown_provider provider_id)
  | Some binding when not (String.equal binding.id provider_id) ->
    Error (Unknown_provider provider_id)
  | Some _ ->
    (match Runtime_wizard_inventory.catalog_api_key_http_binding provider_id with
     | Some binding -> Ok binding
     | None -> Error (Provider_takes_no_api_key provider_id))
;;

let decode_model_row = function
  | `Assoc fields ->
    let ( let+? ) = Option.bind in
    let+? id =
      match List.assoc_opt "id" fields with
      | Some (`String value) -> Some value
      | Some _ | None -> None
    in
    let+? label =
      match List.assoc_opt "label" fields with
      | Some (`String value) -> Some value
      | Some _ | None -> None
    in
    let+? max_context =
      match List.assoc_opt "max_context" fields with
      | Some (`Int value) when value > 0 -> Some value
      | Some _ | None -> None
    in
    let+? supports_tools =
      match List.assoc_opt "supports_tools" fields with
      | Some (`Bool true) -> Some true
      | Some _ | None -> None
    in
    let+? supports_streaming =
      match List.assoc_opt "supports_streaming" fields with
      | Some (`Bool value) -> Some value
      | Some _ | None -> None
    in
    let default_reasoning_effort =
      match List.assoc_opt "default_reasoning_effort" fields with
      | Some (`String effort) when String.trim effort <> "" -> Some effort
      | Some _ | None -> None
    in
    let supports_image_input =
      match List.assoc_opt "supports_image_input" fields with
      | Some (`Bool value) -> Some value
      | Some _ | None -> None
    in
    Some
      { id
      ; label
      ; max_context
      ; default_reasoning_effort
      ; supports_tools
      ; supports_image_input
      ; supports_streaming
      }
  | _ -> None
;;

let catalog_models ~provider_id =
  let* binding = lookup_api_key_binding provider_id in
  let* json =
    Runtime_wizard_inventory.provider_model_rows binding.id
    |> Result.map_error (fun detail -> Catalog_unavailable detail)
  in
  match json with
  | `List rows ->
    Ok (display_name_of_catalog_id binding.id, List.filter_map decode_model_row rows)
  | _ -> Error (Catalog_unavailable "provider model rows did not return a list")
;;

let declared_model_api_names (config : Runtime_schema.config) ~provider_id =
  let _, names_rev =
    List.fold_left
      (fun (seen, acc) (binding : Runtime_schema.binding) ->
        if not (String.equal binding.provider_id provider_id)
        then seen, acc
        else (
          match Runtime_schema.model_of_id config binding.model_id with
          | None -> seen, acc
          | Some model ->
            if String_set.mem model.api_name seen
            then seen, acc
            else String_set.add model.api_name seen, model.api_name :: acc))
      (String_set.empty, [])
      config.bindings
  in
  List.rev names_rev
;;

type mode =
  | New_provider
  | Additional_models

type t =
  { provider_id : string
  ; binding : Catalog_binding.t
  ; mode : mode
  ; specs : Runtime_setup_spec.t list
  }

let all results =
  List.fold_right
    (fun result acc ->
      let* value = result in
      let* values = acc in
      Ok (value :: values))
    results
    (Ok [])
;;

let distinct_models_with_slugs requested =
  let rec go seen_ids seen_slugs = function
    | [] -> Ok ()
    | id :: rest ->
      if String_set.mem id seen_ids
      then Error (Repeated_model id)
      else (
        let slug = model_slug id in
        if slug = ""
        then Error (Invalid_selection (Printf.sprintf "The model %s has no usable model key." id))
        else (
          match String_map.find_opt slug seen_slugs with
          | Some first_id -> Error (Model_slug_collision (first_id, id))
          | None ->
            go (String_set.add id seen_ids) (String_map.add slug id seen_slugs) rest))
  in
  go String_set.empty String_map.empty requested
;;

let build_spec ~binding ~provider_declared ~credential_path (model : model) =
  let normalized_path =
    Runtime_adapter.normalize_http_request_path
      ~kind:binding.Catalog_binding.kind
      ~base_url:binding.base_url
      ~request_path:binding.request_path
  in
  let default_path =
    Runtime_adapter.default_http_request_path
      ~kind:binding.kind
      ~base_url:binding.base_url
  in
  let request_path_field =
    if normalized_path <> ""
       && normalized_path.[0] = '/'
       && not (String.equal normalized_path default_path)
    then [ "request_path", `String normalized_path ]
    else []
  in
  let credential_field =
    match credential_path with
    | Some path -> [ "credential_file", `String path ]
    | None -> []
  in
  let effort_field =
    match model.default_reasoning_effort with
    | Some effort -> [ "reasoning_effort", `String effort ]
    | None -> []
  in
  let image_field =
    match model.supports_image_input with
    | Some value -> [ "supports_image_input", `Bool value ]
    | None -> []
  in
  `Assoc
    ([ "choice", `String (Runtime_setup_spec.choice_name (choice_of_catalog_kind binding.kind))
     ; "provider_id", `String binding.id
     ; "provider_display_name", `String (display_name_of_catalog_id binding.id)
     ; "provider_declared", `Bool provider_declared
     ; "model_key", `String (model_slug model.id)
     ; "model", `String model.id
     ; "max_context", `Int model.max_context
     ; "tools", `Bool model.supports_tools
     ; "streaming", `Bool model.supports_streaming
     ; "endpoint", `String binding.base_url
     ; ( "provider_kind"
       , `String (Llm_provider.Provider_config.string_of_provider_kind binding.kind) )
     ]
     @ request_path_field
     @ credential_field
     @ effort_field
     @ image_field)
  |> Runtime_setup_spec.of_json
  |> Result.map_error (fun error ->
       Invalid_selection (Runtime_setup_spec.error_message error))
;;

let validate_requested_models ~catalog requested =
  let* () = distinct_models_with_slugs requested in
  let* models =
    all
      (List.map
         (fun id ->
           match
             List.find_opt
               (fun (model : model) -> String.equal model.id id && model.supports_tools && model.max_context > 0)
               catalog
           with
           | Some model -> Ok model
           | None -> Error (Unknown_model id))
         requested)
  in
  match models with
  | [] -> Error No_models
  | _ :: _ -> Ok models
;;

let validate_selection ~provider_id ~catalog requested =
  let* _binding = lookup_api_key_binding provider_id in
  let* _models = validate_requested_models ~catalog requested in
  Ok ()
;;

let make_addition ~provider_id ~mode ~credential_path ~catalog requested =
  let* binding = lookup_api_key_binding provider_id in
  let* models = validate_requested_models ~catalog requested in
  let provider_declared =
    match mode with
    | New_provider -> false
    | Additional_models -> true
  in
  let* specs =
    all (List.map (build_spec ~binding ~provider_declared ~credential_path) models)
  in
  Ok { provider_id = binding.id; binding; mode; specs }
;;

let make_new_provider ~provider_id ~credential_path ~catalog requested =
  make_addition
    ~provider_id
    ~mode:New_provider
    ~credential_path:(Some credential_path)
    ~catalog
    requested
;;

let make_additional_models ~provider_id ~catalog requested =
  make_addition
    ~provider_id
    ~mode:Additional_models
    ~credential_path:None
    ~catalog
    requested
;;

let provider_id t = t.provider_id

let check_no_collisions (config : Runtime_schema.config) rendered =
  let model_collision (item : Runtime_setup_spec.rendered) =
    if List.exists
         (fun (m : Runtime_schema.model_spec) -> String.equal m.id item.model_key)
         config.models
    then Some (Model_already_declared item.model_key)
    else None
  in
  let binding_collision (item : Runtime_setup_spec.rendered) =
    if List.exists
         (fun (b : Runtime_schema.binding) ->
           String.equal (Runtime_schema.binding_key b) item.runtime_id)
         config.bindings
    then Some (Binding_already_declared item.runtime_id)
    else None
  in
  match List.find_map model_collision rendered with
  | Some error -> Error error
  | None ->
    (match List.find_map binding_collision rendered with
     | Some error -> Error error
     | None -> Ok ())
;;

let append t text =
  let* config =
    Runtime_toml.parse_string text
    |> Result.map_error (fun errors -> Unparsable_configuration errors)
  in
  let* rendered =
    match t.mode with
    | New_provider ->
      if List.exists
           (fun (p : Runtime_schema.provider) -> String.equal p.id t.provider_id)
           config.providers
      then Error (Provider_already_declared t.provider_id)
      else (
        let* resolved =
          all
            (List.map
               (fun spec ->
                 Runtime_setup_spec.resolve_provider spec config.providers
                 |> Result.map_error (fun error ->
                      Invalid_selection (Runtime_setup_spec.error_message error)))
               t.specs)
        in
        match resolved with
        | [] -> Error No_models
        | first :: rest ->
          Ok
            (Runtime_setup_spec.render ~include_provider:true ~wizard_default:true first
             :: List.map
                  (Runtime_setup_spec.render ~include_provider:false ~wizard_default:false)
                  rest))
    | Additional_models ->
      (match
         List.find_opt
           (fun (p : Runtime_schema.provider) -> String.equal p.id t.provider_id)
           config.providers
       with
       | None -> Error (Provider_not_declared t.provider_id)
       | Some provider when not provider.enabled -> Error (Provider_disabled t.provider_id)
       | Some provider when not (Runtime_setup_credentials.accepts_api_key provider) ->
         Error (Provider_not_http t.provider_id)
       | Some provider
         when not (Runtime_wizard_inventory.declared_provider_matches_catalog_http provider t.binding) ->
         Error (Provider_surface_mismatch t.provider_id)
       | Some _ ->
         let existing_binding_for_api_name api_name =
           List.find_map
             (fun (b : Runtime_schema.binding) ->
               if not (String.equal b.provider_id t.provider_id)
               then None
               else (
                 match Runtime_schema.model_of_id config b.model_id with
                 | Some m when String.equal m.api_name api_name ->
                   Some (Runtime_schema.binding_key b)
                 | Some _ | None -> None))
             config.bindings
         in
         let existing_api_name =
           List.find_map
             (fun spec ->
               existing_binding_for_api_name (Runtime_setup_spec.model_id spec))
             t.specs
         in
         (match existing_api_name with
          | Some runtime_id -> Error (Binding_already_declared runtime_id)
          | None ->
            let has_enabled_binding =
              List.exists
                (fun (b : Runtime_schema.binding) ->
                  b.enabled && String.equal b.provider_id t.provider_id)
                config.bindings
            in
            (match t.specs with
             | [] -> Error No_models
             | first :: rest ->
               Ok
                 (Runtime_setup_spec.render
                    ~include_provider:false
                    ~wizard_default:(not has_enabled_binding)
                    first
                  :: List.map
                       (Runtime_setup_spec.render ~include_provider:false ~wizard_default:false)
                       rest))))
  in
  let* () = check_no_collisions config rendered in
  let separator =
    if String.equal text "" || String.ends_with ~suffix:"\n" text then "\n" else "\n\n"
  in
  let appended =
    text
    ^ separator
    ^ String.concat
        "\n"
        (List.map (fun (item : Runtime_setup_spec.rendered) -> item.runtime_toml) rendered)
  in
  let runtime_ids =
    List.map (fun (item : Runtime_setup_spec.rendered) -> item.runtime_id) rendered
  in
  Ok (appended, runtime_ids)
;;
