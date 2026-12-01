module Store = Keeper_turn_failure_streak_store

module Registry_base_path = Keeper_registry.Registry_base_path

let increment_in_workspace ~storage_base_path ~base_path ~keeper_name =
  let next = Keeper_registry.get_turn_failures_for_base_path ~base_path keeper_name + 1 in
  (match Store.save ~base_path:storage_base_path ~keeper_name next with
   | Ok () -> ()
   | Error error ->
     Log.Keeper.error
       ~keeper_name
       "%s: turn failure increment is process-local because durable publication failed: %s"
       keeper_name
       (Store.error_to_string error));
  Keeper_registry.increment_turn_failures_for_base_path ~base_path keeper_name;
  Keeper_registry.get_turn_failures_for_base_path ~base_path keeper_name
;;

let increment ~base_path ~keeper_name =
  increment_in_workspace ~storage_base_path:base_path
    ~base_path:(Registry_base_path.of_input_exn base_path) ~keeper_name
;;

let increment_for_entry (entry : Keeper_registry.registry_entry) =
  increment_in_workspace ~storage_base_path:entry.base_path
    ~base_path:(Registry_base_path.of_entry entry) ~keeper_name:entry.name
;;

let reset ~base_path ~keeper_name =
  match Store.clear ~base_path ~keeper_name with
  | Ok () ->
    Keeper_registry.reset_turn_failures ~base_path keeper_name;
    Keeper_registry.set_failure_reason ~base_path keeper_name None;
    true
  | Error error ->
    Log.Keeper.error
      ~keeper_name
      "%s: retaining turn failure streak because durable reset did not commit: %s"
      keeper_name
      (Store.error_to_string error);
    false
;;
