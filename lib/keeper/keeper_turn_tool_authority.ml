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
  Keeper_skill_preparation_observation.cache_access Keeper_skill_preparation_observation.Task_product ~snapshot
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

let live_descriptors ~config ~keeper_name =
  let exports = (Keeper_lane_addon_runtime.snapshot ~config ~keeper_name).exports in
  Keeper_tool_descriptor.all_descriptors ()
  @ List.map Keeper_lane_addon_descriptor.create exports
;;
