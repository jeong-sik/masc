open Masc
open Test_workspace_fixture

let keeper_meta_for_goal_filter agent_name =
  let json =
    `Assoc
      [ ("name", `String agent_name)
      ; ("trace_id", `String "trace-goal-filter")
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> meta
  | Error err -> Alcotest.fail ("keeper_meta_for_goal_filter failed: " ^ err)

(* Keepers can claim without a materialized [.masc/agents/] record. The keeper
   backlog failed-task count must exclude the keeper's own claimed task so it
   does not re-trigger a self-wake loop. *)
let test_read_backlog_snapshot_excludes_self_owned_orphan () =
  with_test_env (fun config ->
    let keeper = "keeper-self-filter-agent" in
    let _ = Workspace.bind_session config ~agent_name:keeper ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:keeper ~task_id:"task-001" () in
    delete_agent config ~agent_name:keeper;
    let meta = keeper_meta_for_self_filter keeper in
    let snapshot =
      Keeper_world_observation_inputs.read_backlog_snapshot
        ~config
        ~meta
        ~active_goals:(Keeper_world_observation_inputs.in_progress_goal_ids ~config)
    in
    Alcotest.(check int)
      "keeper's own orphan excluded from failed count"
      0
      snapshot.failed_count
  )

let test_read_backlog_snapshot_falls_back_to_unscoped_claimable_task () =
  with_test_env (fun config ->
    let keeper = "keeper-goal-filter-agent" in
    let _ =
      Masc_test_deps.add_task config ~goal_id:"goal-b" ~title:"Goal B work"
        ~priority:1 ~description:""
    in
    let meta = keeper_meta_for_goal_filter keeper in
    let snapshot =
      Keeper_world_observation_inputs.read_backlog_snapshot
        ~config
        ~meta
        ~active_goals:(Keeper_world_observation_inputs.in_progress_goal_ids ~config)
    in
    Alcotest.(check int)
      "claimable count falls back to unscoped todo"
      1
      (List.length snapshot.claimable_tasks)
  )

let test_read_backlog_snapshot_preserves_unreadable_observation () =
  with_test_env (fun config ->
    let task_id =
      match Keeper_id.Task_id.of_string "task-001" with
      | Ok task_id -> task_id
      | Error message -> Alcotest.fail message
    in
    let current_task_meta =
      { (keeper_meta_for_self_filter "keeper-backlog-recovery-agent") with
        current_task_id = Some task_id
      }
    in
    (* The recovery snapshot can only preserve a task the store already held;
       the setup step that creates it was missing. *)
    let _ =
      Masc_test_deps.add_task
        config
        ~title:"Backlog recovery observation"
        ~priority:1
        ~description:""
    in
    let write_corrupt path =
      Out_channel.with_open_text path (fun channel ->
        output_string channel "{\"tasks\":\"not-current\"}")
    in
    write_corrupt (Workspace.backlog_path config);
    (match
       Keeper_world_observation_inputs.read_current_task
         ~config
         ~meta:current_task_meta
     with
     | Keeper_world_observation_inputs.Recovered_current_task { task; recovery = _ } ->
       Alcotest.(check string) "recovered task id" "task-001" task.id
     | Keeper_world_observation_inputs.No_current_task
     | Keeper_world_observation_inputs.Current_task _
     | Keeper_world_observation_inputs.Current_task_missing _
     | Keeper_world_observation_inputs.Current_task_unavailable _ ->
       Alcotest.fail "valid recovery source was not preserved");
    let meta = keeper_meta_for_self_filter "keeper-backlog-recovery-agent" in
    let snapshot =
      Keeper_world_observation_inputs.read_backlog_snapshot
        ~config
        ~meta
        ~active_goals:(Keeper_world_observation_inputs.in_progress_goal_ids ~config)
    in
    Alcotest.(check int) "recovery unclaimed count is inert" 0 snapshot.unclaimed_count;
    Alcotest.(check int)
      "recovery claimable rows are inert"
      0
      (List.length snapshot.claimable_tasks);
    Alcotest.(check int) "recovery failed count is inert" 0 snapshot.failed_count;
    Alcotest.(check (option int))
      "recovery has no authoritative revision"
      None
      snapshot.revision;
    write_corrupt (Workspace.backlog_recovery_path config);
    let meta = keeper_meta_for_self_filter "keeper-backlog-failure-agent" in
    let snapshot =
      Keeper_world_observation_inputs.read_backlog_snapshot
        ~config
        ~meta
        ~active_goals:(Keeper_world_observation_inputs.in_progress_goal_ids ~config)
    in
    Alcotest.(check int)
      "unreadable unclaimed count is inert"
      0
      snapshot.unclaimed_count;
    Alcotest.(check int)
      "unreadable claimable rows are inert"
      0
      (List.length snapshot.claimable_tasks);
    Alcotest.(check int) "unreadable failed count is inert" 0 snapshot.failed_count;
    Alcotest.(check (option int))
      "unreadable backlog has no fabricated revision"
      None
      snapshot.revision;
    let board_event : Keeper_world_observation.pending_board_event =
      { event_kind = Board_post_created Addressed
      ; post_id = "post-backlog-unreadable"
      ; author = "peer"
      ; title = Some "independent stimulus"
      ; preview = Some "board event must survive a backlog read failure"
      ; hearth = None
      ; post_kind = Board.Human_post
      ; updated_at = 0.0
      ; explicit_mention = false
      ; matched_targets = []
      ; latest_external_author = None
      ; latest_external_preview = None
      }
    in
    let observation =
      Keeper_world_observation.observe
        ~pending_board_events:[ board_event ]
        ~config
        ~meta
    in
    Alcotest.(check (option int))
      "world observation preserves unreadable backlog"
      None
      observation.backlog_revision;
    Alcotest.(check int)
      "independent board stimulus survives unreadable backlog"
      1
      (List.length observation.pending_board_events))

let test_read_current_task_preserves_unavailable_and_missing () =
  with_test_env (fun config ->
    let task_id =
      match Keeper_id.Task_id.of_string "task-001" with
      | Ok task_id -> task_id
      | Error message -> Alcotest.fail message
    in
    (* The phases below remove this task and then corrupt the store, so the
       first phase needs it to exist; the setup step was missing. *)
    let _ =
      Masc_test_deps.add_task
        config
        ~title:"Current task observation"
        ~priority:1
        ~description:""
    in
    let meta =
      { (keeper_meta_for_self_filter "keeper-current-task-observation-agent") with
        current_task_id = Some task_id
      }
    in
    (match Keeper_world_observation_inputs.read_current_task ~config ~meta with
     | Keeper_world_observation_inputs.Current_task _ -> ()
     | Keeper_world_observation_inputs.No_current_task
     | Keeper_world_observation_inputs.Recovered_current_task _
     | Keeper_world_observation_inputs.Current_task_missing _
     | Keeper_world_observation_inputs.Current_task_unavailable _ ->
       Alcotest.fail "existing task was not observed");
    let backlog = Workspace.read_backlog config in
    let without_task = { backlog with tasks = [] } in
    (match Workspace.write_backlog_result config without_task with
     | Ok _ -> ()
     | Error message -> Alcotest.fail message);
    (match Keeper_world_observation_inputs.read_current_task ~config ~meta with
     | Keeper_world_observation_inputs.Current_task_missing { task_id = missing; recovery = None } ->
       Alcotest.(check string)
         "missing task id"
         "task-001"
         (Keeper_id.Task_id.to_string missing)
     | Keeper_world_observation_inputs.Current_task_missing { recovery = Some _; _ } ->
       Alcotest.fail "missing task unexpectedly came from a recovery snapshot"
     | Keeper_world_observation_inputs.No_current_task
     | Keeper_world_observation_inputs.Current_task _
     | Keeper_world_observation_inputs.Recovered_current_task _
     | Keeper_world_observation_inputs.Current_task_unavailable _ ->
       Alcotest.fail "missing task was not distinguished from unavailable");
    let write_corrupt path =
      Out_channel.with_open_text path (fun channel ->
        output_string channel "{\"tasks\":\"not-current\"}")
    in
    write_corrupt (Workspace.backlog_path config);
    write_corrupt (Workspace.backlog_recovery_path config);
    match Keeper_world_observation_inputs.read_current_task ~config ~meta with
    | Keeper_world_observation_inputs.Current_task_unavailable { task_id = unavailable; error } ->
      Alcotest.(check string)
        "unavailable task id"
        "task-001"
        (Keeper_id.Task_id.to_string unavailable);
      Alcotest.(check bool)
        "unavailable error remains visible"
        true
        (String.length error > 0)
    | Keeper_world_observation_inputs.No_current_task
    | Keeper_world_observation_inputs.Current_task _
    | Keeper_world_observation_inputs.Recovered_current_task _
    | Keeper_world_observation_inputs.Current_task_missing _ ->
      Alcotest.fail "unreadable backlog did not remain explicitly unavailable")

let observation_store_jobs () =
  let open Yojson.Safe.Util in
  let lanes = Pool_wait.to_json () in
  [ "read"; "background" ]
  |> List.concat_map (fun lane -> lanes |> member lane |> member "by_name" |> to_list)
  |> List.filter (fun job ->
    String.ends_with ~suffix:"Keeper_world_observation.read_goals_tasks_and_schedules"
      (job |> member "name" |> to_string))
  |> List.fold_left (fun total job -> total + (job |> member "count" |> to_int)) 0
;;

(* A Keeper builds an observation at every wake. The Goal, Task and schedule
   stores go to a worker as one job, and the caller gets the rows a read
   without a pool gives. *)
let test_an_observation_reads_its_stores_in_one_job () =
  with_one_worker_pool (fun ~clock:_ (_ : Domain_pool.t) config ->
    List.iter
      (fun title -> ignore (Masc_test_deps.add_task config ~title ~priority:1 ~description:""))
      [ "first"; "second" ];
    let meta = keeper_meta_for_goal_filter "keeper-pool-observation" in
    let active_goals = Keeper_world_observation_inputs.in_progress_goal_ids ~config in
    let ids rows =
      List.map
        (fun (row : Keeper_world_observation_inputs.claimable_task_identity) ->
           Keeper_id.Task_id.to_string row.task_id)
        rows
    in
    let expected =
      ids
        (Keeper_world_observation_inputs.read_backlog_snapshot ~config ~meta ~active_goals)
          .claimable_tasks
    in
    Alcotest.(check int) "both tasks are claimable" 2 (List.length expected);
    let before = observation_store_jobs () in
    let own_cycle =
      Keeper_world_observation.observe ~pending_board_events:[] ~config ~meta
    in
    Alcotest.(check int) "a cycle's observation is one job" (before + 1)
      (observation_store_jobs ());
    Alcotest.(check (list string)) "with the rows the store holds" expected
      (ids own_cycle.claimable_tasks);
    let direct =
      Keeper_world_observation.observe_direct_keeper_msg ~config ~meta ~active_goals
    in
    Alcotest.(check int) "so is a direct message's" (before + 2) (observation_store_jobs ());
    Alcotest.(check (list string)) "with the same rows" expected (ids direct.claimable_tasks))
;;

let suites =
  [ ( "observation"
    , [ Alcotest.test_case "backlog snapshot excludes self-owned orphan" `Quick
        test_read_backlog_snapshot_excludes_self_owned_orphan
      ; Alcotest.test_case "backlog snapshot falls back to unscoped claimable"
        `Quick
        test_read_backlog_snapshot_falls_back_to_unscoped_claimable_task
      ; Alcotest.test_case "backlog snapshot preserves unreadable observation" `Quick
        test_read_backlog_snapshot_preserves_unreadable_observation
      ; Alcotest.test_case "an observation reads its stores in one job" `Quick
        test_an_observation_reads_its_stores_in_one_job
      ; Alcotest.test_case "read current task preserves unavailable and missing" `Quick
        test_read_current_task_preserves_unavailable_and_missing
      ] )
  ]
