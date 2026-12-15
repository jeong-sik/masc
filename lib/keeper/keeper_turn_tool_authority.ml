type preparation =
  { projection : Keeper_skill_catalog.prepared
  ; catalog : Keeper_skill_catalog.t
  ; diagnostics : Keeper_skill_catalog.projection_diagnostic list
  ; inventory : Keeper_skill_inventory.t
  }

module Preparation_key = struct
  type t = Keeper_skill_catalog.prepared
  let equal left right = left == right
  let hash projection =
    Hashtbl.hash
      (Skill_catalog_snapshot.snapshot_revision
         (Keeper_skill_catalog.prepared_snapshot projection))
end

module Preparations = Ephemeron.K1.Make (Preparation_key)

type preparation_slot =
  { construction_lock : Cross_context_mutex.t
  ; mutable value : preparation option
  }

let preparations : preparation_slot Preparations.t = Preparations.create 0
let preparations_mutex = Stdlib.Mutex.create ()

let of_projection projection =
  let snapshot = Keeper_skill_catalog.prepared_snapshot projection in
  Keeper_skill_preparation_observation.cache_access Keeper_skill_preparation_observation.Catalog_product ~snapshot
    ~descriptor_count:(fun () -> Keeper_skill_catalog.prepared_descriptor_count projection) @@ fun observation ->
  let slot = Stdlib.Mutex.protect preparations_mutex (fun () ->
    match Preparations.find_opt preparations projection with
    | Some slot -> slot
    | None ->
      Preparations.clean preparations;
      let slot = { construction_lock = Cross_context_mutex.create (); value = None } in
      Preparations.add preparations projection slot;
      slot)
  in
  Keeper_skill_preparation_observation.lookup_finished observation;
  Cross_context_mutex.with_lock slot.construction_lock (fun () ->
    Keeper_skill_preparation_observation.lock_acquired observation;
    match slot.value with
    | Some preparation ->
      Keeper_skill_preparation_observation.decided observation Keeper_skill_preparation_observation.Reused;
      preparation
    | None ->
      let catalog, diagnostics = Keeper_skill_catalog.prepared_catalog projection in
      let inventory = Keeper_skill_inventory.of_prepared projection in
      let preparation = { projection; catalog; diagnostics; inventory } in
      slot.value <- Some preparation;
      Keeper_skill_preparation_observation.decided observation Keeper_skill_preparation_observation.Constructed;
      preparation)
;;

let prepare ~snapshot ~descriptors =
  Keeper_skill_catalog.prepare_snapshot ~descriptors snapshot |> of_projection
;;

let retain ~snapshot ~descriptors preparation =
  Keeper_skill_preparation_observation.cache_access Keeper_skill_preparation_observation.Retained_turn_surface ~snapshot
    ~descriptor_count:(fun () -> List.length descriptors) (fun observation ->
      Keeper_skill_preparation_observation.decided observation Keeper_skill_preparation_observation.Reused;
      preparation)
;;

let live_descriptors ~config ~keeper_name ~exports ~one_destination =
  let base_path = config.Workspace.base_path in
  let available = one_destination && Option.is_some (Keeper_fork_workspace.find ~base_path) in
  let enrollment = lazy (
    let keeper = keeper_name in
    match Keeper_registry.get ~base_path keeper with
    | None -> None
    | Some entry ->
      match Keeper_fork_policy.observe ~base_path ~keeper ~uid:entry.meta.keeper_id with
      | Configured slots ->
        (match Runtime_account_access.engine_keeper_admission keeper with
         | Registered_operator_keeper -> Some slots
         | Owner_disabled _ | Active_person_keeper _ | Unregistered_keeper | Authz_uncertain -> None)
      | Unconfigured | Unbound _ | Unreadable -> None) in
  let show (d : Keeper_tool_descriptor.t) =
    match Tool_schemas_fork.find_definition d.internal_name with
    | None -> true
    | Some {action=Start; _} ->
      available && Option.exists (fun slots -> slots > 0) (Lazy.force enrollment)
      && Option.is_some (Keeper_isolated_runtime.fork_route ~keeper_name)
    | Some {action=(Status | Cancel); _} -> available && Option.is_some (Lazy.force enrollment)
  in
  List.filter show (Keeper_tool_descriptor.all_descriptors ())
  @ List.map Keeper_lane_addon_descriptor.create exports
;;

type t =
  { descriptors : Keeper_tool_descriptor.t list
  ; preparation : preparation
  }

let capture_for_destinations ~config ~keeper_name ~snapshot ~exports channels =
  let one_destination = Keeper_fork_policy.one_destination channels in
  let descriptors = live_descriptors ~config ~keeper_name ~exports ~one_destination in
  { descriptors; preparation = prepare ~snapshot ~descriptors }
;;

let capture_with_exports ~config ~keeper_name ~snapshot ~exports =
  capture_for_destinations ~config ~keeper_name ~snapshot ~exports []
;;

let capture ~config ~keeper_name ~snapshot =
  let exports = (Keeper_lane_addon_runtime.snapshot ~config ~keeper_name).exports in
  capture_with_exports ~config ~keeper_name ~snapshot ~exports
;;

let capture_for_wake ~config ~keeper_name ~snapshot ~(wake : Keeper_registry_types.wake_reason) =
  let channels = match wake with
    | Woken payloads -> List.map Keeper_event_queue.continuation_channel_of_payload payloads
    | Chat_request | Proactive_tick -> [] in
  let exports = (Keeper_lane_addon_runtime.snapshot ~config ~keeper_name).exports in
  capture_for_destinations ~config ~keeper_name ~snapshot ~exports channels
;;

let same_descriptors first next =
  first == next || (List.length first = List.length next && List.for_all2 ( == ) first next)
;;

let bind ~descriptors ~snapshot authority =
  let preparation =
    match authority with
    | Some captured
      when same_descriptors captured.descriptors descriptors
           && Keeper_skill_catalog.prepared_matches captured.preparation.projection ~descriptors snapshot ->
      captured.preparation
    | Some _ | None -> prepare ~snapshot ~descriptors
  in
  retain ~snapshot ~descriptors preparation
;;
