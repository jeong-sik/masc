open Masc
open Test_workspace_tasks_fixture

let latest_ring_seq () =
  match Log.Ring.recent ~limit:1 () with
  | entry :: _ -> entry.seq
  | [] -> 0
;;

let detail_string details key =
  match details with
  | `Assoc fields ->
    (match List.assoc_opt key fields with
     | Some (`String value) -> Some value
     | _ -> None)
  | _ -> None
;;

let detail_matches details expected =
  List.for_all
    (fun (key, value) ->
       match detail_string details key with
       | Some actual -> String.equal actual value
       | None -> false)
    expected
;;

let audit_has_entry entries ~agent_id ~action ~details =
  List.exists
    (fun (entry : Masc_test_deps.Audit_rows.row) ->
       String.equal entry.agent_id agent_id
       && Masc_test_deps.Audit_rows.has_action action entry
       && detail_matches entry.details details)
    entries
;;

let ring_has_entry entries ~details =
  List.exists
    (fun (entry : Log.Ring.entry) -> detail_matches entry.details details)
    entries
;;

let test_join_leave_emit_observability () =
  with_test_env (fun config ->
    let before_seq = latest_ring_seq () in
    ignore
      (Workspace.bind_session config ~agent_name:"gemini" ~capabilities:[ "review" ] ());
    let gemini = find_agent_name_by_prefix config "gemini" in
    ignore (Workspace.end_session config ~agent_name:gemini);
    let audit_entries = Masc_test_deps.Audit_rows.read config in
    Alcotest.(check bool)
      "audit join recorded"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:gemini
         ~action:(Audit_log.Custom "agent_session_bound")
         ~details:[ "event_family", "agent_lifecycle"; "event_kind", "session_bound" ]);
    Alcotest.(check bool)
      "audit leave recorded"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:gemini
         ~action:(Audit_log.Custom "agent_session_ended")
         ~details:[ "event_family", "agent_lifecycle"; "event_kind", "session_ended" ]);
    let telemetry_events = Telemetry_eio.read_all_events config in
    let has_bound =
      List.exists
        (fun (entry : Telemetry_eio.event_record) ->
           match entry.event with
           | Telemetry_eio.Agent_session_bound { agent_id; _ } -> String.equal agent_id gemini
           | _ -> false)
        telemetry_events
    in
    let has_left =
      List.exists
        (fun (entry : Telemetry_eio.event_record) ->
           match entry.event with
           | Telemetry_eio.Agent_unbound { agent_id; reason } ->
             String.equal agent_id gemini && String.equal reason "session_ended"
           | _ -> false)
        telemetry_events
    in
    Alcotest.(check bool) "telemetry session bound recorded" true has_bound;
    Alcotest.(check bool) "telemetry leave recorded" true has_left;
    let ring_entries =
      Log.Ring.recent ~limit:50 ~module_filter:"Workspace" ~since_seq:before_seq ()
    in
    Alcotest.(check bool)
      "ring join recorded"
      true
      (ring_has_entry
         ring_entries
         ~details:
           [ "event_family", "agent_lifecycle"; "event_kind", "session_bound"; "agent_id", gemini ]);
    Alcotest.(check bool)
      "ring leave recorded"
      true
      (ring_has_entry
         ring_entries
         ~details:
           [ "event_family", "agent_lifecycle"
           ; "event_kind", "session_ended"
           ; "agent_id", gemini
           ]))
;;

let test_terminal_telemetry_preserves_duration_coverage () =
  with_test_env (fun config ->
    let agent_name = "timing-keeper" and at = "2026-01-01T00:00:00Z" in
    let start = Option.get (Masc_domain.parse_iso8601_opt at) in
    let observe task_id action from_status to_status now =
      let duration_ms = Workspace_task_classify.task_duration_ms_since ~now from_status in
      (Atomic.get Workspace_hooks.observe_task_fn) config
        (Workspace_hooks.Task_moved
           { task_id; agent_name; action; from_status; to_status; notes = None; reason = None
           ; handoff = None; duration_ms; authority = None })
    in
    let active = Masc_domain.InProgress { assignee = agent_name; started_at = at } in
    let submitted = Masc_domain.AwaitingVerification
      { assignee = agent_name; started_at = at; submitted_at = at; verification_id = "proof" } in
    let cancelled = Masc_domain.Cancelled
      { cancelled_by = agent_name; cancelled_at = "2025-12-31T23:59:59Z"; reason = None } in
    let done_at completed_at = Masc_domain.Done { assignee = agent_name; completed_at; notes = None } in
    observe "a-clock-reversed" Cancel active cancelled (start -. 1.0);
    observe "b-same-clock" Done_action submitted (done_at at) start;
    observe "c-measured" Done_action submitted (done_at "2026-01-01T00:00:02Z") (start +. 2.);
    let readings = Telemetry_eio.read_all_events config |> List.filter_map
      (fun (row : Telemetry_eio.event_record) -> match row.event with
        | Task_completed { task_id; duration_ms; success }
          when List.mem task_id ["a-clock-reversed"; "b-same-clock"; "c-measured"] ->
          Some (task_id, (success, duration_ms))
        | _ -> None) |> List.sort compare in
    Alcotest.(check (list (pair string (pair bool (option int))))) "recorded terminal outcomes and elapsed time"
      ["a-clock-reversed", (false, None); "b-same-clock", (true, Some 0);
       "c-measured", (true, Some 2000)] readings)
;;

let test_task_transitions_emit_observability () =
  with_test_env (fun config ->
    let before_seq = latest_ring_seq () in
    let claude = find_agent_name_by_prefix config "claude" in
    let _ = Masc_test_deps.add_task config ~title:"Observed Task" ~priority:1 ~description:"" in
    claim config ~agent_name:claude "task-001";
    ignore
      (ok
         (Workspace.transition_task_r config ~agent_name:claude ~task_id:"task-001"
            ~action:Masc_domain.Start ()));
    complete config ~agent_name:claude "task-001";
    let audit_entries = Masc_test_deps.Audit_rows.read config in
    Alcotest.(check bool)
      "audit claim recorded"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:claude
         ~action:Audit_log.ClaimTask
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "claim"
           ; "task_id", "task-001"
           ]);
    Alcotest.(check bool)
      "audit start recorded"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:claude
         ~action:Audit_log.StartTask
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "start"
           ; "task_id", "task-001"
           ]);
    Alcotest.(check bool)
      "audit submission recorded"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:claude
         ~action:(Audit_log.Custom "task_submit_for_verification")
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "submit_for_verification"
           ; "task_id", "task-001"
           ]);
    Alcotest.(check bool)
      "completion records the assignee and the operator who approved it"
      true
      (audit_has_entry
         audit_entries
         ~agent_id:claude
         ~action:Audit_log.DoneTask
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "done"
           ; "task_id", "task-001"
           ; "authority", "operator-test"
           ]);
    Alcotest.(check bool)
      "no approval is synthesised for a done transition"
      false
      (List.exists
         (Masc_test_deps.Audit_rows.has_action (Audit_log.Custom "task_approve"))
         audit_entries);
    let telemetry_events = Telemetry_eio.read_all_events config in
    let has_started =
      List.exists
        (fun (entry : Telemetry_eio.event_record) ->
           match entry.event with
           | Telemetry_eio.Task_started { task_id; agent_id } ->
             String.equal task_id "task-001" && String.equal agent_id claude
           | _ -> false)
        telemetry_events
    in
    let has_completed =
      List.exists
        (fun (entry : Telemetry_eio.event_record) ->
           match entry.event with
           | Telemetry_eio.Task_completed { task_id; success; _ } ->
             String.equal task_id "task-001" && success
           | _ -> false)
        telemetry_events
    in
    Alcotest.(check bool) "telemetry start recorded" true has_started;
    Alcotest.(check bool) "telemetry completion recorded" true has_completed;
    let ring_entries =
      Log.Ring.recent ~limit:50 ~module_filter:"Task" ~since_seq:before_seq ()
    in
    Alcotest.(check bool)
      "ring claim recorded"
      true
      (ring_has_entry
         ring_entries
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "claim"
           ; "task_id", "task-001"
           ]);
    Alcotest.(check bool)
      "ring start recorded"
      true
      (ring_has_entry
         ring_entries
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "start"
           ; "task_id", "task-001"
           ]);
    (* A verdict-produced Done is observed as the Done it is; "approve" was
       never a [task_action] and so never a transition value. The authority
       rides in the details, not in the transition name. *)
    Alcotest.(check bool)
      "ring completion recorded"
      true
      (ring_has_entry
         ring_entries
         ~details:
           [ "event_family", "task_transition"
           ; "transition", "done"
           ; "task_id", "task-001"
           ]))
;;

let test_task_activity_uses_explicit_actor_kind () =
  with_test_env (fun config ->
    let previous = Atomic.get Workspace_hooks.activity_emit_fn in
    let emitted = ref [] in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.activity_emit_fn previous)
      (fun () ->
         Atomic.set
           Workspace_hooks.activity_emit_fn
           (fun _config ~actor ?subject:_ ~kind ~payload:_ ~tags:_ () ->
              emitted := (actor.Workspace_hooks.kind, actor.id, kind) :: !emitted);
         let agent_name = "keeper-spoof-agent" in
         ignore (Workspace.bind_session config ~agent_name ~capabilities:[ "test" ] ());
         let _ =
           Masc_test_deps.add_task
             config
             ~title:"Actor boundary task"
             ~priority:1
             ~description:""
         in
         (match Workspace.claim_task_r config ~agent_name ~task_id:"task-001" () with
          | Ok _ -> ()
          | Error err ->
            Alcotest.failf "claim_task_r failed: %s" (Masc_domain.show_masc_error err));
         (match
            Workspace.link_task_execution_artifacts_r
              config
              ~task_id:"task-001"
              ~session_id:"session-actor-boundary"
              ()
          with
          | Ok _ -> ()
          | Error err ->
            Alcotest.failf
              "link_task_execution_artifacts_r failed: %s"
              (Masc_domain.show_masc_error err));
         let has_event ~actor_kind ~actor_id ~event_kind =
           List.exists
             (fun (actual_kind, actual_id, actual_event) ->
                String.equal actual_kind actor_kind
                && String.equal actual_id actor_id
                && String.equal actual_event event_kind)
             !emitted
         in
         Alcotest.(check bool)
           "agent mutation emits agent actor"
           true
           (has_event
              ~actor_kind:"agent"
              ~actor_id:agent_name
              ~event_kind:(Event_kind.Task.to_string Event_kind.Task.Claimed));
         Alcotest.(check bool)
           "system mutation emits explicit system actor"
           true
           (has_event
              ~actor_kind:"system"
              ~actor_id:"system"
              ~event_kind:(Event_kind.Task.to_string Event_kind.Task.Linked))))
;;

let suites =
  [ ( "what a move reports"
    , [ Alcotest.test_case
            "join leave fan-out"
            `Quick
            test_join_leave_emit_observability
      ; Alcotest.test_case
            "task transitions fan-out"
            `Quick
            test_task_transitions_emit_observability
      ; Alcotest.test_case "terminal Task duration coverage in telemetry" `Quick
            test_terminal_telemetry_preserves_duration_coverage
      ; Alcotest.test_case
            "task activity actor kind is explicit"
            `Quick
            test_task_activity_uses_explicit_actor_kind
      ] )
  ]
