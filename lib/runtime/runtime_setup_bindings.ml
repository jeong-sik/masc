module Index = Runtime_declaration_index

let filter_map (config : Runtime_schema.config) f =
  let providers =
    List.filter (fun (p : Runtime_schema.provider) -> p.enabled) config.providers
    |> Index.make ~key:(fun (p : Runtime_schema.provider) -> p.id)
  in
  let models = Index.make ~key:(fun (m : Runtime_schema.model_spec) -> m.id) config.models in
  let model_of (binding : Runtime_schema.binding) =
    match binding.spec with
    | Some _ as stated -> stated
    | None -> Index.find models binding.model_id
  in
  List.filter_map
    (fun (binding : Runtime_schema.binding) ->
       if not binding.enabled
       then None
       else (
         match Index.find providers binding.provider_id, model_of binding with
         | Some provider, Some model ->
           (* Setup edits declarations, not a credential-probing runtime.
              Preserve the most specific configured window in its form. *)
           let context =
             Runtime_context_window.declared ~binding ~provider ~model
             |> Option.map (fun (scope, tokens) -> tokens, Runtime_context_laws.origin scope false)
           in
           f binding provider model ~context ~choice:(Runtime_setup_spec.choice_of_provider provider)
         | _ -> None))
    config.bindings
;;

let acp_wire_model (model : Runtime_schema.model_spec) =
  match Runtime_acp_client.model_selection_of_string model.api_name with
  | Keep_cli_default -> None
  | Explicit_model name -> Some name
;;

let suggestions ~client config =
  filter_map config (fun binding provider model ~context ~choice ->
      if provider.api_format <> Runtime_schema.Acp_runtime
         || Option.bind choice Runtime_setup_spec.official_client <> Some client
      then None
      else match acp_wire_model model, context with
      | None, _ | Some _, None -> None
      | Some api_name, Some (tokens, source) ->
        let image =
          Option.bind model.capabilities (fun c -> c.Runtime_schema.supports_image_input)
        in
        Some (`Assoc
          [ "id", `String (Runtime_schema.binding_key binding)
          ; "api_name", `String api_name
          ; "label", `String (Printf.sprintf "%s (%d tokens)" api_name tokens)
          ; "max_context", `Int tokens
          ; "max_context_source", `String (Runtime_context_window.source_name source)
          ; "wizard_default", `Bool binding.wizard_default
          ; "supports_tools", `Bool model.tools_support
          ; "supports_streaming", `Bool model.streaming
          ; "supports_image_input", (match image with None -> `Null | Some b -> `Bool b)
          ]))
;;

let acp_model_rows ~client config = `List (suggestions ~client config)

let installed () =
  let open Result.Syntax in
  let* document = Shipped_runtime_toml.document () in
  Runtime_toml.parse_toml document
  |> Result.map_error (fun errors ->
    String.concat "\n" (List.map (fun (e : Runtime_toml.parse_error) ->
      Printf.sprintf "Installed runtime.toml (%s): %s" e.path e.message) errors))
;;

let installed_acp_model_rows ~client =
  let open Result.Syntax in
  let* config = installed () in
  match suggestions ~client config with
  | [] -> Error "No ACP setup models are declared for this client."
  | _ :: _ as rows -> Ok (`List rows)
;;

let model_slug model_id =
  let buf = Buffer.create (String.length model_id) in
  let pending_dash = ref false in
  String.iter (function
    | ('a' .. 'z' | 'A' .. 'Z' | '0' .. '9') as c ->
      if !pending_dash then Buffer.add_char buf '-';
      pending_dash := false;
      Buffer.add_char buf (Char.lowercase_ascii c)
    | _ -> pending_dash := Buffer.length buf > 0) model_id;
  Buffer.contents buf
;;
