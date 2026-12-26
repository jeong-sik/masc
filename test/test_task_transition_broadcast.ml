(** Every committed [transition_task_r] action reaches the workspace message
    log.

    [claim_task_r] has always broadcast "Claimed <id>", but the transition
    entry point emitted only an activity event. On the reference workspace that
    produced 53 [task.cancelled] activity events against 0 cancellation
    broadcasts over one month, while the claim path produced 196 messages: an
    operator reading the message log saw tasks get claimed and never saw one
    end, and a cancellation reason reached no reader at all.

    These tests drive the real transition path and read the durable message
    store, so a wording change is a failure and dropping the call entirely —
    the original defect — is also a failure. *)

module D = Masc_domain

open Masc

let now = "2026-08-04T00:00:00Z"
let owner = "alice"

let with_test_env f =
  let tmp_dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc_transition_broadcast_%d_%d"
         (Unix.getpid ())
         (int_of_float (Unix.gettimeofday () *. 1000.)))
  in
  Unix.mkdir tmp_dir 0o755;
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  (* Two fibers claiming one task contend for the backlog lock, and the
     loser's retry wait sleeps on this clock. *)
  Time_compat.set_clock (Eio.Stdenv.clock env);
  let config = Workspace.default_config tmp_dir in
  let _ = Workspace.init config ~agent_name:(Some owner) in
  (* [init] binds a namespace session and broadcasts that fact, so the
     assertions below read only what the transition itself produced. *)
  let baseline_seq =
    match Workspace.get_messages_raw config ~since_seq:0 ~limit:1 with
    | (latest : D.message) :: _ -> latest.seq
    | [] -> 0
  in
  Fun.protect
    ~finally:(fun () ->
      let _ = Workspace.reset config in
      try Unix.rmdir tmp_dir with Unix.Unix_error _ -> ())
    (fun () -> f config ~baseline_seq)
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
  ; flaw_rejections = []
  ; execution_links = Masc_domain.no_execution_links
  }
;;

let seed config task =
  let backlog : D.backlog = { tasks = [ task ]; patchbay_task_inputs = Masc_domain.empty_patchbay_task_inputs; task_creation_receipts = []; task_deletion_receipts = []; pending_completion_approvals = []; pending_completion_rejections = []; delivered_completion_rejections = []; last_updated = now; version = 1 } in
  Workspace_backlog.write_backlog config backlog
;;

let contents config ~baseline_seq =
  Workspace.get_messages_raw config ~since_seq:baseline_seq ~limit:50
  |> List.map (fun (message : D.message) -> message.content)
;;

(* Every transition into [AwaitingVerification] persists a request before it
   commits, and this suite has no verification store. The stub stands in for
   one and writes nothing, so the path under test is unchanged. *)
let stub_verification_request ~task_id:_ ~assignee:_ ~verification_id:_ ~claim:_ =
  Ok (fun ~task:_ -> Ok ())
;;

let transition config ~task_id ~action
      ?prepare_verification_request ?(reason = "") ?(notes = "") () =
  let prepare_verification_request =
    match prepare_verification_request with
    | Some prepare -> prepare
    | None -> stub_verification_request
  in
  Workspace.transition_task_r
    config
    ~agent_name:owner
    ~task_id
    ~action
    ~prepare_verification_request
    ~notes
    ~reason
    ()
;;

let check_ok label = function
  | Ok (_ : string) -> ()
  | Error err -> Alcotest.failf "%s: %s" label (D.masc_error_to_string err)
;;

(* The cancellation reason is the payload an operator or the task's author
   needs; a bare "Cancelled task-1" would leave the message log as useless as
   the silent activity event it replaced. The holder's cancel ends the Task,
   so the row says it was cancelled. *)
let test_cancel_broadcasts_reason () =
  with_test_env (fun config ~baseline_seq ->
    seed config
      (make_task ~id:"task-1" ~status:(D.InProgress { assignee = owner; started_at = now }));
    check_ok "cancel"
      (transition config ~task_id:"task-1" ~action:D.Cancel
         ~reason:"BLOCKED: service absent from sandbox" ());
    Alcotest.(check (list string))
      "the cancellation reaches the message log with its reason"
      [ "Cancelled task-1 - BLOCKED: service absent from sandbox" ]
      (contents config ~baseline_seq))
;;

(* An unclaimed Task's cancel is announced the same way as a held one. *)
let test_cancel_of_an_unclaimed_task_is_announced_as_terminal () =
  with_test_env (fun config ~baseline_seq ->
    seed config (make_task ~id:"task-13" ~status:D.Todo);
    check_ok "cancel"
      (transition config ~task_id:"task-13" ~action:D.Cancel
         ~reason:"the defect was fixed elsewhere" ());
    Alcotest.(check (list string))
      "an unclaimed cancellation is announced as done"
      [ "Cancelled task-13 - the defect was fixed elsewhere" ]
      (contents config ~baseline_seq))
;;

exception Turn_stopped

(* [change] saves a change of a Task, and its turn is stopped during that save.
   The save goes on to its end, and the turn meets the stop at its next wait. *)
let stopped_while_saving change =
  let hook = Workspace_backlog.between_backlog_copy_writes_hook in
  let previous = Atomic.get hook in
  match
    Fun.protect
      ~finally:(fun () -> Atomic.set hook previous)
      (fun () ->
        Eio.Cancel.sub (fun turn ->
          Atomic.set hook (fun () -> Eio.Cancel.cancel turn Turn_stopped);
          change ();
          Eio.Fiber.check ()))
  with
  | () -> Alcotest.fail "the change saved nothing"
  | exception Eio.Cancel.Cancelled Turn_stopped -> ()
;;

(* The Task has ended by the time the turn meets the stop, and nothing tells of
   it later. *)
let test_a_turn_stopped_while_saving_still_tells_of_it () =
  with_test_env (fun config ~baseline_seq ->
    let previous = Atomic.get Workspace_hooks.task_terminal_committed_fn in
    let ended = ref [] in
    Fun.protect
      ~finally:(fun () -> Atomic.set Workspace_hooks.task_terminal_committed_fn previous)
      (fun () ->
        Atomic.set Workspace_hooks.task_terminal_committed_fn
          (fun _config ~actor:_ ~(task : D.task) ->
            ended := (task.id, D.task_status_to_string task.task_status) :: !ended;
            Workspace_hooks.Task_terminal_delivered);
        seed config
          (make_task ~id:"task-18" ~status:(D.InProgress { assignee = owner; started_at = now }));
        stopped_while_saving (fun () ->
          ignore
            (transition config ~task_id:"task-18" ~action:D.Cancel
               ~reason:"the premise is gone" ()));
        Alcotest.(check (list string)) "the message log says how the Task ended"
          [ "Cancelled task-18 - the premise is gone" ]
          (contents config ~baseline_seq);
        Alcotest.(check (list (pair string string))) "the end of the Task is reported once"
          [ "task-18", "cancelled" ] !ended))
;;

(* Completion never commits here — the lifecycle demands verification first,
   and the approved verdict commits through [commit_verdict_r], which posts to
   Board. Pinned so that a future "Completed <id>" broadcast is recognised as
   either a lifecycle change or a duplicate of the Board verdict. *)
let test_done_action_is_rejected_and_silent () =
  with_test_env (fun config ~baseline_seq ->
    seed config
      (make_task ~id:"task-3" ~status:(D.InProgress { assignee = owner; started_at = now }));
    (match
       transition config ~task_id:"task-3" ~action:D.Done_action
         ~notes:"evidence at /tmp/proof" ()
     with
     | Ok message -> Alcotest.failf "expected verification requirement, got: %s" message
     | Error (_ : D.masc_error) -> ());
    Alcotest.(check (list string))
      "no message for a completion that never committed"
      []
      (contents config ~baseline_seq))
;;

let test_release_broadcasts_reason () =
  with_test_env (fun config ~baseline_seq ->
    seed config
      (make_task ~id:"task-4" ~status:(D.Claimed { assignee = owner; claimed_at = now }));
    check_ok "release"
      (transition config ~task_id:"task-4" ~action:D.Release
         ~reason:"handing back to the backlog" ());
    Alcotest.(check (list string))
      "release reaches the message log with its reason"
      [ "Released task-4 - handing back to the backlog" ]
      (contents config ~baseline_seq))
;;

let test_claim_and_start_broadcast () =
  with_test_env (fun config ~baseline_seq ->
    seed config (make_task ~id:"task-5" ~status:D.Todo);
    check_ok "claim" (transition config ~task_id:"task-5" ~action:D.Claim ());
    check_ok "start" (transition config ~task_id:"task-5" ~action:D.Start ());
    Alcotest.(check (list string))
      "both ownership steps reach the message log, newest first"
      [ "Started task-5"; "Claimed task-5" ]
      (contents config ~baseline_seq))
;;

(* [auto_start = true] atomically claims and starts a Todo task (or starts an
   already-held Claimed task) in a single backlog revision increment, while an
   idempotent retry on an already-InProgress task must neither increment the
   backlog revision, nor append "Task auto-started — begin work now.", nor
   broadcast a duplicate "Started <id>". Concurrent claims preserve exclusive
   ownership. *)
let test_auto_start_claim_and_idempotent_in_progress_retry () =
  with_test_env (fun config ~baseline_seq ->
    seed config (make_task ~id:"task-20" ~status:D.Todo);
    let version_before = (Workspace.read_backlog config).version in
    (match
       Workspace.claim_task_with_details_r
         config ~agent_name:owner ~task_id:"task-20" ~auto_start:true ()
     with
     | Ok (claimed_task, msg) ->
       Alcotest.(check string)
         "new claim with auto_start transitions directly to in_progress"
         "in_progress"
         (D.task_status_to_string claimed_task.task_status);
       Alcotest.(check string)
         "new claim message includes auto-start notice"
         "alice claimed task-20 Task auto-started — begin work now."
         msg
     | Error err ->
       Alcotest.failf "claim_task_with_details_r failed: %s"
         (D.masc_error_to_string err));
    let version_after_claim_and_start = (Workspace.read_backlog config).version in
    Alcotest.(check int)
      "atomic claim+start commits in a single backlog revision bump"
      (version_before + 1)
      version_after_claim_and_start;
    Alcotest.(check (list string))
      "new auto_start claim broadcasts Claimed then Started (newest first)"
      [ "Started task-20"; "Claimed task-20" ]
      (contents config ~baseline_seq);
    (match
       Workspace.claim_task_with_details_r
         config ~agent_name:owner ~task_id:"task-20" ~auto_start:true ()
     with
     | Ok (existing_task, msg) ->
       Alcotest.(check string)
         "already in_progress task remains in_progress"
         "in_progress"
         (D.task_status_to_string existing_task.task_status);
       Alcotest.(check string)
         "already in_progress retry does not claim a new auto-start happened"
         "Task task-20 is already claimed by you"
         msg
     | Error err ->
       Alcotest.failf "idempotent claim_task_with_details_r failed: %s"
         (D.masc_error_to_string err));
    Alcotest.(check int)
      "idempotent retries on already in_progress task do not bump backlog revision"
      version_after_claim_and_start
      (Workspace.read_backlog config).version;
    Alcotest.(check (list string))
      "idempotent retries on already in_progress task emit no duplicate broadcasts"
      [ "Started task-20"; "Claimed task-20" ]
      (contents config ~baseline_seq);
    (* Verify concurrent claim_task_with_details_r ~auto_start:true grants exclusive ownership *)
    seed config (make_task ~id:"task-22" ~status:D.Todo);
    (* [Fiber.both] runs both fibers for effect and returns unit; this test
       needs both claim results, which [Fiber.pair] returns. *)
    let r_alice, r_bob =
      Eio.Fiber.pair
        (fun () ->
           Workspace.claim_task_with_details_r
             config ~agent_name:"alice" ~task_id:"task-22" ~auto_start:true ())
        (fun () ->
           Workspace.claim_task_with_details_r
             config ~agent_name:"bob" ~task_id:"task-22" ~auto_start:true ())
    in
    let successes =
      List.filter_map
        (function
          | Ok (task, _) -> Some task
          | Error _ -> None)
        [ r_alice; r_bob ]
    in
    Alcotest.(check int)
      "exactly one concurrent claimant succeeds"
      1
      (List.length successes))
;;

(* Deterministic interleaving test for current_task_id projection:
   1. A claim reads task-23 as owned by [owner], then pauses before applying
      [Set_current_task].
   2. While paused, a concurrent release commits to the backlog and completes
      its own owner reconciliation (clearing [current_task_id] to [None]).
   3. When the paused claim projection resumes, its stale revision is detected
      and reconciled against the released backlog, leaving [current_task_id] as
      [None] rather than restoring task-23.
   4. If the authoritative backlog read fails, [sync_keeper_meta_current_task]
      preserves the existing owner binding instead of falling back to the
      unverified [task_id]. *)
let test_current_task_projection_interleaved_release_and_read_failure () =
  with_test_env (fun config ~baseline_seq:_ ->
    Eio.Switch.run @@ fun sw ->
    let task_id = "task-23" in
    let task_id_typed =
      match Keeper_id.Task_id.of_string task_id with
      | Ok id -> id
      | Error msg -> Alcotest.fail msg
    in
    let meta =
      match
        Masc_test_deps.meta_of_json_fixture
          (`Assoc
             [ "name", `String owner
             ; "trace_id", `String "trace-interleaved-projection"
             ; "current_task_id", `String task_id
             ])
      with
      | Ok m -> m
      | Error msg -> Alcotest.fail ("meta_of_json_fixture: " ^ msg)
    in
    (match Keeper_meta_store.replace_snapshot config meta with
     | Ok () -> ()
     | Error msg -> Alcotest.fail ("replace_snapshot: " ^ msg));
    (match
       Keeper_owner_registry.install_from_store
         ~sw
         ~operation_runner:None
         config
     with
     | Ok _ -> ()
     | Error err ->
       Alcotest.fail (Keeper_owner_registry.install_error_to_string err));
    ignore
      (Keeper_registry.For_testing.register
         ~base_path:config.base_path
         owner
         meta);
    let read_persisted_current_task () =
      match Keeper_meta_store.read_meta config owner with
      | Ok (Some persisted) ->
        Option.map Keeper_id.Task_id.to_string persisted.current_task_id
      | Ok None -> Alcotest.fail "keeper metadata missing"
      | Error msg -> Alcotest.fail ("read_meta: " ^ msg)
    in
    let read_registry_current_task () =
      match Keeper_registry.get ~base_path:config.base_path owner with
      | Some entry ->
        Option.map Keeper_id.Task_id.to_string entry.meta.current_task_id
      | None -> Alcotest.fail "keeper registry entry missing"
    in
    Fun.protect
      ~finally:(fun () ->
        Atomic.set
          Keeper_current_task_reconcile.between_ownership_read_and_apply_hook
          ignore;
        Keeper_registry.For_testing.unregister
          ~base_path:config.base_path
          owner)
      (fun () ->
        seed config (make_task ~id:task_id ~status:D.Todo);
        (match
           Workspace.claim_task_with_details_r
             config
             ~agent_name:owner
             ~task_id
             ~auto_start:true
             ()
         with
         | Ok _ -> ()
         | Error err ->
           Alcotest.fail (D.masc_error_to_string err));
        let hook_fired = ref false in
        Atomic.set
          Keeper_current_task_reconcile.between_ownership_read_and_apply_hook
          (fun () ->
            Atomic.set
              Keeper_current_task_reconcile.between_ownership_read_and_apply_hook
              ignore;
            hook_fired := true;
            let handoff : D.task_handoff_context =
              { summary = "concurrent release before claim projection"
              ; reason = Some "interleaved release"
              ; next_step = None
              ; failure_mode = None
              ; evidence_refs = []
              ; updated_at = None
              ; updated_by = None
              }
            in
            check_ok
              "concurrent release"
              (Workspace.release_task_r
                 config
                 ~agent_name:owner
                 ~task_id
                 ~handoff_context:handoff
                 ());
            Keeper_current_task_reconcile.sync_current_task_id_for_agent_name
              ~config
              ~agent_name:owner;
            Alcotest.(check (option string))
              "release reconciliation clears persisted current_task_id while claim is paused"
              None
              (read_persisted_current_task ()));
        Keeper_tool_task_runtime.sync_keeper_meta_current_task
          ~config
          ~meta:{ meta with current_task_id = Some task_id_typed }
          ~task_id;
        Alcotest.(check bool)
          "interleaving hook ran after claim ownership read"
          true
          !hook_fired;
        Alcotest.(check (option string))
          "resumed stale claim projection does not restore released task in persisted meta"
          None
          (read_persisted_current_task ());
        Alcotest.(check (option string))
          "resumed stale claim projection does not restore released task in registry"
          None
          (read_registry_current_task ());
        (* Corrupt primary and recovery backlog files: read failure must not
           fall back to asserting the unverified task_id. *)
        let primary_path = Workspace_backlog.backlog_path config in
        let recovery_path = Workspace_backlog.backlog_recovery_path config in
        Fs_compat.save_file primary_path "corrupt backlog json";
        if Sys.file_exists recovery_path then Unix.unlink recovery_path;
        Keeper_tool_task_runtime.sync_keeper_meta_current_task
          ~config
          ~meta:{ meta with current_task_id = None }
          ~task_id;
        Alcotest.(check (option string))
          "failed backlog read preserves existing current_task_id instead of asserting old claim"
          None
          (read_persisted_current_task ())))
;;

(* Submission publishes the request, its criteria, and its evidence refs to
   Board. A message row would restate a poorer version of that post, so the
   transition stays silent here on purpose. *)
let test_submit_defers_to_board () =
  with_test_env (fun config ~baseline_seq ->
    seed config
      (make_task ~id:"task-8" ~status:(D.InProgress { assignee = owner; started_at = now }));
    check_ok "submit"
      (transition config ~task_id:"task-8" ~action:D.Submit_for_verification
         ~notes:"evidence at /tmp/proof" ());
    Alcotest.(check (list string))
      "submission does not duplicate its Board post as a message"
      []
      (contents config ~baseline_seq))
;;

(* [release_task_r] takes no [reason]: it forwards only [handoff_context].
   Driving the real wrapper here rather than [transition] pins the entry point
   that was publishing a bare "Released <id>" while holding the explanation. *)
let test_release_wrapper_broadcasts_its_handoff_reason () =
  with_test_env (fun config ~baseline_seq ->
    seed config
      (make_task ~id:"task-10" ~status:(D.Claimed { assignee = owner; claimed_at = now }));
    let handoff : D.task_handoff_context =
      { summary = "sandbox lacks the request-menu service"
      ; reason = Some "cannot verify without the service"
      ; next_step = Some "re-file once the sandbox ships it"
      ; failure_mode = None
      ; evidence_refs = []
      ; updated_at = None
      ; updated_by = None
      }
    in
    check_ok "release"
      (Workspace.release_task_r config ~agent_name:owner ~task_id:"task-10"
         ~handoff_context:handoff ());
    Alcotest.(check (list string))
      "the handoff reason reaches the message log"
      [ "Released task-10 - cannot verify without the service" ]
      (contents config ~baseline_seq))
;;

(* A release whose whole explanation is its summary is an ordinary shape.
   Reading only [reason] published a bare "Released <id>" and dropped the
   caller's text. *)
let test_release_broadcasts_a_summary_only_handoff () =
  with_test_env (fun config ~baseline_seq ->
    seed config
      (make_task ~id:"task-12" ~status:(D.Claimed { assignee = owner; claimed_at = now }));
    let handoff : D.task_handoff_context =
      { summary = "returning to the backlog until the sandbox ships the service"
      ; reason = None
      ; next_step = None
      ; failure_mode = None
      ; evidence_refs = []
      ; updated_at = None
      ; updated_by = None
      }
    in
    check_ok "release"
      (Workspace.release_task_r config ~agent_name:owner ~task_id:"task-12"
         ~handoff_context:handoff ());
    Alcotest.(check (list string))
      "the summary reaches the message log"
      [ "Released task-12 - returning to the backlog until the sandbox ships the service" ]
      (contents config ~baseline_seq))
;;

(* An explicit [reason] outranks the handoff context: the caller stated why for
   this transition, while the handoff context describes the work's state. *)
let test_explicit_reason_outranks_handoff_context () =
  with_test_env (fun config ~baseline_seq ->
    seed config
      (make_task ~id:"task-11" ~status:(D.InProgress { assignee = owner; started_at = now }));
    check_ok "cancel"
      (Workspace.transition_task_r config ~agent_name:owner ~task_id:"task-11"
         ~action:D.Cancel ~notes:""
         ~reason:"superseded by task-12"
         ~handoff_context:
           { summary = "partial"
           ; reason = Some "older note"
           ; next_step = None
           ; failure_mode = None
           ; evidence_refs = []
           ; updated_at = None
           ; updated_by = None
           }
         ());
    Alcotest.(check (list string))
      "the stated reason wins"
      [ "Cancelled task-11 - superseded by task-12" ]
      (contents config ~baseline_seq))
;;

(* A note already on the Task is the previous owner's: a release summary kept
   across the claim so the incoming owner can read it. It is not
   this owner's reason to stop. The Cancelled record and the message log read
   one value: this call's [reason] or [handoff_context] — and with neither, the
   cancel is refused rather than explained by someone else. *)
let held_with_the_previous_owners_note ~id =
  { (make_task ~id ~status:(D.InProgress { assignee = owner; started_at = now })) with
    handoff_context =
      Some
        (D.Handoff_decoded
        { summary = "previous owner: half done, see branch wip/1"
        ; reason = None
        ; next_step = None
        ; failure_mode = None
        ; evidence_refs = []
        ; updated_at = None
        ; updated_by = None
        })
  }
;;

(* The activity events a change emits, captured through the hook the emitter
   calls; this suite has no activity store. The server's own hook writes a
   file, and a stopped turn does not get through that. *)
let with_captured_activity f =
  let previous = Atomic.get Workspace_hooks.activity_emit_fn in
  let emitted = ref [] in
  Fun.protect
    ~finally:(fun () -> Atomic.set Workspace_hooks.activity_emit_fn previous)
    (fun () ->
       Atomic.set
         Workspace_hooks.activity_emit_fn
         (fun _config ~actor:_ ?subject:_ ~kind ~payload ~tags:_ () ->
            Eio.Fiber.check ();
            emitted := (kind, payload) :: !emitted);
       f (fun () -> List.rev !emitted))
;;

let cancellation_reasons emitted =
  List.filter_map
    (fun (kind, payload) ->
       if String.equal kind (Event_kind.Task.to_string Event_kind.Task.Cancelled)
       then Some (Yojson.Safe.Util.member "reason" payload)
       else None)
    (emitted ())
;;

(* The durable transition row, read back as the Task's history. It is the one surface no hook sees: [log_event] appends the
   row to the workspace's events log, so the assertion reads that file. *)
let transition_log_reasons config ~task_id =
  match Task.History.read config ~task_id with
  | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
  | Ok { changes; unreadable_rows = _ } ->
    List.filter_map
      (fun row ->
         let field name = Yojson.Safe.Util.member name row in
         if field "type" = `String "task_transition" then Some (field "reason") else None)
      changes
;;

(* What each row of this Task's history says happened, newest first. *)
let history_row_types config ~task_id =
  match Task.History.read config ~task_id with
  | Error error -> Alcotest.fail (Dated_jsonl.read_error_to_string error)
  | Ok { changes; unreadable_rows = _ } ->
    List.map (fun row -> Yojson.Safe.Util.(to_string (member "type" row))) changes
;;

(* Nothing writes the history row or the activity event of a saved change later.
   The dashboard counts submissions, verdicts and what followed a rejection from
   the rows. *)
let test_a_change_saved_by_a_stopped_turn_keeps_its_records () =
  let task_id = "task-19" in
  let claimed = D.Claimed { assignee = owner; claimed_at = now } in
  let started = D.InProgress { assignee = owner; started_at = now } in
  let submitted =
    D.AwaitingVerification
      { assignee = owner; started_at = now; submitted_at = now; verification_id = "vrf-19" }
  in
  let in_backlog status config = seed config (make_task ~id:task_id ~status) in
  let in_archive status config =
    match Workspace.append_archive_tasks config [ make_task ~id:task_id ~status ] with
    | Ok () -> ()
    | Error detail -> Alcotest.fail detail
  in
  List.iter
    (fun (change, prepare, make, row_type, event) ->
      with_test_env (fun config ~baseline_seq:_ ->
      with_captured_activity (fun emitted ->
        prepare config;
        stopped_while_saving (fun () -> make config);
        Alcotest.(check (list string)) (change ^ ": the history row") [ row_type ]
          (history_row_types config ~task_id);
        Alcotest.(check (list string)) (change ^ ": the activity event")
          (List.map Event_kind.Task.to_string (Option.to_list event))
          (List.filter
             (fun kind -> Option.is_some (Event_kind.Task.of_string kind))
             (List.map fst (emitted ()))))))
    [ ( "a cancellation", in_backlog started
      , (fun config -> ignore (transition config ~task_id ~action:D.Cancel ()))
      , "task_transition", Some Event_kind.Task.Cancelled )
    ; ( "a claim", in_backlog D.Todo
      , (fun config -> ignore (Workspace.claim_task_r config ~agent_name:owner ~task_id ()))
      , "task_claim", Some Event_kind.Task.Claimed )
    ; ( "a start by the claimer", in_backlog claimed
      , (fun config ->
          ignore
            (Workspace.claim_task_r config ~agent_name:owner ~task_id ~auto_start:true ()))
      , "task_transition", Some Event_kind.Task.Started )
    ; ( "an operator's recovery", in_backlog started
      , (fun config ->
          ignore
            (Workspace.recover_owned_task_to_todo_r config ~operator_actor:"operator" ~task_id
               ~expected_assignee:owner
               ~expected_version:(Workspace.read_backlog config).version
               ~reason:"its owner cannot continue" ()))
      , "task_transition", Some Event_kind.Task.Released )
    ; ( "a verdict", in_backlog submitted
      , (fun config ->
          ignore
            (Workspace.commit_verdict_r config
               ~authority:(D.Human_operator { operator_id = "operator" })
               ~verdict:D.Verdict_approved ~task_id ~verification_id:"vrf-19" ()))
      , "task_completion_verdict", Some Event_kind.Task.Approved )
    ; ( "a link to its session", in_backlog started
      , (fun config ->
          ignore
            (Workspace.link_task_execution_artifacts_r config ~task_id ~session_id:"session" ()))
      , "task_linked", Some Event_kind.Task.Linked )
    ; ( "a priority", in_backlog D.Todo
      , (fun config -> ignore (Workspace.update_priority config ~task_id ~priority:1))
      , "priority_change", None )
    ; ( "a return from the archive", in_archive started
      , (fun config -> ignore (Workspace.archive_terminal_tasks config ~days:1 ()))
      , "task_restored_from_archive", Some Event_kind.Task.Restored_from_archive )
    ]
;;

let cancelled_reason config ~task_id =
  match
    List.find_opt (fun (task : D.task) -> String.equal task.id task_id)
      (Workspace.get_tasks_raw config)
  with
  | Some { task_status = D.Cancelled { reason; _ }; _ } -> reason
  | Some task ->
    Alcotest.failf "%s is %s, not cancelled" task_id
      (D.task_status_to_string task.task_status)
  | None -> Alcotest.failf "%s vanished" task_id
;;

let test_cancel_does_not_borrow_the_previous_owners_note () =
  with_test_env (fun config ~baseline_seq ->
  with_captured_activity (fun emitted ->
    seed config (held_with_the_previous_owners_note ~id:"task-14");
    check_ok "cancel"
      (transition config ~task_id:"task-14" ~action:D.Cancel ~reason:"the premise is gone" ());
    Alcotest.(check (option string)) "the Cancelled record carries this owner's reason"
      (Some "the premise is gone")
      (cancelled_reason config ~task_id:"task-14");
    Alcotest.(check (list string)) "the message log carries the same reason"
      [ "Cancelled task-14 - the premise is gone" ]
      (contents config ~baseline_seq);
    Alcotest.(check bool) "the activity event carries the same reason" true
      (cancellation_reasons emitted = [ `String "the premise is gone" ]);
    Alcotest.(check bool) "the transition log row carries the same reason" true
      (transition_log_reasons config ~task_id:"task-14"
       = [ `String "the premise is gone" ]);
    match List.find_opt (fun (task : D.task) -> String.equal task.id "task-14")
            (Workspace.get_tasks_raw config) with
    | Some task ->
      Alcotest.(check bool) "the previous owner's note does not ride on the cancel" true
        (Option.is_none task.handoff_context)
    | None -> Alcotest.fail "task-14 vanished"))
;;

(* A cancel that states no reason commits with none: the previous owner's note
   is not put forward as this owner's reason. *)
let test_cancel_without_reason_records_none () =
  with_test_env (fun config ~baseline_seq:_ ->
    seed config (held_with_the_previous_owners_note ~id:"task-2");
    check_ok "cancel" (transition config ~task_id:"task-2" ~action:D.Cancel ());
    Alcotest.(check (option string)) "the Cancelled record carries no reason"
      None
      (cancelled_reason config ~task_id:"task-2"))
;;

(* A stop stated only in handoff_context.summary — the shape the tool schema
   asks for — reaches every surface with that sentence: the record, the
   message log, the committed Task, the activity event and the durable
   transition row. Each is read back here, so a surface that resolves the
   sentence on its own is caught the moment it disagrees. *)
let test_cancel_stated_in_the_summary_reaches_every_surface () =
  with_test_env (fun config ~baseline_seq ->
  with_captured_activity (fun emitted ->
    seed config
      (make_task ~id:"task-15" ~status:(D.InProgress { assignee = owner; started_at = now }));
    check_ok "cancel"
      (Workspace.transition_task_r config ~agent_name:owner ~task_id:"task-15"
         ~action:D.Cancel
         ~handoff_context:
           { summary = "the premise this rests on is gone"
           ; reason = None
           ; next_step = None
           ; failure_mode = None
           ; evidence_refs = []
           ; updated_at = None
           ; updated_by = None
           }
         ());
    Alcotest.(check (option string)) "the Cancelled record carries the summary"
      (Some "the premise this rests on is gone")
      (cancelled_reason config ~task_id:"task-15");
    Alcotest.(check (list string)) "the message log carries the summary"
      [ "Cancelled task-15 - the premise this rests on is gone" ]
      (contents config ~baseline_seq);
    Alcotest.(check bool) "the activity event carries the summary, not null" true
      (cancellation_reasons emitted = [ `String "the premise this rests on is gone" ]);
    Alcotest.(check bool) "the transition log row carries the summary, not null" true
      (transition_log_reasons config ~task_id:"task-15"
       = [ `String "the premise this rests on is gone" ]);
    match List.find_opt (fun (task : D.task) -> String.equal task.id "task-15")
            (Workspace.get_tasks_raw config) with
    | Some { handoff_context = Some (D.Handoff_decoded { summary; _ }); _ } ->
      Alcotest.(check string) "the committed Task keeps the same note"
        "the premise this rests on is gone" summary
    | Some { handoff_context = Some (D.Handoff_unreadable _) | None; _ } ->
      Alcotest.fail "the cancel's own note was dropped"
    | None -> Alcotest.fail "task-15 vanished"))
;;

(* The idempotent no-op returns before the commit, so it must not manufacture a
   message for a transition that never happened. *)
let test_noop_transition_is_silent () =
  with_test_env (fun config ~baseline_seq ->
    seed config
      (make_task ~id:"task-6"
         ~status:(D.Cancelled { cancelled_by = owner; cancelled_at = now; reason = None }));
    check_ok "cancel no-op" (transition config ~task_id:"task-6" ~action:D.Cancel ());
    Alcotest.(check (list string)) "no message for a no-op" [] (contents config ~baseline_seq))
;;

(* A rejected transition must not announce work that did not happen. *)
let test_rejected_transition_is_silent () =
  with_test_env (fun config ~baseline_seq ->
    seed config
      (make_task ~id:"task-7"
         ~status:(D.InProgress { assignee = "bob"; started_at = now }));
    (match transition config ~task_id:"task-7" ~action:D.Cancel ~reason:"not mine" () with
     | Ok message -> Alcotest.failf "expected rejection, got: %s" message
     | Error (_ : D.masc_error) -> ());
    Alcotest.(check (list string))
      "no message for a rejected transition"
      []
      (contents config ~baseline_seq))
;;

let test_verdict_activity_tracks_the_committed_terminal () =
  List.iter
    (fun (verdict, terminal, terminal_kind) ->
      with_test_env (fun config ~baseline_seq:_ ->
        let previous = Atomic.get Workspace_hooks.activity_emit_fn in
        let entity (value : Workspace_hooks.activity_entity) =
          Activity_graph.entity ~kind:value.kind value.id
        in
        Fun.protect
          ~finally:(fun () -> Atomic.set Workspace_hooks.activity_emit_fn previous)
          (fun () ->
            Atomic.set Workspace_hooks.activity_emit_fn
              (fun config ~actor ?subject ~kind ~payload ~tags () ->
                ignore (Activity_graph.emit config ~actor:(entity actor)
                  ?subject:(Option.map entity subject) ~kind ~payload ~tags ()));
            let task_id = "task-16" in
            seed config (make_task ~id:task_id ~status:D.Todo);
            check_ok "claim" (transition config ~task_id ~action:D.Claim ());
            check_ok "start" (transition config ~task_id ~action:D.Start ());
            check_ok "submit"
              (transition config ~task_id ~action:D.Submit_for_verification
                 ~notes:"measured evidence" ());
            let status () =
              (List.find (fun (task : D.task) -> String.equal task.id task_id)
                 (Workspace.get_tasks_raw config)).task_status
            in
            let verification_id =
              match status () with
              | D.AwaitingVerification { verification_id; _ } -> verification_id
              | _ -> Alcotest.fail "submission must remain awaiting verification"
            in
            (match Workspace.commit_verdict_r config ~task_id ~verification_id
                ~authority:(D.Human_operator { operator_id = "operator-reviewer" })
                ~verdict ~notes:"reviewed request" () with
             | Ok _ -> ()
             | Error error -> Alcotest.fail (D.masc_error_to_string error));
            Alcotest.(check string) "committed terminal" terminal
              (D.task_status_to_string (status ()));
            let events = Masc_test_deps.newest_activity config ~limit:20
              ~keep:(fun event -> match event.Activity_graph.subject with
                | Some subject -> String.equal subject.kind "task" && String.equal subject.id task_id
                | None -> false) in
            Alcotest.(check (list string)) "events describe committed states"
              [ "task.claimed"; "task.started"; "task.submit_for_verification"; terminal_kind ]
              (List.map (fun (event : Activity_graph.event) -> event.kind) events))))
    [ D.Verdict_approved, "done", "task.approved"
    ; D.Verdict_rejected { reason = "the evidence does not show it"; flaws = None },
        "in_progress", "task.rejected"
    ]
;;

(* What the evaluator read rides on the verdict's activity event. A subscriber
   to task transitions is told the verdict alone, and a verdict that names no
   reads carries no member. *)
let test_verdict_activity_carries_what_the_evaluator_read () =
  let no_reads =
    `Assoc [ "reads", `List []; "record", `Int 0; "live", `Int 0; "other", `Int 0; "unjournaled", `Int 0 ]
  in
  List.iter
    (fun reads ->
      with_test_env (fun config ~baseline_seq:_ ->
        let previous_activity = Atomic.get Workspace_hooks.activity_emit_fn in
        let previous_push = Atomic.get Workspace_hooks.push_task_event_fn in
        let pushes = ref [] in
        let entity (value : Workspace_hooks.activity_entity) =
          Activity_graph.entity ~kind:value.kind value.id
        in
        Fun.protect
          ~finally:(fun () ->
            Atomic.set Workspace_hooks.activity_emit_fn previous_activity;
            Atomic.set Workspace_hooks.push_task_event_fn previous_push)
          (fun () ->
            Atomic.set Workspace_hooks.activity_emit_fn
              (fun config ~actor ?subject ~kind ~payload ~tags () ->
                ignore (Activity_graph.emit config ~actor:(entity actor)
                  ?subject:(Option.map entity subject) ~kind ~payload ~tags ()));
            Atomic.set Workspace_hooks.push_task_event_fn
              (fun ~event_type ~details -> pushes := (event_type, details) :: !pushes);
            let task_id = "task-17" in
            seed config (make_task ~id:task_id ~status:D.Todo);
            check_ok "claim" (transition config ~task_id ~action:D.Claim ());
            check_ok "start" (transition config ~task_id ~action:D.Start ());
            check_ok "submit"
              (transition config ~task_id ~action:D.Submit_for_verification
                 ~notes:"measured evidence" ());
            let status () =
              (List.find (fun (task : D.task) -> String.equal task.id task_id)
                 (Workspace.get_tasks_raw config)).task_status
            in
            let verification_id =
              match status () with
              | D.AwaitingVerification { verification_id; _ } -> verification_id
              | _ -> Alcotest.fail "submission must remain awaiting verification"
            in
            (match Workspace.commit_verdict_r config ~task_id ~verification_id
               ~authority:(D.Human_operator { operator_id = "operator-reviewer" })
               ~verdict:D.Verdict_approved ~notes:"reviewed request" ?evidence_reads:reads () with
             | Ok _ -> ()
             | Error error -> Alcotest.fail (D.masc_error_to_string error));
            let events =
              Masc_test_deps.newest_activity config ~limit:20
                ~keep:(fun event -> match event.Activity_graph.subject with
                  | Some subject -> String.equal subject.kind "task" && String.equal subject.id task_id
                  | None -> false)
            in
            (match
               List.find_opt
                 (fun (event : Activity_graph.event) -> String.equal event.kind "task.approved")
                 events
             with
             | None -> Alcotest.fail "no verdict activity event"
             | Some event ->
               let open Yojson.Safe.Util in
               Alcotest.(check bool)
                 "the verdict activity carries the reads it was given, or no member"
                 true
                 (Yojson.Safe.equal (member "evidence_reads" event.payload)
                    (Option.value reads ~default:`Null)));
            let verdict_pushes =
              List.filter
                (fun (_, details) ->
                   match List.assoc_opt "action" details with
                   | Some (`String action) -> String.equal action "completion_verdict"
                   | _ -> false)
                !pushes
            in
            Alcotest.(check bool)
              "the verdict was pushed once, and the push does not carry the reads"
              true
              (match verdict_pushes with
               | [ (_, details) ] -> not (List.mem_assoc "evidence_reads" details)
               | _ -> false))))
    [ Some no_reads; None ]
;;

let test_submit_schedules_review_after_log_failure () =
  with_test_env (fun config ~baseline_seq:_ ->
    let task_id = "task-submit-log-failure" in
    seed config (make_task ~id:task_id ~status:(D.InProgress { assignee = owner; started_at = now }));
    let dated = Dated_jsonl.Store.dated_path_now (Workspace.task_ledger config) in
    if Sys.file_exists dated.Dated_jsonl.Store.path then Unix.unlink dated.path;
    Unix.mkdir dated.path 0o755;
    let previous = Atomic.get Workspace_hooks.verification_submitted_fn in
    let scheduled = ref None in
    Fun.protect
      ~finally:(fun () ->
        Atomic.set Workspace_hooks.verification_submitted_fn previous;
        Unix.rmdir dated.path)
      (fun () ->
        Atomic.set Workspace_hooks.verification_submitted_fn
          (fun _config ~task:_ ~assignee ~verification_id ->
            scheduled := Some (assignee, verification_id));
        check_ok "committed submit survives failed event append"
          (transition config ~task_id ~action:D.Submit_for_verification
             ~notes:"Deliverable and evidence: event-log fault scenario" ());
        match List.find_opt (fun (task : D.task) -> String.equal task.id task_id)
                (Workspace.get_tasks_raw config) with
        | Some { task_status = D.AwaitingVerification { assignee; verification_id; _ }; _ } ->
            Alcotest.(check (option (pair string string)))
              "committed obligation reaches authority scheduling"
              (Some (assignee, verification_id)) !scheduled
        | Some _ | None -> Alcotest.fail "submission did not remain committed"))
;;

let capture_broadcast_deliveries f =
  let recorded = ref [] in
  let prev = ref (fun _ -> Workspace_broadcast.Passive) in
  prev :=
    Workspace_broadcast.For_testing.replace_on_broadcast_mention
      (fun (delivery : Workspace_broadcast.broadcast_delivery) ->
         recorded := (delivery.content, delivery.audience) :: !recorded;
         !prev delivery);
  Fun.protect
    ~finally:(fun () ->
      let _ :
        Workspace_broadcast.broadcast_delivery ->
        Workspace_broadcast.mention_delivery
        =
        Workspace_broadcast.For_testing.replace_on_broadcast_mention !prev
      in
      ())
    (fun () ->
       f ();
       !recorded)
;;

let is_system_record = function
  | Workspace_broadcast.System_record -> true
  | Workspace_broadcast.Fleet_conversation -> false
;;

let test_claim_next_broadcasts_system_record () =
  with_test_env (fun config ~baseline_seq ->
    seed config (make_task ~id:"task-1" ~status:D.Todo);
    let deliveries =
      capture_broadcast_deliveries (fun () ->
        match Workspace_task_schedule.claim_next_r config ~agent_name:owner () with
        | D.Claim_next_claimed { task_id; _ } ->
          Alcotest.(check string) "claim_next claimed expected task" "task-1" task_id
        | D.Claim_next_no_unclaimed ->
          Alcotest.fail "expected claim_next_r to claim task-1"
        | D.Claim_next_error msg ->
          Alcotest.failf "claim_next_r failed: %s" msg)
    in
    Alcotest.(check (list string))
      "claim_next broadcasts Claimed <id> to message log"
      [ "Claimed task-1" ]
      (contents config ~baseline_seq);
    Alcotest.(check (list (pair string bool)))
      "claim_next broadcast uses System_record audience"
      [ "Claimed task-1", true ]
      (List.map (fun (content, audience) -> content, is_system_record audience) deliveries))
;;

let test_claim_next_auto_start_broadcasts_claim_and_start () =
  with_test_env (fun config ~baseline_seq ->
    seed config (make_task ~id:"task-1" ~status:D.Todo);
    let deliveries =
      capture_broadcast_deliveries (fun () ->
        match
          Workspace_task_schedule.claim_next_r config ~agent_name:owner ~auto_start:true ()
        with
        | D.Claim_next_claimed { task_id; _ } ->
          Alcotest.(check string) "claim_next auto_start claimed task" "task-1" task_id
        | D.Claim_next_no_unclaimed ->
          Alcotest.fail "expected claim_next_r ~auto_start:true to claim task-1"
        | D.Claim_next_error msg ->
          Alcotest.failf "claim_next_r failed: %s" msg)
    in
    Alcotest.(check (list string))
      "claim_next auto_start broadcasts Claimed then Started (newest first)"
      [ "Started task-1"; "Claimed task-1" ]
      (contents config ~baseline_seq);
    Alcotest.(check (list (pair string bool)))
      "claim_next auto_start broadcasts both use System_record audience"
      [ "Started task-1", true; "Claimed task-1", true ]
      (List.map (fun (content, audience) -> content, is_system_record audience) deliveries))
;;

let () =
  Alcotest.run
    "task transition broadcast"
    [ ( "committed transitions"
      , [ Alcotest.test_case "submit scheduling survives event log failure" `Quick
            test_submit_schedules_review_after_log_failure
        ; Alcotest.test_case "claim_next broadcasts System_record" `Quick
            test_claim_next_broadcasts_system_record
        ; Alcotest.test_case "claim_next auto_start broadcasts Claimed and Started" `Quick
            test_claim_next_auto_start_broadcasts_claim_and_start
        ; Alcotest.test_case "cancel carries its reason" `Quick
            test_cancel_broadcasts_reason
        ; Alcotest.test_case "an unclaimed cancel is terminal" `Quick
            test_cancel_of_an_unclaimed_task_is_announced_as_terminal
        ; Alcotest.test_case "a turn stopped while saving still tells of it" `Quick
            test_a_turn_stopped_while_saving_still_tells_of_it
        ; Alcotest.test_case "a change saved by a stopped turn keeps its records" `Quick
            test_a_change_saved_by_a_stopped_turn_keeps_its_records
        ; Alcotest.test_case "cancel without reason records none" `Quick
            test_cancel_without_reason_records_none
        ; Alcotest.test_case "release carries its reason" `Quick
            test_release_broadcasts_reason
        ; Alcotest.test_case "claim and start" `Quick test_claim_and_start_broadcast
        ; Alcotest.test_case "auto_start claim and idempotent in_progress retry" `Quick
            test_auto_start_claim_and_idempotent_in_progress_retry
        ; Alcotest.test_case
            "interleaved release and backlog read failure preserve current_task_id authority"
            `Quick
            test_current_task_projection_interleaved_release_and_read_failure
        ; Alcotest.test_case "submit defers to its Board post" `Quick
            test_submit_defers_to_board
        ; Alcotest.test_case "release wrapper carries its handoff reason" `Quick
            test_release_wrapper_broadcasts_its_handoff_reason
        ; Alcotest.test_case "release carries a summary-only handoff" `Quick
            test_release_broadcasts_a_summary_only_handoff
        ; Alcotest.test_case "cancel does not borrow the previous owner's note" `Quick
            test_cancel_does_not_borrow_the_previous_owners_note
        ; Alcotest.test_case "cancel stated in the summary reaches every surface" `Quick
            test_cancel_stated_in_the_summary_reaches_every_surface
        ; Alcotest.test_case "explicit reason outranks handoff context" `Quick
            test_explicit_reason_outranks_handoff_context
        ; Alcotest.test_case "verdict activity follows the committed terminal" `Quick
            test_verdict_activity_tracks_the_committed_terminal
        ; Alcotest.test_case "verdict activity carries what the evaluator read" `Quick
            test_verdict_activity_carries_what_the_evaluator_read
        ] )
    ; ( "uncommitted transitions"
      , [ Alcotest.test_case "no-op is silent" `Quick test_noop_transition_is_silent
        ; Alcotest.test_case "rejected is silent" `Quick
            test_rejected_transition_is_silent
        ; Alcotest.test_case "done_action is rejected and silent" `Quick
            test_done_action_is_rejected_and_silent
        ] )
    ]
;;
