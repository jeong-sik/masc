open Keeper_status_bridge

let keeper_count (config : Workspace.config) : int option =
  match Keeper_meta_store.keeper_names_result config with
  | Ok names -> Some (List.length names)
  | Error detail ->
    Log.Keeper.warn "keeper_count: keeper names unread: %s" detail;
    None

let running_keeper_count (config : Workspace.config) : int =
  (match Keeper_meta_store.keeper_names_result config with
   | Ok names -> names
   | Error detail ->
     Log.Keeper.warn "running_keeper_count: keeper names unread: %s" detail;
     [])
  |> List.fold_left
       (fun count name ->
         match Keeper_meta_store.read_meta config name with
         | Ok (Some meta) when runtime_keepalive_running config meta -> count + 1
         | Ok (None) | Error _ | Ok (Some _) -> count)
       0
