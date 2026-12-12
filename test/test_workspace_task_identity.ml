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
        ~task_id ~verification_id:"v" ~producer:owner ~reason:"retry" ~authority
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

let test_wire_identity () =
  let decode ids =
    let row = D.task_to_yojson (make_task ~id:"task-1" ~status:D.Todo) in
    let fields = match row with
      | `Assoc fields -> List.remove_assoc "id" fields
      | _ -> Alcotest.fail "expected a stored Task object" in
    let task = `Assoc (List.map (fun id -> "id", id) ids @ fields) in
    D.backlog_of_yojson
      (`Assoc ["tasks", `List [task]; "version", `Int 1; "last_updated", `String now])
  in
  Alcotest.(check bool) "unique identity" true (Result.is_ok (decode [`String "task-1"]));
  List.iter (fun ids ->
    Alcotest.(check bool) "corrupt row refused before the next rewrite" true
      (Result.is_error (decode ids)))
    [[`String "task-1"; `String "task-2"]; [`String "task-1"; `String "task-1"];
     []; [`Null]; [`String "  "]]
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
    | D.Claim_next_error detail -> Alcotest.fail detail)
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
      ignore (require (submit (fun ~task:_ ~assignee ~verification_id ~claim:_ ->
        prepared := Some (assignee, verification_id); Ok ())));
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
    let failed = submit (fun ~task:_ ~assignee:_ ~verification_id:_ ~claim:_ -> Error "offline") in
    Alcotest.(check bool) "preparation failure" true (Result.is_error failed && read () = before);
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
    ignore (require (verdict judge second (D.Verdict_rejected { reason = "missing evidence" })));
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

let () =
  Alcotest.run "task identity"
    [ "backlog", [
        Alcotest.test_case "ambiguous rows cannot authorize a write" `Quick
          test_ambiguous_task_is_not_a_transition_target;
        Alcotest.test_case "aliases cannot authorize claims or reruns" `Quick
          test_alias_and_predecessor;
        Alcotest.test_case "wire identity cannot disappear on decode" `Quick test_wire_identity;
        Alcotest.test_case "live approval amid other work" `Quick test_interleaved_verdict;
        Alcotest.test_case "an unrelated duplicate cannot move the selected row" `Quick
          test_one_target_among_unrelated_duplicates
      ] ]
;;
