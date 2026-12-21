(* Keeper_unified_turn_pre_dispatch.

   Extracted from keeper_unified_turn.ml (L166-228) during the
   run_keeper_cycle stage decomposition. Owns the runtime-execution builder. *)

open Keeper_meta_contract
open Keeper_context_runtime

let profile_load_error ~keeper_name error =
  Agent_core.Error.Config
    (Agent_core.Error.InvalidConfig
       { field = "keeper.profile"
       ; detail =
           Printf.sprintf
             "keeper %s profile is invalid: %s"
             keeper_name
             (Keeper_types_profile.keeper_toml_load_error_to_string error)
       })

let load_profile_defaults ~base_path ~keeper_name =
  Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
    ~base_path
    keeper_name
  |> Result.map_error (profile_load_error ~keeper_name)

(* [effective_meta_of_profile_defaults] already names the keeper and the
   allowed values in its message, so this only picks the field the operator
   has to edit. *)
let profile_overlay_error detail =
  Agent_core.Error.Config
    (Agent_core.Error.InvalidConfig
       { field = "keeper.sandbox_profile"; detail })

(* The meta a turn runs with is the registry entry's meta with the keeper TOML
   overlaid. Durable keeper JSON does not carry the config half of
   [keeper_meta] at all -- [Keeper_meta_json_parse] fills those eleven fields
   with placeholders and the store never writes them back -- so
   [entry.meta.sandbox_profile] is the decoder's [Docker] placeholder and only
   the TOML says which profile the keeper declared.

   Returning both halves together means a caller cannot hold the profile
   defaults without the meta they belong to, so no turn entry point can load
   the defaults and then run the turn on the un-overlaid [entry.meta]. *)
let turn_profile_and_meta ~base_path ~(entry_meta : keeper_meta) :
    (Keeper_types_profile.keeper_profile_defaults * keeper_meta, Agent_core.Error.t) result =
  match load_profile_defaults ~base_path ~keeper_name:entry_meta.name with
  | Error _ as error -> error
  | Ok profile_defaults ->
    (match
       Keeper_meta_contract.effective_meta_of_profile_defaults
         profile_defaults
         entry_meta
     with
     | Ok meta -> Ok (profile_defaults, meta)
     | Error detail ->
       Error (profile_overlay_error detail))

let build_direct_runtime_execution
      ~model_choice
      ~(meta : keeper_meta)
      ~(runtime_id : string)
      ~(deferred_runtime_lane : Keeper_turn_driver.deferred_runtime_lane option)
  : ( Keeper_turn_runtime_budget.runtime_execution
    , Agent_core.Error.t )
    result
  =
  let runtime_id = String.trim runtime_id in
  if String.equal runtime_id "" then
    Error (Agent_core.Error.Internal "runtime_id must be non-empty")
  else
  let open Result.Syntax in
  let* assignment =
    match Runtime.resolve_assignment runtime_id with
    | `Unavailable missing ->
        Error (Runtime_agent_core_runner.runtime_catalog_error_to_core_error
          ("Capability catalog entry unavailable: " ^ Runtime.missing_catalog_model_to_string missing))
    | (`Lane _ | `Missing) as assignment -> Ok assignment
  in
  let* entry_runtime_id, remaining_context_ids =
    match assignment with
    | `Missing -> Ok (runtime_id, [])
    | `Lane lane ->
      let* lane = Keeper_model_choice.for_request ~keeper_name:(Some meta.name) model_choice lane in
      (match Runtime_lane.ordered_candidates_for ~keeper_name:meta.name lane with
       | first :: rest -> Ok (first, rest)
       | [] ->
         Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig
           { field = "runtime_id"
           ; detail = Printf.sprintf "Runtime lane %s has no candidates" runtime_id
           })))
  in
  (* A deferred walk resumes at [Keeper_turn_driver.resumed_head] and then
     rotates through the rest of [Keeper_turn_driver.resumed_walk_ids], the
     walk's own list. The hint belongs to the turn that resumes at that head;
     a hint for another runtime is a caller mistake, not a list to skip. *)
  let* remaining_context_ids =
    match deferred_runtime_lane with
    | None -> Ok remaining_context_ids
    | Some hint
      when not (String.equal (Keeper_turn_driver.resumed_head hint) runtime_id) ->
      Error
        (Agent_core.Error.Internal
           (Printf.sprintf
              "deferred runtime lane resumes at %s but the turn runs %s"
              (Keeper_turn_driver.resumed_head hint)
              runtime_id))
    | Some hint ->
      Ok
        (List.fold_left
           (fun ids candidate_id ->
              if String.equal candidate_id entry_runtime_id
                 || List.exists (String.equal candidate_id) ids
              then ids
              else ids @ [ candidate_id ])
           remaining_context_ids
           (Keeper_turn_driver.resumed_walk_ids hint))
  in
  let log_pre_dispatch_error ~site detail =
    Log.Keeper.error
      ~keeper_name:meta.name
      "%s: pre_dispatch: %s failed for runtime_id=%s: %s"
      meta.name
      site
      runtime_id
      detail
  in
  match
    Keeper_context_runtime.resolve_max_context_resolution_for_runtime_id
      ~requested_override:meta.max_context_override
      ~runtime_id:entry_runtime_id
  with
  | Error error ->
    let detail =
      Keeper_context_runtime.max_context_resolution_error_to_string error
    in
    log_pre_dispatch_error ~site:"resolve_context_window" detail;
    Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig
            { field = "runtime.context_window"; detail }))
  | Ok entry_resolution ->
    (* #28765: the prompt is shaped once per turn, but in-turn failover
       means any candidate in the entry point's lane can end up serving
       that same prompt. The only single budget no serving candidate can
       overflow is the minimum across the lane's candidates — and a minimum
       is order-independent. A runtime outside any lane
       keeps its own resolution. A lane's entry resolution belongs to its
       first candidate, because its ID is a routing label and can shadow a
       runtime binding. The lane is resolved once through the same
       [Runtime.resolve_assignment] SSOT used by the driver. A candidate without a
       resolvable context window is excluded from the minimum with a
       warning — it would serve a prompt shaped without its window
       either way, which is exactly the pre-#28765 behavior. *)
    let max_context_resolution =
      List.fold_left
        (fun (smallest : Keeper_context_runtime.max_context_resolution)
          candidate_id ->
          if String.equal candidate_id entry_runtime_id
          then smallest
          else (
            match
              Keeper_context_runtime
              .resolve_max_context_resolution_for_runtime_id
                ~requested_override:meta.max_context_override
                ~runtime_id:candidate_id
            with
            | Error error ->
              Log.Keeper.warn
                ~keeper_name:meta.name
                "%s: pre_dispatch: lane candidate %s has no resolvable \
                 context window (%s); it does not bound the turn budget"
                meta.name
                candidate_id
                (Keeper_context_runtime.max_context_resolution_error_to_string
                   error);
              smallest
            | Ok resolution ->
              if resolution.effective_budget < smallest.effective_budget
              then resolution
              else smallest))
        entry_resolution
        remaining_context_ids
    in
    if max_context_resolution.effective_budget < entry_resolution.effective_budget
    then
      Log.Keeper.info
        ~keeper_name:meta.name
        "%s: pre_dispatch: lane %s turn budget bound by a smaller sibling \
         window: entry effective=%d lane-min effective=%d"
        meta.name
        runtime_id
        entry_resolution.effective_budget
        max_context_resolution.effective_budget;
    let max_context =
      Keeper_turn_runtime_budget.resolved_max_context_for_turn
        ~meta
        max_context_resolution
    in
    let temperature =
      Runtime_inference.resolve_temperature
        ~runtime_id:entry_runtime_id
        ~fallback:Keeper_config.keeper_unified_temperature
    in
    Ok
      { Keeper_turn_runtime_budget.runtime_id
      ; max_context_resolution
      ; max_context
      ; temperature
      }

let build_runtime_execution = build_direct_runtime_execution ~model_choice:None
