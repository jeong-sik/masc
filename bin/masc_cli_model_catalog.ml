open Cmdliner

(* Catalog model families are selectable suggestions, not account entitlement.
   Do not expose broad fallback rows such as [gpt], [cc:] or [claude_code]
   as if they were concrete CLI model IDs. *)
type wizard_model_client = Wizard_claude_code | Wizard_codex

let wizard_model_client_arg =
  Arg.enum [ "claude-code", Wizard_claude_code; "codex", Wizard_codex ]

let wizard_model_entries client catalog =
  let suggested_client = match client with
    | Wizard_claude_code -> Llm_provider.Model_catalog.Claude_code
    | Wizard_codex -> Llm_provider.Model_catalog.Codex in
  Llm_provider.Model_catalog.model_entries catalog
  |> List.filter (fun (entry : Llm_provider.Model_catalog.model_entry) ->
      List.mem suggested_client entry.suggested_clients)

let wizard_exact_model_entries ~prefer_bare model entries =
  let requested = Llm_provider.Model_identifiers.Model_id.of_string model in
  let exact_entries = entries
    |> List.filter (fun (entry : Llm_provider.Model_catalog.model_entry) ->
      match requested with
      | Error _ -> false
      | Ok requested ->
        let same raw = match Llm_provider.Model_identifiers.Model_id.of_string raw with
          | Ok id -> Llm_provider.Model_identifiers.Model_id.equal id requested
          | Error _ -> false in
        Llm_provider.Model_identifiers.Model_id.equal entry.model_id requested
        || Option.fold ~none:false ~some:(List.exists same) entry.supported_models)
  in
  let entries =
    if prefer_bare
    then
      match List.filter (fun (entry : Llm_provider.Model_catalog.model_entry) ->
        Option.is_none entry.provider_name) exact_entries with
      | [] -> exact_entries
      | bare -> bare
    else exact_entries
  in
  entries

let wizard_model_image_input ~prefer_bare model entries =
  let values = wizard_exact_model_entries ~prefer_bare model entries
    |> List.map (fun (entry : Llm_provider.Model_catalog.model_entry) ->
         match entry.supports_image_input with
         | Some _ as declared -> declared
         | None ->
           Option.bind entry.base_label (fun preset ->
             (Llm_provider.Capability_profile.capabilities_of_preset preset).declared_image_input))
    |> List.sort_uniq (Option.compare Bool.compare) in
  match values with [Some value] -> Some value | _ -> None

let wizard_model_context ?(prefer_bare = false) model entries =
  let contexts = wizard_exact_model_entries ~prefer_bare model entries
    |> List.filter_map (fun (entry : Llm_provider.Model_catalog.model_entry) ->
      match entry.max_context_tokens with
      | Some context when context > 0 -> Some context
      | _ -> None)
    |> List.sort_uniq Int.compare
  in
  match contexts with [ context ] -> Some context | [] | _ :: _ -> None

let runtime_model_list_cmd =
  let client =
    Arg.(value & pos 0 (some wizard_model_client_arg) None & info [] ~docv:"CLIENT")
  in
  let provider =
    Arg.(value & opt (some string) None & info [ "provider" ] ~docv:"PROVIDER"
      ~doc:"List the catalog's curated rows for one named provider instead of a client's.")
  in
  let usage = "runtime-model-list: pass a CLIENT (claude-code, codex) or --provider PROVIDER, not both" in
  let run client provider =
    let models_result = match client, provider with
      | Some _, Some _ | None, None -> Error usage
      | Some client, None ->
        (match Llm_provider.Model_catalog.load_default () with
         | Error message -> Error message
         | Ok catalog ->
           let entries = wizard_model_entries client catalog in
           let entries = match client with
             | Wizard_codex -> List.filter (fun (entry : Llm_provider.Model_catalog.model_entry) ->
                 Option.is_none entry.provider_name) entries
             | Wizard_claude_code -> entries in
           Ok
             (`List
               (entries
                |> List.map (fun (entry : Llm_provider.Model_catalog.model_entry) ->
                       Llm_provider.Model_identifiers.Model_id.to_string entry.model_id)
                |> List.sort_uniq String.compare
                |> List.filter_map (fun model ->
                     Option.map (fun context -> `Assoc [ "id", `String model
                                                       ; "label", `String model
                                                       ; "max_context", `Int context
                                                       ; "supports_image_input", (match wizard_model_image_input
                                                           ~prefer_bare:(match client with Wizard_codex -> true | Wizard_claude_code -> false)
                                                           model entries with Some value -> `Bool value | None -> `Null)
                                                       ; "release", Model_release_evidence.default_model_json
                                                           ~publisher:(match client with Wizard_claude_code -> "anthropic" | Wizard_codex -> "openai")
                                                           ~model_id:model ])
                       (* Bare rows describe the native client; a direct API
                          row can have a different context for the same ID. *)
                       (wizard_model_context
                          ~prefer_bare:(match client with Wizard_codex -> true | Wizard_claude_code -> false)
                          model entries)))))
      | None, Some provider_id -> Runtime_wizard_inventory.provider_model_rows provider_id
    in
    match models_result with
    | Error message -> prerr_endline message; 1
    | Ok models ->
      print_endline (Yojson.Safe.to_string (`Assoc [
        "source", `String "installed MASC model catalog";
        "account_availability_verified", `Bool false;
        "models", models ]));
      0
  in
  Cmd.v (Cmd.info "runtime-model-list" ~doc:"List catalog model IDs and context limits for an official client or, with --provider, a named catalog provider; account availability is not verified.")
    Term.(const run $ client $ provider)

let runtime_model_info_cmd =
  let model = Arg.(required & pos 0 (some string) None & info [] ~docv:"MODEL") in
  let client = Arg.(value & opt (some wizard_model_client_arg) None & info [ "client" ] ~docv:"CLIENT") in
  let provider = Arg.(value & opt (some string) None & info ["provider"]
    ~doc:"Limit exact catalog metadata to this provider identity; no endpoint or model-name inference.") in
  let run model client provider =
    match Llm_provider.Model_catalog.load_default () with
    | Error message -> prerr_endline message; 1
    | Ok catalog ->
      let entries = match client with
        | None -> Llm_provider.Model_catalog.model_entries catalog
        | Some client -> wizard_model_entries client catalog
      in
      let entries = match provider with
        | None -> entries
        | Some provider -> (match Agent_core.Provider_runtime_binding.find provider with
          | None -> []
          | Some binding ->
            let scoped = List.filter (fun (entry : Llm_provider.Model_catalog.model_entry) ->
              match entry.provider_name with
              | Some name -> name = binding.id || List.mem name binding.aliases
              | None -> false) entries in
            let has_exact_scoped = List.exists
              (fun (entry : Llm_provider.Model_catalog.model_entry) ->
                (match Llm_provider.Model_identifiers.Model_id.of_string model with
                 | Ok id -> Llm_provider.Model_identifiers.Model_id.equal entry.model_id id
                 | Error _ -> false)
                || Option.fold ~none:false ~some:(List.mem model) entry.supported_models)
              scoped in
            if has_exact_scoped then scoped else
            List.filter (fun (entry : Llm_provider.Model_catalog.model_entry) ->
              match entry.provider_name with
              | None -> true
              | Some name -> name = binding.id || List.mem name binding.aliases) entries) in
      (* A generic family prefix is not evidence for an unknown model. The
         explicit provider owns its scoped exact row; Codex owns its bare
         exact row. Conflicts within that chosen source remain unknown. *)
      let prefer_bare = match client, provider with
        | Some Wizard_codex, None -> true
        | Some Wizard_claude_code, _ | None, _ | Some Wizard_codex, Some _ -> false in
      match wizard_model_context ~prefer_bare model entries with
      | Some context ->
        print_endline (Yojson.Safe.to_string (`Assoc ["model", `String model; "max_context", `Int context])); 0
      | None -> 1
  in
  Cmd.v (Cmd.info "runtime-model-info" ~doc:"Read an exact model's declared context size from the installed catalog.")
    Term.(const run $ model $ client $ provider)
