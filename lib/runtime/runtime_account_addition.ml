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
      "runtime.toml declares the model %s of this account already. Remove that model table, \
       then add the account."
      model_key

type t =
  { choice : Runtime_setup_spec.choice
  ; account_home : string
  ; provider_id : string
  ; rendered : Runtime_setup_spec.rendered list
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
  | first :: rest ->
    (* The first model brings the provider and is its wizard default; the
       others are models of the same connection. *)
    let rendered =
      Runtime_setup_spec.render ~include_provider:true ~wizard_default:true first
      :: List.map (Runtime_setup_spec.render ~include_provider:false ~wizard_default:false) rest in
    Ok { choice = choice_of_client client; account_home;
         provider_id = Runtime_setup_spec.provider_id first; rendered }

let provider_id t = t.provider_id

let runtime_ids t =
  List.map (fun (rendered : Runtime_setup_spec.rendered) -> rendered.runtime_id) t.rendered

let append t text =
  let* config = Runtime_toml.parse_string text
    |> Result.map_error (fun errors -> Unparsable_configuration errors) in
  let declares (provider : Runtime_schema.provider) =
    String.equal provider.id t.provider_id
    || (Runtime_setup_spec.choice_of_provider provider = Some t.choice
        && Runtime_setup_spec.account_home_matches t.choice
             (Some t.account_home) provider.account_home) in
  (* A model table keyed by this account's hash outlives the account's
     removal; writing it again would repeat a table, which runtime.toml
     refuses. *)
  let own_model (model : Runtime_schema.model_spec) =
    List.exists (fun (rendered : Runtime_setup_spec.rendered) -> String.equal rendered.model_key model.id)
      t.rendered in
  match List.find_opt declares config.providers, List.find_opt own_model config.models with
  | Some provider, (_ : Runtime_schema.model_spec option) -> Error (Already_declared provider.id)
  | None, Some model -> Error (Model_declared model.id)
  | None, None ->
    let separator = if String.equal text "" || String.ends_with ~suffix:"\n" text then "\n" else "\n\n" in
    Ok (text ^ separator
        ^ String.concat "\n"
            (List.map (fun (rendered : Runtime_setup_spec.rendered) -> rendered.runtime_toml)
               t.rendered))
