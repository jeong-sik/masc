open Masc
open Test_workspace_fixture

(* Records done-hook dispatch targets while [f] runs, restoring the previous
   hook.  Observes [hebbian_on_task_done_fn] because it receives the assignee
   the completion side effects are keyed on. *)
let with_done_hook_recorder f =
  let recorded = ref [] in
  let prev =
    Atomic.exchange Workspace_hooks.hebbian_on_task_done_fn
      (fun _config ~assignee ~active_agents:_ ->
        recorded := assignee :: !recorded)
  in
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.hebbian_on_task_done_fn prev)
    (fun () -> f recorded)

let with_verdict_projection_recorders f =
  let terminal = ref [] in
  let notifications = ref [] in
  let previous_terminal =
    Atomic.exchange Workspace_hooks.task_terminal_committed_fn
      (fun _config ~actor ~(task : Masc_domain.task) ->
        terminal := (actor, task.id) :: !terminal;
        Workspace_hooks.Task_terminal_delivered)
  in
  let previous_notification =
    Atomic.exchange Workspace_hooks.verification_notify_verdict_fn
      (fun _config ~task_id ~producer:_ ~authority ~verification_id ~decision ->
        notifications :=
          (task_id, authority, verification_id, decision) :: !notifications)
  in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set Workspace_hooks.task_terminal_committed_fn previous_terminal;
      Atomic.set Workspace_hooks.verification_notify_verdict_fn
        previous_notification)
    (fun () -> f terminal notifications)
;;

let test_approve_completion_credits_assignee () =
  with_test_env (fun config ->
    with_done_hook_recorder (fun recorded ->
      with_verdict_projection_recorders (fun terminal notifications ->
      let _ = Masc_test_deps.add_task config ~title:"Parity Task" ~priority:1 ~description:"" in
      let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
      let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
      let submitted =
        Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
          ~action:Masc_domain.Submit_for_verification ~notes:"evidence attached" ()
      in
      Alcotest.(check bool) "submit ok" true
        (match submitted with Ok _ -> true | Error _ -> false);
      Alcotest.(check (list string)) "no done hook before approve" [] !recorded;
      let approved =
        Workspace.commit_verdict_r
          config
          ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
          ~verdict:Masc_domain.Verdict_approved
          ~task_id:"task-001"
          ~verification_id:(verification_id_for_task config "task-001")
          ~notes:"verified submitted evidence"
          ()
      in
      Alcotest.(check bool) "approve ok" true
        (match approved with Ok _ -> true | Error _ -> false);
      (* The verdict actor is an authority, not an agent, so the done hook must
         still credit the producer. *)
      Alcotest.(check (list string))
        "approve completion credits assignee" [ test_agent_a ] !recorded;
      Alcotest.(check bool)
        "terminal reconciliation retains operator provenance"
        true
        (match !terminal with
         | [ Workspace_hooks.Task_terminal_operator "operator-test", "task-001" ] -> true
         | _ -> false);
      Alcotest.(check int)
        "authority verdict notification emitted once"
        1
        (List.length !notifications)))
    )

let test_operator_rejection_rebinds_producer () =
  with_test_env (fun config ->
    let _ =
      Masc_test_deps.add_task
        config
        ~title:"Rejected Task"
        ~priority:1
        ~description:""
    in
    let _ =
      Workspace.bind_session
        config
        ~agent_name:test_agent_a
        ~capabilities:[]
        ()
    in
    let _ =
      Workspace.claim_task_r
        config
        ~agent_name:test_agent_a
        ~task_id:"task-001" ()
    in
    let _ =
      Workspace.transition_task_r
        config
        ~agent_name:test_agent_a
        ~task_id:"task-001"
        ~action:Masc_domain.Submit_for_verification
        ~notes:"evidence"
        ()
    in
    let rejected =
      Workspace.commit_verdict_r
        config
        ~authority:
          (Masc_domain.Human_operator { operator_id = "operator-test" })
        ~verdict:
          (Masc_domain.Verdict_rejected { reason = "missing focused test"; flaws = None })
        ~task_id:"task-001"
        ~verification_id:(verification_id_for_task config "task-001")
        ()
    in
    Alcotest.(check bool)
      "reject committed"
      true
      (Result.is_ok rejected);
    (match find_task config "task-001" with
     | Some
         { task_status =
             Masc_domain.InProgress { assignee; _ }
         ; _
         }
       when String.equal assignee test_agent_a -> ()
     | _ -> Alcotest.fail "rejection did not return task to producer");
    match
      Workspace.get_agents_raw config
      |> List.find_opt (fun (agent : Masc_domain.agent) ->
             String.equal agent.name test_agent_a)
    with
    | Some { status = Masc_domain.Busy; current_task = Some "task-001"; _ } -> ()
    | _ -> Alcotest.fail "rejection did not restore producer task binding")

(* The producer claims a second task while the first waits on its verdict.
   Rejecting the first returns it to the producer but leaves the second as the
   producer's current task, with its backlog row untouched. *)
let test_operator_rejection_keeps_other_active_task () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Rejected Task" ~priority:1 ~description:"" in
    let _ = Masc_test_deps.add_task config ~title:"Next Task" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    let _ =
      Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
        ~action:Masc_domain.Submit_for_verification ~notes:"evidence" ()
    in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-002" () in
    let rejected =
      Workspace.commit_verdict_r config
        ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
        ~verdict:(Masc_domain.Verdict_rejected { reason = "missing focused test"; flaws = None })
        ~task_id:"task-001"
        ~verification_id:(verification_id_for_task config "task-001")
        ()
    in
    Alcotest.(check bool) "reject committed" true (Result.is_ok rejected);
    (match find_task config "task-001" with
     | Some { task_status = Masc_domain.InProgress { assignee; _ }; _ }
       when String.equal assignee test_agent_a -> ()
     | _ -> Alcotest.fail "rejection did not return task to producer");
    (match find_task config "task-002" with
     | Some { task_status = Masc_domain.Claimed { assignee; _ }; _ }
       when String.equal assignee test_agent_a -> ()
     | _ -> Alcotest.fail "rejection changed the producer's other task");
    match
      Workspace.get_agents_raw config
      |> List.find_opt (fun (agent : Masc_domain.agent) ->
             String.equal agent.name test_agent_a)
    with
    | Some { status = Masc_domain.Busy; current_task = Some "task-002"; _ } -> ()
    | _ -> Alcotest.fail "rejection moved the producer off its other active task")

let test_operator_verdict_boundary_is_reachable () =
  with_test_env (fun config ->
    let _ =
      Masc_test_deps.add_task
        config
        ~title:"Operator Boundary Task"
        ~priority:1
        ~description:""
    in
    let _ =
      Workspace.bind_session
        config
        ~agent_name:test_agent_a
        ~capabilities:[]
        ()
    in
    let _ =
      Workspace.claim_task_r
        config
        ~agent_name:test_agent_a
        ~task_id:"task-001" ()
    in
    let submitted =
      Workspace.transition_task_r
        config
        ~agent_name:test_agent_a
        ~task_id:"task-001"
        ~action:Masc_domain.Submit_for_verification
        ~notes:"evidence"
        ~prepare_verification_request:(Verification_protocol.prepare_submit_request ~config)
        ()
    in
    Alcotest.(check bool) "submit with evidence snapshot" true
      (Result.is_ok submitted);
    let task=Workspace.get_tasks_raw config |> List.find (fun (task : Masc_domain.task) -> task.id="task-001") in
    let verification_id=match task.Masc_domain.task_status with
      | AwaitingVerification {verification_id;_} -> verification_id
      | Todo | Claimed _ | InProgress _ | Done _ | Cancelled _ -> Alcotest.fail "actual verification submission not awaiting" in
    let evidence =
      Server_routes_http_routes_verification.For_testing.operator_evidence_json
        ~config
        ~operator_id:"operator-test"
        ~task_id:"task-001"
        ~verification_id
    in
    (match evidence with
     | Ok json ->
       Alcotest.(check string)
         "authority evidence available"
         "available"
         Yojson.Safe.Util.(
           json
           |> member "evidence"
           |> member "access"
           |> to_string)
     | Error message -> Alcotest.fail message);
    let base_path = Unix.realpath config.Workspace.base_path in
    let masc_root = Unix.realpath (Workspace.masc_dir config) in
    let scope base root =
      "expected_workspace", `Assoc ["base_path", `String base; "masc_root", `String root]
    in
    let workspace = scope base_path masc_root in
    let commit fields =
      Server_routes_http_routes_verification.For_testing.commit_operator_verdict_json
        ~config ~operator_id:"operator-test"
        (`Assoc (fields @
          [ "task_id", `String "task-001"
          ; "verification_id", `String verification_id
          ; "verdict", `String "approve"
          ; "notes", `String "evidence checked"
          ]))
    in
    List.iter (fun (fields, expected) ->
      let status, _ = commit fields in
      Alcotest.(check bool) "refusal status" true (status = expected);
      Alcotest.(check string) "refusal preserves the pending submission"
        verification_id (verification_id_for_task config "task-001"))
      [ [scope (base_path ^ "-other") masc_root], `Conflict
      ; [scope base_path (masc_root ^ "-other")], `Conflict
      ; [scope "." masc_root], `Bad_request
      ; [workspace; workspace], `Bad_request
      ; [workspace; "operator_id", `String "other"], `Bad_request
      ; [workspace; "verdict", `String "reject"], `Bad_request ];
    let status, receipt = commit [workspace] in
    Alcotest.(check bool) "committed" true (status = `OK);
    let open Yojson.Safe.Util in
    Alcotest.(check string) "the submitted Task" "task-001"
      (receipt |> member "task_id" |> to_string);
    Alcotest.(check string) "the accepted submission" verification_id
      (receipt |> member "verification_id" |> to_string);
    Alcotest.(check string) "the matched workspace" base_path
      (receipt |> member "workspace" |> member "base_path" |> to_string);
    Alcotest.(check string) "the matched state directory" masc_root
      (receipt |> member "workspace" |> member "masc_root" |> to_string);
    Alcotest.(check string) "the committed verdict" "approve"
      (receipt |> member "verdict" |> to_string);
    Alcotest.(check bool) "the decision changed the Task" false
      (receipt |> member "noop" |> to_bool);
    match find_task config "task-001" with
    | Some { task_status = Masc_domain.Done _; _ } -> ()
    | _ -> Alcotest.fail "operator boundary did not complete the task")

let test_operator_verdict_parser_rejects_reasonless_rejection () =
  match
    Server_routes_http_routes_verification.For_testing
    .parse_operator_verdict_json
      (`Assoc
        [ "task_id", `String "task-001"
        ; "verification_id", `String "vrf-read"
        ; "verdict", `String "reject"
        ])
  with
  | Error message when String_util.contains_substring message "reason" -> ()
  | Ok _ | Error _ -> Alcotest.fail "reasonless rejection must fail parsing"

(* The operator reads one submission's evidence and clicks. If the producer
   resubmits in between, the Task now awaits a different submission, and a
   verdict that only named the Task would land on evidence nobody read. The
   verdict names the submission the operator read; the commit refuses a stale
   one with 409 and leaves the Task where it was. *)
let test_operator_verdict_on_a_superseded_submission_is_refused () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Resubmitted" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    let submit notes =
      match
        Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
          ~action:Masc_domain.Submit_for_verification ~notes
          ~prepare_verification_request:(Verification_protocol.prepare_submit_request ~config)
          ()
      with
      | Ok _ -> verification_id_for_task config "task-001"
      | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e)
    in
    let read_by_operator = submit "first evidence" in
    let current = submit "second evidence" in
    Alcotest.(check bool) "resubmission issues a fresh verification id" false
      (String.equal read_by_operator current);
    let verdict_for verification_id =
      match
        Server_routes_http_routes_verification.For_testing.parse_operator_verdict_json
          (`Assoc
            [ "task_id", `String "task-001"
            ; "verification_id", `String verification_id
            ; "verdict", `String "approve"
            ])
      with
      | Ok request -> request
      | Error message -> Alcotest.fail message
    in
    (match
       Server_routes_http_routes_verification.For_testing.commit_operator_verdict
         ~config ~operator_id:"operator-test" (verdict_for read_by_operator)
     with
     | Error
         (Masc_domain.Task
            (Masc_domain.Task_error.VerificationSuperseded { requested; current = live; _ })
          as error) ->
       Alcotest.(check string) "names the submission the operator read"
         read_by_operator requested;
       Alcotest.(check string) "names the submission now awaiting" current live;
       Alcotest.(check bool) "answered as a conflict" true
         (Server_auth.http_status_of_auth_error error = `Conflict)
     | Error e ->
       Alcotest.fail ("wrong refusal: " ^ Masc_domain.masc_error_to_string e)
     | Ok _ -> Alcotest.fail "a verdict on a superseded submission must be refused");
    Alcotest.(check string) "the refused verdict leaves the Task awaiting the new submission"
      current (verification_id_for_task config "task-001");
    (match
       Server_routes_http_routes_verification.For_testing.commit_operator_verdict
         ~config ~operator_id:"operator-test" (verdict_for current)
     with
     | Ok _ -> ()
     | Error e -> Alcotest.fail (Masc_domain.masc_error_to_string e));
    match find_task config "task-001" with
    | Some { task_status = Masc_domain.Done _; _ } -> ()
    | Some _ | None -> Alcotest.fail "a verdict on the current submission must complete the Task")

let test_operator_verdict_parser_requires_verification_id () =
  let parse fields =
    Server_routes_http_routes_verification.For_testing.parse_operator_verdict_json
      (`Assoc fields)
  in
  (match parse [ "task_id", `String "task-001"; "verdict", `String "approve" ] with
   | Error message when String_util.contains_substring message "verification_id" -> ()
   | Ok _ | Error _ -> Alcotest.fail "a verdict without verification_id must fail parsing");
  match
    parse
      [ "task_id", `String "task-001"
      ; "verification_id", `String "vrf-read"
      ; "verdict", `String "approve"
      ; "verfication_id", `String "vrf-typo"
      ]
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "an unknown verdict field must fail parsing"

(* Replaces the approve-notes guard. An approval no longer needs a justification
   string because the caller authenticates the completion authority before this
   provenance value reaches the workspace. A *rejection* still needs a reason:
   the producer has to know what to fix. *)
let test_verdict_rejects_blank_rejection_reason () =
  with_test_env (fun config ->
    let _ = Masc_test_deps.add_task config ~title:"Justification Task" ~priority:1 ~description:"" in
    let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
    let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
    let _ =
      Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
        ~action:Masc_domain.Submit_for_verification ~notes:"evidence" ()
    in
    let rejected =
      Workspace.commit_verdict_r
        config
        ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
        ~verdict:(Masc_domain.Verdict_rejected { reason = "   "; flaws = None })
        ~task_id:"task-001"
        ~verification_id:(verification_id_for_task config "task-001")
        ()
    in
    Alcotest.(check bool) "blank rejection reason refused before commit" false
      (match rejected with Ok _ -> true | Error _ -> false);
    (* A refused verdict leaves the obligation untouched, and the obligation
       carries no verifier binding to mutate in the first place. *)
    match find_task config "task-001" with
    | Some { task_status = Masc_domain.AwaitingVerification { assignee; _ }; _ }
      when String.equal assignee test_agent_a -> ()
    | _ -> Alcotest.fail "refused verdict mutated the verification state")

(** Read today's event log and return all lines *)
let read_event_log config =
  let events_dir = Filename.concat (Workspace.masc_dir config) "events" in
  let open Unix in
  let tm = gmtime (gettimeofday ()) in
  let month_dir = Filename.concat events_dir
    (Printf.sprintf "%04d-%02d" (tm.tm_year + 1900) (tm.tm_mon + 1)) in
  let day_file = Filename.concat month_dir
    (Printf.sprintf "%02d.jsonl" tm.tm_mday) in
  if Sys.file_exists day_file then begin
    let ic = open_in day_file in
    let lines = ref [] in
    (try while true do
      lines := input_line ic :: !lines
    done with End_of_file -> ());
    close_in ic;
    List.rev !lines
  end else
    []

(* The steps after a verdict's commit can take minutes, and a server that stops
   during them runs none of the rest. *)
let test_a_verdict_row_comes_before_its_follow_ups () =
  with_test_env (fun config ->
    let verdict_rows () =
      List.length
        (List.filter
           (fun line ->
             Workspace_task_loop_event.(
               match of_json (Yojson.Safe.from_string line) with
               | Event (Verdict _) -> true
               | Event (Transition _) | Unreadable_loop_row | Not_a_loop_row -> false))
           (read_event_log config))
    in
    let at_first_step = ref [] in
    let previous =
      Atomic.exchange Workspace_hooks.task_terminal_committed_fn
        (fun _config ~actor:_ ~task:_ ->
          at_first_step := verdict_rows () :: !at_first_step;
          Workspace_hooks.Task_terminal_delivered)
    in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.task_terminal_committed_fn previous)
      (fun () ->
        let _ = Masc_test_deps.add_task config ~title:"Judged Task" ~priority:1 ~description:"" in
        let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
        let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
        let _ =
          Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
            ~action:Masc_domain.Submit_for_verification ~notes:"evidence attached" ()
        in
        let approved =
          Workspace.commit_verdict_r config
            ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
            ~verdict:Masc_domain.Verdict_approved
            ~task_id:"task-001"
            ~verification_id:(verification_id_for_task config "task-001")
            ()
        in
        Alcotest.(check bool) "approved" true (Result.is_ok approved);
        Alcotest.(check (list int)) "the row is there at the first step" [ 1 ] !at_first_step;
        Alcotest.(check int) "the row is written once" 1 (verdict_rows ())))

(* A rejection that no Keeper can take puts its Task back in the backlog. The
   review looks at the Task once more right after its verdict, so a delivery
   that came before the follow-ups would make the review's own verdict look like
   somebody else's change. The follow-up here is the last one. *)
let test_a_verdicts_delivery_is_asked_for_last_and_always () =
  let with_hook hook replacement f =
    let previous = Atomic.exchange hook replacement in
    Fun.protect ~finally:(fun () -> Atomic.set hook previous) f
  in
  let steps_of_a_rejection ~follow_up =
    let steps = ref [] in
    with_test_env (fun config ->
      let _ = Masc_test_deps.add_task config ~title:"Judged Task" ~priority:1 ~description:"" in
      let _ = Workspace.bind_session config ~agent_name:test_agent_a ~capabilities:[] () in
      let _ = Workspace.claim_task_r config ~agent_name:test_agent_a ~task_id:"task-001" () in
      let _ =
        Workspace.transition_task_r config ~agent_name:test_agent_a ~task_id:"task-001"
          ~action:Masc_domain.Submit_for_verification ~notes:"evidence attached" ()
      in
      with_hook Workspace_hooks.verification_notify_verdict_fn
        (fun _config ~task_id:_ ~producer:_ ~authority:_ ~verification_id:_ ~decision:_ ->
          steps := "follow-up" :: !steps;
          follow_up ())
        (fun () ->
          with_hook Workspace_hooks.rejection_delivery_requested_fn
            (fun _config ->
              steps := "delivery" :: !steps;
              (* The caller still gets its own cancellation. *)
              failwith "injected failure of the delivery")
            (fun () ->
              match
                Workspace.commit_verdict_r config
                  ~authority:(Masc_domain.Human_operator { operator_id = "operator-test" })
                  ~verdict:(Masc_domain.Verdict_rejected { reason = "no evidence"; flaws = None })
                  ~task_id:"task-001"
                  ~verification_id:(verification_id_for_task config "task-001")
                  ()
              with
              | (_ : (_, Masc_domain.masc_error) result) -> ()
              | exception Eio.Cancel.Cancelled Exit -> ())));
    List.rev !steps
  in
  Alcotest.(check (list string)) "after the follow-ups" [ "follow-up"; "delivery" ]
    (steps_of_a_rejection ~follow_up:ignore);
  Alcotest.(check (list string)) "also when the caller ends during one" [ "follow-up"; "delivery" ]
    (steps_of_a_rejection ~follow_up:(fun () -> raise (Eio.Cancel.Cancelled Exit)))

let suites =
  [ ( "verdict"
    , [ Alcotest.test_case "approve completion credits assignee" `Quick
        test_approve_completion_credits_assignee
      ; Alcotest.test_case "operator rejection rebinds producer" `Quick
        test_operator_rejection_rebinds_producer
      ; Alcotest.test_case "operator rejection keeps other active task" `Quick
        test_operator_rejection_keeps_other_active_task
      ; Alcotest.test_case "operator verdict boundary is reachable" `Quick
        test_operator_verdict_boundary_is_reachable
      ; Alcotest.test_case "operator rejection parser requires reason" `Quick
        test_operator_verdict_parser_rejects_reasonless_rejection
      ; Alcotest.test_case "operator verdict on a superseded submission is refused" `Quick
        test_operator_verdict_on_a_superseded_submission_is_refused
      ; Alcotest.test_case "operator verdict parser requires verification_id" `Quick
        test_operator_verdict_parser_requires_verification_id
      ; Alcotest.test_case "operator rejection requires non-empty reason" `Quick
        test_verdict_rejects_blank_rejection_reason
      ; Alcotest.test_case "a verdict row comes before its follow-ups" `Quick
        test_a_verdict_row_comes_before_its_follow_ups
      ; Alcotest.test_case "a verdict's delivery is asked for last and always" `Quick
        test_a_verdicts_delivery_is_asked_for_last_and_always
      ] )
  ]
