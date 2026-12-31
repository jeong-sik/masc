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

(* [effective_meta_of_profile_defaults] already names the keeper and the
   allowed values in its message, so this only picks the field the operator
   has to edit. *)
let profile_overlay_error detail =
  Agent_core.Error.Config
    (Agent_core.Error.InvalidConfig
       { field = "keeper.sandbox_profile"; detail })

type profile_refusal =
  | Profile_not_loaded of Keeper_types_profile.keeper_toml_load_error
  | Profile_not_overlaid of string

(* The meta a turn runs with is the registry entry's meta with the keeper TOML
   overlaid. Durable keeper JSON does not carry the config half of
   [keeper_meta] at all -- [Keeper_meta_json_parse] fills those eleven fields
   with placeholders and the store never writes them back -- so
   [entry.meta.sandbox_profile] is the decoder's [Docker] placeholder and only
   the TOML says which profile the keeper declared.

   Returning both halves together means a caller cannot hold the profile
   defaults without the meta they belong to, so no turn entry point can load
   the defaults and then run the turn on the un-overlaid [entry.meta]. *)
let profile_and_meta ~base_path ~(entry_meta : keeper_meta) =
  match
    Keeper_types_profile.load_keeper_profile_defaults_result_for_base_path
      ~base_path
      entry_meta.name
  with
  | Error error -> Error (Profile_not_loaded error)
  | Ok profile_defaults ->
    Keeper_meta_contract.effective_meta_of_profile_defaults profile_defaults entry_meta
    |> Result.map (fun meta -> profile_defaults, meta)
    |> Result.map_error (fun detail -> Profile_not_overlaid detail)

let turn_profile_and_meta ~base_path ~(entry_meta : keeper_meta) :
    (Keeper_types_profile.keeper_profile_defaults * keeper_meta, Agent_core.Error.t) result =
  profile_and_meta ~base_path ~entry_meta
  |> Result.map_error (function
    | Profile_not_loaded error -> profile_load_error ~keeper_name:entry_meta.name error
    | Profile_not_overlaid detail -> profile_overlay_error detail)

let turn_route ~keeper_name =
  Keeper_meta_contract.runtime_route ~keeper_name
  |> Result.map_error (fun missing ->
    Agent_core.Error.Config
      (Agent_core.Error.InvalidConfig
         { field = "keeper.runtime"
         ; detail =
             Printf.sprintf
               "keeper %s: %s"
               keeper_name
               (Keeper_meta_contract.missing_runtime_route_to_string missing)
         }))

let build_direct_runtime_execution
      ~model_choice
      ~(meta : keeper_meta)
      ~(runtime_id : string)
      ~(deferred_runtime_lane : Keeper_walk_order.deferred_runtime_lane option)
  : ( Keeper_turn_runtime_budget.runtime_execution
    , Agent_core.Error.t )
    result
  =
  let open Result.Syntax in
  let snapshot = Runtime.Routing.capture () in
  let lookup = Runtime.Routing.get_runtime_by_id snapshot in
  let* entry_runtime_id, remaining_context_ids =
    match deferred_runtime_lane with
    | Some hint ->
      (* The driver already fixed the binding order. A lane named after
         that binding is a different route, even if it is still live. *)
      (match Keeper_walk_order.resumed_walk_ids hint with
       | head :: rest when String.equal head runtime_id -> Ok (head, rest)
       | head :: _ ->
         Error
           (Agent_core.Error.Internal
              (Printf.sprintf
                 "deferred runtime lane resumes at %s but the turn runs %s"
                 head runtime_id))
       | [] -> Error (Agent_core.Error.Internal "deferred runtime lane has no candidates"))
    | None ->
      (match Runtime.Routing.resolve_assignment snapshot runtime_id with
       | `Missing -> Ok (runtime_id, [])
       | `Lane lane ->
         let* lane = Keeper_model_choice.for_request ~keeper_name:(Some meta.name) model_choice lane in
         (match Runtime_lane.ordered_candidates_for ~keeper_name:meta.name lane with
          | first :: rest -> Ok (first, rest)
          | [] ->
            Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig
              { field = "runtime_id"
              ; detail = Printf.sprintf "Runtime lane %s has no candidates" runtime_id
              }))))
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
    Keeper_context_runtime.resolve_lane_budget
      ~lookup
      ~requested_override:meta.max_context_override
      ~entry_runtime_id
      ~remaining_ids:remaining_context_ids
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
  | Ok { entry_runtime; entry = entry_resolution; limiting = max_context_resolution
       ; unresolved_candidates } ->
    (* #28765: the same prompt travels with the walk. The lane label
       can shadow a binding. Only concrete candidates bound the turn. *)
    List.iter
      (fun id ->
        Log.Keeper.warn ~keeper_name:meta.name
          "%s: pre_dispatch: lane candidate %s has no resolvable context window; \
           it does not bound the turn budget" meta.name id)
      unresolved_candidates;
    if max_context_resolution.effective_budget < entry_resolution.effective_budget
    then
      Log.Keeper.info
        ~keeper_name:meta.name
        "%s: pre_dispatch: lane %s turn budget bound by a smaller sibling \
         window: binding=%s entry effective=%d lane-min effective=%d"
        meta.name
        runtime_id
        max_context_resolution.budget_runtime_id
        entry_resolution.effective_budget
        max_context_resolution.effective_budget;
    let max_context =
      Keeper_turn_runtime_budget.resolved_max_context_for_turn
        ~meta
        max_context_resolution
    in
    let temperature =
      Runtime_inference.temperature
        ~declared:(Runtime_instance.temperature_of_runtime entry_runtime)
        ~fallback:Keeper_config.keeper_unified_temperature
    in
    Ok
      { Keeper_turn_runtime_budget.runtime_id
      ; max_context_resolution
      ; max_context
      ; temperature
      }

let build_runtime_execution = build_direct_runtime_execution ~model_choice:None
