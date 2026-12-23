include Keeper_fork_installation

let lookup ~keeper runner (completion : Keeper_event_queue.fork_completion) =
  let store = Keeper_fork_runner.store runner in
  Eio_guard.run_in_systhread ~label:"fork-pocket" (fun () ->
    Keeper_fork_store.get store ~keeper ~id:completion.fk_id)
;;

let may_open_alone meta =
  Keeper_lifecycle_gate_env.enabled Reactive meta
  || Keeper_lifecycle_gate_env.enabled Proactive meta
;;

let may_wake ~base_path ~keeper ~trace ~enabled stimulus =
  match Keeper_event_queue.fork_completion stimulus with
  | None -> true
  | Some c ->
    enabled && (match find ~base_path with
     | None -> true
     | Some runner ->
       match lookup ~keeper runner c with
       | Error _ -> true
       | Ok None -> false
       | Ok (Some row) ->
         Result.is_ok (Keeper_fork_join.validate row ~keeper ~trace ~post_id:stimulus.post_id c))
;;

type joined =
  { pocket : Yojson.Safe.t
  ; made_in : Ids.Turn_ref.t option list
  }

let read_pocket ~config ~keeper ~trace ~post_id (completion : Keeper_event_queue.fork_completion) =
  let ( let* ) = Result.bind in
  let base_path = config.Workspace.base_path in
  let original = Keeper_registry.observe_current_owner ~base_path keeper in
  let* runner =
    find ~base_path |> Option.to_result ~none:"fork supervisor unavailable" in
  let* found = lookup ~keeper runner completion |> Result.map_error Keeper_fork_store.describe in
  let* row = Option.to_result ~none:"fork not found for this Keeper" found in
  let* project = Eio_guard.run_in_systhread ~label:"fork-recall" (fun () ->
    Keeper_fork_join.prepare row ~keeper ~trace ~post_id completion) in
  let basis = match row.input.source with
    | Dialogue _ -> None
    | Thought _ -> Keeper_fork_basis.capture ~config row.input
    | Panel _ | Panel_delivery _ -> Keeper_execution_basis.capture ~base_path ~keeper_name:keeper in
  let* pocket = match original with
    | Some (_,refresh) when Option.is_none (refresh ()) -> Error "fork owner changed during recall"
    | Some _ -> project ~basis
    | None -> project ~basis:None in
  Ok { pocket; made_in = Keeper_fork_join.made_in row }
;;
