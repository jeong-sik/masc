type error = Validation of string | Persistence of string
type applied =
  { message : string
  ; curator_refresh : Server_workspace_memory_curator.refresh option
  }

let saving ~base_path key save =
  let appraisal_prompt = List.mem key
    [Prompt_names.candle_appraiser_grade;Prompt_names.candle_appraiser_relation;
     Prompt_names.candle_appraiser_weights] in
  let briefing_prompt = String.equal key Prompt_names.workspace_memory_briefing in
  let before =
    if appraisal_prompt || briefing_prompt then Some (Prompt_registry.resolve_prompt key)
    else None in
  let world_directory =
    if briefing_prompt then
      Some (Fs_compat.realpath_lenient (Workspace_memory_ledger.directory ~base_path))
    else None in
  let notify_changed () = match before with
    | None -> ()
    | Some resolution ->
        let override_value = Prompt_registry.override_entries ()
          |> List.find_opt (fun (entry : Prompt_override_persistence.entry) -> entry.key = key)
          |> Option.map (fun entry -> entry.Prompt_override_persistence.value) in
        let _, effective = Prompt_registry_types.resolve_source
          ~override_value ~file_value:resolution.file_value in
        if effective <> resolution.effective then begin
          if appraisal_prompt then Candle_payout_worker.wake ();
          Option.iter (fun directory -> Workspace_memory_changed.written ~directory)
            world_directory
        end in
  Eio_guard.protect ~finally:notify_changed save

let applied ~base_path ~key message =
  let curator_refresh =
    if String.equal key Prompt_names.workspace_memory_curator
       || String.equal key Prompt_names.workspace_memory_briefing
    then Some (Server_workspace_memory_curator.request ~base_path)
    else None in
  { message; curator_refresh }

let error_of_registry = function
  | Prompt_registry.Validation_error message -> Validation message
  | Prompt_registry.Persistence_error message -> Persistence message

let override_set = "override set"

let apply ~base_path request =
  let key = Server_prompt_override_request.key request in
  saving ~base_path key (fun () ->
    (match request with
     | Server_prompt_override_request.Clear _ ->
       Prompt_registry.clear_prompt_override_persisted ~base_path key
       |> Result.map (fun () -> "override cleared")
       |> Result.map_error (fun message -> Persistence message)
     | Server_prompt_override_request.Set { value; _ } ->
       Prompt_registry.set_override_persisted ~base_path key value
       |> Result.map (fun () -> override_set)
       |> Result.map_error error_of_registry)
    |> Result.map (applied ~base_path ~key))

let set_if_current ~base_path ~expected key value =
  saving ~base_path key (fun () ->
    Prompt_registry.set_override_persisted_if_current ~base_path ~expected key value
    |> Result.map (fun written ->
      if written then Some (applied ~base_path ~key override_set) else None)
    |> Result.map_error error_of_registry)

let refresh_json = function
  | None -> `Null
  | Some Server_workspace_memory_curator.Queued -> `Assoc ["status", `String "queued"]
  | Some Server_workspace_memory_curator.No_owner -> `Assoc ["status", `String "no_owner"]
  | Some (Server_workspace_memory_curator.Unavailable detail) ->
    `Assoc ["status", `String "unavailable"; "detail", `String detail]
