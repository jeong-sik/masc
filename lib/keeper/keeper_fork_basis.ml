let ( let* ) = Option.bind

module Laws = Keeper_fork_laws
module Membership = Workspace_goal_membership
module Backlog = Workspace_backlog

let linked_goals config task_id =
  let* ids = Workspace_goal_index.task_goals_authoritative_r config ~task_id
    |> Result.to_option in
  match ids with
  | [] -> Some []
  | _ :: _ ->
    let* goals = match Goal_store.load_source config with
      | Available state -> Some state.goals
      | Unavailable _ | Uninitialized -> None in
    let rec collect reversed = function
      | [] -> Some (List.rev reversed)
      | id :: rest ->
        let* goal = Laws.unique_goal
          (fun (g:Goal_store.goal) -> String.equal (String.trim g.id) id)
          (fun g -> String.equal g.id id) goals in
        collect (Goal_store.goal_to_yojson goal :: reversed) rest in
    collect [] ids
;;

let task_evidence config keeper id =
  (* Use the same lease order as assignment. Fork submission can already
     hold intake. Neither a busy writer nor a saturated shared worker may
     make intake wait for another reader. Only the optional prior is lost. *)
  let enter path f =
    match Workspace_utils.try_with_file_lock config (path config) f with
    | Lock_acquired result -> result
    | Lock_contended | Lock_unavailable _ -> None in
  Executor_pool_ref.with_worker_context (fun () ->
    enter Membership.goals_path (fun () ->
    enter Membership.backlog_lock_path (fun () ->
    enter Membership.goal_task_links_lock_path (fun () ->
      let* snapshot = Backlog.read_prepared_backlog_r config
        |> Result.to_option in
      let* task = Workspace_task_lifecycle.find_for_update ~task_id:id snapshot.backlog.tasks
        |> Result.to_option |> Option.join in
      let active = Backlog.Task_id_map.find_opt id snapshot.active_assignees_by_task_id
        |> Option.exists (Workspace_task_classify.same_task_actor config keeper) in
      let candidate =
        let* goals = linked_goals config id in
        Some (`List [Masc_domain.task_to_yojson task; `List goals]) in
      let held = Result.is_ok (Membership.commit config (fun () -> ())) in
      Laws.seal_evidence held active candidate))))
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
        | Some id -> task_evidence config input.keeper id in
      Some (Keeper_fork.digest (`List [`String "keeper-fork-task-v1";
        `String (Keeper_id.Uid.to_string uid); `String input.trace; `String input.parent; evidence]))
    in
    let latest = refresh () in
    Keeper_fork_laws.retained_basis (Option.equal String.equal)
      (Option.exists valid latest) input.task
      (Option.map (fun (e:Keeper_registry_types.registry_entry) -> assignment e.meta) latest) stamp
;;
