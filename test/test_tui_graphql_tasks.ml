(** TUI GraphQL [Query.tasks] contract tests (RFC #57418 §3.4 & §5).

    Exercises the exact query generated from
    [lib/masc_tui/protocol/tasks_graphql.atd] against live
    [Masc_test_graphql.handle_query] and decodes the server's JSON response
    through [Masc_tui_protocol.Wire_tasks.decode_tasks_graphql]. *)

module Workspace = Masc.Workspace
module Wire_tasks = Masc_tui_protocol.Wire_tasks
module Tasks_query = Masc_tui_protocol.Tasks_graphql_query
module Tasks_t = Masc_tui_protocol.Tasks_graphql_t
module Tasks_j = Masc_tui_protocol.Tasks_graphql_j
module Norm = Masc_tui_protocol.Planning_graphql_normalize

let temp_dir () =
  let dir = Filename.temp_file "test_tui_graphql_tasks_" "" in
  Unix.unlink dir;
  Unix.mkdir dir 0o755;
  dir

let cleanup_dir dir =
  try Fs_compat.remove_tree dir with _ -> ()

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> cleanup_dir base_path)
    (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      f ~config)

let write_raw path content =
  Out_channel.with_open_bin path (fun oc -> output_string oc content)

let ok_or_fail label = function
  | Ok v -> v
  | Error msg -> Alcotest.failf "%s: %s" label msg

let contains_substring ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  if nlen = 0 then true
  else
    let rec loop i =
      if i + nlen > hlen then false
      else if String.equal (String.sub haystack i nlen) needle then true
      else loop (i + 1)
    in
    loop 0

let make_task ~id ~title ?(description = "") ?(priority = 2) ?contract ~created_at
    task_status : Masc_domain.task =
  {
    id;
    title;
    description;
    task_status;
    priority;
    files = [];
    created_at;
    created_by = None;
    predecessor_task_id = None;
    contract;
    handoff_context = None;
    cycle_count = 0;
    released_rejection_verification_id = None;
    flaw_rejections = [];
    execution_links = Masc_domain.no_execution_links;
  }

let test_live_graphql_roundtrip_all_lifecycles_and_rejections () =
  with_workspace @@ fun ~config ->
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Tasks pass"))
  in
  ignore
    (match
       Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester")
         ~id:"goal-tui-1" ~title:"TUI Tasks Goal" ~measure
         ~procedure:"Decode Query.tasks" ~priority:1 ()
     with
     | Ok v -> v
     | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let mk_rejection ~task_id ~committed_at :
      Masc_domain.pending_completion_rejection =
    {
      task_id;
      verification_id = "vrf-" ^ task_id;
      producer = "keeper-a";
      reason = "recheck required";
      authority = Masc_domain.Human_operator { operator_id = "op-1" };
      committed_at;
    }
  in
  (* [currentTasks] drops a Task that ended more than a day ago, so the two
     that must be listed end just before this run. *)
  let seconds_ago s =
    Masc_domain.iso8601_of_unix_seconds (Unix.gettimeofday () -. s)
  in
  let done_at = seconds_ago 120.0 in
  let cancelled_at = seconds_ago 60.0 in
  let long_ago = seconds_ago (3.0 *. 86_400.0) in
  let stated : Masc_domain.task_contract =
    {
      completion_contract = [ "로그인, 로그아웃 성공"; "다시 로그인 성공" ];
      required_evidence = [ "화면 캡처"; "요청 ID" ];
      inspect_gate_evidence = [];
      verify_gate_evidence = [ "automated review" ];
    }
  in
  let seeded =
    [ make_task ~id:"t-old" ~title:"Ended days ago" ~priority:3
        ~created_at:"2026-12-01T00:00:00Z"
        (Masc_domain.Done
           { assignee = "keeper-d"; completed_at = long_ago; notes = None })
    ; make_task ~id:"t-todo" ~title:"Todo item" ~description:"" ~priority:1
        ~contract:stated ~created_at:"2026-12-01T00:00:01Z" Masc_domain.Todo
    ; make_task ~id:"t-claim" ~title:"Claimed item" ~description:"Details here"
        ~priority:2 ~created_at:"2026-12-01T00:00:02Z"
        (Masc_domain.Claimed
           { assignee = "keeper-c"; claimed_at = "2026-12-01T00:01:00Z" })
    ; make_task ~id:"t-prog" ~title:"Running item" ~priority:2
        ~contract:{ stated with required_evidence = [] }
        ~created_at:"2026-12-01T00:00:03Z"
        (Masc_domain.InProgress
           { assignee = "keeper-p"; started_at = "2026-12-01T00:02:00Z" })
    ; make_task ~id:"t-verify" ~title:"Awaiting item" ~priority:1
        ~contract:{ stated with completion_contract = [] }
        ~created_at:"2026-12-01T00:00:04Z"
        (Masc_domain.AwaitingVerification
           {
             assignee = "keeper-v";
             started_at = "2026-12-01T00:02:30Z";
             submitted_at = "2026-12-01T00:03:00Z";
             verification_id = "vrf-99";
           })
    ; make_task ~id:"t-done" ~title:"Done item" ~priority:3
        ~created_at:"2026-12-01T00:00:05Z"
        (Masc_domain.Done
           {
             assignee = "keeper-d";
             completed_at = done_at;
             notes = Some "verified";
           })
    ; make_task ~id:"t-cancel" ~title:"Cancelled item" ~priority:4
        ~created_at:"2026-12-01T00:00:06Z"
        (Masc_domain.Cancelled
           {
             cancelled_by = "operator";
             cancelled_at;
             reason = Some "superseded";
           })
    ]
  in
  let current = Workspace_backlog.read_backlog config in
  Workspace_backlog.write_backlog config
    {
      current with
      tasks = seeded;
      pending_completion_rejections =
        [ mk_rejection ~task_id:"t-claim" ~committed_at:"2026-12-01T00:01:15Z" ];
      delivered_completion_rejections =
        [ mk_rejection ~task_id:"t-prog" ~committed_at:"2026-12-01T00:02:40Z" ];
    };
  Masc_test_deps.write_goal_links config [ "goal-tui-1", [ "t-todo" ] ];
  let run_query () =
    let resp =
      Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
        ~allow_mutations:false ~query:Tasks_query.compact_query ()
    in
    (match resp.status with
     | `OK -> ()
     | `Bad_request ->
         Alcotest.failf "expected HTTP 200 OK, got 400: %s" resp.body);
    Yojson.Safe.from_string resp.body
  in
  let decoded =
    ok_or_fail "decode_tasks_graphql"
      (Wire_tasks.decode_tasks_graphql (run_query ()))
  in
  Alcotest.(check (list string))
    "not ended in backlog order, then recently ended newest first"
    [ "t-todo"; "t-claim"; "t-prog"; "t-verify"; "t-cancel"; "t-done" ]
    (List.map (fun (t : Wire_tasks.task) -> t.id) decoded.tasks);
  let find tid =
    List.find (fun (t : Wire_tasks.task) -> String.equal t.id tid) decoded.tasks
  in
  let r_todo = find "t-todo" in
  (match r_todo.contract with
   | None -> Alcotest.fail "Todo task lost the author's requirements"
   | Some read ->
       Alcotest.(check (list string)) "criteria before the first submission"
         stated.completion_contract read.completion_contract;
       Alcotest.(check (list string)) "only the author's evidence requirements"
         stated.required_evidence read.required_evidence);
  Alcotest.(check (option string)) "blank description -> None" None
    r_todo.description;
  (match r_todo.goal_link with
   | Wire_tasks.Linked gid ->
       Alcotest.(check string) "t-todo goal link" "goal-tui-1" gid
   | Wire_tasks.Unlinked -> Alcotest.fail "expected t-todo Linked");
  (match r_todo.status with
   | Wire_tasks.Todo -> ()
   | Wire_tasks.Claimed _ | Wire_tasks.InProgress _
   | Wire_tasks.AwaitingVerification _ | Wire_tasks.Done _
   | Wire_tasks.Cancelled _ ->
       Alcotest.fail "expected Todo");
  Alcotest.(check bool) "t-todo no unanswered_rejection" true
    (Option.is_none r_todo.unanswered_rejection);
  let r_claim = find "t-claim" in
  Alcotest.(check bool) "another task has no authored criteria" true
    (Option.is_none r_claim.contract);
  Alcotest.(check (option string)) "nonblank description" (Some "Details here")
    r_claim.description;
  (match r_claim.goal_link with
   | Wire_tasks.Unlinked -> ()
   | Wire_tasks.Linked g -> Alcotest.failf "expected Unlinked, got %s" g);
  (match r_claim.status with
   | Wire_tasks.Claimed { assignee; claimed_at } ->
       Alcotest.(check string) "claim assignee" "keeper-c" assignee;
       Alcotest.(check string) "claimed_at" "2026-12-01T00:01:00Z" claimed_at
   | Wire_tasks.Todo | Wire_tasks.InProgress _
   | Wire_tasks.AwaitingVerification _ | Wire_tasks.Done _
   | Wire_tasks.Cancelled _ ->
       Alcotest.fail "expected Claimed");
  (match r_claim.unanswered_rejection with
   | Some { committed_at; delivery = Wire_tasks.Awaiting_delivery } ->
       Alcotest.(check string) "claim rej at" "2026-12-01T00:01:15Z" committed_at
   | Some { delivery = Wire_tasks.Delivered; _ } | None ->
       Alcotest.fail "expected Awaiting_delivery for t-claim");
  let r_prog = find "t-prog" in
  (match r_prog.contract with
   | None -> Alcotest.fail "Rejection erased the completion criteria"
   | Some read ->
       Alcotest.(check (list string)) "criteria on a returned task"
         stated.completion_contract read.completion_contract;
       Alcotest.(check (list string)) "review evidence is not an author request"
         [] read.required_evidence);
  (match r_prog.unanswered_rejection with
   | Some { committed_at; delivery = Wire_tasks.Delivered } ->
       Alcotest.(check string) "delivered rej at"
         "2026-12-01T00:02:40Z" committed_at
   | Some { delivery = Wire_tasks.Awaiting_delivery; _ } | None ->
       Alcotest.fail "expected Delivered for t-prog");
  let r_verify = find "t-verify" in
  (match r_verify.contract with
   | None -> Alcotest.fail "Evidence-only task lost its requirements"
   | Some read ->
       Alcotest.(check (list string)) "verification adds no criteria"
         [] read.completion_contract;
       Alcotest.(check (list string)) "evidence on the submitted task"
         stated.required_evidence read.required_evidence);
  (match r_verify.status with
   | Wire_tasks.AwaitingVerification
       { assignee; started_at; submitted_at; verification_id } ->
       Alcotest.(check string) "verify assignee" "keeper-v" assignee;
       Alcotest.(check string) "verify started_at" "2026-12-01T00:02:30Z"
         started_at;
       Alcotest.(check string) "verify submitted_at" "2026-12-01T00:03:00Z"
         submitted_at;
       Alcotest.(check string) "verification_id" "vrf-99" verification_id
   | Wire_tasks.Todo | Wire_tasks.Claimed _ | Wire_tasks.InProgress _
   | Wire_tasks.Done _ | Wire_tasks.Cancelled _ ->
       Alcotest.fail "expected AwaitingVerification");
  (match (find "t-done").status with
   | Wire_tasks.Done { assignee; completed_at; notes } ->
       Alcotest.(check string) "done assignee" "keeper-d" assignee;
       Alcotest.(check string) "completed_at" done_at completed_at;
       Alcotest.(check (option string)) "notes" (Some "verified") notes
   | Wire_tasks.Todo | Wire_tasks.Claimed _ | Wire_tasks.InProgress _
   | Wire_tasks.AwaitingVerification _ | Wire_tasks.Cancelled _ ->
       Alcotest.fail "expected Done");
  (match (find "t-cancel").status with
   | Wire_tasks.Cancelled { cancelled_by; cancelled_at = decoded_at; reason } ->
       Alcotest.(check string) "cancelled_by" "operator" cancelled_by;
       Alcotest.(check string) "cancelled_at" cancelled_at decoded_at;
       Alcotest.(check (option string)) "reason" (Some "superseded") reason
   | Wire_tasks.Todo | Wire_tasks.Claimed _ | Wire_tasks.InProgress _
   | Wire_tasks.AwaitingVerification _ | Wire_tasks.Done _ ->
       Alcotest.fail "expected Cancelled");
  (* Corrupt backlog -> TasksBacklogUnavailable fails closed *)
  let recovery_path = Workspace_backlog.backlog_recovery_path config in
  if Sys.file_exists recovery_path then Unix.unlink recovery_path;
  write_raw (Workspace_backlog.backlog_path config) "{corrupt";
  Workspace_backlog.invalidate_backlog_cache config;
  match Wire_tasks.decode_tasks_graphql (run_query ()) with
  | Ok _ -> Alcotest.fail "expected Error on TasksBacklogUnavailable"
  | Error msg ->
      Alcotest.(check bool)
        "mentions tasks backlog unavailable" true
        (contains_substring ~needle:"tasks backlog unavailable" msg)

(* [currentTasks] leaves out a Task that ended days ago, and the archive takes
   it later. Neither changes how many Tasks the Goal has. *)
let test_counts_hold_the_tasks_the_list_leaves_out () =
  with_workspace @@ fun ~config ->
  let goal_id = "goal-counted" in
  let measure =
    Goal_measure.done_when
      ~condition:(ok_or_fail "cond" (Goal_measure.make_label "Its Tasks are counted"))
  in
  (match
     Goal_store.upsert_goal_with_events config ~actor:(Goal_event_row.Person "tester")
       ~id:goal_id ~title:"Counted Goal" ~measure ~procedure:"Count its Tasks" ~priority:1 ()
   with
   | Ok _ -> ()
   | Error err -> Alcotest.fail (Goal_store.write_error_to_string err));
  let days_ago days =
    Masc_domain.iso8601_of_unix_seconds (Unix.gettimeofday () -. (days *. 86_400.0))
  in
  let ended = days_ago 3.0 in
  let current = Workspace_backlog.read_backlog config in
  Workspace_backlog.write_backlog config
    { current with
      tasks =
        [ make_task ~id:"task-001" ~title:"Open" ~created_at:ended Masc_domain.Todo
        ; make_task ~id:"task-002" ~title:"Ended days ago" ~created_at:ended
            (Masc_domain.Done { assignee = "keeper-d"; completed_at = ended; notes = None })
        ]
    };
  Masc_test_deps.write_goal_links config [ goal_id, [ "task-001"; "task-002" ] ];
  let read () =
    let resp =
      Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ())
        ~allow_mutations:false ~query:Tasks_query.compact_query ()
    in
    ok_or_fail "decode_tasks_graphql"
      (Wire_tasks.decode_tasks_graphql (Yojson.Safe.from_string resp.body))
  in
  let check_read label =
    let read = read () in
    Alcotest.(check (list string)) (label ^ ": listed") [ "task-001" ]
      (List.map (fun (t : Wire_tasks.task) -> t.id) read.tasks);
    match Wire_tasks.goal_counts ~goal_id read.linked_counts with
    | Some (Ok { Wire_tasks.total; done_count }) ->
        Alcotest.(check (pair int int)) (label ^ ": done and total") (1, 2) (done_count, total)
    | Some (Error reason) -> Alcotest.failf "%s: no counts: %s" label reason
    | None -> Alcotest.failf "%s: the Goal is not in the answer" label
  in
  check_read "in the backlog";
  ignore (Workspace.archive_terminal_tasks config ~days:1 ());
  Alcotest.(check (list string)) "the ended Task left the backlog" [ "task-001" ]
    (List.map (fun (t : Masc_domain.task) -> t.id) (Workspace_backlog.read_backlog config).tasks);
  check_read "in the archive";
  write_raw (Workspace_utils_paths_backend.archive_path config) "{corrupt";
  let unread = read () in
  Alcotest.(check int) "an unreadable archive leaves the list" 1 (List.length unread.tasks);
  match Wire_tasks.goal_counts ~goal_id unread.linked_counts with
  | Some (Error reason) ->
      Alcotest.(check bool) "and the reason names the Task" true
        (contains_substring ~needle:"task-002" reason)
  | Some (Ok _) | None -> Alcotest.fail "expected why the Goal has no counts"

let test_atd_writer_denormalize_roundtrip () =
  let root : Tasks_t.query_root =
    {
      Tasks_t.tasks =
        Tasks_t.TasksBacklogUnavailable { Tasks_t.detail = "disk offline" };
      goals = Tasks_t.GoalsSnapshot { Tasks_t.goals = [] };
    }
  in
  let envelope =
    Tasks_j.string_of_query_root root
    |> Yojson.Safe.from_string
    |> Norm.wrap_graphql_data
  in
  match Wire_tasks.decode_tasks_graphql envelope with
  | Ok _ -> Alcotest.fail "expected Error"
  | Error msg ->
      Alcotest.(check bool) "contains detail" true
        (contains_substring ~needle:"disk offline" msg)

let () =
  let open Alcotest in
  run "Tui_graphql_tasks"
    [ ( "roundtrip"
      , [ test_case "live Graphql_api tasks decodes all 6 lifecycles, unansweredRejection, and unavailable union"
            `Quick test_live_graphql_roundtrip_all_lifecycles_and_rejections
        ; test_case "a Goal's counts hold the Tasks the list leaves out" `Quick
            test_counts_hold_the_tasks_the_list_leaves_out
        ; test_case "atdgen TasksBacklogUnavailable writer round-trips through wrap_graphql_data"
            `Quick test_atd_writer_denormalize_roundtrip
        ] )
    ]
