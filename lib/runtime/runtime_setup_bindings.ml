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
  match Runtime_acp_protocol.model_selection_of_string model.api_name with
  | Keep_cli_default -> None
  | Explicit_model name -> Some name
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
