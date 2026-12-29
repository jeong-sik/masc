type error = Validation of string | Persistence of string

type outcome =
  | Written of { curator_refresh : Workspace_memory_refresh.t option }
  | Moved

let saving key save =
  let appraisal_prompt = List.mem key
    [Prompt_names.candle_appraiser_grade;Prompt_names.candle_appraiser_relation;
     Prompt_names.candle_appraiser_weights] in
  let before = if appraisal_prompt then Some (Prompt_registry.resolve_prompt key) else None in
  let notify_changed () = match before with
    | None -> ()
    | Some resolution ->
        let override_value = Prompt_registry.override_entries ()
          |> List.find_opt (fun (entry : Prompt_override_persistence.entry) -> entry.key = key)
          |> Option.map (fun entry -> entry.Prompt_override_persistence.value) in
        let _, effective = Prompt_registry_types.resolve_source
          ~override_value ~file_value:resolution.file_value in
        if effective <> resolution.effective then Candle_payout_worker.wake () in
  Eio_guard.protect ~finally:notify_changed save

let written ~(refresh_curator : base_path:string -> Workspace_memory_refresh.t) ~base_path ~key =
  let curator_refresh =
    if List.mem key [Prompt_names.workspace_memory_curator; Prompt_names.workspace_memory_search]
    then Some (refresh_curator ~base_path)
    else None in
  Written { curator_refresh }

let error_of_registry = function
  | Prompt_registry.Validation_error message -> Validation message
  | Prompt_registry.Persistence_error message -> Persistence message

let write ~refresh_curator ~base_path ~revision key value =
  saving key (fun () ->
    Prompt_registry.write_override ~base_path ~revision key value
    |> Result.map (function
      | Prompt_registry.Written -> written ~refresh_curator ~base_path ~key
      | Prompt_registry.Moved -> Moved)
    |> Result.map_error error_of_registry)

let set_if_current ~refresh_curator ~base_path ~expected key value =
  saving key (fun () ->
    Prompt_registry.set_override_persisted_if_current ~base_path ~expected key value
    |> Result.map (fun saved -> if saved then written ~refresh_curator ~base_path ~key else Moved)
    |> Result.map_error error_of_registry)
