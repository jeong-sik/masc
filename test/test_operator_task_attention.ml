(** The operator task list: owner Keeper-route observations and submissions
    awaiting a verdict. A missing queue alone does not establish that an
    external session is gone. *)
module D = Masc_domain
module W = Workspace_core
module Attention = Masc.Operator_task_attention

let () = Mirage_crypto_rng_unix.use_default ()

let ok = function Ok value -> value | Error detail -> Alcotest.fail detail

let workspace_ok = function
  | Ok value -> value
  | Error error -> Alcotest.fail (D.masc_error_to_string error)

let live_keeper = "edgar.a.poe"
let vanished = "codex-mcp-client"
let undecodable = "half-written-keeper"
let stop_reason = "the issue this task answers was closed upstream on 2026-07-27"

let with_workspace f =
  (* The verification-request adapter is part of the contract: the cancel
     claim's record is written by the installed runtime hook, not by the
     test. *)
  Masc.Workspace_metric_hooks.install ();
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let base_path = Filename.temp_dir "masc-operator-attention-" "" in
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Switch.on_release sw (fun () ->
        Fs_compat.clear_fs ();
        Masc_test_deps.cleanup_test_workspace base_path);
      let config = W.default_config base_path in
      ignore (W.init config ~agent_name:(Some live_keeper));
      f config))

let persist_keeper config name =
  let meta =
    ok (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]))
  in
  ok
    (Masc.Keeper_fs.save_json_atomic
       (Masc.Keeper_types_profile.keeper_meta_path config name)
       (Masc.Keeper_meta_json.meta_to_json meta))

let add_task config ~title =
  ignore (W.add_task config ~title ~priority:1 ~description:title)

let set_status config ~task_id ~status =
  let backlog = ok (Workspace_backlog.read_backlog_r config) in
  let tasks =
    List.map
      (fun (task : D.task) ->
         if String.equal task.id task_id then { task with task_status = status } else task)
      backlog.tasks
  in
  W.write_backlog config { backlog with tasks }

let in_progress ~assignee ~started_at = D.InProgress { assignee; started_at }

let project config =
  Attention.project ~config (ok (Workspace_backlog.read_backlog_r config)).tasks

let producer_handoff_summary = "stopped: the upstream issue was closed"

(* A Keeper gives up work it holds the way it does in production: claim,
   start, cancel with a reason and a handoff. The Task ends at once under the
   producer's name, and nothing is left for the operator to move. *)
let test_a_holders_cancel_is_not_an_operator_row () =
  with_workspace (fun config ->
    add_task config ~title:"a task its producer gives up on";
    ignore
      (workspace_ok
         (W.transition_task_r config ~agent_name:live_keeper ~task_id:"task-001"
            ~action:D.Claim ()));
    ignore
      (workspace_ok
         (W.transition_task_r config ~agent_name:live_keeper ~task_id:"task-001"
            ~action:D.Start ()));
    let handoff_context =
      { D.summary = producer_handoff_summary
      ; reason = Some stop_reason
      ; next_step = None
      ; failure_mode = None
      ; evidence_refs = []
      ; updated_at = None
      ; updated_by = Some live_keeper
      }
    in
    ignore
      (workspace_ok
         (W.transition_task_r config ~agent_name:live_keeper ~task_id:"task-001"
            ~action:D.Cancel ~reason:stop_reason ~handoff_context ()));
    Alcotest.(check int) "no operator row" 0 (List.length (project config));
    match (ok (Workspace_backlog.read_backlog_r config)).tasks with
    | [ { task_status = D.Cancelled { cancelled_by; reason; _ }; handoff_context; _ } ] ->
      Alcotest.(check string) "the stop is the producer's" live_keeper cancelled_by;
      Alcotest.(check (option string)) "with the producer's reason"
        (Some stop_reason) reason;
      Alcotest.(check (option string)) "and the producer's handoff"
        (Some producer_handoff_summary)
        (match handoff_context with
         | Some (D.Handoff_decoded context) -> Some context.summary
         | Some (D.Handoff_unreadable _) | None -> None)
    | _ -> Alcotest.fail "the holder's cancel must end the task")

(* A completion that was submitted and has no verdict is a row. The backlog
   alone says so; whether its review is running or stopped is not asked. *)
let test_a_submission_awaiting_a_verdict_is_a_row () =
  with_workspace (fun config ->
    persist_keeper config live_keeper;
    add_task config ~title:"work submitted as finished";
    set_status config ~task_id:"task-001"
      ~status:
        (D.AwaitingVerification
           { assignee = live_keeper
           ; started_at = "2026-09-01T00:00:00Z"
           ; submitted_at = "2026-09-02T00:00:00Z"
           ; verification_id = "vrf-completion"
           });
    match project config with
    | [ Attention.Awaiting_verdict { task_id; title; producer; since } as item ] ->
      Alcotest.(check string) "the submitted task is the row" "task-001" task_id;
      Alcotest.(check string) "carries the task title" "work submitted as finished" title;
      Alcotest.(check string) "named by who submitted it" live_keeper producer;
      Alcotest.(check string) "waiting since the submission, not since the work started"
        "2026-09-02T00:00:00Z" since;
      Alcotest.(check string) "summary names id, title, and producer"
        "task-001 · work submitted as finished: submitted as complete by edgar.a.poe, \
         awaiting a verdict"
        (Attention.summary ~ko:false item)
    | items ->
      Alcotest.failf "a submission awaiting a verdict is one row (got %d rows)"
        (List.length items))

(* The route is the same one rejection delivery computes: a name with a
   registry entry or Keeper meta can receive delivery through a Keeper. *)
let test_a_held_task_is_listed_only_without_a_keeper_route () =
  with_workspace (fun config ->
    persist_keeper config live_keeper;
    add_task config ~title:"held by a Keeper that is still there";
    add_task config ~title:"held by a session without a Keeper queue";
    set_status config ~task_id:"task-001"
      ~status:(in_progress ~assignee:live_keeper ~started_at:"2026-09-03T00:00:00Z");
    set_status config ~task_id:"task-002"
      ~status:(in_progress ~assignee:vanished ~started_at:"2026-09-04T00:00:00Z");
    match project config with
    | [ Attention.Held_without_keeper_route { task_id; title; assignee; since } as item ] ->
      Alcotest.(check string) "the task without a route is the row" "task-002" task_id;
      Alcotest.(check string) "carries the task title" "held by a session without a Keeper queue" title;
      Alcotest.(check string) "named by who holds it" vanished assignee;
      Alcotest.(check string) "waiting since it started" "2026-09-04T00:00:00Z" since;
      Alcotest.(check string) "summary names id, title, and holder"
        "task-002 · held by a session without a Keeper queue: held by codex-mcp-client, which has no Keeper queue"
        (Attention.summary ~ko:false item)
    | items ->
      Alcotest.failf "a live Keeper's task is not an operator row (got %d rows)"
        (List.length items))

let test_an_active_session_without_a_keeper_queue_is_only_a_route_observation () =
  with_workspace (fun config ->
    let assignee = "codex-active-session" in
    ignore (Workspace_lifecycle.bind_session config ~agent_name:assignee ~capabilities:[] ());
    let agents, _ = Workspace_query.get_active_agents_observed config in
    Alcotest.(check bool) "the external session is active" true
      (List.exists (fun (agent : D.agent) -> String.equal agent.name assignee) agents);
    add_task config ~title:"work held by an active external session";
    set_status config ~task_id:"task-001"
      ~status:(in_progress ~assignee ~started_at:"2026-09-03T00:00:00Z");
    match project config with
    | [ Attention.Held_without_keeper_route { assignee = observed; _ } as item ] ->
      Alcotest.(check string) "the route observation retains the owner" assignee observed;
      Alcotest.(check string) "suggest inspecting the owner before recovery"
        "inspect the task owner before choosing recovery" (Attention.next_step item)
    | items -> Alcotest.failf "expected one missing route, got %d" (List.length items))

(* A file at the meta path this binary cannot decode is a Keeper whose record
   needs repair, not a Keeper that is gone. Folding the two together would put
   a task up for recovery whose owner is still running. *)
let test_ambiguous_producer () =
  with_workspace (fun config ->
    persist_keeper config live_keeper;
    let alias = " " ^ live_keeper ^ " " in
    add_task config ~title:"verify ownership";
    set_status config ~task_id:"task-001"
      ~status:(in_progress ~assignee:alias ~started_at:"2026-09-05T00:00:00Z");
    match project config with
    | [ Attention.Producer_identity_ambiguous { producer; _ } ] ->
      Alcotest.(check string) "retain the owner exactly as recorded" alias producer
    | _ -> Alcotest.fail "owner ambiguity misclassified as a missing or damaged Keeper")

let test_an_undecodable_keeper_record_is_its_own_row () =
  with_workspace (fun config ->
    let meta_path = Masc.Keeper_types_profile.keeper_meta_path config undecodable in
    Fs_compat.mkdir_p (Filename.dirname meta_path);
    Out_channel.with_open_text meta_path (fun out -> output_string out "[]");
    add_task config ~title:"held by a Keeper whose record does not decode";
    set_status config ~task_id:"task-001"
      ~status:(in_progress ~assignee:undecodable ~started_at:"2026-09-05T00:00:00Z");
    match project config with
    | [ Attention.Producer_record_unreadable { producer; detail; _ } ] ->
      Alcotest.(check string) "named by whose record it is" undecodable producer;
      Alcotest.(check bool) "and says what could not be read" true
        (String.length detail > 0)
    | items ->
      Alcotest.failf "an undecodable record is its own row, got %d" (List.length items))

(* The earliest claim, start or submission remains first, whatever its kind. *)
let test_rows_are_oldest_first () =
  with_workspace (fun config ->
    add_task config ~title:"abandoned later";
    add_task config ~title:"abandoned first";
    add_task config ~title:"submitted in between";
    set_status config ~task_id:"task-001"
      ~status:(in_progress ~assignee:vanished ~started_at:"2026-09-10T00:00:00Z");
    set_status config ~task_id:"task-002"
      ~status:(in_progress ~assignee:vanished ~started_at:"2026-09-02T00:00:00Z");
    set_status config ~task_id:"task-003"
      ~status:
        (D.AwaitingVerification
           { assignee = vanished
           ; started_at = "2026-09-01T00:00:00Z"
           ; submitted_at = "2026-09-05T00:00:00Z"
           ; verification_id = "vrf-in-between"
           });
    Alcotest.(check (list string)) "oldest wait first"
      [ "task-002"; "task-003"; "task-001" ]
      (List.map Attention.task_id (project config)))

let test_terminal_and_unclaimed_tasks_are_not_rows () =
  with_workspace (fun config ->
    add_task config ~title:"nobody has claimed this";
    add_task config ~title:"finished";
    add_task config ~title:"stopped";
    set_status config ~task_id:"task-002"
      ~status:
        (D.Done
           { assignee = vanished; completed_at = "2026-09-06T00:00:00Z"; notes = None });
    set_status config ~task_id:"task-003"
      ~status:
        (D.Cancelled
           { cancelled_by = vanished
           ; cancelled_at = "2026-09-06T00:00:00Z"
           ; reason = None
           });
    Alcotest.(check int) "todo and terminal tasks wait on nobody" 0
      (List.length (project config)))

let () =
  Alcotest.run "operator_task_attention"
    [ ( "task owner route observations"
      , [ Alcotest.test_case "a holder's cancel is not an operator row" `Quick
            test_a_holders_cancel_is_not_an_operator_row
        ; Alcotest.test_case "a submission awaiting a verdict is a row" `Quick
            test_a_submission_awaiting_a_verdict_is_a_row
        ; Alcotest.test_case "a held task is listed only without a Keeper route" `Quick
            test_a_held_task_is_listed_only_without_a_keeper_route
        ; Alcotest.test_case "an active external session can lack a Keeper route" `Quick
            test_an_active_session_without_a_keeper_queue_is_only_a_route_observation
        ; Alcotest.test_case "a padded owner is distinct from a damaged record" `Quick
            test_ambiguous_producer
        ; Alcotest.test_case "an undecodable keeper record is its own row" `Quick
            test_an_undecodable_keeper_record_is_its_own_row
        ; Alcotest.test_case "rows are oldest first" `Quick test_rows_are_oldest_first
        ; Alcotest.test_case "terminal and unclaimed tasks are not rows" `Quick
            test_terminal_and_unclaimed_tasks_are_not_rows
        ] )
    ]
