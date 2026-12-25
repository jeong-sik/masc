(** Exercise the durable gap between verdict commit and producer delivery.
    No completion-agent observer is installed: reconciliation must reconstruct
    its work from a fresh authoritative backlog read. *)
module D = Masc_domain
module W = Workspace_core
module Approval = Workspace_task_approval_outbox
module Outbox = Workspace_task_rejection_outbox
module Wake = Masc.Completion_authority_wakeup
module Task_wake = Masc.Keeper_task_outcome_wake
module Queue = Keeper_event_queue_persistence

let () = Mirage_crypto_rng_unix.use_default ()

let ok = function Ok value -> value | Error detail -> Alcotest.fail detail
let workspace_ok = function
  | Ok value -> value
  | Error error -> Alcotest.fail (D.masc_error_to_string error)

let with_workspace_runtime f =
  (* Install the production notification adapter. Neither verdict depends on
     this best-effort projection for its durable delivery obligation. *)
  Masc.Workspace_metric_hooks.install ();
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let base_path = Filename.temp_dir "masc-completion-repair-" "" in
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Switch.on_release sw (fun () ->
        Fs_compat.clear_fs ();
        Masc_test_deps.cleanup_test_workspace base_path);
      let config = W.default_config base_path in
      ignore (W.init config ~agent_name:(Some "repair-producer"));
      ignore (Masc_test_deps.add_task config ~title:"recover rejected work" ~priority:1
                ~description:"rejection must reach the producer after restart");
      f ~sw ~domain_mgr:(Eio.Stdenv.domain_mgr env) ~clock:(Eio.Stdenv.clock env) ~process_mgr:(Eio.Stdenv.process_mgr env) config))

let with_workspace f =
  with_workspace_runtime (fun ~sw:_ ~domain_mgr:_ ~clock:_ ~process_mgr:_ config -> f config)

let producer = "repair-producer"
let task_id = "task-001"
let reason = "the deployed destination does not contain the submitted change"
let system = D.System_llm_agent { agent_run_id = "repair-verifier-run" }
let human = D.Human_operator { operator_id = "repair-operator" }

let persist_producer config =
  let meta = ok (Masc_test_deps.meta_of_json_fixture
                   (`Assoc [ "name", `String producer ])) in
  ok (Masc.Keeper_fs.save_json_atomic
        (Masc.Keeper_types_profile.keeper_meta_path config producer)
        (Masc.Keeper_meta_json.meta_to_json meta))

let prepare_submission config verification_id =
  let backlog = ok (Workspace_backlog.read_backlog_r config) in
  let tasks = List.map (fun (task : D.task) ->
    { task with task_status = D.AwaitingVerification
        { assignee = producer; started_at = "2026-09-09T00:00:00Z"
        ; submitted_at = D.now_iso (); verification_id
        } }) backlog.tasks in
  W.write_backlog config { backlog with tasks }

let commit config ~authority ~verification_id verdict =
  ignore (workspace_ok (W.commit_verdict_r config ~authority ~verdict
                         ~task_id ~verification_id ()))

let submit_repair config =
  ignore (workspace_ok (W.transition_task_r config ~agent_name:producer ~task_id
    ~action:D.Submit_for_verification
    ~prepare_verification_request:(fun ~task_id ~assignee ~verification_id ~claim:_ ->
      Ok (fun ~task:_ ->
        Masc.Verification.create_request ~base_path:config.W.base_path
          ~request_id:verification_id ~task_id ~output:(`Assoc [])
          ~criteria:[] ~worker:assignee () |> Result.map (fun _ -> ())))
    ~notes:"note:repaired destination and resubmitted evidence" ()));
  match (ok (Workspace_backlog.read_backlog_r config)).tasks with
  | [{task_status=D.AwaitingVerification {verification_id;_};_}] -> verification_id
  | [] | _ :: _ :: _
  | [{task_status=(D.Todo | D.Claimed _ | D.InProgress _ | D.Done _ | D.Cancelled _);_}] ->
    Alcotest.fail "resubmission must create a new verification"

let standing config ~verification_id ~authority =
  Outbox.standing config ~task_id ~verification_id ~producer ~reason ~authority

let pending config = ok (Outbox.pending config)
let one_rejection config =
  match pending config with
  | [item] -> item
  | items -> Alcotest.failf "expected one rejection, found %d" (List.length items)

let check_rejection_retired config item =
  Alcotest.(check bool) "stale confirmation reports no delivery" true
    (ok (Outbox.acknowledge config ~item ~delivery:Queued) = Already_retired)

let approvals config = ok (Approval.pending config)
let queue config =
  ok (Queue.load_result ~base_path:config.W.base_path ~keeper_name:producer)
  |> Keeper_event_queue.to_list

let check_pending config expected =
  Alcotest.(check int) "durable obligations" expected (List.length (pending config))

let reconcile ?(unroutable = 0) config ~delivered ~retained =
  let report = ok (Wake.reconcile_pending ~config) in
  Alcotest.(check int) "delivered" delivered report.Wake.delivered;
  Alcotest.(check int) "unroutable" unroutable report.Wake.unroutable;
  Alcotest.(check int) "retained" retained report.Wake.retained

let check_rejections config ~verification_ids ~authority =
  let actual_ids = List.map (fun stimulus ->
    match stimulus.Keeper_event_queue.payload with
    | Keeper_event_queue.Completion_authority_rejected rejection ->
      Alcotest.(check string) "task identity" task_id rejection.car_task_id;
      Alcotest.(check string) "exact reason" reason rejection.car_reason;
      Alcotest.(check bool) "typed authority" true
        (authority = rejection.car_authority);
      rejection.car_verification_id
    | _ -> Alcotest.fail "expected only typed rejection stimuli") (queue config) in
  Alcotest.(check (list string)) "exact verification identities without duplicates"
    (List.sort String.compare verification_ids) (List.sort String.compare actual_ids)

let check_rejection config ~verification_id ~authority =
  check_rejections config ~verification_ids:[verification_id] ~authority

let test_commit_gap authority () =
  with_workspace (fun config ->
    persist_producer config;
    let verification_id = "vrf-crash-after-commit" in
    prepare_submission config verification_id;
    commit config ~authority ~verification_id (D.Verdict_rejected { reason; flaws = None });
    (* Reload both configuration and backlog, without retaining a notification. *)
    let recovered = W.default_config config.W.base_path in
    (match (ok (Workspace_backlog.read_backlog_r recovered)).tasks with
     | [ { task_status = D.InProgress { assignee; _ }; _ } ] ->
       Alcotest.(check string) "producer still owns repair" producer assignee
     | _ -> Alcotest.fail "rejection must return work to InProgress");
    (match pending recovered with
     | [ obligation ] ->
       Alcotest.(check string) "outbox verification" verification_id
         obligation.D.verification_id;
       Alcotest.(check string) "outbox producer" producer obligation.D.producer;
       Alcotest.(check bool) "outbox authority" true
         (authority = obligation.D.authority)
     | _ -> Alcotest.fail "committed rejection has no durable delivery obligation");
    Alcotest.(check int) "no observer was needed at commit" 0
      (List.length (queue recovered));
    reconcile recovered ~delivered:1 ~retained:0;
    check_pending recovered 0;
    check_rejection recovered ~verification_id ~authority;
    reconcile recovered ~delivered:0 ~retained:0;
    check_rejection recovered ~verification_id ~authority)

(* The screens read a rejection from the same backlog read as its Task. *)
let test_the_reader_carries_a_rejection_until_the_producer_answers () =
  with_workspace (fun config ->
    persist_producer config;
    let verification_id = "vrf-unanswered" in
    prepare_submission config verification_id;
    let unanswered () = snd (W.get_tasks_with_unanswered_rejections_safe config) in
    Alcotest.(check int) "nothing before the verdict" 0 (List.length (unanswered ()));
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    (match unanswered () with
     | [ W.Rejection_awaiting_delivery rejection ] ->
       Alcotest.(check string) "the rejected Task" task_id rejection.D.task_id;
       Alcotest.(check string) "its verification" verification_id
         rejection.D.verification_id
     | [] | [ W.Rejection_delivered _ ] | _ :: _ :: _ ->
       Alcotest.fail "a committed rejection waits for delivery");
    reconcile config ~delivered:1 ~retained:0;
    (match unanswered () with
     | [ W.Rejection_delivered rejection ] ->
       Alcotest.(check string) "the same verification" verification_id
         rejection.D.verification_id
     | [] | [ W.Rejection_awaiting_delivery _ ] | _ :: _ :: _ ->
       Alcotest.fail "a delivered rejection stays until the producer answers");
    Alcotest.(check int) "the Task list is the same read" 1
      (List.length (fst (W.get_tasks_with_unanswered_rejections_safe config)));
    ignore (submit_repair config);
    Alcotest.(check int) "a resubmission answers it" 0 (List.length (unanswered ())))

(* The loop is measured from the rows the transitions and the verdicts wrote
   to the task event log. Nothing here writes a row by hand. *)
let test_the_event_log_measures_the_loop () =
  with_workspace (fun config ->
    persist_producer config;
    ignore (workspace_ok (W.transition_task_r config ~agent_name:producer ~task_id
      ~action:D.Claim ()));
    ignore (workspace_ok (W.transition_task_r config ~agent_name:producer ~task_id
      ~action:D.Start ()));
    let first = submit_repair config in
    commit config ~authority:system ~verification_id:first (D.Verdict_rejected { reason; flaws = None });
    let second = submit_repair config in
    commit config ~authority:system ~verification_id:second D.Verdict_approved;
    let now = Unix.gettimeofday () in
    let hour = 3600.0 in
    let read ~window_start ~window_end =
      match Masc.Dashboard_task_loop.read config ~window_start ~window_end with
      | Ok { loop; unreadable_rows } ->
        Alcotest.(check int) "every row of the log read" 0 unreadable_rows;
        loop
      | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
    in
    let loop = read ~window_start:(now -. hour) ~window_end:(now +. hour) in
    Alcotest.(check int) "one rejection" 1 loop.rejected;
    Alcotest.(check int) "one approval" 1 loop.approved;
    Alcotest.(check int) "both verdicts found their submissions" 0
      loop.verdicts_without_submission;
    (match loop.submit_to_verdict with
     | Some { samples; _ } -> Alcotest.(check int) "both verdicts were timed" 2 samples
     | None -> Alcotest.fail "the verdicts were not timed");
    Alcotest.(check int) "the rejection was answered by a resubmission" 1
      loop.after_rejection.resubmitted;
    Alcotest.(check int) "no rejection is left unanswered" 0 loop.after_rejection.unanswered;
    (* A window that ended before any of it holds none of it. *)
    let earlier =
      read ~window_start:(now -. (3.0 *. hour)) ~window_end:(now -. (2.0 *. hour))
    in
    Alcotest.(check (pair int int)) "nothing in an earlier window" (0, 0)
      (earlier.approved, earlier.rejected))

let snapshot_path config =
  Filename.concat
    (Filename.concat
       (Common.keepers_runtime_dir_of_base ~base_path:config.W.base_path) producer)
    Queue.snapshot_filename

let test_queue_failure_retains_obligation () =
  with_workspace (fun config ->
    persist_producer config;
    let verification_id = "vrf-queue-write-failed" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let path = snapshot_path config in
    Fs_compat.mkdir_p (Filename.dirname path);
    Out_channel.with_open_text path (fun out -> output_string out "{corrupt queue");
    reconcile config ~delivered:0 ~retained:1;
    check_pending config 1;
    Alcotest.(check string) "failed queue read preserves corrupt authority"
      "{corrupt queue" (In_channel.with_open_text path In_channel.input_all);
    (* Remove only our injected corrupt fixture, then retry the same obligation. *)
    Sys.remove path;
    reconcile config ~delivered:1 ~retained:0;
    check_pending config 0;
    check_rejection config ~verification_id ~authority:system)

let only_task config =
  match (ok (Workspace_backlog.read_backlog_r config)).tasks with
  | [ task ] -> task
  | tasks ->
    Alcotest.failf "the fixture holds exactly one task, found %d" (List.length tasks)

let set_tasks config tasks =
  let backlog = ok (Workspace_backlog.read_backlog_r config) in
  W.write_backlog config { backlog with tasks }

(* An MCP client that claimed and submitted the Task (codex-mcp-client in
   the 2026-09-12 fleet) has no registry entry and no Keeper meta, so no queue
   under its name is ever read. The obligation used to be retained and retried
   every interval for good: nine of them logged 12,960 errors a day. Ending the
   obligation alone still left the Task held by a name that will never act, so
   the Task comes back to the backlog with the verdict on it. *)
let test_rejection_with_no_keeper_returns_the_task_to_todo () =
  with_workspace (fun config ->
    let verification_id = "vrf-no-keeper-producer" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    check_pending config 1;
    (match pending config with
     | [ rejection ] ->
       Alcotest.(check string) "typed rejection retains verification correlation"
         verification_id rejection.D.verification_id;
       Alcotest.(check string) "typed rejection retains its reason" reason rejection.reason;
       Alcotest.(check bool) "typed rejection retains its authority" true
         (rejection.authority = system)
     | _ -> Alcotest.fail "rejection must have one durable typed obligation");
    reconcile config ~delivered:0 ~unroutable:1 ~retained:0;
    check_pending config 0;
    Alcotest.(check int) "no queue is written under a name no Keeper reads" 0
      (List.length (queue config));
    (match only_task config with
     | { task_status = D.Todo; handoff_context = Some (D.Handoff_decoded handoff); _ } ->
       Alcotest.(check (option string)) "the verdict's reason stays on the Task"
         (Some reason) handoff.reason;
       Alcotest.(check (list string)) "verification correlation is not submitted evidence"
         [] handoff.evidence_refs;
       Alcotest.(check (option string)) "the deciding authority is the releaser"
         (Some "repair-verifier-run") handoff.updated_by;
       (* The three fields above are also what the verdict's own rejection
          handoff carries, so they hold whether or not the release writes one.
          These do not: they are the release saying why the task came back and
          that anyone may take it. *)
       Alcotest.(check bool) "the note says the verdict had nowhere to go" true
         (Astring.String.is_infix ~affix:"no producer Keeper" handoff.summary);
       Alcotest.(check (option string)) "and what the next agent does with it"
         (Some "Any agent may claim this task and answer the rejection")
         handoff.next_step
     | { task_status; _ } ->
       Alcotest.failf "a rejection with no Keeper must release the Task, found %s"
         (D.task_status_to_string task_status));
    let events = Dated_jsonl.Store.at
      (Dated_jsonl.Store.root_of_base_path ~base_path:config.W.base_path)
      Dated_jsonl.Store.Root.Events |> Dated_jsonl.open_store in
    let event = match Dated_jsonl.find_latest_entry_result events (function
      | Dated_jsonl.Parsed (`Assoc _ as json) ->
        let open Yojson.Safe.Util in
        if member "type" json = `String "task_completion_verdict"
           && member "verification_id" json = `String verification_id
        then Some json else None
      | Dated_jsonl.Parsed _ -> None
      | Dated_jsonl.Malformed_json {detail; _} -> Alcotest.fail detail) with
      | Ok (Some event) -> event
      | Ok None -> Alcotest.fail "unroutable release lost its verdict audit"
      | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error) in
    let open Yojson.Safe.Util in
    List.iter (fun (field, expected) ->
      Alcotest.(check string) ("durable verdict audit retains " ^ field)
        expected (event |> member field |> to_string))
      [ "task_id", task_id; "verification_id", verification_id; "reason", reason
      ; "verdict", "rejected"; "authority_kind", "system_llm_agent"
      ; "authority_actor", "repair-verifier-run" ];
    reconcile config ~delivered:0 ~retained:0)

(* An exact rejection relation for an impossible Task state is corrupt
   authority, rather than permission to release a newly claimed Task. *)
let test_a_claimed_task_conflict_preserves_the_obligation () =
  with_workspace (fun config ->
    let verification_id = "vrf-no-keeper-claimed" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let backlog = ok (Workspace_backlog.read_backlog_r config) in
    let tasks = List.map (fun (task:D.task) -> {task with task_status=
      D.Claimed {assignee=producer;claimed_at="2026-09-09T00:00:00Z"}}) backlog.tasks in
    W.write_backlog config {backlog with tasks};
    let before = only_task config in
    reconcile config ~delivered:0 ~unroutable:0 ~retained:1;
    check_pending config 1;
    Alcotest.(check string) "conflicting claimed Task is untouched" (D.show_task before)
      (D.show_task (only_task config));
    Alcotest.(check int) "no delivery from conflicting authority" 0 (List.length (queue config)))

(* The releaser is read off the obligation's authority, and an operator's
   verdict is recorded as an operator's release. A system verdict is what every
   other case here carries, so this is the other half of that mapping. *)
let test_an_operator_verdict_releases_as_the_operator () =
  with_workspace (fun config ->
    let verification_id = "vrf-no-keeper-operator-verdict" in
    prepare_submission config verification_id;
    commit config ~authority:human ~verification_id (D.Verdict_rejected { reason; flaws = None });
    reconcile config ~delivered:0 ~unroutable:1 ~retained:0;
    match only_task config with
    | { task_status = D.Todo; handoff_context = Some (D.Handoff_decoded handoff); _ } ->
      Alcotest.(check (option string)) "the operator who decided is the releaser"
        (Some "repair-operator") handoff.updated_by
    | { task_status; _ } ->
      Alcotest.failf "an operator's rejection releases too, found %s"
        (D.task_status_to_string task_status))

(* The status is half the guard and the assignee is the other half. A task
   that stayed [InProgress] but changed hands belongs to whoever holds it now,
   and releasing it would take work away from an agent that is still there. *)
let test_a_task_held_by_someone_else_is_not_released () =
  with_workspace (fun config ->
    let verification_id = "vrf-no-keeper-handed-over" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let backlog = ok (Workspace_backlog.read_backlog_r config) in
    let tasks =
      List.map
        (fun (task : D.task) ->
           { task with
             task_status =
               D.InProgress { assignee = "someone-else"; started_at = "2026-09-09T00:00:00Z" }
           })
        backlog.tasks
    in
    W.write_backlog config { backlog with tasks };
    let before = only_task config in
    reconcile config ~delivered:0 ~unroutable:0 ~retained:1;
    check_pending config 1;
    Alcotest.(check string) "the new holder keeps the task"
      (D.show_task before) (D.show_task (only_task config)))

(* The route is read before the backlog lock is taken. A Keeper meta landing at
   the producer's name in between means the verdict can be delivered after all,
   and releasing the task then would lose the delivery the queue now accepts.
   Called directly: the race is exactly the window reconcile cannot open. *)
let test_a_queue_that_appears_before_the_lock_keeps_the_task () =
  with_workspace (fun config ->
    let verification_id = "vrf-no-keeper-then-keeper" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let before = only_task config in
    match
      W.release_unroutable_rejected_task_r config ~item:(one_rejection config)
        ~still_unroutable:(fun () -> Ok false)
        ()
    with
    | Ok W.Producer_became_routable ->
      Alcotest.(check string) "the task waits for the delivery it can now have"
        (D.show_task before) (D.show_task (only_task config));
      check_pending config 1
    | Ok (W.Released _ | W.Producer_route_unread _
        | W.Rejection_superseded) ->
      Alcotest.fail "a routable producer must not have its task released"
    | Error error -> Alcotest.fail (D.masc_error_to_string error))

(* A route that cannot be read under the lock is its own outcome, carrying the
   read's detail, and not a backlog error: the backlog is fine, and the
   producer may be a Keeper whose meta this binary does not decode. *)
let test_an_unread_route_under_the_lock_is_its_own_outcome () =
  with_workspace (fun config ->
    let verification_id = "vrf-no-keeper-then-unread" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let before = only_task config in
    let route_detail = "the producer's meta does not decode" in
    match
      W.release_unroutable_rejected_task_r config ~item:(one_rejection config)
        ~still_unroutable:(fun () -> Error route_detail)
        ()
    with
    | Ok (W.Producer_route_unread { detail }) ->
      Alcotest.(check string) "the read's own detail" route_detail detail;
      Alcotest.(check string) "the task is left untouched"
        (D.show_task before) (D.show_task (only_task config));
      check_pending config 1
    | Ok (W.Released _ | W.Producer_became_routable
        | W.Rejection_superseded) ->
      Alcotest.fail "an unread route must not release or pass as routable"
    | Error error ->
      Alcotest.failf "an unread route was reported as a backlog error: %s"
        (D.masc_error_to_string error))

(* The same window with a meta this binary does not decode, through the real
   route read. The first routing read found nothing, so delivery goes to the
   release; the meta that lands before the lock may be a Keeper, so the task
   stays and the release answers [Error], the arm [reconcile_pending] counts
   as retained. *)
let test_an_undecodable_meta_that_appears_before_the_lock_keeps_the_task () =
  with_workspace (fun config ->
    let verification_id = "vrf-no-keeper-then-undecodable" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let item =
      match pending config with
      | [ item ] -> item
      | items -> Alcotest.failf "one obligation, found %d" (List.length items)
    in
    (match
       Wake.wake_rejected_producer ~config ~item
     with
     | Wake.Delivery (Task_wake.Unroutable_producer _) -> ()
     | Wake.Rejection_superseded _ -> Alcotest.fail "current rejection was superseded"
     | Wake.Delivery
         ( Task_wake.Previously_settled _ | Task_wake.Queued_for_later _
         | Task_wake.Signaled _ | Task_wake.Durable_deferred _
         | Task_wake.Durable_wake_failed _ | Task_wake.Producer_identity_lookup_failed _
         | Task_wake.Durable_queue_failed _ ) ->
       Alcotest.fail "the first routing read must find no Keeper");
    let meta_path = Masc.Keeper_types_profile.keeper_meta_path config producer in
    Fs_compat.mkdir_p (Filename.dirname meta_path);
    let before = only_task config in
    Unix.symlink "missing.json" meta_path;
    Alcotest.(check bool) "unreadable path blocks release" true
      (Result.is_error (Wake.release_unroutable_task ~config item));
    check_pending config 1;
    Alcotest.(check bool) "no release for unreadable metadata" true (only_task config = before);
    Unix.unlink meta_path;
    Out_channel.with_open_text meta_path (fun out -> output_string out "[]");
    (match Wake.release_unroutable_task ~config item with
     | Error _ -> ()
     | Ok (`Superseded | `Release_refused | `Released _) ->
       Alcotest.fail "a producer whose meta cannot be read must keep its task");
    Alcotest.(check string) "the task is left where the delivery expects it"
      (D.show_task before) (D.show_task (only_task config));
    check_pending config 1;
    Alcotest.(check string) "the meta is left as it landed" "[]"
      (In_channel.with_open_text meta_path In_channel.input_all);
    (* The next interval reads the same meta first and keeps the obligation. *)
    reconcile config ~delivered:0 ~unroutable:0 ~retained:1;
    check_pending config 1)

(* Release precedes acknowledgement. A release that fails must therefore leave
   the obligation standing: if the order were the other way, this obligation
   would be gone and the task would stay held by a name that will never act. *)
let test_a_failed_release_keeps_the_obligation () =
  with_workspace (fun config ->
    let verification_id = "vrf-no-keeper-unwritable" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let backlog_dir = Filename.dirname (Workspace_backlog.backlog_path config) in
    let mode = (Unix.stat backlog_dir).Unix.st_perm in
    Unix.chmod backlog_dir 0o555;
    let report = ok (Wake.reconcile_pending ~config) in
    Unix.chmod backlog_dir mode;
    if report.Wake.unroutable > 0
    then
      Alcotest.fail
        "the fixture could not make the backlog unwritable, so this case proves \
         nothing about the order";
    Alcotest.(check int) "a failed release is kept for the next interval" 1
      report.Wake.retained;
    check_pending config 1;
    (match only_task config with
     | { task_status = D.InProgress _; _ } -> ()
     | { task_status; _ } ->
       Alcotest.failf "a failed release must not move the task, found %s"
         (D.task_status_to_string task_status));
    reconcile config ~delivered:0 ~unroutable:1 ~retained:0;
    check_pending config 0)

(* A release that fails the same way every interval is the shape #36461
   removed. An obligation whose task id is not a task id can never be released,
   so it ends here with the reason on the record rather than being retried for
   good. *)
let test_a_release_that_can_never_succeed_ends_the_obligation broken_id () =
  with_workspace (fun config ->
    let verification_id = "vrf-no-keeper-unusable-id" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let backlog = ok (Workspace_backlog.read_backlog_r config) in
    let broken =
      List.map
        (fun (item : D.pending_completion_rejection) ->
           { item with task_id = broken_id })
        backlog.pending_completion_rejections
    in
    W.write_backlog config { backlog with pending_completion_rejections = broken };
    let item = one_rejection config in
    let confirm still_unroutable =
      Outbox.acknowledge config ~item ~delivery:(Release_refused {still_unroutable}) in
    Alcotest.(check bool) "new route prevents permanent retirement" true
      (Result.is_error (confirm (fun () -> Ok false)));
    Alcotest.(check bool) "unreadable route keeps the obligation" true
      (Result.is_error (confirm (fun () -> Error "route unavailable")));
    check_pending config 1;
    reconcile config ~delivered:0 ~unroutable:1 ~retained:0;
    check_pending config 0;
    Alcotest.(check bool) "invalid id never becomes a delivery" true
      ((ok (Workspace_backlog.read_backlog_r config)).delivered_completion_rejections = []))

(* Between the verdict and this delivery the same producer name can submit
   again. That submission is the current answer, so the obligation ends without
   touching the Task: releasing it would throw away work nobody rejected. *)
let test_release_leaves_a_task_that_moved_on () =
  with_workspace (fun config ->
    let verification_id = "vrf-no-keeper-resubmitted" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    ignore (submit_repair config);
    let before = only_task config in
    reconcile config ~delivered:0 ~unroutable:0 ~retained:0;
    check_pending config 0;
    Alcotest.(check string) "the newer submission is left exactly as it stands"
      (D.show_task before) (D.show_task (only_task config)))

(* A vanished Task with a still-current relation is inconsistent authority.
   Do not turn a failed authoritative join into successful delivery. *)
let test_missing_task_preserves_the_conflicting_obligation () =
  with_workspace (fun config ->
    let verification_id = "vrf-no-keeper-deleted-task" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    set_tasks config [];
    reconcile config ~delivered:0 ~unroutable:0 ~retained:1;
    check_pending config 1;
    Alcotest.(check int) "missing Task cannot create a queue row" 0 (List.length (queue config)))

(* Release retires its relation in the same Task commit. Replaying a held
   pre-release snapshot after that commit cannot recreate a delivery receipt. *)
let test_release_before_acknowledgement_replays_idempotently () =
  with_workspace (fun config ->
    let verification_id = "vrf-no-keeper-replay" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let obligation = match pending config with
      | [item] -> item | items -> Alcotest.failf "one obligation, found %d" (List.length items) in
    (match Wake.release_unroutable_task ~config obligation with
     | Ok (`Released _) -> ()
     | Ok (`Superseded | `Release_refused) ->
       Alcotest.fail "current unroutable rejection was not released"
     | Error detail -> Alcotest.fail detail);
    let released = only_task config in
    (match released.handoff_context with
     | Some (D.Handoff_decoded handoff) ->
       Alcotest.(check (list string))
         "unroutable rejection does not turn its verification ID into evidence"
         [] handoff.evidence_refs;
       Alcotest.(check (option string)) "release retains the correction reason"
         (Some reason) handoff.reason
     | Some (D.Handoff_unreadable _) | None ->
       Alcotest.fail "unroutable release must retain the correction handoff");
    check_pending config 0;
    (match Wake.release_unroutable_task ~config obligation with
     | Ok `Superseded -> ()
     | Ok (`Released _ | `Release_refused) ->
       Alcotest.fail "released snapshot retained authority"
     | Error detail -> Alcotest.fail detail);
    check_rejection_retired config obligation;
    check_pending config 0;
    Alcotest.(check int) "stale release ACK cannot create a receipt" 0
      (List.length (ok (Workspace_backlog.read_backlog_r config)).delivered_completion_rejections);
    Alcotest.(check string) "the replay leaves the released Task untouched"
      (D.show_task released) (D.show_task (only_task config)))

(* A file at the Keeper meta path that this binary does not decode is a Keeper
   whose meta the boot path re-materialises, not an absent one. It must not be
   discharged as unroutable: the obligation waits and reaches the queue once
   the meta reads again. *)
let test_undecodable_producer_meta_retains_obligation () =
  with_workspace (fun config ->
    let verification_id = "vrf-undecodable-producer-meta" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let meta_path = Masc.Keeper_types_profile.keeper_meta_path config producer in
    Fs_compat.mkdir_p (Filename.dirname meta_path);
    Out_channel.with_open_text meta_path (fun out -> output_string out "[]");
    reconcile config ~delivered:0 ~unroutable:0 ~retained:1;
    check_pending config 1;
    persist_producer config;
    reconcile config ~delivered:1 ~retained:0;
    check_pending config 0;
    check_rejection config ~verification_id ~authority:system)

let test_enqueue_before_ack_is_idempotent () =
  with_workspace (fun config ->
    persist_producer config;
    let verification_id = "vrf-crash-after-enqueue" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    (* Simulate a process stopping after durable enqueue and before outbox ack. *)
    (match Wake.wake_rejected_producer ~config ~item:(one_rejection config) with
     | Wake.Delivery
         ( Task_wake.Signaled _ | Task_wake.Durable_deferred _
         | Task_wake.Durable_wake_failed _ ) -> ()
     | Wake.Rejection_superseded _ -> Alcotest.fail "current rejection was superseded"
     | Wake.Delivery
         ( Task_wake.Previously_settled _ | Task_wake.Queued_for_later _
         | Task_wake.Unroutable_producer _ | Task_wake.Producer_identity_lookup_failed _
         | Task_wake.Durable_queue_failed _ ) ->
       Alcotest.fail "fixture failed to durably enqueue rejection");
    check_pending config 1;
    check_rejection config ~verification_id ~authority:system;
    reconcile (W.default_config config.W.base_path) ~delivered:1 ~retained:0;
    check_pending config 0;
    check_rejection config ~verification_id ~authority:system)

let test_approval_has_no_repair_obligation () =
  with_workspace (fun config ->
    persist_producer config;
    let verification_id = "vrf-approved" in
    prepare_submission config verification_id;
    commit config ~authority:human ~verification_id D.Verdict_approved;
    check_pending config 0;
    Alcotest.(check int) "approval committed a delivery obligation" 1
      (List.length (approvals config));
    reconcile config ~delivered:1 ~retained:0;
    Alcotest.(check int) "approval delivery acknowledged" 0 (List.length (approvals config));
    Alcotest.(check int) "approval has no rejection stimulus" 0
      (List.length
         (List.filter
            (fun stimulus ->
               match stimulus.Keeper_event_queue.payload with
               | Keeper_event_queue.Task_outcome _ -> false
               | _ -> true)
            (queue config)));
    (* The approval still reaches the producer in its own right: the twin wake
       carries the typed outcome, with no rejection/repair obligation. *)
    Alcotest.(check (list string)) "approval wake carries the exact verification"
      [ verification_id ]
      (List.filter_map
         (fun stimulus ->
            match stimulus.Keeper_event_queue.payload with
            | Keeper_event_queue.Task_outcome outcome ->
              Alcotest.(check string) "approval task identity" task_id
                outcome.to_task_id;
              Alcotest.(check bool) "typed authority" true
                (human = outcome.to_authority);
              Some outcome.to_verification_id
            | _ -> None)
         (queue config)))

let check_approved config ~verification_ids ~authority =
  let identities = List.map (fun stimulus ->
    match stimulus.Keeper_event_queue.payload with
    | Keeper_event_queue.Task_outcome outcome ->
      Alcotest.(check bool) "approval is carried" true (stimulus.urgency = Low);
      Alcotest.(check string) "approval task" task_id outcome.to_task_id;
      Alcotest.(check string) "approval producer" producer outcome.to_producer;
      Alcotest.(check bool) "approval authority" true (authority = outcome.to_authority);
      outcome.to_verification_id
    | _ -> Alcotest.fail "approval delivered a non-outcome stimulus") (queue config) in
  Alcotest.(check (list string)) "exact approved verification identities"
    (List.sort String.compare verification_ids) (List.sort String.compare identities)

let check_done config =
  match (only_task config).task_status with
  | D.Done _ -> ()
  | _ -> Alcotest.fail "approval delivery must leave the Task completed"

let approved_snapshot config verification_id =
  persist_producer config;
  prepare_submission config verification_id;
  commit config ~authority:system ~verification_id D.Verdict_approved;
  match approvals config with
  | [item] -> item
  | _ -> Alcotest.fail "expected one approval obligation"

let dispatch_approval config item = Task_wake.wake_approved_producer ~config ~item

let check_retired config item =
  match dispatch_approval config item with
  | Task_wake.Approval_superseded -> ()
  | Task_wake.Approval_delivery _ -> Alcotest.fail "retired approval was not skipped"

let test_invalid_completion_cannot_authorize_delivery () =
  with_workspace (fun config ->
    let item = approved_snapshot config "vrf-ambiguous" in
    let path = Workspace_backlog.backlog_path config in
    let read () = In_channel.with_open_text path In_channel.input_all in
    let write data = Out_channel.with_open_text path (fun out -> output_string out data) in
    let mirror () = In_channel.with_open_text
        (Workspace_backlog.backlog_recovery_path config) In_channel.input_all in
    let original = read () and recovery = mirror () in
    let fields = Yojson.Safe.from_string original |> Yojson.Safe.Util.to_assoc in
    let task = match List.assoc "tasks" fields with
      | `List [`Assoc row] -> row
      | _ -> Alcotest.fail "expected one persisted Task" in
    List.iter (fun duplicate ->
      let damaged = Yojson.Safe.to_string
          (`Assoc (("tasks", `List [`Assoc (task @ [duplicate])]) :: List.remove_assoc "tasks" fields)) in
      write damaged;
      (match dispatch_approval config item with
       | Task_wake.Approval_delivery (Durable_queue_failed _) -> ()
       | _ -> Alcotest.failf "ambiguous %s authorized delivery" (fst duplicate));
      Alcotest.(check bool) "recovery is not authoritative" true
        (Result.is_error (Wake.reconcile_pending ~config));
      Alcotest.(check int) "no queue publication" 0 (List.length (queue config));
      Alcotest.(check string) "primary remains untouched" damaged (read ());
      Alcotest.(check string) "recovery remains untouched" recovery (mirror ()))
      [ "status", `String "cancelled"; "assignee", `String "other";
        "completed_at", `String "2026-09-09T00:00:00Z"; "status", `String "done" ];
    write original;
    reconcile config ~delivered:1 ~retained:0;
    check_approved config ~verification_ids:[item.verification_id] ~authority:system)

let test_shutdown_retains_approval () =
  let module Fence = Masc.Keeper_shutdown_intake_fence in
  with_workspace (fun config ->
    let item = approved_snapshot config "vrf-shutdown" in
    let operation_id = Masc.Keeper_shutdown_types.Operation_id.generate () in
    let base_path = config.W.base_path in
    (match Fence.begin_shutdown ~base_path ~keeper_name:producer ~operation_id with
     | Fence.Reserved _ -> ()
     | Fence.Already_reserved _ -> Alcotest.fail "shutdown fixture already reserved");
    Fun.protect ~finally:(fun () ->
      ignore (Fence.rollback_shutdown ~base_path ~keeper_name:producer ~operation_id))
      (fun () ->
        reconcile config ~delivered:0 ~retained:1;
        Alcotest.(check bool) "pending during shutdown" true (approvals config = [item]);
        Alcotest.(check int) "no publication during shutdown" 0 (List.length (queue config)));
    reconcile config ~delivered:1 ~retained:0;
    check_approved config ~verification_ids:[item.verification_id] ~authority:system)

let test_archived_approval_recovery () =
  with_workspace (fun config ->
    let item = approved_snapshot config "vrf-archive" in
    let backlog = ok (Workspace_backlog.read_backlog_r config) in
    ok (Workspace_task_id.append_archive_tasks config backlog.tasks);
    W.write_backlog config {backlog with tasks = []};
    reconcile (W.default_config config.W.base_path) ~delivered:1 ~retained:0;
    check_approved config ~verification_ids:[item.verification_id] ~authority:system;
    Alcotest.(check bool) "archived approval was confirmed" true (approvals config = []))

let test_deleted_approval_snapshot () =
  with_workspace (fun config ->
    let item = approved_snapshot config "vrf-deleted" in
    (match workspace_ok (Workspace_task.delete_task_r config ~task_id) with
     | Workspace_task.Task_deleted -> ()
     | _ -> Alcotest.fail "the Task should be deleted");
    Alcotest.(check bool) "deletion retired the approval" true (approvals config = []);
    check_retired config item;
    Alcotest.(check int) "deleted approval cannot create a queue row" 0 (List.length (queue config)))

let test_retired_approval_snapshot () =
  with_workspace (fun config ->
    let verification_id = "vrf-acked" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id D.Verdict_approved;
    let item = List.hd (approvals config) in
    reconcile config ~delivered:0 ~unroutable:1 ~retained:0;
    persist_producer config;
    check_retired config item;
    Alcotest.(check int) "a stale snapshot cannot reissue an acknowledged approval" 0 (List.length (queue config)))

let test_confirm_exact_approval () =
  with_workspace (fun config ->
    let item = approved_snapshot config "vrf-exact-ack" in
    (match dispatch_approval config item with
     | Task_wake.Approval_delivery (Queued_for_later _) -> ()
     | _ -> Alcotest.fail "fixture could not enqueue approval");
    let read () = ok (Workspace_backlog.read_backlog_r config) in
    let backlog = read () in
    let confirm () = Approval.acknowledge config ~item ~delivery:Approval.Queued in
    let refuse snapshot =
      W.write_backlog config snapshot;
      let before = read () in
      Alcotest.(check bool) "conflicting acknowledgement refused" true (Result.is_error (confirm ()));
      Alcotest.(check bool) "no source change" true (before = read ())
    in
    List.iter (fun changed -> refuse {backlog with pending_completion_approvals = [changed]})
      [ {item with authority = human}; {item with producer = "another"};
        {item with committed_at = "2026-09-09T00:00:00Z"} ];
    refuse {backlog with tasks = []};
    let other = {item with task_id = "task-043"} in
    W.write_backlog config {backlog with pending_completion_approvals = [other; item]};
    Alcotest.(check bool) "first confirmation" true (ok (confirm ()) = Approval.Acknowledged);
    let after = read () in
    Alcotest.(check bool) "other Task survives" true (after.pending_completion_approvals = [other]);
    Alcotest.(check bool) "duplicate confirmation" true (ok (confirm ()) = Approval.Already_retired);
    Alcotest.(check bool) "duplicate confirmation writes nothing" true (read () = after))

let test_unreadable_route_retains_approval () =
  with_workspace (fun config ->
    let verification_id = "vrf-malformed-route" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id D.Verdict_approved;
    let pending = approvals config in
    let path = Masc.Keeper_types_profile.keeper_meta_path config producer in
    let retained () =
      reconcile config ~delivered:0 ~retained:1;
      Alcotest.(check bool) "approval still pending" true (approvals config = pending);
      Alcotest.(check int) "no delivery to a different Keeper" 0 (List.length (queue config));
      check_done config
    in
    Unix.symlink "missing-meta.json" path;
    retained ();
    Unix.unlink path;
    let other = ok (Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String "other"])) in
    ok (Masc.Keeper_fs.save_json_atomic path (Masc.Keeper_meta_json.meta_to_json other));
    retained ();
    persist_producer config;
    reconcile config ~delivered:1 ~retained:0;
    check_approved config ~verification_ids:[verification_id] ~authority:system)

let test_approval_route_changes () =
  with_workspace (fun config ->
    let verification_id = "vrf-returning-route" in
    prepare_submission config verification_id;
    commit config ~authority:human ~verification_id D.Verdict_approved;
    let item = List.hd (approvals config) in
    (match dispatch_approval config item with
     | Task_wake.Approval_delivery (Unroutable_producer _) -> ()
     | _ -> Alcotest.fail "expected no producer route yet");
    let retain still_unroutable =
      let delivery = Approval.Unroutable {still_unroutable} in
      Alcotest.(check bool) "late route blocks acknowledgement" true
        (Result.is_error (Approval.acknowledge config ~item ~delivery));
      Alcotest.(check bool) "still pending" true (approvals config = [item]);
      check_done config
    in
    retain (fun () -> Error "metadata unavailable");
    persist_producer config;
    retain (fun () ->
      match Task_wake.producer_keeper ~config ~producer ~task_id with
      | Ok _ -> Ok false
      | Error _ -> Alcotest.fail "the new Keeper is routable");
    reconcile config ~delivered:1 ~retained:0;
    check_approved config ~verification_ids:[verification_id] ~authority:human;
    check_done config)

let consume_one config =
  let module Registry = Masc.Keeper_registry_event_queue in
  let base_path = config.W.base_path in
  let snapshot = Queue.load_selections_with_errors ~base_path ~keeper_name:producer in
  let selection = match snapshot.read_errors, snapshot.pending with
    | [], [selection] -> selection
    | _ -> Alcotest.fail "expected a readable pending stimulus" in
  (match ok (Registry.terminalize_pending_turn_completed_result
               ~base_path producer ~applied_at:(Unix.gettimeofday ()) ~selection) with
   | Registry.Turn_source_acked (Acked receipt) ->
     Alcotest.(check int) "consumed" 0 (List.length (queue config));
     receipt
   | Registry.Turn_source_acked (Ack_committed_followup_failed {detail; _}) ->
     Alcotest.fail detail
   | _ -> Alcotest.fail "first turn must consume the source")

let queue_without_ack config ~approved ~verification_id =
  if approved then (
    let item = approved_snapshot config verification_id in
    match dispatch_approval config item with
    | Task_wake.Approval_delivery (Queued_for_later _) -> ()
    | _ -> Alcotest.fail "fixture could not enqueue approval")
  else (
    persist_producer config;
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    ignore (Wake.wake_rejected_producer ~config ~item:(one_rejection config)));
  match queue config with
  | [source] -> source
  | _ -> Alcotest.fail "expected one queued verdict"

let test_consumed_before_ack approved () =
  with_workspace (fun config ->
    let verification_id = "vrf-consume-before-ack" in
    ignore (queue_without_ack config ~approved ~verification_id);
    ignore (consume_one config);
    let restarted = W.default_config config.W.base_path in
    let published =
      if approved then (
        match dispatch_approval restarted (List.hd (approvals restarted)) with
        | Task_wake.Approval_delivery delivery -> delivery
        | Task_wake.Approval_superseded -> Alcotest.fail "approval is still pending")
      else (
        match Wake.wake_rejected_producer ~config:restarted ~item:(one_rejection restarted) with
        | Wake.Delivery delivery -> delivery
        | Wake.Rejection_superseded _ -> Alcotest.fail "rejection is still pending")
    in
    (match published with
     | Task_wake.Previously_settled {keeper_name} ->
       Alcotest.(check string) "no second wake" producer keeper_name
     | _ -> Alcotest.fail "a terminal source must not wake the Keeper again");
    reconcile restarted ~delivered:1 ~retained:0;
    Alcotest.(check int) "consumed verdict must not reappear" 0 (List.length (queue restarted));
    Alcotest.(check bool) "source confirmed" true (approvals restarted = [] && pending restarted = []))

let displace_before_upgrade config (source : Keeper_event_queue.stimulus) =
  let base_path = config.W.base_path in
  let keeper_name = producer in
  let owner = Queue.resolve_owner_identity ~base_path ~keeper_name
      |> Result.map_error Queue.owner_identity_error_to_string |> ok in
  let path = Queue.For_testing.verdict_receipt_path owner ~post_id:source.post_id in
  ignore (consume_one config);
  let later : Keeper_event_queue.stimulus =
    { post_id = "later"; payload = Bootstrap; arrived_at = Unix.gettimeofday (); urgency = Normal } in
  ok (Masc.Keeper_registry_event_queue.enqueue_durable_result ~base_path producer later);
  ignore (consume_one config);
  (* Older releases projected the transition but did not write this digest.
     Keep all the original disk bytes except for that new side effect. *)
  Unix.unlink path;
  path

let legacy_verdict config approved =
  let source = queue_without_ack config ~approved ~verification_id:"vrf-old-release" in
  let path = displace_before_upgrade config source in
  source, path

let recover_in_fresh_process base_path =
  Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
      let config = W.default_config base_path in
      let notifications = ref 0 in
      Masc.Keeper_working_context_signal.install (fun ~base_path:_ ~keeper_name:_ ->
        incr notifications);
      reconcile config ~delivered:1 ~retained:0;
      Alcotest.(check int) "the completed delivery did not signal again" 0 !notifications;
      Alcotest.(check int) "no second queue entry" 0 (List.length (queue config));
      reconcile config ~delivered:0 ~retained:0))

let test_legacy_verdict approved () =
  with_workspace_runtime (fun ~sw:_ ~domain_mgr:_ ~clock ~process_mgr config ->
    let _, path = legacy_verdict config approved in
    Eio.Time.with_timeout_exn clock 30. (fun () ->
      Eio.Process.run process_mgr
        [ Sys.executable_name; "--recover-consumed-verdict"; config.W.base_path ]);
    Alcotest.(check bool) "the child persisted the imported receipt" true (Sys.file_exists path);
    Alcotest.(check bool) "the child acknowledged the exact Workspace entry" true
      (approvals config = [] && pending config = []);
    Alcotest.(check int) "no resurrected verdict on disk" 0 (List.length (queue config)))

let test_legacy_wrong_authority () =
  with_workspace (fun config ->
    let _, path = legacy_verdict config true in
    let old = ok (Workspace_backlog.read_backlog_r config) in
    let changed = { (List.hd (approvals config)) with authority = human } in
    W.write_backlog config { old with pending_completion_approvals = [changed] };
    reconcile config ~delivered:0 ~retained:1;
    Alcotest.(check bool) "another authority was not imported" false (Sys.file_exists path);
    Alcotest.(check bool) "changed source stays pending" true (approvals config = [changed]);
    Alcotest.(check int) "another payload did not reuse the same post" 0 (List.length (queue config));
    W.write_backlog config old;
    reconcile config ~delivered:1 ~retained:0;
    Alcotest.(check bool) "the original authority can recover" true (Sys.file_exists path))

let test_legacy_ambiguous () =
  with_workspace (fun config ->
    let source, path = legacy_verdict config true in
    let changed = match source.payload with
      | Task_outcome outcome ->
        { source with payload = Task_outcome {outcome with to_authority = human} }
      | _ -> Alcotest.fail "expected approval" in
    (* Project a second, individually valid receipt for a different payload
       under the same post. Neither can decide this replay by itself. *)
    ok (Masc.Keeper_registry_event_queue.enqueue_durable_result
          ~base_path:config.W.base_path producer changed);
    ignore (displace_before_upgrade config changed);
    reconcile config ~delivered:0 ~retained:1;
    Alcotest.(check bool) "neither receipt was imported" false (Sys.file_exists path);
    Alcotest.(check int) "ambiguous verdict was not reissued" 0 (List.length (queue config)))

let test_legacy_invalid_row () =
  with_workspace (fun config ->
    let source, path = legacy_verdict config false in
    let store = Dated_jsonl.open_store (Masc.Keeper_reaction_ledger.location
        ~base_path:config.W.base_path ~keeper_name:producer) in
    let paths = Dated_jsonl.range_day_file_paths_result store
        ~since:"0000-01-01" ~until:"9999-12-31"
        |> Result.map_error Dated_jsonl.read_error_to_string |> ok in
    let matched line =
      let open Yojson.Safe.Util in
      match Yojson.Safe.from_string line |> member "reaction" with
      | `Assoc _ as row ->
          member "post_id" row = `String source.post_id && member "transition_id" row <> `Null
      | _ -> false in
    let file, lines = match List.find_map (fun file ->
      let lines = In_channel.with_open_bin file In_channel.input_lines in
      if List.exists matched lines then Some (file, lines) else None) paths with
      | Some pair -> pair
      | None -> Alcotest.fail "expected source-bearing transition" in
    let change f =
      let rows = List.map (fun line -> if matched line then f line else line) lines in
      ok (Fs_compat.save_file_atomic file (String.concat "\n" rows ^ "\n")) in
    let corrupt f =
      change f;
      reconcile config ~delivered:0 ~retained:1;
      Alcotest.(check bool) "no imported receipt" false (Sys.file_exists path);
      Alcotest.(check int) "unknown outcome is not a fresh event" 0 (List.length (queue config))
    in
    corrupt (fun _ -> "truncated");
    let change_reaction f line =
      let fields = Yojson.Safe.Util.to_assoc (Yojson.Safe.from_string line) in
      let payload = List.assoc "reaction" fields |> Yojson.Safe.Util.to_assoc in
      Yojson.Safe.to_string (`Assoc (("reaction", `Assoc (f payload))
        :: List.remove_assoc "reaction" fields)) in
    corrupt (change_reaction (fun fields ->
      ("source_count", `Int 2) :: List.remove_assoc "source_count" fields));
    corrupt (change_reaction (fun fields -> ("post_id", `String source.post_id) :: fields));
    change Fun.id;
    reconcile config ~delivered:1 ~retained:0;
    Alcotest.(check bool) "restored receipt imported" true (Sys.file_exists path))

let test_legacy_turn_started () =
  with_workspace (fun config ->
    let verification_id = "vrf-only-started" in
    ignore (approved_snapshot config verification_id);
    let outcome : Keeper_event_queue.task_outcome =
      { to_task_id = task_id; to_verification_id = verification_id;
        to_producer = producer; to_authority = system } in
    let source : Keeper_event_queue.stimulus =
      { post_id = Keeper_event_queue.task_outcome_post_id outcome; urgency = Immediate;
        arrived_at = 2.; payload = Task_outcome outcome } in
    Masc.Keeper_reaction_ledger.record_event_queue_turn_started
      ~base_path:config.W.base_path ~keeper_name:producer source;
    reconcile config ~delivered:1 ~retained:0;
    check_approved config ~verification_ids:[verification_id] ~authority:system)

let test_approval_task_conflicts () =
  with_workspace (fun config ->
    let item = approved_snapshot config "vrf-confirm-owner" in
    let backlog = ok (Workspace_backlog.read_backlog_r config) in
    let task = only_task config in
    let with_status task_status = {task with D.task_status} in
    let other = with_status (D.Done {assignee = "other"; completed_at = item.committed_at; notes = None}) in
    List.iter (fun tasks ->
      W.write_backlog config {backlog with tasks};
      let before = ok (Workspace_backlog.read_backlog_r config) in
      reconcile config ~delivered:0 ~retained:1;
      Alcotest.(check int) "contradictory Task cannot issue an approval" 0 (List.length (queue config));
      Alcotest.(check bool) "the source remains intact" true
        (before = ok (Workspace_backlog.read_backlog_r config)))
      [[task; other]; [other]; [with_status D.Todo]; [with_status (D.InProgress {
          assignee = producer; started_at = item.committed_at })]];
    W.write_backlog config backlog;
    reconcile config ~delivered:1 ~retained:0;
    check_approved config ~verification_ids:[item.verification_id] ~authority:system)

let test_approval_projection_failure_recovers_after_restart () =
  with_workspace (fun config ->
    persist_producer config;
    let verification_id = "vrf-approved-projection-failed" in
    prepare_submission config verification_id;
    let saved = Atomic.get Workspace_hooks.verification_notify_verdict_fn in
    Fun.protect ~finally:(fun () -> Atomic.set Workspace_hooks.verification_notify_verdict_fn saved)
      (fun () ->
        Atomic.set Workspace_hooks.verification_notify_verdict_fn
          (fun _ ~task_id:_ ~producer:_ ~authority:_ ~verification_id:_ ~decision:_ ->
            failwith "fixture: Board/SSE projection unavailable");
        commit config ~authority:human ~verification_id D.Verdict_approved);
    let recovered = W.default_config config.W.base_path in
    check_done recovered;
    Alcotest.(check int) "no notification hook was needed" 0 (List.length (queue recovered));
    Alcotest.(check int) "fresh read owns approval delivery" 1 (List.length (approvals recovered));
    reconcile recovered ~delivered:1 ~retained:0;
    check_done recovered;
    check_approved recovered ~verification_ids:[verification_id] ~authority:human;
    reconcile recovered ~delivered:0 ~retained:0)

let test_approval_queue_failure_retains_obligation () =
  with_workspace (fun config ->
    persist_producer config;
    let verification_id = "vrf-approved-queue-failed" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id D.Verdict_approved;
    let path = snapshot_path config in
    Fs_compat.mkdir_p (Filename.dirname path);
    Out_channel.with_open_text path (fun out -> output_string out "{corrupt queue");
    reconcile config ~delivered:0 ~retained:1;
    Alcotest.(check int) "failed enqueue retains approval" 1 (List.length (approvals config));
    check_done config;
    Sys.remove path;
    reconcile (W.default_config config.W.base_path) ~delivered:1 ~retained:0;
    check_approved config ~verification_ids:[verification_id] ~authority:system;
    Alcotest.(check int) "recovered approval acknowledged" 0 (List.length (approvals config)))

let test_approval_enqueue_before_ack_is_idempotent () =
  with_workspace (fun config ->
    let verification_id = "vrf-approved-before-ack" in
    let item = approved_snapshot config verification_id in
    (match dispatch_approval config item with
     | Task_wake.Approval_delivery (Queued_for_later _) -> ()
     | _ -> Alcotest.fail "fixture could not enqueue approval");
    (* The persisted source remains after the queue write: replay the same
       crash window in a fresh configuration, without a second model verdict. *)
    Alcotest.(check int) "source not yet acknowledged" 1 (List.length (approvals config));
    let stale = {item with verification_id = "vrf-stale"} in
    Alcotest.(check bool) "superseded acknowledgement is distinct" true
      (ok (Approval.acknowledge config ~item:stale ~delivery:Approval.Queued)
       = Approval.Already_retired);
    Alcotest.(check int) "stale acknowledgement cannot lose current approval" 1
      (List.length (approvals config));
    reconcile (W.default_config config.W.base_path) ~delivered:1 ~retained:0;
    check_approved config ~verification_ids:[verification_id] ~authority:system;
    check_done config;
    reconcile config ~delivered:0 ~retained:0)

let test_prior_immediate_approval_replays_without_an_extra_wake () =
  with_workspace (fun config ->
    let verification_id = "vrf-before-carry" in
    let item = approved_snapshot config verification_id in
    let outcome : Keeper_event_queue.task_outcome =
      { to_task_id = task_id; to_verification_id = verification_id;
        to_producer = producer; to_authority = system }
    in
    let committed : Keeper_event_queue.stimulus =
      { post_id = Keeper_event_queue.task_outcome_post_id outcome;
        urgency = Immediate; arrived_at = 1.; payload = Task_outcome outcome }
    in
    ok (Masc.Keeper_registry_event_queue.enqueue_durable_result
          ~base_path:config.W.base_path producer committed);
    (match dispatch_approval config item with
     | Task_wake.Approval_delivery (Queued_for_later _) -> ()
     | _ -> Alcotest.fail "the same approved verification did not replay");
    Alcotest.(check bool) "the original ACK source survives replay" true (queue config = [committed]);
    Alcotest.(check bool) "old priority does not schedule a tick" true
      (Masc.Keeper_stimulus_wake_policy.effective_urgency committed = Low);
    Alcotest.(check bool) "old priority does not force a follow-up" true
      (Masc.Keeper_arrived_stimuli.inbound_mode_of_stimulus committed = Coalesce);
    let snapshot = Queue.load_selections_with_errors
        ~base_path:config.W.base_path ~keeper_name:producer in
    Alcotest.(check int) "the durable queue is readable" 0 (List.length snapshot.read_errors);
    let round = Masc.Keeper_arrived_stimuli.next_round
        ~run_started_at:0. ~shown:[] snapshot.pending in
    (match round.listed with
     | [row] ->
       Alcotest.(check bool) "model input reports the effective carry priority" true
         (row.urgency = Low && row.mode = Coalesce)
     | [] | _ :: _ :: _ -> Alcotest.fail "expected the one retained approval");
    let fleet = Masc.Keeper_reaction_ledger.fleet_summary_json
        ~base_path:config.W.base_path ~keeper_names:[producer] ~limit_per_keeper:5
        ~owner_lifecycle:(fun ~keeper_name:_ -> Queue.Lifecycle_unknown "test owner") in
    let open Yojson.Safe.Util in
    (match fleet |> member "durable_event_queue_by_keeper" |> to_list with
     | [health] ->
       Alcotest.(check int) "operator still sees the durable approval" 1
         (health |> member "durable_event_queue_pending_count" |> to_int);
       Alcotest.(check int) "operator does not count the old priority as immediate" 0
         (health |> member "immediate_count" |> to_int)
     | [] | _ :: _ :: _ -> Alcotest.fail "expected health for one Keeper");
    let changed = {item with authority = human} in
    (match dispatch_approval config changed with
     | Task_wake.Approval_delivery (Durable_queue_failed _) -> ()
     | _ -> Alcotest.fail "a different verdict authority was accepted as a replay");
    (* Now the source permits the changed verdict. The queue still has to
       reject it against the existing delivery identity. *)
    W.write_backlog config
      { (ok (Workspace_backlog.read_backlog_r config)) with pending_completion_approvals = [changed] };
    reconcile config ~delivered:0 ~retained:1;
    Alcotest.(check bool) "conflicting source retained" true (approvals config = [changed]);
    Alcotest.(check bool) "the prior delivery was not replaced" true (queue config = [committed]))
;;

let test_unroutable_approval_stays_completed () =
  with_workspace (fun config ->
    let verification_id = "vrf-approved-no-keeper" in
    prepare_submission config verification_id;
    commit config ~authority:human ~verification_id D.Verdict_approved;
    reconcile config ~delivered:0 ~unroutable:1 ~retained:0;
    check_done config;
    Alcotest.(check int) "unroutable terminal outcome acknowledged" 0 (List.length (approvals config)))

let test_approval_codec_fails_closed () =
  with_workspace (fun config ->
    prepare_submission config "vrf-approved-codec";
    commit config ~authority:system ~verification_id:"vrf-approved-codec" D.Verdict_approved;
    let fields = W.read_backlog config |> D.backlog_to_yojson |> Yojson.Safe.Util.to_assoc in
    let entries = List.assoc "pending_completion_approvals" fields in
    let row = match entries with `List [row] -> row | _ -> Alcotest.fail "missing approval" in
    let row_fields = Yojson.Safe.Util.to_assoc row in
    let corrupt values = `Assoc (("pending_completion_approvals", values)
      :: List.remove_assoc "pending_completion_approvals" fields) in
    List.iter (fun json ->
      Alcotest.(check bool) "malformed approval obligation is never silently dropped" true
        (Result.is_error (D.backlog_of_yojson json)))
      [ corrupt (`String "invalid")
      ; corrupt (`List [row; row])
      ; corrupt (`List [`Assoc (("unexpected", `Bool true) :: row_fields)])
      ; corrupt (`List [`Assoc (("producer", `String "") :: List.remove_assoc "producer" row_fields)])
      ; `Assoc (("pending_completion_approvals", entries) :: fields) ])

let test_resubmit_supersedes_and_stale_ack_preserves_new_rejection () =
  with_workspace (fun config ->
    persist_producer config;
    let old_id = "vrf-old-rejection" in
    prepare_submission config old_id;
    commit config ~authority:system ~verification_id:old_id
      (D.Verdict_rejected { reason; flaws = None });
    check_pending config 1;
    let snapshot = one_rejection config in
    let new_id = submit_repair config in
    Alcotest.(check bool) "new submission identity" true (old_id <> new_id);
    check_pending config 0;
    (match W.commit_verdict_r config ~authority:system
             ~verdict:(D.Verdict_rejected { reason; flaws = None }) ~task_id
             ~verification_id:old_id () with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "superseded verdict was allowed to commit");
    commit config ~authority:human ~verification_id:new_id (D.Verdict_rejected { reason; flaws = None });
    check_rejection_retired config snapshot;
    check_pending config 1;
    reconcile config ~delivered:1 ~retained:0;
    check_rejection config ~verification_id:new_id ~authority:human)

let expect_superseded ~verification_id = function
  | Wake.Rejection_superseded {task_id=actual_task;verification_id=actual_verification} ->
    Alcotest.(check string) "superseded task" task_id actual_task;
    Alcotest.(check string) "superseded verification" verification_id actual_verification
  | Wake.Delivery
      ( Task_wake.Previously_settled _ | Task_wake.Queued_for_later _
         | Task_wake.Signaled _ | Task_wake.Durable_deferred _ | Task_wake.Durable_wake_failed _
      | Task_wake.Unroutable_producer _ | Task_wake.Producer_identity_lookup_failed _
      | Task_wake.Durable_queue_failed _ ) ->
    Alcotest.fail "old rejection still owned delivery"

let test_stale_rejection_cannot_confirm_a_replacement () =
  with_workspace (fun config ->
    persist_producer config;
    let verification_id = "vrf-reused-relation" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let stale = List.hd (pending config) in
    let newer = {stale with authority = human} in
    let backlog = ok (Workspace_backlog.read_backlog_r config) in
    W.write_backlog config {backlog with pending_completion_rejections = [newer]};
    expect_superseded ~verification_id
      (Wake.wake_rejected_producer ~config ~item:stale);
    Alcotest.(check int) "superseded source did not publish" 0 (List.length (queue config));
    check_rejection_retired config stale;
    let after = ok (Workspace_backlog.read_backlog_r config) in
    Alcotest.(check bool) "untouched replacement remains pending" true
      (after.pending_completion_rejections = [newer] && after.delivered_completion_rejections = []);
    reconcile config ~delivered:1 ~retained:0;
    check_rejection config ~verification_id ~authority:human)

let test_rejection_confirmation () =
  with_workspace (fun config ->
    persist_producer config;
    let verification_id = "vrf-exact-rejection" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let item = one_rejection config in
    ignore (Wake.wake_rejected_producer ~config ~item);
    check_rejection config ~verification_id ~authority:system;
    let read () = ok (Workspace_backlog.read_backlog_r config) in
    let backlog = read () and task = only_task config in
    let confirm () = Outbox.acknowledge config ~item ~delivery:Queued in
    let route () = Alcotest.fail "stale authority reached the route" in
    let refuse snapshot =
      W.write_backlog config snapshot;
      let before = read () in
      Alcotest.(check bool) "no second publication" true
        (Result.is_error (Outbox.deliver_if_pending config ~item
          ~deliver:(fun () -> Alcotest.fail "conflict reached queue")));
      Alcotest.(check bool) "no Task release" true
        (Result.is_error (W.release_unroutable_rejected_task_r config ~item
                            ~still_unroutable:route ()));
      Alcotest.(check bool) "refuse confirmation" true (Result.is_error (confirm ()));
      Alcotest.(check bool) "preserve the exact backlog" true (read () = before)
    in
    List.iter (fun changed -> refuse {backlog with pending_completion_rejections = [changed]})
      [ {item with reason = "amended verdict"}; {item with producer = "other"}
      ; {item with committed_at = "2001-01-01T00:00:00Z"} ];
    refuse {backlog with pending_completion_rejections = [item; {item with task_id = " " ^ task_id}]};
    refuse {backlog with tasks = []};
    refuse {backlog with tasks = [task; task]};
    refuse {backlog with tasks = [{task with task_status = D.Todo}]};
    refuse {backlog with tasks =
        [{task with task_status = D.InProgress {assignee="other";started_at=item.committed_at}}]};
    let deletion : D.task_deletion_receipt =
      {deletion_id = "deleted"; deleted_task_id = ok (D.task_deletion_task_id_of_string task_id);
       requested_at = item.committed_at; phase = D.Cleanup_verified} in
    refuse {backlog with task_deletion_receipts = [deletion]};
    let approval : D.pending_completion_approval =
      {task_id; verification_id; producer; authority=system; committed_at=item.committed_at} in
    refuse {backlog with pending_completion_approvals = [approval]};
    let other = {item with task_id = "task-043"} in
    W.write_backlog config {backlog with pending_completion_rejections = [other; item]};
    Alcotest.(check bool) "valid obligation cannot be discarded" true
      (Result.is_error (Outbox.acknowledge config ~item
          ~delivery:(Release_refused {still_unroutable=route})));
    Alcotest.(check bool) "one confirmation" true (ok (confirm ()) = Acknowledged);
    let after = read () in
    Alcotest.(check bool) "only this obligation moved" true
      (after.pending_completion_rejections=[other] && after.delivered_completion_rejections=[item]);
    check_rejection_retired config item;
    Alcotest.(check bool) "no duplicate write" true (read () = after))

(* After queue publication the working-context notification runs outside
   the backlog lock. Simulate a competing repair there, before the first
   reconciler can confirm the delivery. *)
let test_competing_rejection_ack () =
  with_workspace (fun config ->
    persist_producer config;
    let verification_id = "vrf-confirmed-by-peer" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let item = one_rejection config in
    let peer = ref None in
    Fun.protect
      ~finally:(fun () -> Masc.Keeper_working_context_signal.install (fun ~base_path:_ ~keeper_name:_ -> ()))
      (fun () ->
        Masc.Keeper_working_context_signal.install (fun ~base_path:_ ~keeper_name ->
          if String.equal keeper_name producer && Option.is_none !peer then
            peer := Some (Outbox.acknowledge config ~item ~delivery:Queued));
        reconcile config ~delivered:0 ~retained:0);
    Alcotest.(check bool) "the other writer confirmed exactly once" true
      (!peer = Some (Ok Outbox.Acknowledged));
    check_rejection config ~verification_id ~authority:system;
    check_pending config 0;
    Alcotest.(check bool) "one delivered relation" true
      ((ok (Workspace_backlog.read_backlog_r config)).delivered_completion_rejections = [item]))

let test_rejection_alias () =
  with_workspace (fun config ->
    let verification_id = "vrf-alias" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let row = one_rejection config in
    let item = {row with task_id = " " ^ task_id ^ " "} in
    let read () = ok (Workspace_backlog.read_backlog_r config) in
    let original = read () in
    let blocked snapshot =
      W.write_backlog config snapshot;
      let before = read () in
      let still_unroutable () = Alcotest.fail "an alias reached the route check" in
      Alcotest.(check bool) "cannot retire ambiguous invalid id" true
        (Result.is_error (Outbox.acknowledge config ~item
           ~delivery:(Release_refused {still_unroutable})));
      Alcotest.(check bool) "no change to the primary" true (read () = before)
    in
    let bad = {original with pending_completion_rejections=[item]} in
    blocked bad;
    let empty = {bad with tasks=[]} in
    blocked {empty with pending_completion_rejections=[item; row]};
    blocked {empty with delivered_completion_rejections=[row]};
    let approval : D.pending_completion_approval =
      {task_id; verification_id; producer; authority=human; committed_at=item.committed_at} in
    blocked {empty with pending_completion_approvals=[approval]};
    let deletion : D.task_deletion_receipt =
      {deletion_id="delete"; deleted_task_id=ok (D.task_deletion_task_id_of_string task_id);
       requested_at=item.committed_at; phase=D.Cleanup_verified} in
    blocked {empty with task_deletion_receipts=[deletion]};
    ok (Workspace_task_id.append_archive_tasks config original.tasks);
    blocked empty)

let test_legacy_producer_alias ?(published=false) approval () =
  with_workspace (fun config ->
    let verification_id = "vrf-legacy-producer" in
    persist_producer config;
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id
      (if approval then D.Verdict_approved else D.Verdict_rejected { reason; flaws = None });
    let read () = ok (Workspace_backlog.read_backlog_r config) in
    let original = read () and task = only_task config in
    let alias = " " ^ producer ^ " " in
    let task_status = match task.task_status with
      | D.InProgress r -> D.InProgress {r with assignee=alias}
      | D.Done r -> D.Done {r with assignee=alias}
      | _ -> Alcotest.fail "expected a settled submission" in
    let tasks = [{task with task_status}] in
    W.write_backlog config
      { original with tasks
      ; pending_completion_approvals = List.map (fun (row : D.pending_completion_approval) ->
          {row with producer=alias}) original.pending_completion_approvals
      ; pending_completion_rejections = List.map (fun (row : D.pending_completion_rejection) ->
          {row with producer=alias}) original.pending_completion_rejections };
    let before = read () in
    let expected =
      if not published then []
      else (
        (* Older binaries used the trimmed name only for the destination. *)
        let outcome : Keeper_event_queue.task_outcome =
          { to_task_id=task_id; to_verification_id=verification_id; to_producer=alias
          ; to_authority=system } in
        let queued : Keeper_event_queue.stimulus =
          { post_id=Keeper_event_queue.task_outcome_post_id outcome
          ; payload=Task_outcome outcome; urgency=Low; arrived_at=1. } in
        ok (Masc.Keeper_registry_event_queue.enqueue_durable_result
              ~base_path:config.W.base_path producer queued);
        Queue.For_testing.reset_snapshot_cache_for_testing ();
        [queued])
    in
    reconcile config ~delivered:0 ~retained:1;
    Alcotest.(check bool) "no release or acknowledgement" true (before = read ());
    Alcotest.(check bool) "no new delivery" true (queue config = expected);
    W.write_backlog config original;
    if published then (
      (* Correcting only the Workspace cannot rewrite a previous delivery. *)
      let restored = read () in
      reconcile config ~delivered:0 ~retained:1;
      Alcotest.(check bool) "old delivery remains intact" true (queue config = expected);
      Alcotest.(check bool) "conflicting evidence cannot confirm" true (restored = read ()))
    else (
      reconcile config ~delivered:1 ~retained:0;
      reconcile config ~delivered:0 ~retained:0;
      if approval then check_approved config ~verification_ids:[verification_id] ~authority:system
      else check_rejection config ~verification_id ~authority:system))

let test_retirement_during_delivery approval retire () =
  with_workspace (fun config ->
    let verification_id = "vrf-observed-first" and other_id = "task-002" in
    let other_name = "peer-producer" in
    persist_producer config;
    let meta = ok (Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String other_name])) in
    let path = Masc.Keeper_types_profile.keeper_meta_path config other_name in
    ok (Masc.Keeper_fs.save_json_atomic path (Masc.Keeper_meta_json.meta_to_json meta));
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id
      (if approval then D.Verdict_approved else D.Verdict_rejected { reason; flaws = None });
    let backlog = ok (Workspace_backlog.read_backlog_r config) and task = only_task config in
    let other_status = match task.task_status with
      | D.InProgress r -> D.InProgress {r with assignee=other_name}
      | D.Done r -> D.Done {r with assignee=other_name}
      | _ -> Alcotest.fail "expected a settled submission" in
    let tasks = [task; {task with id=other_id; task_status=other_status}] in
    let confirm =
      if approval then (
        let first = List.hd (approvals config) in
        let item = {first with task_id=other_id; producer=other_name; verification_id="vrf-peer"} in
        W.write_backlog config {backlog with tasks; pending_completion_approvals = [first;item]};
        ignore (dispatch_approval config item);
        fun () -> ok (Approval.acknowledge config ~item ~delivery:Queued) = Acknowledged)
      else (
        let first = one_rejection config in
        let item = {first with task_id=other_id; producer=other_name; verification_id="vrf-peer"} in
        W.write_backlog config {backlog with tasks; pending_completion_rejections = [first;item]};
        ignore (Wake.wake_rejected_producer ~config ~item);
        fun () -> ok (Outbox.acknowledge config ~item ~delivery:Queued) = Acknowledged)
    in
    let receiver = ok (Queue.load_result ~base_path:config.W.base_path ~keeper_name:other_name) in
    Alcotest.(check int) "the peer really queued the other verdict" 1
      (Keeper_event_queue.length receiver);
    ok (Fs_compat.save_file_atomic path "{invalid");
    let observed = ref false in
    Fun.protect
      ~finally:(fun () -> Masc.Keeper_working_context_signal.install (fun ~base_path:_ ~keeper_name:_ -> ()))
      (fun () ->
        Masc.Keeper_working_context_signal.install (fun ~base_path:_ ~keeper_name ->
          if String.equal keeper_name producer then observed := not retire || confirm ());
        reconcile config ~delivered:1 ~retained:(if retire then 0 else 1));
    Alcotest.(check bool) "interleaving executed" true !observed;
    let remains = if approval then List.length (approvals config) else List.length (pending config) in
    Alcotest.(check int) "retry exactly the surviving obligation" (if retire then 0 else 1) remains)

let test_snapshot_before_resubmit_cannot_enqueue () =
  with_workspace (fun config ->
    persist_producer config;
    let old_id = "vrf-snapshot-before-resubmit" in
    prepare_submission config old_id;
    commit config ~authority:system ~verification_id:old_id (D.Verdict_rejected { reason; flaws = None });
    let snapshot = match pending config with
      | [item] -> item | _ -> Alcotest.fail "missing original pending rejection" in
    let new_id = submit_repair config in
    expect_superseded ~verification_id:old_id
      (Wake.wake_rejected_producer ~config ~item:snapshot);
    Alcotest.(check int) "old snapshot cannot create a queue row" 0 (List.length (queue config));
    check_pending config 0;
    match (only_task config).task_status with
    | D.AwaitingVerification {verification_id;_} ->
      Alcotest.(check string) "new submission keeps authority" new_id verification_id
    | D.Todo | D.Claimed _ | D.InProgress _ | D.Done _ | D.Cancelled _ ->
      Alcotest.fail "old wake changed the newer submission")

let test_delivered_receipt_remains_current_until_resubmit () =
  with_workspace (fun config ->
    persist_producer config;
    let old_id = "vrf-delivered-before-resubmit" in
    prepare_submission config old_id;
    commit config ~authority:system ~verification_id:old_id (D.Verdict_rejected { reason; flaws = None });
    let snapshot = one_rejection config in
    reconcile config ~delivered:1 ~retained:0;
    check_pending config 0;
    Alcotest.(check bool) "ACK retains current rejection authority" true
      (ok (standing config ~verification_id:old_id ~authority:system) = Outbox.Current);
    let backlog = ok (Workspace_backlog.read_backlog_r config) in
    (match backlog.delivered_completion_rejections with
     | [receipt] ->
       Alcotest.(check string) "exact delivered receipt" old_id receipt.D.verification_id
     | _ -> Alcotest.fail "ACK did not preserve the delivered relation");
    expect_superseded ~verification_id:old_id
      (Wake.wake_rejected_producer ~config ~item:snapshot);
    check_rejection config ~verification_id:old_id ~authority:system;
    let new_id = submit_repair config in
    Alcotest.(check bool) "resubmission retires delivered authority" true
      (ok (standing config ~verification_id:old_id ~authority:system) = Outbox.Obsolete);
    let backlog = ok (Workspace_backlog.read_backlog_r config) in
    Alcotest.(check int) "resubmission retires old receipt" 0
      (List.length backlog.delivered_completion_rejections);
    commit config ~authority:human ~verification_id:new_id (D.Verdict_rejected { reason; flaws = None });
    check_rejection_retired config snapshot;
    check_pending config 1;
    Alcotest.(check int) "stale ACK cannot install an old receipt" 0
      (List.length (ok (Workspace_backlog.read_backlog_r config)).delivered_completion_rejections);
    check_rejection config ~verification_id:old_id ~authority:system)

let test_competing_authority_rejection_is_obsolete () =
  with_workspace (fun config ->
    persist_producer config;
    let shared_id = "vrf-competing-hitl-and-llm" in
    prepare_submission config shared_id;
    commit config ~authority:human ~verification_id:shared_id (D.Verdict_rejected { reason = "human rejected first"; flaws = None });
    Alcotest.(check bool) "human rejection remains current for human authority" true
      (Outbox.standing config ~task_id ~verification_id:shared_id ~producer
         ~reason:"human rejected first" ~authority:human = Ok Outbox.Current);
    Alcotest.(check bool) "competing system rejection on same verification_id is obsolete, not corrupt" true
      (Outbox.standing config ~task_id ~verification_id:shared_id ~producer
         ~reason:"llm rejected second" ~authority:system = Ok Outbox.Obsolete))

let test_old_unroutable_snapshot_cannot_release_new_rejection () =
  with_workspace (fun config ->
    let old_id = "vrf-release-snapshot" in
    prepare_submission config old_id;
    commit config ~authority:system ~verification_id:old_id (D.Verdict_rejected { reason; flaws = None });
    let snapshot = match pending config with
      | [item] -> item | _ -> Alcotest.fail "missing original pending rejection" in
    let new_id = submit_repair config in
    commit config ~authority:human ~verification_id:new_id (D.Verdict_rejected { reason; flaws = None });
    let before = only_task config in
    (match Wake.release_unroutable_task ~config snapshot with
     | Ok `Superseded -> ()
     | Ok (`Released _ | `Release_refused) ->
       Alcotest.fail "old rejection snapshot retained release authority"
     | Error detail -> Alcotest.fail detail);
    (match W.release_unroutable_rejected_task_r config ~item:snapshot
       ~still_unroutable:(fun () -> Alcotest.fail "old identity reached route/effect check") () with
     | Ok W.Rejection_superseded -> ()
     | Ok (W.Released _ | W.Producer_became_routable
         | W.Producer_route_unread _) ->
       Alcotest.fail "old direct release did not report supersession"
     | Error error -> Alcotest.fail (D.masc_error_to_string error));
    Alcotest.(check string) "new rejected work remains held" (D.show_task before)
      (D.show_task (only_task config));
    match pending config with
    | [item] ->
      Alcotest.(check string) "new pending rejection survives old release" new_id
        item.D.verification_id;
      Alcotest.(check bool) "new rejection authority survives" true (item.authority=human)
    | _ -> Alcotest.fail "old release changed the newer pending rejection")

let test_corrupt_primary_blocks_wake_without_changing_queue () =
  with_workspace (fun config ->
    persist_producer config;
    let verification_id = "vrf-corrupt-primary-before-ack" in
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
    let item = one_rejection config in
    (match Wake.wake_rejected_producer ~config ~item with
     | Wake.Delivery
         ( Task_wake.Signaled _ | Task_wake.Durable_deferred _
         | Task_wake.Durable_wake_failed _ ) -> ()
     | Wake.Rejection_superseded _
     | Wake.Delivery
         ( Task_wake.Previously_settled _ | Task_wake.Queued_for_later _
         | Task_wake.Unroutable_producer _ | Task_wake.Producer_identity_lookup_failed _
         | Task_wake.Durable_queue_failed _ ) ->
       Alcotest.fail "fixture did not enqueue the current rejection");
    check_pending config 1;
    let queue_path = snapshot_path config in
    let before_queue = In_channel.with_open_text queue_path In_channel.input_all in
    let backlog_path = Workspace_backlog.backlog_path config in
    let before_backlog = In_channel.with_open_text backlog_path In_channel.input_all in
    let corrupt = "{corrupt authoritative backlog" in
    Out_channel.with_open_text backlog_path (fun out -> output_string out corrupt);
    (match Wake.wake_rejected_producer ~config ~item with
     | Wake.Delivery (Task_wake.Durable_queue_failed _) -> ()
     | Wake.Rejection_superseded _
     | Wake.Delivery
         ( Task_wake.Previously_settled _ | Task_wake.Queued_for_later _
         | Task_wake.Signaled _ | Task_wake.Durable_deferred _ | Task_wake.Durable_wake_failed _
         | Task_wake.Unroutable_producer _ | Task_wake.Producer_identity_lookup_failed _ ) ->
       Alcotest.fail "wake accepted a recovered or corrupt primary backlog");
    Alcotest.(check bool) "standing never trusts recovered primary" true
      (Result.is_error (standing config ~verification_id ~authority:system));
    Alcotest.(check string) "queue unchanged across failed authority read" before_queue
      (In_channel.with_open_text queue_path In_channel.input_all);
    Alcotest.(check string) "corrupt primary preserved" corrupt
      (In_channel.with_open_text backlog_path In_channel.input_all);
    Out_channel.with_open_text backlog_path (fun out -> output_string out before_backlog);
    check_pending config 1;
    reconcile config ~delivered:1 ~retained:0;
    check_rejection config ~verification_id ~authority:system)

(* A Task without a relation has no rejection left to answer. A lost list
   would say that of every Task, so the backlog is not read without it. *)
let test_a_backlog_that_lost_a_rejection_list_is_not_read () =
  List.iter (fun lost ->
    with_workspace (fun config ->
      let verification_id = "vrf-lost-list" in
      prepare_submission config verification_id;
      commit config ~authority:system ~verification_id (D.Verdict_rejected { reason; flaws = None });
      let path = Workspace_backlog.backlog_path config in
      let fields = Yojson.Safe.from_file path |> Yojson.Safe.Util.to_assoc in
      Yojson.Safe.to_file path (`Assoc (List.remove_assoc lost fields));
      let bytes () = In_channel.with_open_text path In_channel.input_all in
      let before = bytes () in
      Alcotest.(check bool) (lost ^ ": the rejection is not called obsolete") true
        (Result.is_error (standing config ~verification_id ~authority:system));
      Alcotest.(check bool) (lost ^ ": no step commits over it") true
        (Result.is_error (W.transition_task_r config ~agent_name:producer ~task_id
          ~action:D.Release ()));
      Alcotest.(check string) (lost ^ ": the file keeps its bytes") before (bytes ())))
    [ "pending_completion_rejections"; "delivered_completion_rejections" ]

let test_corrupt_explicit_outbox_is_not_empty () =
  with_workspace (fun config ->
    let path = Workspace_backlog.backlog_path config in
    let fields = Yojson.Safe.from_file path |> Yojson.Safe.Util.to_assoc in
    let corrupt = `Assoc (("pending_completion_rejections", `String "corrupt")
                          :: List.remove_assoc "pending_completion_rejections" fields) in
    Yojson.Safe.to_file path corrupt;
    (match Outbox.pending config with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "malformed outbox was silently treated as empty");
    (match Wake.reconcile_pending ~config with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "reconciliation accepted malformed authoritative backlog");
    Alcotest.(check bool) "corrupt backlog preserved" true
      (Yojson.Safe.from_file path = corrupt))

let test_daemon_delivery ?(approve=false) ~start_before_commit () =
  with_workspace_runtime (fun ~sw ~domain_mgr:_ ~clock ~process_mgr:_ config ->
    (* The server installs this clock before it starts the daemon. Without it, a
       Task lock another fiber holds for a moment fails instead of being waited
       for. *)
    Time_compat.set_clock clock;
    Eio.Switch.on_release sw Time_compat.clear_clock;
    persist_producer config;
    let verification_id = "vrf-native-daemon-repair" in
    let verdict = if approve then D.Verdict_approved else D.Verdict_rejected { reason; flaws = None } in
    let check_delivered = if approve then check_approved else check_rejections in
    let reviewer_calls = ref 0 in
    let previous_reviewer =
      Atomic.get Masc.Task.Anti_rationalization.run_llm_reviewer_fn in
    Eio.Switch.on_release sw (fun () ->
      Atomic.set Masc.Task.Anti_rationalization.run_llm_reviewer_fn previous_reviewer);
    Atomic.set Masc.Task.Anti_rationalization.run_llm_reviewer_fn
      (fun ~base_path:_ ?sw:_ ?execution_owner:_ ~evaluator_runtime:_ ~candidate_kind:_ ~prompt:_ ?system_prompt:_ ?goal_blocks:_
          ~report_tool_schema:_ ~lookup:_ ~on_tool_result:_
          ~attempt_continuation:_ ~on_runtime_attempt_error:_ () ->
        incr reviewer_calls;
        Alcotest.fail "delivery recovery must not invoke a model");
    (* Poll only the durable result, never manually reconcile. The bound belongs
       to this test's failure detection, not the product's recovery policy. *)
    let await_delivery expected_count =
      Eio.Time.with_timeout_exn clock 5.0 (fun () ->
        let rec await () =
          if pending config = [] && approvals config = [] && List.length (queue config) = expected_count then ()
          else (Eio.Time.sleep clock 0.01; await ())
        in
        await ())
    in
    let boot_id = "vrf-native-daemon-boot-sentinel" in
    if start_before_commit then (
      prepare_submission config boot_id;
      commit config ~authority:system ~verification_id:boot_id (D.Verdict_rejected { reason; flaws = None });
      Masc.Completion_authority_agent.start ~sw ~clock ~config;
      await_delivery 1;
      check_rejection config ~verification_id:boot_id ~authority:system;
      (* The daemon scans boot review scopes before delivering this sentinel.
         Its queue row and acknowledged outbox prove that startup recovery has
         finished before the second commit. Only a fresh hook wake can now
         deliver the second verdict. Leave the first row intact and verify
         both exact identities, so no test-side queue mutation drives delivery. *)
      check_pending config 0);
    prepare_submission config verification_id;
    commit config ~authority:system ~verification_id verdict;
    if not start_before_commit then
      Masc.Completion_authority_agent.start ~sw ~clock ~config;
    let verification_ids =
      if start_before_commit then [boot_id; verification_id] else [verification_id] in
    await_delivery (List.length verification_ids);
    if approve && start_before_commit then (
      (* The sentinel is a rejection: the fixture may resubmit rejected work,
         but must not approve a completed Task twice (outcome ids are task-keyed). *)
      let actual = List.map (fun stimulus ->
        match stimulus.Keeper_event_queue.payload with
        | Keeper_event_queue.Completion_authority_rejected rejection ->
          "rejected", rejection.car_verification_id
        | Keeper_event_queue.Task_outcome outcome -> "approved", outcome.to_verification_id
        | _ -> Alcotest.fail "unexpected daemon stimulus") (queue config) in
      Alcotest.(check (list (pair string string))) "boot sentinel and committed approval"
        (List.sort Stdlib.compare ["rejected", boot_id; "approved", verification_id])
        (List.sort Stdlib.compare actual))
    else check_delivered config ~verification_ids ~authority:system;
    check_pending config 0;
    Alcotest.(check int) "repair delivery uses no model" 0 !reviewer_calls)

module Fresh = Masc_test_deps.Fresh_process

type storage = File_store | Memory_store | Busy_memory

let verdict_worker (approval, storage) =
  let busy = storage = Busy_memory in
  let module Intake = Masc.Keeper_shutdown_intake_fence in
  with_workspace_runtime @@ fun ~sw ~domain_mgr ~clock:_ ~process_mgr:_ filesystem ->
  Eio_guard.enable ();
  let config = filesystem in
  let base_path = config.W.base_path and keeper_name = producer in
  let verification_id = "blocked-worker" in
  persist_producer config;
  prepare_submission config verification_id;
  commit config ~authority:system ~verification_id
    (if approval then D.Verdict_approved else D.Verdict_rejected { reason; flaws = None });
  let config =
    if storage = File_store then filesystem
    else (
      let backend = Backend.Memory.create () in
      let memory = {filesystem with Workspace_utils.backend = Memory backend} in
      let path = Workspace_backlog.backlog_path memory in
      let key = match Workspace_utils.key_of_path memory path with
        | Some key -> key | None -> Alcotest.fail "backlog outside workspace" in
      (match Backend.Memory.set backend key (In_channel.with_open_bin path In_channel.input_all) with
       | Ok () -> () | Error error -> Alcotest.fail (Backend_types.show_error error));
      memory)
  in
  let module Q = Keeper_event_queue in
  let stimulus, publish, retired =
    if approval then (
      let item = List.hd (approvals config) in
      let outcome : Q.task_outcome =
        {to_task_id=task_id; to_verification_id=verification_id; to_producer=producer;
         to_authority=system} in
      let stimulus : Q.stimulus =
        {post_id=Q.task_outcome_post_id outcome; payload=Task_outcome outcome;
         urgency=Low; arrived_at=1.} in
      stimulus, (fun deliver ->
        match Approval.deliver_if_pending config ~item ~deliver with
        | Ok (Published ()) -> Ok ()
        | Ok Superseded -> Alcotest.fail "approval displaced"
        | Error _ as error -> error),
      (fun () -> Approval.is_retired config ~item))
    else (
      let item = one_rejection config in
      let rejected : Q.completion_authority_rejection =
        {car_task_id=task_id; car_verification_id=verification_id; car_reason=reason;
         car_authority=system} in
      let stimulus : Q.stimulus =
        {post_id=Q.completion_authority_rejection_post_id rejected;
         payload=Completion_authority_rejected rejected; urgency=Immediate; arrived_at=1.} in
      stimulus, (fun deliver ->
        match Outbox.deliver_if_pending config ~item ~deliver with
        | Ok (Published ()) -> Ok ()
        | Ok Superseded -> Alcotest.fail "rejection displaced"
        | Error _ as error -> error),
      (fun () -> Outbox.is_retired config ~item))
  in
  Keeper_event_queue_snapshot_codec.install ~sw domain_mgr;
  let pool = Domain_pool.create ~sw ~domain_count:1 domain_mgr in
  let locked, acquired = Eio.Promise.create () in
  let occupied, started = Eio.Promise.create () in
  let writer_locked, writing = Eio.Promise.create () in
  let caller = Domain.self () in
  let writer () =
    if busy then (
      Eio.Promise.await occupied;
      (* A concurrent writer can already hold the backlog mutex while
         decoding on the only worker, which is waiting for intake. *)
      workspace_ok (Workspace_utils_ops.with_file_lock_r config
        (Workspace_backlog.backlog_lock_path config) (fun () ->
          Eio.Promise.resolve writing ();
          ignore (ok (Workspace_backlog.read_backlog_r config)))))
  in
  let issue token =
    publish (fun () ->
      Alcotest.(check bool) "issuer still owns intake" true
        (Intake.intake_token_matches token ~base_path ~keeper_name);
      Masc.Keeper_registry_event_queue.enqueue_verdict_deferred_notifications_result
        ~intake_token:token ~base_path keeper_name stimulus
      |> Result.map (fun _ -> ()))
  in
  let owner () =
    let run token =
      Eio.Promise.resolve acquired ();
      Eio.Promise.await occupied;
      if busy then (
        Eio.Promise.await writer_locked;
        let refused = publish (fun () -> Alcotest.fail "published while busy") in
        Alcotest.(check bool) "contention can retry" true (Result.is_error refused))
      else ok (issue token)
    in
    ignore (Intake.run_durable_intake_observing ~base_path ~keeper_name run);
    if busy then Alcotest.(check bool) "obligation survives" false (retired ())
  in
  let waiter () =
    Eio.Promise.await locked;
    let worker =
      Domain_pool.submit_cpu ~name:__FUNCTION__ pool (fun () ->
        Eio.Promise.resolve started ();
        fst (Intake.run_durable_intake_observing ~base_path ~keeper_name
               (fun _ -> Domain.self ())))
    in
    Alcotest.(check bool) "one worker on a different domain" true (worker <> caller)
  in
  Workspace_backlog.invalidate_backlog_cache config;
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests (fun () ->
      Executor_pool_ref.For_testing.with_pool (Domain_pool.executor_pool pool)
        (fun () -> Eio.Fiber.all [owner; waiter; writer]));
  if busy then (
    Alcotest.(check bool) "contention did not publish" true (queue config = []);
    ignore (Intake.run_durable_intake_observing ~base_path ~keeper_name
              (fun token -> ok (issue token))));
  Alcotest.(check bool) "one durable verdict" true (queue config = [stimulus])

let progress_cases =
  { Fresh.all = List.concat_map (fun storage -> [true,storage; false,storage])
                  [File_store; Memory_store; Busy_memory]
  ; name = (fun (approval, storage) ->
      (if approval then "approval-" else "rejection-") ^
      (match storage with File_store -> "file" | Memory_store -> "memory"
                        | Busy_memory -> "busy"))
  ; run = verdict_worker }

let check_progress approval storage () =
  Fresh.check progress_cases (approval, storage) ~within_s:20.
    ~contract:"a verdict with intake cannot require the worker waiting for that intake"

let () =
  Fresh.run_requested_case progress_cases;
  match Array.to_list Sys.argv with
  | [_; "--recover-consumed-verdict"; base_path] -> recover_in_fresh_process base_path
  | _ ->
  Alcotest.run "Completion repair delivery"
    [ "durable verdict delivery",
      [ Alcotest.test_case "system commit survives missing consumer" `Quick (test_commit_gap system)
      ; Alcotest.test_case "human commit survives missing consumer" `Quick (test_commit_gap human)
      ; Alcotest.test_case "a rejection with no Keeper to deliver to returns the task to todo"
          `Quick test_rejection_with_no_keeper_returns_the_task_to_todo
      ; Alcotest.test_case "a task that moved on is left alone"
          `Quick test_release_leaves_a_task_that_moved_on
      ; Alcotest.test_case "a task held by someone else is left alone"
          `Quick test_a_task_held_by_someone_else_is_not_released
      ; Alcotest.test_case "a conflicting claimed task preserves the obligation"
          `Quick test_a_claimed_task_conflict_preserves_the_obligation
      ; Alcotest.test_case "an operator verdict releases as the operator"
          `Quick test_an_operator_verdict_releases_as_the_operator
      ; Alcotest.test_case "a queue that appears before the lock keeps the task"
          `Quick test_a_queue_that_appears_before_the_lock_keeps_the_task
      ; Alcotest.test_case "an unread route under the lock is its own outcome"
          `Quick test_an_unread_route_under_the_lock_is_its_own_outcome
      ; Alcotest.test_case "an undecodable meta before the lock keeps the task"
          `Quick test_an_undecodable_meta_that_appears_before_the_lock_keeps_the_task
      ; Alcotest.test_case "a failed release keeps the obligation"
          `Quick test_a_failed_release_keeps_the_obligation
      ; Alcotest.test_case "a release that can never succeed ends the obligation"
          `Quick (test_a_release_that_can_never_succeed_ends_the_obligation "task/001")
      ; Alcotest.test_case "standalone invalid id with padding can retire"
          `Quick (test_a_release_that_can_never_succeed_ends_the_obligation " task/001 ")
      ; Alcotest.test_case "invalid id cannot discard a live or archived alias"
          `Quick test_rejection_alias
      ; Alcotest.test_case "a missing task preserves the conflicting obligation"
          `Quick test_missing_task_preserves_the_conflicting_obligation
      ; Alcotest.test_case "release before acknowledgement replays idempotently"
          `Quick test_release_before_acknowledgement_replays_idempotently
      ; Alcotest.test_case "an undecodable producer meta retains the obligation"
          `Quick test_undecodable_producer_meta_retains_obligation
      ; Alcotest.test_case "daemon startup recovers committed repair" `Quick
          (test_daemon_delivery ~start_before_commit:false)
      ; Alcotest.test_case "running daemon receives commit hook" `Quick
          (test_daemon_delivery ~start_before_commit:true)
      ; Alcotest.test_case "queue failure retains and retries" `Quick test_queue_failure_retains_obligation
      ; Alcotest.test_case "enqueue before acknowledgement deduplicates" `Quick test_enqueue_before_ack_is_idempotent
      ; Alcotest.test_case "ambiguous completion fields cannot issue approval" `Quick
          test_invalid_completion_cannot_authorize_delivery
      ; Alcotest.test_case "approval survives Keeper shutdown" `Quick test_shutdown_retains_approval
      ; Alcotest.test_case "archived approval recovers" `Quick test_archived_approval_recovery
      ; Alcotest.test_case "deletion retires an approval snapshot" `Quick test_deleted_approval_snapshot
      ; Alcotest.test_case "acknowledgment retires an approval snapshot" `Quick test_retired_approval_snapshot
      ; Alcotest.test_case "approval confirmation requires the entire verdict" `Quick test_confirm_exact_approval
      ; Alcotest.test_case "unreadable or mismatched routes retain approval" `Quick
          test_unreadable_route_retains_approval
      ; Alcotest.test_case "an approval route can appear before confirmation" `Quick test_approval_route_changes
      ; Alcotest.test_case "earlier approval recovers in a fresh process" `Quick (test_legacy_verdict true)
      ; Alcotest.test_case "earlier rejection recovers in a fresh process" `Quick (test_legacy_verdict false)
      ; Alcotest.test_case "legacy post with wrong authority" `Quick test_legacy_wrong_authority
      ; Alcotest.test_case "legacy conflicting transitions" `Quick test_legacy_ambiguous
      ; Alcotest.test_case "legacy damaged transition" `Quick test_legacy_invalid_row
      ; Alcotest.test_case "legacy turn entry does not establish settlement" `Quick test_legacy_turn_started
      ; Alcotest.test_case "consume approval before workspace ACK" `Quick (test_consumed_before_ack true)
      ; Alcotest.test_case "consume rejection before workspace ACK" `Quick (test_consumed_before_ack false)
      ; Alcotest.test_case "contradictory tasks retain an approval" `Quick test_approval_task_conflicts
      ; Alcotest.test_case "approval boot recovery" `Quick
          (test_daemon_delivery ~approve:true ~start_before_commit:false)
      ; Alcotest.test_case "approval live commit wake" `Quick
          (test_daemon_delivery ~approve:true ~start_before_commit:true)
      ; Alcotest.test_case "approval survives projection failure and restart" `Quick test_approval_projection_failure_recovers_after_restart
      ; Alcotest.test_case "approval queue failure retains delivery" `Quick test_approval_queue_failure_retains_obligation
      ; Alcotest.test_case "earlier immediate approval replays without another wake" `Quick
          test_prior_immediate_approval_replays_without_an_extra_wake
      ; Alcotest.test_case "approval enqueue before ack deduplicates" `Quick test_approval_enqueue_before_ack_is_idempotent
      ; Alcotest.test_case "unroutable approval remains Done" `Quick test_unroutable_approval_stays_completed
      ; Alcotest.test_case "approval codec fails closed" `Quick test_approval_codec_fails_closed
      ; Alcotest.test_case "approval creates no repair" `Quick test_approval_has_no_repair_obligation
      ; Alcotest.test_case "resubmission and stale acknowledgement" `Quick test_resubmit_supersedes_and_stale_ack_preserves_new_rejection
      ; Alcotest.test_case "rejection confirmation rechecks every field and Task"
          `Quick test_rejection_confirmation
      ; Alcotest.test_case "approval reads with the sole worker waiting for intake"
          `Quick (check_progress true File_store)
      ; Alcotest.test_case "rejection reads with the sole worker waiting for intake"
          `Quick (check_progress false File_store)
      ; Alcotest.test_case "approval keeps the Memory backend on an Eio fiber"
          `Quick (check_progress true Memory_store)
      ; Alcotest.test_case "rejection keeps the Memory backend on an Eio fiber"
          `Quick (check_progress false Memory_store)
      ; Alcotest.test_case "approval yields intake to a busy Memory writer"
          `Quick (check_progress true Busy_memory)
      ; Alcotest.test_case "rejection yields intake to a busy Memory writer"
          `Quick (check_progress false Busy_memory)
      ; Alcotest.test_case "keep an approval for a legacy producer alias"
          `Quick (test_legacy_producer_alias true)
      ; Alcotest.test_case "keep a rejection for a legacy producer alias"
          `Quick (test_legacy_producer_alias false)
      ; Alcotest.test_case "preserve a pre-upgrade alias even after Workspace repair"
          `Quick (test_legacy_producer_alias ~published:true true)
      ; Alcotest.test_case "do not retry a retired rejection on route failure"
          `Quick (test_retirement_during_delivery false true)
      ; Alcotest.test_case "do not retry a retired approval on route failure"
          `Quick (test_retirement_during_delivery true true)
      ; Alcotest.test_case "route failure retains a current rejection"
          `Quick (test_retirement_during_delivery false false)
      ; Alcotest.test_case "route failure retains a current approval"
          `Quick (test_retirement_during_delivery true false)
      ; Alcotest.test_case "concurrent recovery counts a delivery once"
          `Quick test_competing_rejection_ack
      ; Alcotest.test_case "stale rejection cannot confirm a replacement"
          `Quick test_stale_rejection_cannot_confirm_a_replacement
      ; Alcotest.test_case "old snapshot cannot enqueue after resubmission" `Quick test_snapshot_before_resubmit_cannot_enqueue
      ; Alcotest.test_case "delivered authority retires only on resubmission" `Quick test_delivered_receipt_remains_current_until_resubmit
      ; Alcotest.test_case "competing authority rejection on same verification_id is obsolete" `Quick test_competing_authority_rejection_is_obsolete
      ; Alcotest.test_case "old release cannot retire a newer rejection" `Quick test_old_unroutable_snapshot_cannot_release_new_rejection
      ; Alcotest.test_case "corrupt primary preserves queue and pending rejection" `Quick test_corrupt_primary_blocks_wake_without_changing_queue
      ; Alcotest.test_case "a backlog that lost a rejection list is not read" `Quick test_a_backlog_that_lost_a_rejection_list_is_not_read
      ; Alcotest.test_case "corrupt outbox fails closed" `Quick test_corrupt_explicit_outbox_is_not_empty
      ; Alcotest.test_case "the reader carries a rejection until the producer answers" `Quick
          test_the_reader_carries_a_rejection_until_the_producer_answers
      ; Alcotest.test_case "the event log measures the loop" `Quick
          test_the_event_log_measures_the_loop
      ] ]
