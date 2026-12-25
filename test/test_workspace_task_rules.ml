open Masc
open Test_workspace_fixture

let test_add_task_uses_archive_max_id () =
  with_test_env (fun config ->
    let archive_path = Filename.concat (Workspace.masc_dir config) "tasks-archive.json" in
    let archive_json =
      `Assoc [
        ("archived_at", `String "2026-01-01T00:00:00Z");
        ("tasks", `List [
          `Assoc [("id", `String "task-005")];
        ]);
      ]
    in
    Yojson.Safe.to_file archive_path archive_json;

    let created = Masc_test_deps.add_task config ~title:"Archive Test" ~priority:1 ~description:"" in
    Alcotest.(check string) "uses archive max id" "task-006" created.task_id)

(* --- Task Edge Cases --- *)

let test_complete_by_wrong_agent () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Test" ~priority:1 ~description:"" in
    let _ = Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" () in

    (* Provider_f tries to complete claude's task - should fail *)
    (match transition_done_r config ~agent_name:"gemini" ~task_id:"task-001" ~notes:"" with
     | Error (Masc_domain.Task (Masc_domain.Task_error.TransitionRejected
         { task_id; requested_agent; action;
           reason = Masc_domain.Task_error.Current_owner_required { current_assignee };
           _ })) ->
       Alcotest.(check string) "refusal identifies the attempted task" "task-001" task_id;
       Alcotest.(check string) "refusal identifies the attempted actor" "gemini" requested_agent;
       Alcotest.(check bool) "refusal identifies the completion submission" true
         (action = Masc_domain.Submit_for_verification);
       Alcotest.(check string) "refusal identifies the current assignee" "claude" current_assignee
     | Error error ->
       Alcotest.failf "expected the typed owner refusal, received: %s"
         (Masc_domain.masc_error_to_string error)
     | Ok result -> Alcotest.failf "wrong agent completed the task: %s" result);
    let backlog = match Workspace.read_backlog_r config with
      | Ok backlog -> backlog
      | Error detail -> Alcotest.failf "cannot read the final authoritative backlog: %s" detail in
    match backlog.tasks
          |> List.find_opt (fun (task : Masc_domain.task) -> task.id = "task-001") with
    | Some { task_status = Masc_domain.Claimed { assignee; _ }; _ } ->
      Alcotest.(check string) "refused submission preserves the claimed owner" "claude" assignee
    | Some _ -> Alcotest.fail "refused submission changed the task state"
    | None -> Alcotest.fail "refused submission lost the task"
  )

let test_a_claim_names_a_stored_task_and_a_usable_agent () =
  with_test_env (fun config ->
    ignore (Masc_test_deps.add_task config ~title:"Open" ~priority:1 ~description:"");
    let refused label expected ~agent_name ~task_id =
      match Workspace.claim_task_r config ~agent_name ~task_id () with
      | Error error -> Alcotest.(check bool) label true (expected error)
      | Ok _ -> Alcotest.failf "%s was claimed" label
    in
    let open Masc_domain in
    refused "an unknown Task" is_task_not_found ~agent_name:"claude" ~task_id:"task-999";
    refused "an empty Task id"
      (function Task (Task_error.InvalidId _) -> true | _ -> false)
      ~agent_name:"claude" ~task_id:"";
    let bad_name = function Agent (Agent_error.InvalidName _) -> true | _ -> false in
    refused "an empty name" bad_name ~agent_name:"" ~task_id:"task-001";
    refused "a name that is too long" bad_name ~agent_name:(String.make 100 'x')
      ~task_id:"task-001";
    Alcotest.(check bool) "the Task is still open" true
      (match Workspace.get_tasks_raw config with
       | [ { task_status = Todo; _ } ] -> true
       | _ -> false))

let test_one_task_moves_without_the_others () =
  with_test_env (fun config ->
    List.iter
      (fun title ->
         ignore (Masc_test_deps.add_task config ~title ~priority:1 ~description:""))
      [ "A"; "B"; "C" ];
    let moved = function
      | Ok _ -> ()
      | Error error -> Alcotest.fail (Masc_domain.masc_error_to_string error)
    in
    moved (Workspace.claim_task_r config ~agent_name:"claude" ~task_id:"task-001" ());
    moved (Workspace.claim_task_r config ~agent_name:"gemini" ~task_id:"task-002" ());
    moved (transition_done_r config ~agent_name:"claude" ~task_id:"task-001" ~notes:"");
    Alcotest.(check (list (pair string string))) "each Task's own status"
      [ "task-001", "done"; "task-002", "claimed"; "task-003", "todo" ]
      (Workspace.get_tasks_raw config
       |> List.map (fun (task : Masc_domain.task) ->
         task.id, Masc_domain.task_status_to_string task.task_status)
       |> List.sort compare))

(* --- Portal Edge Cases --- *)




(* ============================================================ *)
(* Robustness Tests - Boundary Values & State Consistency       *)
(* ============================================================ *)

(* --- Boundary Value Tests --- *)

let test_a_task_is_stored_as_given () =
  with_test_env (fun config ->
    let given =
      [ "Zero", 0; "High", 999; "Urgent", -1; "日本語タスク", 1; String.make 1000 'x', 1 ]
    in
    List.iter
      (fun (title, priority) ->
         ignore (Masc_test_deps.add_task config ~title ~priority ~description:"中文描述"))
      given;
    Alcotest.(check (list (triple string int string)))
      "title, priority and description"
      (List.map (fun (title, priority) -> title, priority, "中文描述") given)
      (Workspace.get_tasks_raw config
       |> List.map (fun (task : Masc_domain.task) ->
         task.title, task.priority, task.description))
  )

(* === verification-required done guard === *)

let test_default_task_done_requires_verification_submission () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Default Task" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    let direct =
      Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
        ~action:Masc_domain.Done_action
        ~notes:"done" ()
    in
    (match direct with
     | Error e ->
       Alcotest.(check bool) "error requires verification submission" true
         (String_util.contains_substring
            (Masc_domain.masc_error_to_string e)
            "must be submitted for verification")
     | Ok _ -> Alcotest.fail "default task bypassed verification submission");
    Alcotest.(check bool) "default task remains nonterminal" true
      (match find_task config "task-001" with
       | Some { task_status = Masc_domain.Claimed _; _ } -> true
       | Some _ | None -> false))

(** The task surface compares actors by exact identity: a task claimed under the
    canonical "keeper-bob-agent" is not transitionable by the alias
    "keeper-bob". Callers reach the surface through
    [Keeper_tool_shared_runtime.keeper_agent_sender], which yields
    [meta.agent_name], so the canonical spelling is what a keeper actually
    passes. The refusal names the owning identity. *)
let test_an_alias_cannot_start_a_claimed_task () =
  with_test_env (fun config ->
    (* Join with canonical agent name to establish the identity recorded at claim time *)
    let _ = Workspace.bind_session config ~agent_name:"keeper-bob-agent" ~capabilities:["code"] () in
    let _ = Masc_test_deps.add_task config ~title:"Alias Task" ~priority:1 ~description:"" in
    (* Claim using the canonical name — assignee is recorded as "keeper-bob-agent" *)
    (match Workspace.claim_task_r config ~agent_name:"keeper-bob-agent" ~task_id:"task-001" () with
     | Ok _ -> ()
     | Error e -> Alcotest.failf "claim failed: %s" (Masc_domain.show_masc_error e));
    (match Workspace.transition_task_r config ~agent_name:"keeper-bob" ~task_id:"task-001"
             ~action:Masc_domain.Start () with
     | Ok _ -> Alcotest.fail "alias start was accepted for a canonically claimed task"
     | Error e ->
       let message = Masc_domain.show_masc_error e in
       Alcotest.(check bool)
         "refusal names the owning identity"
         true
         (String_util.contains_substring message "keeper-bob-agent"))
  )

let test_an_alias_cannot_cancel_a_claimed_task () =
  with_test_env (fun config ->
    let _ = Workspace.bind_session config ~agent_name:"keeper-bob-agent" ~capabilities:["code"] () in
    let _ = Masc_test_deps.add_task config ~title:"Alias Cancel Task" ~priority:1 ~description:"" in
    (match Workspace.claim_task_r config ~agent_name:"keeper-bob-agent" ~task_id:"task-001" () with
     | Ok _ -> ()
     | Error e -> Alcotest.failf "claim failed: %s" (Masc_domain.show_masc_error e));
    (match Workspace.transition_task_r config ~agent_name:"keeper-bob" ~task_id:"task-001"
             ~action:Masc_domain.Cancel ~reason:"test" () with
     | Ok _ -> Alcotest.fail "alias cancel was accepted for a canonically claimed task"
     | Error e ->
       let message = Masc_domain.show_masc_error e in
       Alcotest.(check bool)
         "refusal names the owning identity"
         true
         (String_util.contains_substring message "keeper-bob-agent"))
  )

(* A Keeper that asked for one status read "No active tasks (all
   done/cancelled)." while other Tasks were open (#53076). *)
let test_an_empty_status_filter_names_the_status () =
  with_test_env (fun config ->
    ignore (Masc_test_deps.add_task config ~title:"Open" ~priority:1 ~description:"");
    (match Workspace.claim_task_r config ~agent_name:"alice" ~task_id:"task-001" () with
     | Ok _ -> ()
     | Error e -> Alcotest.failf "claim failed: %s" (Masc_domain.show_masc_error e));
    List.iter
      (fun status ->
        let name = Masc_domain.Task_status_tag.to_string status in
        let answer = Workspace.list_tasks ~status config in
        Alcotest.(check bool) (name ^ ": the answer names the status") true
          (String_util.contains_substring answer name);
        Alcotest.(check bool) (name ^ ": it does not say that all Tasks are over") false
          (String_util.contains_substring answer "all done/cancelled"))
      Masc_domain.Task_status_tag.[ Todo; Awaiting_verification ])

let suites =
  [ ( "task"
    , [ Alcotest.test_case "a claim names a stored Task and a usable agent" `Quick
        test_a_claim_names_a_stored_task_and_a_usable_agent
      ; Alcotest.test_case "one Task moves without the others" `Quick
        test_one_task_moves_without_the_others
      ; Alcotest.test_case "complete by wrong agent" `Quick test_complete_by_wrong_agent
      ; Alcotest.test_case "a task is stored as given" `Quick
        test_a_task_is_stored_as_given
      ; Alcotest.test_case "task id uses archive max" `Quick test_add_task_uses_archive_max_id
      ; Alcotest.test_case "an empty status filter names the status" `Quick
        test_an_empty_status_filter_names_the_status
      ; Alcotest.test_case "default task done requires verification submission" `Quick
        test_default_task_done_requires_verification_submission
      ; Alcotest.test_case "an alias cannot start a Task claimed under the full name" `Quick test_an_alias_cannot_start_a_claimed_task
      ; Alcotest.test_case "an alias cannot cancel a Task claimed under the full name" `Quick test_an_alias_cannot_cancel_a_claimed_task
      ] )
  ]
