open Masc
open Test_workspace_tasks_fixture

let claim_next config ~agent_name =
  match Workspace.claim_next_r config ~agent_name () with
  | Workspace.Claim_next_claimed { task_id; _ } -> Some task_id
  | Workspace.Claim_next_no_unclaimed -> None
  | Workspace.Claim_next_error detail -> Alcotest.fail (Masc_domain.masc_error_to_string detail)
;;

let test_claim_next_follows_priority () =
  with_test_env (fun config ->
    let add title priority =
      ignore (Masc_test_deps.add_task config ~title ~priority ~description:"")
    in
    add "Low" 5;
    add "High" 1;
    add "Medium" 3;
    Alcotest.(check (list (option string)))
      "the most urgent Task first, until none is left"
      [ Some "task-002"; Some "task-003"; Some "task-001"; None ]
      (List.map
         (fun agent_name -> claim_next config ~agent_name)
         [ "claude"; "gemini"; "claude"; "gemini" ]))
;;

let test_claim_next_skips_done_and_cancelled () =
  with_test_env (fun config ->
    let add title priority =
      ignore (Masc_test_deps.add_task config ~title ~priority ~description:"")
    in
    add "Done Task" 1;
    add "Cancelled Task" 2;
    add "Todo Task" 3;
    claim config ~agent_name:"alice" "task-001";
    complete config ~agent_name:"alice" "task-001";
    ignore (ok (cancel config ~agent_name:"alice" ~reason:"cancelled" "task-002"));
    Alcotest.(check (list (option string)))
      "only the open Task is claimed"
      [ Some "task-003"; None ]
      (List.map (fun agent_name -> claim_next config ~agent_name) [ "claude"; "gemini" ]);
    Alcotest.(check (list string))
      "finished work keeps its status"
      [ "done"; "cancelled"; "claimed" ]
      (List.map
         (fun (task : Masc_domain.task) -> Masc_domain.task_status_to_string task.task_status)
         (Workspace.get_tasks_raw config)))
;;

let test_claim_next_reconciles_stale_agent_current_task () =
  with_test_env (fun config ->
    let agent_name =
      match Workspace.get_agents_raw config with
      | [ agent ] -> agent.Masc_domain.name
      | _ -> Alcotest.fail "expected exactly one bound agent"
    in
    let _ = Masc_test_deps.add_task config ~title:"Cancelled already" ~priority:1 ~description:"" in
    claim config ~agent_name "task-001";
    (match
       Workspace.transition_task_r
         config
         ~agent_name
         ~task_id:"task-001"
         ~action:Masc_domain.Cancel
         ~reason:"terminal stale-cache fixture"
         ()
     with
     | Ok _ -> ()
     | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    let agent_file =
      Filename.concat (Workspace.agents_dir config) (Workspace.safe_filename agent_name ^ ".json")
    in
    let stale_agent =
      match Workspace.read_json config agent_file |> Masc_domain.agent_of_yojson with
      | Ok agent ->
        { agent with status = Masc_domain.Busy; current_task = Some "task-001" }
      | Error msg -> Alcotest.fail ("agent parse failed: " ^ msg)
    in
    Workspace.write_json config agent_file (Masc_domain.agent_to_yojson stale_agent);
    match Workspace.claim_next_r config ~agent_name () with
    | Workspace.Claim_next_no_unclaimed ->
      let agents = Workspace.get_agents_raw config in
      let agent_after =
        List.find_opt
          (fun (agent : Masc_domain.agent) -> String.equal agent.name agent_name)
          agents
      in
      (match agent_after with
       | Some agent ->
         Alcotest.(check (option string))
           "stale current_task cleared"
           None
           agent.current_task;
         Alcotest.(check string)
           "status reset to active"
           "active"
           (Masc_domain.agent_status_to_string agent.status)
       | None -> Alcotest.fail "agent missing after reconcile")
    | _ -> Alcotest.fail "expected no_unclaimed after stale reconcile")
;;

(** An agent that already holds a Task claims the next unclaimed one. *)
let test_claim_next_claims_another_task_while_holding_one () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Alpha" ~priority:1 ~description:"" in
    let _ = Masc_test_deps.add_task config ~title:"Beta" ~priority:2 ~description:"" in
    let first = claim_next config ~agent_name:"claude" in
    let second = claim_next config ~agent_name:"claude" in
    Alcotest.(check (list (option string)))
      "both tasks claimed in priority order"
      [ Some "task-001"; Some "task-002" ]
      [ first; second ];
    let holders =
      Workspace.get_tasks_raw config
      |> List.filter_map (fun (task : Masc_domain.task) ->
        match Masc_domain.task_assignee_of_status task.task_status with
        | Some holder -> Some (task.id, holder)
        | None -> None)
    in
    Alcotest.(check (list (pair string string)))
      "claude holds both tasks"
      [ "task-001", "claude"; "task-002", "claude" ]
      holders)
;;

let done_status assignee =
  Masc_domain.Done
    { assignee; completed_at = Masc_domain.now_iso (); notes = Some "completed" }
;;

let test_release_cycles_keep_the_task_claimable () =
  with_test_env (fun config ->
    let claude = find_agent_name_by_prefix config "claude" in
    let _ = Masc_test_deps.add_task config ~title:"Retryable task" ~priority:1 ~description:"" in
    for _ = 1 to 3 do
      claim config ~agent_name:claude "task-001";
      match Workspace.release_task_r config ~agent_name:claude ~task_id:"task-001" () with
      | Ok _ -> ()
      | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e)
    done;
    let task = task_by_id config "task-001" in
    Alcotest.(check int) "release cycles still tracked" 3 task.cycle_count;
    match Workspace.claim_task_r config ~agent_name:claude ~task_id:"task-001" () with
    | Ok _ -> ()
    | Error e ->
      Alcotest.fail
        ("retryable task should remain claimable: " ^ Masc_domain.masc_error_to_string e))
;;

let test_update_priority () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:5 ~description:"" in
    let update priority =
      match Workspace.update_priority config ~task_id:"task-001" ~priority with
      | Ok (Workspace.Updated { old_priority; new_priority; _ }) ->
        old_priority, new_priority, (task_by_id config "task-001").priority
      | Ok (Workspace.Not_found _) -> Alcotest.fail "updated task was reported missing"
      | Error _ -> Alcotest.fail "priority update failed"
    in
    Alcotest.(check (triple int int int)) "old, new and stored" (5, 1, 1) (update 1);
    Alcotest.(check (triple int int int)) "a negative priority is kept" (1, -1, -1)
      (update (-1)))
;;

let test_update_priority_nonexistent () =
  with_test_env (fun config ->
    let result = Workspace.update_priority config ~task_id:"task-999" ~priority:1 in
    match result with
    | Ok (Workspace.Not_found { task_id }) -> Alcotest.(check string) "task id" "task-999" task_id
    | Ok (Workspace.Updated _) -> Alcotest.fail "missing task was reported updated"
    | Error _ -> Alcotest.fail "missing task returned a storage error")
;;

let test_update_priority_corrupt_backlog_is_error () =
  with_test_env (fun config ->
    Workspace.write_json config (Workspace.backlog_path config) (`String "corrupt");
    match Workspace.update_priority config ~task_id:"task-001" ~priority:1 with
    | Error (Workspace.Backlog_read_error _) -> ()
    | Ok _ -> Alcotest.fail "corrupt backlog was reported as a successful update"
    | Error _ -> Alcotest.fail "corrupt backlog returned the wrong typed error")
;;

let test_claim_task_r_already_claimed () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    claim config ~agent_name:"gemini" "task-001";
    let result = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in
    match result with
    | Error (Masc_domain.Task (Masc_domain.Task_error.AlreadyClaimed _)) -> ()
    | _ -> Alcotest.fail "Expected TaskAlreadyClaimed")
;;

(* Finished work stays finished for every actor, the one who finished it
   included. Running it again is a new Task linked by [predecessor_task_id]. *)
let test_claim_task_r_refuses_finished_work () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Finished" ~priority:1 ~description:"" in
    List.iter
      (fun task_status ->
         update_task config "task-001" (fun task -> { task with task_status });
         List.iter
           (fun agent_name ->
              match Workspace.claim_task_r config ~agent_name ~task_id:"task-001" () with
              | Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState _)) ->
                Alcotest.(check bool) (agent_name ^ ": the status is kept") true
                  ((task_by_id config "task-001").task_status = task_status)
              | Error error ->
                Alcotest.failf "%s was refused for another reason: %s" agent_name
                  (Masc_domain.show_masc_error error)
              | Ok _ -> Alcotest.failf "%s claimed finished work" agent_name)
           [ "bob"; "alice" ])
      [ done_status "alice"
      ; Masc_domain.Cancelled
          { cancelled_by = "alice"
          ; cancelled_at = "2026-07-13T00:00:00Z"
          ; reason = Some "withdrawn"
          }
      ])
;;

let suites =
  [ ( "claims and priority"
    , [ Alcotest.test_case "claim_next follows priority" `Quick test_claim_next_follows_priority
      ; Alcotest.test_case
            "claim_next skips finished work"
            `Quick
            test_claim_next_skips_done_and_cancelled
      ; Alcotest.test_case
            "reconciles stale current_task"
            `Quick
            test_claim_next_reconciles_stale_agent_current_task
      ; Alcotest.test_case
            "claims another task while holding one"
            `Quick
            test_claim_next_claims_another_task_while_holding_one
      ; Alcotest.test_case
            "release cycles keep the task claimable"
            `Quick
            test_release_cycles_keep_the_task_claimable
      ; Alcotest.test_case
            "claim_task_r already claimed"
            `Quick
            test_claim_task_r_already_claimed
      ; Alcotest.test_case
            "claim_task_r refuses finished work"
            `Quick
            test_claim_task_r_refuses_finished_work
      ; Alcotest.test_case "a priority is updated" `Quick test_update_priority
      ; Alcotest.test_case "a priority of a missing Task" `Quick test_update_priority_nonexistent
      ; Alcotest.test_case
            "corrupt backlog is an error"
            `Quick
            test_update_priority_corrupt_backlog_is_error
      ] )
  ]
