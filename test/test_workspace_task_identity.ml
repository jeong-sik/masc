module D = Masc_domain

let owner = "alice"
let now = "2026-08-04T00:00:00Z"

let with_workspace f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Time_compat.set_clock (Eio.Stdenv.clock env);
  let dir = Filename.temp_dir "task-identity" "" in
  Fun.protect ~finally:(fun () -> Time_compat.clear_clock (); Fs_compat.remove_tree dir) (fun () ->
    let config = Workspace_utils.default_config dir in
    ignore (Workspace_init.init config ~agent_name:(Some owner));
    f config)
;;

let make_task ~id ~status : D.task =
  { id
  ; title = "test task"
  ; description = "desc"
  ; task_status = status
  ; priority = 3
  ; files = []
  ; created_at = now
  ; created_by = None
  ; predecessor_task_id = None
  ; contract = None
  ; handoff_context = None
  ; cycle_count = 0
  ; released_rejection_verification_id = None
  ; flaw_rejections = []
  ; execution_links = Masc_domain.no_execution_links
  }
;;

let read_backlog config =
  match Workspace_backlog.read_backlog_r config with
  | Ok backlog -> backlog
  | Error detail -> Alcotest.fail detail
;;

let require = function
  | Ok result -> result
  | Error error -> Alcotest.fail (D.masc_error_to_string error)
;;

(* A list read from the primary can carry the same ID twice. Checking the
   first row before replacing every match would even rewrite a terminal
   sibling. Check the persisted snapshot, including version and outboxes. *)
let test_ambiguous_task_is_not_a_transition_target () =
  with_workspace (fun config ->
    let task_id = "task-1" in
    let read () = read_backlog config in
    let closed = make_task ~id:task_id
        ~status:(D.Done { assignee = "other"; completed_at = now; notes = None }) in
    let duplicate status =
      let task = make_task ~id:task_id ~status in
      let unrelated = make_task ~id:"task-2" ~status:D.Todo in
      Workspace_backlog.write_backlog config
        { (read ()) with tasks = [task; unrelated; closed] };
      read ()
    in
    (* Any error other than the typed invalid state fails the test. *)
    let refused label before = function
      | Error (D.Task (D.Task_error.InvalidState _)) ->
        Alcotest.(check bool) label true (read () = before)
      | Error error -> Alcotest.failf "%s: %s" label (D.masc_error_to_string error)
      | Ok _ -> Alcotest.failf "%s accepted an ambiguous Task" label
    in
    let todo = duplicate D.Todo in
    refused "claim" todo (Workspace_task_claim.claim_task_r config ~agent_name:owner ~task_id ());
    refused "transition" todo (Workspace_task.transition_task_r config ~agent_name:owner ~task_id ~action:D.Claim ());
    (match Workspace_query.update_priority config ~task_id ~priority:1 with
     | Error (Workspace_query.Invalid_priority_target (D.Task (D.Task_error.InvalidState _))) ->
       Alcotest.(check bool) "priority" true (read () = todo)
     | _ -> Alcotest.fail "priority change did not reject duplicate ids");
    (match Workspace_task_schedule.claim_next_r config ~agent_name:owner ~auto_start:true () with
     | D.Claim_next_error _ -> Alcotest.(check bool) "scheduler" true (read () = todo)
     | D.Claim_next_claimed _ | D.Claim_next_no_unclaimed ->
       Alcotest.fail "scheduler did not surface the ambiguous claim");
    let pending = duplicate (D.AwaitingVerification
      { assignee = owner; started_at = now; submitted_at = now; verification_id = "v" }) in
    refused "approval" pending
      (Workspace_task.commit_verdict_r config ~task_id ~verification_id:"v"
         ~authority:(D.Human_operator { operator_id = "operator" })
         ~verdict:D.Verdict_approved ());
    refused "cancel" pending
      (Workspace_task.cancel_task_as_operator_r config ~task_id ~operator_id:"operator"
         ~reason:"stop" ());
    refused "delete" pending (Workspace_task.delete_task_r config ~task_id);
    refused "attach" pending
      (Workspace_task.link_task_execution_artifacts_r config ~task_id ~session_id:"session-a" ());
    let active = duplicate (D.InProgress {assignee = owner; started_at = now}) in
    refused "recover" active
      (Workspace_task.recover_owned_task_to_todo_r config ~task_id ~operator_actor:"operator"
         ~expected_assignee:owner ~expected_version:active.version ~reason:"recover" ());
    let authority = D.Human_operator { operator_id = "operator" } in
    let rejection : D.pending_completion_rejection =
      { task_id; verification_id = "v"; producer = owner; reason = "retry"; authority; committed_at = now }
    in
    Workspace_backlog.write_backlog config { active with pending_completion_rejections = [rejection] };
    let before = read () in
    let delivered = Workspace_task_rejection_outbox.deliver_if_pending config
        ~item:rejection
        ~deliver:(fun () -> Alcotest.fail "ambiguous rejection reached the producer") in
    Alcotest.(check bool) "ambiguous rejection stays unresolved" true (Result.is_error delivered);
    Alcotest.(check bool) "pending rejection remains" true (read () = before))
;;

let test_alias_and_predecessor () =
  with_workspace (fun config ->
    let task_id = "task-1" in
    let predecessor = make_task ~id:task_id
        ~status:(D.Done { assignee = owner; completed_at = now; notes = None }) in
    let insert tasks =
      Workspace_backlog.write_backlog config { (read_backlog config) with tasks };
      read_backlog config
    in
    List.iter (fun id ->
      let todo = make_task ~id ~status:D.Todo in
      let before = insert [predecessor; todo] in
      (match Workspace_task_create.add_task_with_result ~predecessor_task_id:task_id
          config ~title:"rerun" ~priority:1 ~description:"" with
       | Error (Workspace_task_create.Invalid_predecessor (D.Task (D.Task_error.InvalidState _))) -> ()
       | _ -> Alcotest.fail "a terminal first row authorized a rerun");
      Alcotest.(check bool) "rerun preserved the snapshot" true (read_backlog config = before))
      [task_id; " task-1 "];
    let alias = make_task ~id:" task-1 " ~status:D.Todo in
    let before = insert [alias] in
    (match Workspace_task_claim.claim_task_r config ~agent_name:owner ~task_id () with
     | Error (D.Task (D.Task_error.InvalidState _)) -> ()
     | _ -> Alcotest.fail "a noncanonical stored id was treated as absent or claimable");
    (match Workspace_task_schedule.claim_next_r config ~agent_name:owner ~auto_start:true () with
     | D.Claim_next_error _ -> ()
     | _ -> Alcotest.fail "scheduler accepted a noncanonical stored id");
    Alcotest.(check bool) "alias preserved" true (read_backlog config = before))
;;

(* A stored backlog around one Task row. *)
let decode_backlog task =
  D.backlog_of_yojson
    (`Assoc
       [ "tasks", `List [task]; "version", `Int 1; "last_updated", `String now
       ; "pending_completion_rejections", `List []
       ; "delivered_completion_rejections", `List [] ])
;;

let test_wire_identity () =
  let decode ids =
    let row = D.task_to_yojson (make_task ~id:"task-1" ~status:D.Todo) in
    let fields = match row with
      | `Assoc fields -> List.remove_assoc "id" fields
      | _ -> Alcotest.fail "expected a stored Task object" in
    decode_backlog (`Assoc (List.map (fun id -> "id", id) ids @ fields))
  in
  Alcotest.(check bool) "unique identity" true (Result.is_ok (decode [`String "task-1"]));
  List.iter (fun ids ->
    Alcotest.(check bool) "corrupt row refused before the next rewrite" true
      (Result.is_error (decode ids)))
    [[`String "task-1"; `String "task-2"]; [`String "task-1"; `String "task-1"];
     []; [`Null]; [`String "  "]]
;;

let test_wire_lifecycle () =
  List.iter (fun status ->
    let row = D.task_to_yojson (make_task ~id:"task-1" ~status) |> Yojson.Safe.Util.to_assoc in
    Alcotest.(check bool) "canonical task accepted" true (Result.is_ok (decode_backlog (`Assoc row)));
    let decode ids =
      let links = List.map (fun id -> "released_rejection_verification_id", id) ids in
      decode_backlog (`Assoc (links @ row))
    in
    let may_have_predecessor = match status with
      | D.Todo | D.Claimed _ | D.InProgress _ -> true
      | D.AwaitingVerification _ | D.Done _ | D.Cancelled _ -> false in
    Alcotest.(check bool) "only a Task awaiting its next submission can keep a released ID"
      may_have_predecessor (Result.is_ok (decode [`String "previous"]));
    List.iter (fun ids ->
      Alcotest.(check bool) "an ambiguous or malformed predecessor is refused" true
        (Result.is_error (decode ids)))
      [[`String "a"; `String "b"]; [`Null]; [`String " "]; [`Int 1]];
    Task_status_observation.to_yojson status |> Yojson.Safe.Util.to_assoc
    |> List.iter (fun ((name, _) as field) ->
      Alcotest.(check bool) ("duplicate " ^ name) true
        (Result.is_error (decode_backlog (`Assoc (field :: row))))))
    [ D.Todo; D.Claimed {assignee = owner; claimed_at = now};
      D.InProgress {assignee = owner; started_at = now};
      D.AwaitingVerification {assignee = owner; started_at = now; submitted_at = now; verification_id = "v"};
      D.Done {assignee = owner; completed_at = now; notes = Some "notes"};
      D.Cancelled {cancelled_by = owner; cancelled_at = now; reason = Some "reason"} ]
;;

let test_one_target_among_unrelated_duplicates () =
  with_workspace (fun config ->
    let task_id = "task-2" in
    let closed = make_task ~id:"task-1"
        ~status:(D.Cancelled { cancelled_by = "other"; cancelled_at = now; reason = None }) in
    let todo = make_task ~id:task_id ~status:D.Todo in
    Workspace_backlog.write_backlog config
      { (read_backlog config) with tasks = [closed; todo; closed] };
    let claimed, _ = require
        (Workspace_task_claim.claim_task_with_details_r config ~agent_name:owner ~task_id ()) in
    let check_rows action selected =
      Alcotest.(check bool) action true
        ((read_backlog config).tasks = [closed; selected; closed])
    in
    check_rows "only the requested row changed" claimed;
    let started, _ = require (Workspace_task_claim.claim_task_with_details_r
        config ~agent_name:owner ~task_id ~auto_start:true ()) in
    check_rows "self-owned claim auto-started in place" started;
    let before = read_backlog config in
    ignore (require (Workspace_task_claim.claim_task_r
        config ~agent_name:owner ~task_id ~auto_start:true ()));
    Alcotest.(check bool) "repeated auto-start did not commit" true (read_backlog config = before);
    ignore (require (Workspace_task.transition_task_r config ~agent_name:owner ~task_id
        ~action:D.Release ()));
    match Workspace_task_schedule.claim_next_r config ~agent_name:owner ~auto_start:true () with
    | D.Claim_next_claimed result ->
      Alcotest.(check string) "scheduler claimed the same task" task_id result.task_id;
      let row = List.find (fun (t : D.task) -> String.equal task_id t.id)
          (read_backlog config).tasks in
      check_rows "neighbors survived" row;
      (match row.task_status with
       | D.InProgress { assignee; _ } ->
         Alcotest.(check string) "scheduler started for owner" owner assignee
       | D.Todo | D.Claimed _ | D.AwaitingVerification _ | D.Done _ | D.Cancelled _ ->
         Alcotest.fail "auto-claim did not start the selected row")
    | D.Claim_next_no_unclaimed -> Alcotest.fail "unique claim was hidden"
    | D.Claim_next_error detail -> Alcotest.fail (D.masc_error_to_string detail))
;;

let test_interleaved_verdict () =
  with_workspace (fun config ->
    let task_id = "task-1" and other_id = "task-2" in
    let read () = read_backlog config in
    let task id = List.find (fun (t : D.task) -> String.equal t.id id) (read ()).tasks in
    let status () = (task task_id).task_status in
    Workspace_backlog.write_backlog config
      { (read ()) with tasks = List.map (fun id -> make_task ~id ~status:D.Todo) [task_id; other_id] };
    let initial = read () in
    (match Workspace_task_schedule.claim_next_r config ~agent_name:"" ~auto_start:true () with
     | D.Claim_next_error _ -> ()
     | _ -> Alcotest.fail "an unnamed actor was allowed to take work");
    Alcotest.(check bool) "invalid actor did not commit" true (read () = initial);
    let start task_id =
      ignore (require (Workspace_task_claim.claim_task_r config ~agent_name:owner ~task_id
                         ~auto_start:true ()))
    in
    start task_id;
    let started = status () in
    let submit prepare_verification_request =
      Workspace_task.transition_task_r config ~agent_name:owner ~task_id
        ~action:D.Submit_for_verification ~prepare_verification_request ~notes:"result" ()
    in
    let submitted () =
      let prepared = ref None in
      ignore (require (submit (fun ~task_id:_ ~assignee ~verification_id ~claim:_ ->
        prepared := Some (assignee, verification_id); Ok (fun ~task:_ -> Ok ()))));
      match status () with
      | D.AwaitingVerification {assignee; verification_id; _}
        when !prepared = Some (assignee, verification_id) && String.equal assignee owner ->
        verification_id
      | _ -> Alcotest.fail "pending identity differs from the prepared submission"
    in
    let first = submitted () in
    start other_id;
    let other = task other_id in
    let before = read () in
    let check_refused label prepare =
      let refused = Result.is_error (submit prepare) in
      Alcotest.(check bool) label true (refused && read () = before)
    in
    check_refused "evidence that could not be read"
      (fun ~task_id:_ ~assignee:_ ~verification_id:_ ~claim:_ -> Error "offline");
    check_refused "request that could not be written"
      (fun ~task_id:_ ~assignee:_ ~verification_id:_ ~claim:_ -> Ok (fun ~task:_ -> Error "full"));
    let second = submitted () in
    let verdict authority verification_id verdict =
      Workspace_task.commit_verdict_r config ~task_id ~verification_id ~authority ~verdict ()
    in
    let judge = D.System_llm_agent { agent_run_id = "judge-run" } in
    let before = read () in
    (match verdict judge first D.Verdict_approved with
     | Error (D.Task (D.Task_error.VerificationSuperseded {requested; current; _}))
       when String.equal requested first && String.equal current second -> ()
     | _ -> Alcotest.fail "superseded approval was not refused");
    Alcotest.(check bool) "stale verdict changed nothing" true (read () = before);
    ignore (require (verdict judge second (D.Verdict_rejected { reason = "missing evidence"; flaws = None })));
    Alcotest.(check bool) "producer and original start reinstated" true (status () = started);
    (match (read ()).pending_completion_rejections with
     | [r] when String.equal r.producer owner && String.equal r.verification_id second -> ()
     | _ -> Alcotest.fail "rejection lost its provenance");
    let third = submitted () in
    Alcotest.(check bool) "resubmission retired the rejection" true
      ((read ()).pending_completion_rejections = []);
    let operator = D.Human_operator {operator_id = "operator"} in
    ignore (require (verdict operator third D.Verdict_approved));
    let closed = read () in
    (match status (), closed.pending_completion_approvals with
     | D.Done {assignee; _}, [a] when String.equal assignee owner
          && String.equal a.verification_id third && a.authority = operator -> ()
     | _ -> Alcotest.fail "approval did not close the current submission");
    let cancel = Workspace_task.cancel_task_as_operator_r config ~operator_id:"operator"
        ~task_id ~reason:"stop" () in
    Alcotest.(check bool) "Done is final" true (Result.is_error cancel && read () = closed);
    Alcotest.(check bool) "other Task unchanged across verdicts" true (task other_id = other))
;;

let test_reservation_before_creation () =
  with_workspace (fun config ->
    let archive = Workspace_utils_paths_backend.archive_path config in
    let read () = read_backlog config in
    let create () =
      Workspace_task_create.add_task_with_result config ~title:"work" ~priority:1 ~description:""
    in
    let row = "more", 1, "", None, None in
    let batch = Workspace_task_create.batch_add_tasks_with_contracts_result config in
    let expect_batch_failure before =
      (match batch [row; row] with
       | Error (Batch_backlog_read_failed (Task_numbers_unavailable _)) -> ()
       | _ -> Alcotest.fail "batch did not reject an unavailable range");
      Alcotest.(check bool) "no partial batch" true (read () = before)
    in
    let expect_failure before =
      (match create () with
       | Error (Backlog_read_failed (Task_numbers_unavailable _)) -> ()
       | _ -> Alcotest.fail "single creation reused an unavailable number");
      Alcotest.(check bool) "no rejected creation" true (read () = before)
    in
    let initial = read () in
    Fs_compat.save_file archive {|{"tasks":[],"tasks":[{"id":"task-009"}]}|};
    expect_failure initial;
    expect_batch_failure initial;
    let numbered n = Printf.sprintf "task-%d" n in
    Fs_compat.save_file archive
      (Printf.sprintf {|{"tasks":[{"id":" %s "}]}|} (numbered (max_int - 1)));
    expect_batch_failure initial;
    (match create () with
     | Ok created -> Alcotest.(check string) "last valid id" (numbered max_int) created.task_id
     | Error e -> Alcotest.fail (Workspace_task_create.add_task_error_to_string e));
    let last = read () in
    expect_failure last;
    (match batch [] with
     | Ok { count = 0; task_ids = []; _ } -> ()
     | _ -> Alcotest.fail "empty batch tried to reserve a number");
    Alcotest.(check bool) "no empty commit" true (read () = last))
;;

let authority = D.Human_operator { operator_id = "operator" }

let test_verdict_preserves_readable_copies () =
  with_workspace (fun config ->
    let task_id = "task-1" in
    let files () =
      Fs_compat.load_file (Workspace_backlog.backlog_path config),
      Fs_compat.load_file (Workspace_backlog.backlog_recovery_path config)
    in
    let verdicts = [D.Verdict_approved; D.Verdict_rejected { reason = "revise"; flaws = None }] in
    Workspace_backlog.write_backlog config (read_backlog config);
    let base = read_backlog config in
    let awaiting ~assignee ~verification_id pending_completion_approvals =
      let task = make_task ~id:task_id
          ~status:(D.AwaitingVerification {assignee; started_at = now; submitted_at = now;
                                            verification_id}) in
      { base with tasks = [task]; pending_completion_approvals }
    in
    (* The reader refuses a row whose assignee or verification id is blank, and with it the whole
       backlog, so such a row is not written. *)
    let blank = ["", "v"; "  ", "v"; owner, ""; owner, " "] in
    let before = files () in
    List.iter (fun (assignee, verification_id) ->
      (match Workspace_backlog.write_backlog config (awaiting ~assignee ~verification_id []) with
       | () -> Alcotest.fail "a row the reader refuses was written"
       | exception Workspace_backlog.Backlog_write_failed _ -> ());
      Alcotest.(check bool) "primary and recovery retained" true (before = files ());
      Workspace_backlog.invalidate_backlog_cache config;
      Alcotest.(check bool) "backlog remains readable" true (read_backlog config = base))
      blank;
    (* A verdict on a file that already holds such a row stops at the read, and neither copy
       changes. *)
    List.iter (fun (assignee, verification_id) ->
      awaiting ~assignee ~verification_id []
      |> D.backlog_to_yojson
      |> Yojson.Safe.to_string
      |> Fs_compat.save_file (Workspace_backlog.backlog_path config);
      let before = files () in
      List.iter (fun verdict ->
        let result =
          Workspace_task.commit_verdict_r config ~task_id ~authority ~verification_id ~verdict () in
        Alcotest.(check bool) "primary and recovery retained" true (before = files ());
        match result with
        | Error (D.System (D.System_error.IoError _)) -> ()
        | _ -> Alcotest.fail "a verdict on an unreadable row was not refused at the read")
        verdicts)
      blank;
    (* A row that reads cleanly but already has a pending approval is refused by the verdict. *)
    let pending : D.pending_completion_approval =
      { task_id; producer = owner; verification_id = "old"; authority; committed_at = now }
    in
    Workspace_backlog.write_backlog config (awaiting ~assignee:owner ~verification_id:"v" [pending]);
    let snapshot = read_backlog config in
    let before = files () in
    List.iter (fun verdict ->
      let result =
        Workspace_task.commit_verdict_r config ~task_id ~authority ~verification_id:"v" ~verdict () in
      Alcotest.(check bool) "primary and recovery retained" true (before = files ());
      (match result with
       | Error (D.Task (D.Task_error.InvalidState _)) -> ()
       | _ -> Alcotest.fail "unsafe delivery was not rejected");
      Alcotest.(check bool) "backlog remains readable" true (read_backlog config = snapshot))
      verdicts)
;;

let test_rejection_reconciles_agent_file () =
  with_workspace (fun config ->
    let task_id = "task-1" and verification_id = "v" in
    let path = Filename.concat (Workspace_utils_paths_backend.agents_dir config) (owner ^ ".json") in
    let pending = make_task ~id:task_id
        ~status:(D.AwaitingVerification {assignee = owner; started_at = now; submitted_at = now;
                                          verification_id}) in
    let active id = make_task ~id ~status:(D.InProgress {assignee = owner; started_at = now}) in
    List.iter (fun (current, others, expected) ->
      Workspace_utils.write_json config path (D.agent_to_yojson
        { id = None; name = owner; agent_type = "worker"; status = D.Busy; capabilities = [];
          current_task = Some current; session_bound_at = now; last_seen = now; meta = None });
      Workspace_backlog.write_backlog config
        { (read_backlog config) with tasks = pending :: others; pending_completion_rejections = [] };
      ignore (require (Workspace_task.commit_verdict_r config ~task_id ~verification_id ~authority
                         ~verdict:(D.Verdict_rejected { reason = "revise"; flaws = None }) ()));
      (match D.agent_of_yojson (Workspace_utils.read_json config path) with
       | Error detail -> Alcotest.fail detail
       | Ok agent ->
         Alcotest.(check (option string)) "focus after rejection" (Some expected) agent.current_task;
         Alcotest.(check bool) "busy" true (agent.status = D.Busy));
      Alcotest.(check bool) "other rows unchanged" true
        (List.tl (read_backlog config).tasks = others))
      [ "bad/id", [active "bad/id"], task_id
      ; "task-2", [active "task-2"; active " task-2 "], task_id
      ; "task-2", [active "task-2"], "task-2" ])
;;

let test_restart_after_delete () =
  with_workspace (fun config ->
    let task_id = "task-971" in
    let stale = make_task ~id:task_id ~status:D.Todo in
    (* A restore has committed the live row, but the process stopped
       before dropping the nonterminal archive copy. *)
    Workspace_backlog.write_backlog config { (read_backlog config) with tasks = [stale] };
    (match Workspace_task_id.append_archive_tasks config [stale] with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    ignore (require (Workspace_task.delete_task_r config ~task_id));
    let deleted = read_backlog config in
    Alcotest.(check bool) "deletion recorded" true
      (deleted.tasks = [] && deleted.task_deletion_receipts <> []);
    for _pass = 1 to 2 do
      ignore (Workspace_gc.archive_terminal_tasks config ~days:1 ());
      Alcotest.(check bool) "no resurrection" true (read_backlog config = deleted)
    done)
;;

let test_verdict_numbers_survive_restore () =
  with_workspace (fun config ->
    let empty = read_backlog config in
    let approval : D.pending_completion_approval =
      { task_id = "task-991"; producer = owner; verification_id = "old";
        authority; committed_at = now } in
    let rejected : D.pending_completion_rejection =
      { task_id = "task-992"; producer = owner; verification_id = "old";
        authority; committed_at = now; reason = "retry" } in
    List.iter (fun (backlog, next) ->
      Workspace_backlog.write_backlog config backlog;
      match Workspace_task_create.add_task_with_result config ~title:"new" ~priority:1
              ~description:"" with
      | Ok created -> Alcotest.(check string) "previously used identity is reserved" next created.task_id
      | Error e -> Alcotest.fail (Workspace_task_create.add_task_error_to_string e))
      [{empty with pending_completion_approvals = [approval]}, "task-992";
       {empty with pending_completion_rejections = [rejected]}, "task-993";
       {empty with delivered_completion_rejections = [{rejected with task_id = "task-993"}]}, "task-994"])
;;

let test_approval_requires_one_current_source () =
  with_workspace (fun config ->
    let module Outbox = Workspace_task_approval_outbox in
    let ok = function Ok value -> value | Error reason -> Alcotest.fail reason in
    let task_id = "task-48" and verification_id = "v" in
    let item : D.pending_completion_approval =
      { task_id; verification_id; producer = owner; authority; committed_at = now } in
    let reject : D.pending_completion_rejection =
      { task_id; verification_id; producer = owner; authority; committed_at = now; reason = "retry" } in
    let receipt : D.task_deletion_receipt =
      { deletion_id = "deleted"; deleted_task_id = ok (D.task_deletion_task_id_of_string task_id);
        requested_at = now; phase = D.Cleanup_verified } in
    let task = make_task ~id:task_id
        ~status:(D.Done { assignee = owner; completed_at = now; notes = Some "done" }) in
    let live = { (read_backlog config) with tasks = [task]; pending_completion_approvals = [item] } in
    let dispatch ?(expected = item) snapshot verdict =
      Workspace_backlog.write_backlog config snapshot;
      let before = read_backlog config in
      let called = ref false in
      let result = Outbox.deliver_if_pending config ~item:expected
          ~deliver:(fun () -> called := true; Ok task_id) in
      (match verdict, result with
       | `Publish, Ok (Outbox.Published id) -> Alcotest.(check string) "receipt" task_id id
       | `Retired, Ok Outbox.Superseded | `Conflict, Error _ -> ()
       | _, Error reason -> Alcotest.fail reason
       | _ -> Alcotest.fail "unexpected approval disposition");
      Alcotest.(check bool) "publication authorized" (verdict = `Publish) !called;
      Alcotest.(check bool) "no implicit acknowledgement" true (read_backlog config = before)
    in
    dispatch live `Publish;
    dispatch {live with pending_completion_approvals = []} `Retired;
    dispatch {live with pending_completion_approvals = [{item with verification_id = "v2"}]} `Retired;
    dispatch ~expected:{item with authority = D.System_llm_agent {agent_run_id = "operator"}}
      live `Conflict;
    let padded = { item with task_id = task_id ^ " " } in
    dispatch ~expected:padded {live with pending_completion_approvals = [padded]} `Conflict;
    dispatch {live with pending_completion_approvals = [padded; item]} `Conflict;
    dispatch {live with task_deletion_receipts = [receipt]} `Conflict;
    dispatch {live with pending_completion_rejections = [reject]} `Conflict;
    dispatch {live with delivered_completion_rejections = [reject]} `Conflict;
    let archived = {live with tasks = []} in
    dispatch archived `Conflict;
    ok (Workspace_task_id.append_archive_tasks config [task]);
    dispatch archived `Publish;
    dispatch {archived with task_deletion_receipts = [receipt]} `Conflict;
    dispatch {live with tasks = [{task with task_status = D.Todo}]} `Conflict;
    let stale = {task with task_status = D.Done
      {assignee = owner; completed_at = "2025-10-10T10:00:00Z"; notes = None}} in
    ok (Workspace_task_id.append_archive_tasks config [stale]);
    dispatch archived `Conflict;
    dispatch live `Publish)
;;

let test_archived_status () =
  with_workspace (fun config ->
    let task =
      make_task ~id:"task-1"
        ~status:(D.Done { assignee = owner; completed_at = now; notes = None })
    in
    let row = D.task_to_yojson task in
    let read rows =
      Workspace_utils.write_json config (Workspace_utils.archive_path config)
        (`Assoc [ "tasks", `List rows ]);
      Workspace_task_id.read_archived_task_status_r config ~task_id:task.id
    in
    let other = `Assoc [ "id", `String "task-900"; "status", `String "damaged" ] in
    Alcotest.(check bool) "another Task's damaged row does not hide this one" true
      (match read [ other; row ] with Ok (Some _) -> true | Ok None | Error _ -> false);
    Alcotest.(check bool) "absent" true
      (match read [ other ] with Ok None -> true | Ok (Some _) | Error _ -> false);
    Alcotest.(check bool) "a repeated id says neither" true
      (Result.is_error (read [ row; row ]));
    Alcotest.(check bool) "a row without an id may be this one" true
      (Result.is_error (read [ `Assoc [ "status", `String "done" ] ])))
;;

let () =
  Alcotest.run "task identity"
    [ "backlog", [
        Alcotest.test_case "ambiguous rows cannot authorize a write" `Quick
          test_ambiguous_task_is_not_a_transition_target;
        Alcotest.test_case "archived status" `Quick test_archived_status;
        Alcotest.test_case "aliases cannot authorize claims or reruns" `Quick
          test_alias_and_predecessor;
        Alcotest.test_case "wire identity cannot disappear on decode" `Quick test_wire_identity;
        Alcotest.test_case "approval publication requires current completion evidence" `Quick
          test_approval_requires_one_current_source;
        Alcotest.test_case "competing lifecycle fields" `Quick test_wire_lifecycle;
        Alcotest.test_case "live approval amid other work" `Quick test_interleaved_verdict;
        Alcotest.test_case "reserve a complete id range before creation" `Quick
          test_reservation_before_creation;
        Alcotest.test_case "unsafe verdict leaves both copies readable" `Quick
          test_verdict_preserves_readable_copies;
        Alcotest.test_case "rejection updates a real agent file" `Quick
          test_rejection_reconciles_agent_file;
        Alcotest.test_case "GC after interrupted restore and deletion" `Quick
          test_restart_after_delete;
        Alcotest.test_case "verdict deliveries reserve their original ids" `Quick
          test_verdict_numbers_survive_restore;
        Alcotest.test_case "an unrelated duplicate cannot move the selected row" `Quick
          test_one_target_among_unrelated_duplicates
      ] ]
;;
