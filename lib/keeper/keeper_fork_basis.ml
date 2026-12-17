let ( let* ) = Option.bind

let linked_goals config id =
  let* registry = Workspace_goal_index.read_goal_task_links_authoritative_r config
    |> Result.to_option in
  let ids = List.filter_map (fun (goal, tasks) ->
    if List.mem id tasks then Some goal else None) registry |> List.sort_uniq String.compare in
  match ids with
  | [] -> Some []
  | _ :: _ ->
    let* goals = Goal_store.load_goals_by_id_result config |> Result.to_option in
    let rec collect reversed = function
      | [] -> Some (List.rev reversed)
      | id :: rest ->
        let* goal = Goal_store.Goal_id_map.find_opt id goals in
        collect (Goal_store.goal_to_yojson goal :: reversed) rest in
    collect [] ids
;;

let task_evidence config = function
  | None -> Some `Null
  | Some id ->
    let* source = Workspace.read_backlog_observation_with_source_r config |> Result.to_option in
    (match source.recovered_from with
     | Some _ -> None
     | None ->
       let* task = Workspace_task_lifecycle.find_for_update ~task_id:id source.observed_backlog.tasks
         |> Result.to_option |> Option.join in
       let* goals = linked_goals config id in
       Some (`List [Masc_domain.task_to_yojson task; `List goals]))
;;

let assignment (meta:Keeper_meta_contract.keeper_meta) =
  Option.map Keeper_id.Task_id.to_string meta.current_task_id
;;

let capture ~config (input:Keeper_fork.input) =
  let base_path = config.Workspace.base_path in
  let* entry, refresh = Keeper_registry.observe_current_owner ~base_path input.keeper in
  let* uid = entry.meta.keeper_id in
  let valid (entry:Keeper_registry_types.registry_entry) =
    Option.exists (Keeper_id.Uid.equal uid) entry.meta.keeper_id &&
    String.equal input.trace (Keeper_id.Trace_id.to_string entry.meta.runtime.trace_id) in
  if not (valid entry && Option.equal String.equal input.task (assignment entry.meta))
  then None
  else
    let stamp =
      let* evidence = match input.task with
        | None -> Some `Null
        | Some _ ->
          (* The workspace backend needs an Eio context, including for
             a negative lookup of an absent Goal link registry. *)
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            task_evidence config input.task) in
      Some (Keeper_fork.digest (`List [`String "keeper-fork-task-v1";
        `String (Keeper_id.Uid.to_string uid); `String input.trace; `String input.parent; evidence]))
    in
    let latest = refresh () in
    Keeper_fork_laws.retained_basis (Option.equal String.equal)
      (Option.exists valid latest) input.task
      (Option.map (fun (e:Keeper_registry_types.registry_entry) -> assignment e.meta) latest) stamp
;;
