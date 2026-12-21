open Result.Syntax

type error =
  | No_models
  | Repeated_model of string
  | Unknown_model of string
  | Invalid_selection of string
  | Unparsable_configuration of Runtime_toml.parse_error list
  | Already_declared of string
  | Model_declared of string

let error_message = function
  | No_models -> "Choose at least one model."
  | Repeated_model id -> Printf.sprintf "The model %s is named twice." id
  | Unknown_model id ->
    Printf.sprintf "The catalog does not suggest the model %s for this client." id
  | Invalid_selection detail -> detail
  | Unparsable_configuration errors ->
    "runtime.toml does not parse: "
    ^ String.concat "; "
        (List.map (fun (error : Runtime_toml.parse_error) -> error.path ^ ": " ^ error.message)
           errors)
  | Already_declared provider_id ->
    Printf.sprintf "The provider %s declares this account already." provider_id
  | Model_declared model_key ->
    Printf.sprintf
      "runtime.toml already declares [models.%s] with settings that differ from \
       this account's catalog defaults. Align or rename that model table before \
       adding this account."
      model_key

type t =
  { choice : Runtime_setup_spec.choice
  ; account_home : string
  ; provider_id : string
  ; specs : Runtime_setup_spec.t list
  ; runtime_ids : string list
  }

let choice_of_client = function
  | Runtime_client_models.Claude_code -> Runtime_setup_spec.Claude_code
  | Codex -> Codex

let spec ~client ~account_home (model : Runtime_client_models.model) =
  `Assoc
    ([ "choice", `String (Runtime_setup_spec.choice_name (choice_of_client client))
     ; "model", `String model.api_name
     ; "max_context", `Int model.max_context
     ; "tools", `Bool true
     ; "streaming", `Bool true
     ; "account_home", `String account_home
     ]
     @ (match model.reasoning_effort with
        | Some effort ->
          [ "reasoning_effort", `String (Llm_provider.Reasoning_effort.to_string effort) ]
        | None -> [])
     @
     match model.supports_image_input with
     | Some value -> [ "supports_image_input", `Bool value ]
     | None -> [])
  |> Runtime_setup_spec.of_json
  |> Result.map_error (fun error -> Invalid_selection (Runtime_setup_spec.error_message error))

module String_set = Set.Make (String)

let distinct requested =
  let rec go seen = function
    | [] -> Ok ()
    | id :: rest ->
      if String_set.mem id seen then Error (Repeated_model id) else go (String_set.add id seen) rest in
  go String_set.empty requested

let all results =
  List.fold_right (fun result acc ->
      let* value = result in
      let* values = acc in
      Ok (value :: values))
    results (Ok [])

let make ~client ~account_home ~catalog requested =
  let* () = distinct requested in
  let module Index = Runtime_declaration_index in
  let index = Index.make ~key:(fun (m : Runtime_client_models.model) -> m.id) catalog in
  let* models = all (List.map (fun id ->
      match Index.matching index id with
      | [model] -> Ok model
      | [] -> Error (Unknown_model id)
      | _ :: _ :: _ -> Error (Invalid_selection "Ambiguous catalog selection."))
      requested) in
  let* specs = all (List.map (spec ~client ~account_home) models) in
  match specs with
  | [] -> Error No_models
  | first :: _ ->
    let runtime_ids =
      List.map
        (fun s ->
           (Runtime_setup_spec.render ~include_provider:false ~include_model:false s).runtime_id)
        specs
    in
    Ok { choice = choice_of_client client; account_home;
         provider_id = Runtime_setup_spec.provider_id first; specs; runtime_ids }

let provider_id t = t.provider_id

let runtime_ids t = t.runtime_ids

let append t text =
  let* config = Runtime_toml.parse_string text
    |> Result.map_error (fun errors -> Unparsable_configuration errors) in
  let declares (provider : Runtime_schema.provider) =
    String.equal provider.id t.provider_id
    || (Runtime_setup_spec.choice_of_provider provider = Some t.choice
        && Runtime_setup_spec.account_home_matches t.choice
             (Some t.account_home) provider.account_home) in
  match List.find_opt declares config.providers with
  | Some provider -> Error (Already_declared provider.id)
  | None ->
    (* Reuse an existing [models.<model_key>] table when another account already
       declared the exact same model specification; refuse only when an existing
       table under that key carries differing/hand-edited fields. *)
    let rec render_rows ~is_first ~seen_models acc = function
      | [] -> Ok (List.rev acc)
      | spec :: rest ->
        let preview = Runtime_setup_spec.render ~include_provider:false ~include_model:false spec in
        let existing_model =
          List.find_opt
            (fun (m : Runtime_schema.model_spec) -> String.equal m.id preview.model_key)
            config.models
        in
        let* include_model =
          match existing_model with
          | None -> Ok (not (String_set.mem preview.model_key seen_models))
          | Some model when Runtime_setup_spec.model_matches_spec spec model -> Ok false
          | Some model -> Error (Model_declared model.id)
        in
        let row =
          Runtime_setup_spec.render
            ~include_provider:is_first
            ~include_model
            ~wizard_default:is_first
            spec
        in
        render_rows
          ~is_first:false
          ~seen_models:(String_set.add row.model_key seen_models)
          (row :: acc)
          rest
    in
    let* rows = render_rows ~is_first:true ~seen_models:String_set.empty [] t.specs in
    let separator = if String.equal text "" || String.ends_with ~suffix:"\n" text then "\n" else "\n\n" in
    Ok (text ^ separator
        ^ String.concat "\n"
            (List.map (fun (rendered : Runtime_setup_spec.rendered) -> rendered.runtime_toml)
               rows))
