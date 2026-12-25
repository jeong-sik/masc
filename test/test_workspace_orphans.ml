open Masc
open Test_workspace_fixture

let test_audit_orphan_tasks () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Orphan Candidate" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    (* While agent is active, no orphans *)
    let orphans_before = Workspace.audit_orphan_tasks config in
    Alcotest.(check int) "no orphans while active" 0 (List.length orphans_before);
    delete_agent config ~agent_name:test_agent_a;
    (* Now the task is orphaned (claimed by test_agent_a but agent is gone) *)
    let orphans_after = Workspace.audit_orphan_tasks config in
    Alcotest.(check int) "one orphan detected" 1 (List.length orphans_after);
    let (task, assignee) = List.hd orphans_after in
    Alcotest.(check string) "orphan assignee" test_agent_a assignee;
    Alcotest.(check string) "orphan task id" "task-001" task.id;
    Alcotest.(check int)
      "provided task snapshot is authoritative"
      0
      (List.length (Workspace.audit_orphan_tasks_in_tasks config []))
  )

let test_audit_orphan_awaiting_verification_tasks () =
  with_test_env (fun config ->
    (
        let _ =
          Masc_test_deps.add_task config ~title:"Verification Orphan Candidate"
            ~priority:1 ~description:""
        in
        let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
        let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
        match
          Workspace.transition_task_r config ~agent_name:test_agent_a
            ~task_id:"task-001" ~action:Masc_domain.Submit_for_verification
            ~notes:"verification orphan setup notes"
            ()
        with
        | Error err ->
            Alcotest.failf "submit for verification failed: %s"
              (Masc_domain.show_masc_error err)
        | Ok _ ->
            let orphans_before = Workspace.audit_orphan_tasks config in
            Alcotest.(check int) "no verification orphans while active" 0
              (List.length orphans_before);
            delete_agent config ~agent_name:test_agent_a;
            let orphans_after = Workspace.audit_orphan_tasks config in
            Alcotest.(check int) "one verification orphan detected" 1
              (List.length orphans_after);
            let (task, assignee) = List.hd orphans_after in
            Alcotest.(check string) "verification orphan assignee" test_agent_a
              assignee;
            Alcotest.(check string) "verification orphan task id" "task-001"
              task.id))

let test_audit_orphan_ignores_elapsed_last_seen_for_active_agent () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Observed Task" ~priority:1 ~description:"" in
    let agent = "observed-active-agent" in
    let _ = Workspace.bind_session config ~agent_name:agent ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:agent ~task_id:"task-001" () in
    Workspace.update_local_agent_state config ~agent_name:agent (fun record ->
      { record with last_seen = "2020-01-01T00:00:00Z" });
    let orphans = Workspace.audit_orphan_tasks config in
    Alcotest.(check int) "elapsed last_seen cannot orphan an active task" 0
      (List.length orphans)
  )

let assert_prefixed_identity_does_not_claim_membership ~assignee ~active_name =
  with_test_env (fun config ->
    let _ =
      Masc_test_deps.add_task
        config
        ~title:"Identity Boundary"
        ~priority:1
        ~description:""
    in
    let backlog = Workspace.read_backlog config in
    let tasks =
      List.map
        (fun (task : Masc_domain.task) ->
           if String.equal task.id "task-001"
           then
             { task with
               task_status =
                 Masc_domain.Claimed { assignee; claimed_at = "2026-01-01T00:00:00Z" }
             }
           else task)
        backlog.tasks
    in
    Workspace.write_backlog config { backlog with tasks };
    let state = Workspace.read_state config in
    Workspace.write_state
      config
      { state with active_agents = active_name :: state.active_agents };
    let orphans = Workspace.audit_orphan_tasks config in
    Alcotest.(check bool)
      (Printf.sprintf "%s does not confer identity to %s" active_name assignee)
      true
      (List.exists
         (fun ((task : Masc_domain.task), orphan_assignee) ->
            String.equal task.id "task-001"
            && String.equal orphan_assignee assignee)
         orphans))

let test_audit_orphan_requires_exact_registered_identity () =
  assert_prefixed_identity_does_not_claim_membership
    ~assignee:"alice"
    ~active_name:"alice-worker";
  assert_prefixed_identity_does_not_claim_membership
    ~assignee:"alice-worker"
    ~active_name:"alice"

let test_keeper_tasks_audit_excludes_self_owned_orphan () =
  with_test_env (fun config ->
    let keeper = "keeper-task-audit-self-filter-agent" in
    let _ = Workspace.bind_session config ~agent_name:keeper ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:keeper ~task_id:"task-001" () in
    delete_agent config ~agent_name:keeper;
    let meta = keeper_meta_for_self_filter keeper in
    let payload =
      Keeper_tool_task_runtime.handle_keeper_task_tool
        ~config
        ~meta
        ~name:"keeper_tasks_audit"
        ~args:(`Assoc [])
      |> Yojson.Safe.from_string
    in
    let orphan_count =
      Yojson.Safe.Util.(payload |> member "orphan_count" |> to_int)
    in
    Alcotest.(check int) "keeper's own orphan excluded from audit" 0 orphan_count
  )

let suites =
  [ ( "orphan"
    , [ Alcotest.test_case "audit orphan tasks" `Quick test_audit_orphan_tasks
      ; Alcotest.test_case
        "audit orphan awaiting verification tasks"
        `Quick
        test_audit_orphan_awaiting_verification_tasks
      ; Alcotest.test_case "audit orphan ignores elapsed last_seen" `Quick
        test_audit_orphan_ignores_elapsed_last_seen_for_active_agent
      ; Alcotest.test_case "audit orphan requires exact identity" `Quick
        test_audit_orphan_requires_exact_registered_identity
      ; Alcotest.test_case "keeper tasks audit excludes self-owned orphan" `Quick
        test_keeper_tasks_audit_excludes_self_owned_orphan
      ] )
  ]
