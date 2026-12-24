(* Board-unavailable-result — keeper_world_observation_board_signal's
   [Board_unavailable] exception (and [raise_unavailable]) were removed in
   favor of an explicit [(_, board_unavailable) result] contract.

   Incident this replaces: [Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator] returning
   [Post_not_found] (a post swept from the in-memory store — permanent) was
   modeled as a transient exception. Nothing on the stimulus-intake path
   caught it, so it crashed the keeper heartbeat cycle via the generic
   handler in [keeper_heartbeat_loop.ml], the lease was requeued as
   [Cycle_crashed], and the SAME poisoned stimulus re-crashed every
   heartbeat forever.

   These tests pin:
   1. the incident's exact shape (a stimulus naming a post_id that was never
      created) does not raise, is reported as [Error unavailable] naming the
      missing post, and the stimulus-intake layer consumes it without
      crashing — stable across a second pass.
   2. a source that renders no observation still spends an admission slot,
      and a missing post does not.
   3. a queued comment keeps its own author and body after later replies.
   4. Board replay routes exact replies instead of historical participation. *)

open Alcotest
open Masc
(* These tests check how the Board routes a text, not who is declared: every
   name with the shape of a Keeper name stands for itself. *)
let every_name_declared =
  Recipient_lookup.make (fun candidate ->
    Ok
      (Result.to_option
         (Board.Agent_id.parse (Recipient_lookup.Candidate.to_string candidate))))
;;

let () = Mirage_crypto_rng_unix.use_default ()
let () = Random.self_init ()

(** Temp directory for test isolation — set before any Board.global call
    (mirrors test_board_dispatch.ml's [fresh_test_base_path]). *)
let fresh_test_base_path () =
  let dir =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-test-board-unavailable-%06x" (Random.bits ()))
  in
  Fs_compat.mkdir_p dir;
  Masc_test_deps.adopt_workspace dir;
  dir
;;

let with_eio f () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (fresh_test_base_path ());
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:every_name_declared ());
  f ()
;;

let test_meta name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
         [ "name", `String name
         ; "trace_id", `String ("trace-" ^ name)
         ])
  with
  | Ok meta -> meta
  | Error message -> Alcotest.failf "test meta failed: %s" message
;;

let poison_post_id = "nonexistent-post-poison-test"

(* A [Board_signal] stimulus naming a post_id that was never created in this
   test's isolated JSONL store — the exact shape of the reported incident
   (post swept from the store between the signal firing and the keeper
   consuming it). *)
let poison_board_signal_stimulus () : Keeper_event_queue.stimulus =
  { Keeper_event_queue.post_id = poison_post_id
  ; urgency = Keeper_event_queue.Normal
  ; arrived_at = Time_compat.now ()
  ; payload =
      Keeper_event_queue.Board_signal
        { kind = Keeper_event_queue.Post_created
        ; author = "external-author"
        ; title = "poison stimulus"
        ; content = "references a post_id that was never created"
        ; hearth = None
        ; updated_at = Some (Time_compat.now ())
        ; audience = Keeper_event_queue.Audience_discoverable
        }
  }
;;

(* (1) [pending_board_event_of_stimulus] must report the failed board read
   as [Error unavailable] — never raise — naming the missing post, the
   dominant real crash-loop cause. *)
let test_poison_stimulus_reports_permanent_error () =
  let meta = test_meta "poison-report" in
  match
    Keeper_world_observation.pending_board_event_of_stimulus ~base_path:(Env_config_core.base_path ())
      ~meta
      (poison_board_signal_stimulus ())
  with
  | Ok _ -> fail "a stimulus naming a nonexistent post must not resolve to Ok"
  | Error unavailable ->
    check
      bool
      "post_id names the missing post"
      true
      (String.equal
         unavailable.Keeper_world_observation_board_signal.post_id
         poison_post_id);
    check
      bool
      "answers that the post is missing (masc keeper-cycle-exception incident cause)"
      true
      (unavailable.Keeper_world_observation_board_signal.error
       = Board.Read_post_not_found poison_post_id)
;;

(* (1) The stimulus-intake layer is where the crash actually happened:
   [Board_signal.raise_unavailable] propagated past every catch site up to
   [keeper_heartbeat_loop.ml]'s generic exception handler, which requeued
   the lease as [Cycle_crashed] — so the SAME poisoned stimulus re-crashed
   the keeper heartbeat every cycle forever. This pins the fix: the intake
   helper must not raise, must return [], and a second pass over the same
   stimulus (simulating the next heartbeat cycle re-leasing the same
   durable stimulus) must ALSO return [] — the counterfactual for the old
   loop, which would have crashed again here instead. *)
let test_poison_stimulus_intake_does_not_crash_and_stays_dropped () =
  let meta = test_meta "poison-intake" in
  let stim = poison_board_signal_stimulus () in
  let first_pass =
    Keeper_heartbeat_stimulus_intake.pending_board_events_of_stimulus_result
      ~config:(Workspace.default_config (Env_config_core.base_path ()))
      ~meta_after_triage:meta
      stim
  in
  (match first_pass with
   | Keeper_heartbeat_stimulus_intake.Stimulus_observed events ->
     check
       int
       "first pass produces no pending_board_event (consumed, not crashed)"
       0
       (List.length events)
   | Keeper_heartbeat_stimulus_intake.Stimulus_board_unavailable _
   | Keeper_heartbeat_stimulus_intake.Stimulus_connector_retry_later _
   | Keeper_heartbeat_stimulus_intake.Stimulus_connector_missing _
   | Keeper_heartbeat_stimulus_intake.Stimulus_owner_mention_withdrawn _
   | Keeper_heartbeat_stimulus_intake.Stimulus_owner_mention_cable_unread _
   | Keeper_heartbeat_stimulus_intake.Stimulus_ask_retry_later _
   | Keeper_heartbeat_stimulus_intake.Stimulus_ask_missing _
   | Keeper_heartbeat_stimulus_intake.Stimulus_fork_unavailable _
   | Keeper_heartbeat_stimulus_intake.Stimulus_invalid_verdict _
   | Keeper_heartbeat_stimulus_intake.Stimulus_completion_rejection_obsolete
   | Keeper_heartbeat_stimulus_intake.Stimulus_completion_rejection_retry_later _
   | Keeper_heartbeat_stimulus_intake.Stimulus_ask_not_answered _ ->
     fail "Board source reported another source's read failure");
  let second_pass =
    Keeper_heartbeat_stimulus_intake.pending_board_events_of_stimulus_result
      ~config:(Workspace.default_config (Env_config_core.base_path ()))
      ~meta_after_triage:meta
      stim
  in
  match second_pass with
  | Keeper_heartbeat_stimulus_intake.Stimulus_observed events ->
    check
      int
      "second pass over the same stimulus stays empty (no crash-loop resurgence)"
      0
      (List.length events)
  | Keeper_heartbeat_stimulus_intake.Stimulus_board_unavailable _
   | Keeper_heartbeat_stimulus_intake.Stimulus_connector_retry_later _
   | Keeper_heartbeat_stimulus_intake.Stimulus_connector_missing _
   | Keeper_heartbeat_stimulus_intake.Stimulus_owner_mention_withdrawn _
   | Keeper_heartbeat_stimulus_intake.Stimulus_owner_mention_cable_unread _
   | Keeper_heartbeat_stimulus_intake.Stimulus_ask_retry_later _
   | Keeper_heartbeat_stimulus_intake.Stimulus_ask_missing _
   | Keeper_heartbeat_stimulus_intake.Stimulus_fork_unavailable _
   | Keeper_heartbeat_stimulus_intake.Stimulus_invalid_verdict _
   | Keeper_heartbeat_stimulus_intake.Stimulus_completion_rejection_obsolete
   | Keeper_heartbeat_stimulus_intake.Stimulus_completion_rejection_retry_later _
   | Keeper_heartbeat_stimulus_intake.Stimulus_ask_not_answered _ ->
    fail "Board source reported another source's read failure"
;;

let test_poison_durable_source_is_retired_during_intake () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run
  @@ fun sw ->
  let base_path = fresh_test_base_path () in
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:every_name_declared ());
  Keeper_registry.For_testing.clear ();
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.clear ())
  @@ fun () ->
  let meta = test_meta "poison-durable" in
  let config = Workspace.default_config base_path in
  let ctx : _ Keeper_types_profile.context =
    { config
    ; agent_name = "board-unavailable-test"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  ignore (Keeper_registry.For_testing.register ~base_path meta.name meta);
  let stimulus = poison_board_signal_stimulus () in
  (match
     Keeper_registry_event_queue.enqueue_durable_result
       ~base_path
       meta.name
       stimulus
   with
   | Ok () -> ()
   | Error message -> failf "failed to seed durable poison: %s" message);
  let intake =
    Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx
      ~meta_after_triage:meta
      ~pending_board_events:[]
  in
  check int "no empty source is offered to a provider turn" 0
    (Keeper_heartbeat_source_batch.count intake.source_batch);
  check int "no fabricated Board observation is returned" 0
    (List.length intake.pending_board_events);
  check bool "permanent retirement is not an intake error" true
    (Option.is_none intake.event_queue_intake_error);
  let queued =
    match Keeper_registry_event_queue.snapshot_result ~base_path meta.name with
    | Ok queue -> queue
    | Error message -> failf "failed to reload durable queue: %s" message
  in
  check int "the permanently unavailable durable source is acknowledged" 0
    (Keeper_event_queue.length queued)
;;

(* Actual Board and durable queue stores. The configured admission limit bounds
   the sources carried by one turn; these cases do not run a provider or claim
   that a full Keeper turn completed. *)
let with_intake_sources ?(installation = fun ~base_path:_ ~keeper_name:_ run -> run ()) ~max_events f =
  Masc_test_deps.with_file_owned_values
    [ ( Env_config_keeper.KeeperAdmissionBounds.max_events_env_key
      , string_of_int max_events )
    ]
  @@ fun () ->
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run
  @@ fun sw ->
  let base_path = fresh_test_base_path () in
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:every_name_declared ());
  Keeper_registry.For_testing.clear ();
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.clear ())
  @@ fun () ->
  let meta = test_meta "intake-sources" in
  let config = Workspace.default_config base_path in
  let ctx : _ Keeper_types_profile.context =
    { config
    ; agent_name = "board-unavailable-test"
    ; sw
    ; clock = Eio.Stdenv.clock env
    ; proc_mgr = None
    ; net = None
    ; publication_recovery_provider =
        Masc_test_deps.non_runtime_publication_recovery_provider
    }
  in
  ignore (Keeper_registry.For_testing.register ~base_path meta.name meta);
  let create_source label =
    match
      Board_dispatch.create_post ~author:"external-author" ~content:label
        ~post_kind:Board.Human_post ~visibility:Board.Internal ()
    with
    | Ok post -> Board.Post_id.to_string post.id
    | Error error -> failf "failed to create Board source: %s" (Board.Post_publication_failure.to_string error)
  in
  let seed stimulus =
    match Keeper_registry_event_queue.enqueue_durable_result ~base_path meta.name stimulus with
    | Ok () -> ()
    | Error message -> failf "failed to seed durable stimulus: %s" message
  in
  let seed_board label =
    let post_id = create_source label in
    seed { (poison_board_signal_stimulus ()) with post_id };
    post_id
  in
  let intake () =
    Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
      ~ctx ~meta_after_triage:meta ~pending_board_events:[]
  in
  let pending () =
    match Keeper_registry_event_queue.pending_selections_result ~base_path meta.name with
    | Ok selections -> selections
    | Error message -> failf "failed to reload durable selections: %s" message
  in
  installation ~base_path ~keeper_name:meta.name @@ fun () ->
  f ~seed ~seed_board ~intake ~pending
;;

let admitted_ids intake =
  Keeper_heartbeat_source_batch.stimuli intake.Keeper_heartbeat_stimulus_intake.source_batch
  |> List.map (fun (stimulus : Keeper_event_queue.stimulus) -> stimulus.post_id)
;;

let test_empty_observation_source_still_spends_an_admission_slot () =
  with_intake_sources ~max_events:1 @@ fun ~seed ~seed_board ~intake ~pending:_ ->
  let bootstrap =
    { (poison_board_signal_stimulus ()) with
      post_id = "bootstrap-limit"; payload = Keeper_event_queue.Bootstrap }
  in
  seed bootstrap;
  let (_ : string) = seed_board "must not join the Bootstrap turn at limit1" in
  let selected = intake () in
  check (list string) "Bootstrap is admitted despite producing no Board observation"
    [ bootstrap.post_id ] (admitted_ids selected);
  check int "the later source was not rendered" 0 (List.length selected.pending_board_events)
;;

(* An installation with people, where a Member owns the Keeper of these cases. *)
let owned_by_a_person ~base_path ~keeper_name run =
  Masc_test_rbac_fixture.with_fixture ~base_path (fun people ->
    Masc_test_rbac_fixture.create_person_keeper people ~owner:people.worker_user_id
      ~keeper_id:"reviewer" ~engine_name:keeper_name;
    run ())
;;

(* The turn's admission refuses a batch with one row that opens no turn on the
   owner's Runtime, and a refused turn acknowledges nothing. Beside a post for
   everybody the owner's patch would wait for good. *)
let test_a_board_row_does_not_hold_a_persons_patch_back () =
  let patch_row =
    { (poison_board_signal_stimulus ()) with
      post_id = "patch-row"
    ; payload =
        Keeper_event_queue.Patchbay_event
          { pe_event_id = "event-1"
          ; pe_sentence = "Task task-1 was submitted for verification by ana."
          ; pe_operator_summary = None
          ; pe_outcome = None
          ; pe_receiver_admitted = true
          ; pe_cue = None
          }
    }
  in
  let opens_a_turn rows =
    let payloads =
      List.map (fun (stimulus : Keeper_event_queue.stimulus) -> stimulus.payload) rows
    in
    Result.is_ok
      (Keeper_agent_run.resolve_turn_walk_owner ~keeper_name:"intake-sources"
         ~turn_kind:Turn_record.Autonomous
         ~wake_reason:(Some (Keeper_registry.Woken payloads))
         ~person_caller:None
         ~chat_writer:(lazy Slack_turn_admission_laws.Not_slack))
  in
  let rows_of intake =
    Keeper_heartbeat_source_batch.stimuli intake.Keeper_heartbeat_stimulus_intake.source_batch
  in
  (with_intake_sources ~max_events:8 @@ fun ~seed ~seed_board ~intake ~pending:_ ->
   let post = seed_board "lunch is at noon" in
   seed patch_row;
   let selected = intake () in
   check (list string) "an operator's Keeper takes both in one turn"
     [ post; patch_row.post_id ] (admitted_ids selected);
   check bool "and the turn is admitted" true (opens_a_turn (rows_of selected)));
  with_intake_sources ~installation:owned_by_a_person ~max_events:8
  @@ fun ~seed ~seed_board ~intake ~pending ->
  let (_ : string) = seed_board "lunch is at noon" in
  seed patch_row;
  let selected = intake () in
  check (list string) "a person's Keeper takes the patch's row alone"
    [ patch_row.post_id ] (admitted_ids selected);
  check bool "and the turn is admitted" true (opens_a_turn (rows_of selected));
  check bool "with the post in it the turn is refused" false
    (opens_a_turn
       (List.map
          (fun (row : Keeper_event_queue_state.pending_selection) -> row.source)
          (pending ())));
  check int "the post stays in the queue" 2 (List.length (pending ()))
;;

let test_a_board_post_is_not_sent_to_a_persons_keeper () =
  let keeper = test_meta "intake-sources" in
  let everybody_and_by_name seed_board =
    let signal : Board_dispatch.board_signal =
      { kind = Board_dispatch.Board_post_created
      ; post_id = seed_board "lunch is at noon"
      ; author = "external-author"
      ; title = ""
      ; content = "lunch is at noon"
      ; hearth = None
      ; updated_at = None
      }
    in
    List.map
      (fun audience ->
         match Keeper_board_audience.route_for_keeper ~audience ~meta:keeper ~signal with
         | Keeper_world_observation_board_signal.Available (Keeper_board_audience.Deliver _) ->
           "deliver"
         | Keeper_world_observation_board_signal.Available
             Keeper_board_audience.Judge_discoverable -> "judge"
         | Keeper_world_observation_board_signal.Available Keeper_board_audience.Ignore ->
           "ignore"
         | Keeper_world_observation_board_signal.Unavailable _ -> "unavailable")
      [ Keeper_board_audience.Broadcast
      ; Keeper_board_audience.Targets
          (Option.to_list (Keeper_identity.Keeper_id.of_string keeper.name))
      ]
  in
  (with_intake_sources ~max_events:8 @@ fun ~seed:_ ~seed_board ~intake:_ ~pending:_ ->
   check (list string) "an operator's Keeper gets both" [ "deliver"; "deliver" ]
     (everybody_and_by_name seed_board));
  with_intake_sources ~installation:owned_by_a_person ~max_events:8
  @@ fun ~seed:_ ~seed_board ~intake:_ ~pending:_ ->
  check (list string) "a person's Keeper gets neither" [ "ignore"; "ignore" ]
    (everybody_and_by_name seed_board)
;;

let test_permanent_absence_does_not_spend_an_admission_slot () =
  with_intake_sources ~max_events:1 @@ fun ~seed ~seed_board ~intake ~pending ->
  seed (poison_board_signal_stimulus ());
  let readable = seed_board "readable source after permanently absent post" in
  let selected = intake () in
  check (list string) "a retired poison does not block a readable source"
    [ readable ] (admitted_ids selected);
  check int "only permanent absence is ACKed during intake" 1 (List.length (pending ()))
;;

let test_unavailable_posts_source_retains_the_exact_durable_selection () =
  with_intake_sources ~max_events:1 @@ fun ~seed:_ ~seed_board ~intake ~pending ->
  let post_id = seed_board "retain this queued source" in
  let original = match pending () with
    | [selection] -> selection | _ -> fail "expected one queued Board source" in
  let store = Board.global () in
  let posts = Board.persist_path store in
  let held = posts ^ ".test-held" in
  Unix.rename posts held;
  Fun.protect ~finally:(fun () -> if Sys.file_exists held then Unix.rename held posts)
  @@ fun () ->
  (match Masc_board_handlers.Board_votes_json.load_persisted_posts store with
   | Error _ -> () | Ok _ -> fail "missing posts source was admitted");
  (match Board_dispatch.read_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Ok _ -> () | Error error -> fail (Board.show_board_read_error error));
  let selected = intake () in
  check (list string) "an unavailable source is not admitted" [] (admitted_ids selected);
  (match selected.event_queue_intake_error with
   | Some (Keeper_heartbeat_stimulus_intake.Board_unavailable
       { error = Board.Read_source_unavailable _; _ } as error) ->
     check bool "an unavailable source is not a crashed cycle" false
       (Keeper_heartbeat_stimulus_intake.event_queue_intake_error_counts_as_cycle_failure error)
   | _ -> fail "unavailable posts source lost its typed retention reason");
  (match pending () with
   | [selection] ->
     check bool "the exact queued selection was not acknowledged" true
       (Keeper_event_queue_state.same_entry original selection)
   | _ -> fail "the unavailable source did not stay queued");
  Unix.rename held posts;
  (match Masc_board_handlers.Board_votes_json.load_persisted_posts store with
   | Ok _ -> () | Error (_, error) -> fail (Printexc.to_string error));
  let recovered = intake () in
  check (list string) "the retained source is admitted after recovery" [post_id]
    (admitted_ids recovered);
  (match pending () with
   | [selection] ->
     check bool "recovery keeps the same queued selection" true
       (Keeper_event_queue_state.same_entry original selection)
   | _ -> fail "source selection changed during recovery")
;;

let rejection_ok = function Ok value -> value | Error detail -> fail detail

let rejection_workspace_ok = function
  | Ok value -> value
  | Error error -> fail (Masc_domain.masc_error_to_string error)

let prepare_intake_rejection () =
  let config = Workspace.default_config (Env_config_core.base_path ()) in
  let producer = "intake-sources" in
  let verification_id = "vrf-intake-original" in
  let reason = "submitted evidence does not prove the requested result" in
  let authority = Masc_domain.System_llm_agent {agent_run_id="intake-verifier"} in
  ignore (Workspace.init config ~agent_name:(Some producer));
  ignore (Workspace.add_task config ~title:"repair rejected work" ~priority:1
    ~description:"exercise the durable rejection consumer boundary");
  let backlog = rejection_ok (Workspace_backlog.read_backlog_r config) in
  let task_id = match backlog.tasks with
    | [task] -> task.Masc_domain.id
    | [] | _ :: _ :: _ -> fail "expected one Task" in
  let tasks = List.map (fun (task : Masc_domain.task) ->
    {task with task_status=Masc_domain.AwaitingVerification
      {assignee=producer; started_at="2026-10-23T00:00:00Z";
       submitted_at=Masc_domain.now_iso (); verification_id}}) backlog.tasks in
  Workspace.write_backlog config {backlog with tasks};
  ignore (rejection_workspace_ok (Workspace.commit_verdict_r config ~authority
    ~verdict:(Masc_domain.Verdict_rejected { reason; flaws = None }) ~task_id ~verification_id ()));
  let rejection : Keeper_event_queue.completion_authority_rejection =
    {car_task_id=task_id; car_verification_id=verification_id;
     car_reason=reason; car_authority=authority} in
  let stimulus =
    { (poison_board_signal_stimulus ()) with
      post_id=Keeper_event_queue.completion_authority_rejection_post_id rejection;
      payload=Keeper_event_queue.Completion_authority_rejected rejection } in
  config, task_id, verification_id, stimulus
;;

let acknowledge_rejection config ~task_id ~verification_id =
  let module Outbox = Workspace_task_rejection_outbox in
  match rejection_ok (Outbox.pending config) with
  | [item] when item.task_id = task_id && item.verification_id = verification_id ->
    check bool "acknowledge exact observation" true
      (rejection_ok (Outbox.acknowledge config ~item ~delivery:Queued) = Acknowledged)
  | _ -> fail "expected one pending rejection"
;;

let test_delivered_rejection_remains_current_at_intake () =
  with_intake_sources ~max_events:1 @@ fun ~seed ~seed_board:_ ~intake ~pending ->
  let config,task_id,verification_id,stimulus = prepare_intake_rejection () in
  seed stimulus;
  acknowledge_rejection config ~task_id ~verification_id;
  let selected = intake () in
  check (list string) "delivery ACK retains current consumer authority"
    [stimulus.post_id] (admitted_ids selected);
  check int "current rejection is projected" 1 (List.length selected.pending_board_events);
  check int "current rejection carries its turn trigger" 1 (List.length selected.event_queue_triggers);
  check int "admission leaves the exact queue source for turn settlement" 1 (List.length (pending ()))
;;

let test_superseded_rejection_is_retired_before_projection () =
  with_intake_sources ~max_events:1 @@ fun ~seed ~seed_board ~intake ~pending ->
  let config,task_id,_verification_id,stimulus = prepare_intake_rejection () in
  seed stimulus;
  ignore (rejection_workspace_ok (Workspace.transition_task_r config
    ~agent_name:"intake-sources" ~task_id ~action:Masc_domain.Submit_for_verification
    ~prepare_verification_request:(fun ~task ~assignee ~verification_id ~claim:_ ->
      Verification.create_request ~base_path:config.base_path ~request_id:verification_id
        ~task_id:task.Masc_domain.id ~output:(`Assoc []) ~criteria:[] ~worker:assignee ()
      |> Result.map (fun _ -> ()))
    ~notes:"note:repaired the evidence and resubmitted" ()));
  let before = rejection_ok (Workspace_backlog.read_backlog_r config) in
  let readable = seed_board "independent work after superseded rejection" in
  let selected = intake () in
  check (list string) "obsolete rejection spends no admission slot" [readable] (admitted_ids selected);
  check int "obsolete rejection has no turn trigger" 0 (List.length selected.event_queue_triggers);
  check int "only independent work remains queued" 1 (List.length (pending ()));
  let after = rejection_ok (Workspace_backlog.read_backlog_r config) in
  check bool "stale queue ACK cannot change the newer submission" true (before=after)
;;

(* The producer gives the rejected Task back and takes it again before it
   reads the rejection. The release answered it, so the queued row goes
   although the same producer has the Task in progress. *)
let test_rejection_of_a_released_and_retaken_task_is_retired () =
  with_intake_sources ~max_events:1 @@ fun ~seed ~seed_board ~intake ~pending ->
  let config,task_id,_verification_id,stimulus = prepare_intake_rejection () in
  seed stimulus;
  List.iter (fun action ->
    ignore (rejection_workspace_ok (Workspace.transition_task_r config
      ~agent_name:"intake-sources" ~task_id ~action ())))
    [ Masc_domain.Release; Masc_domain.Claim; Masc_domain.Start ];
  let readable = seed_board "independent work after a released rejection" in
  let selected = intake () in
  check (list string) "the answered rejection spends no admission slot" [readable]
    (admitted_ids selected);
  check bool "the answered rejection is no intake error" true
    (Option.is_none selected.event_queue_intake_error);
  check int "only independent work remains queued" 1 (List.length (pending ()))
;;

let test_missing_or_malformed_delivered_evidence_preserves_active_rejection () =
  List.iter (fun malformed ->
    with_intake_sources ~max_events:1 @@ fun ~seed ~seed_board ~intake ~pending ->
    let config,task_id,verification_id,stimulus = prepare_intake_rejection () in
    seed stimulus;
    acknowledge_rejection config ~task_id ~verification_id;
    let path = Workspace_backlog.backlog_path config in
    let fields = Yojson.Safe.from_file path |> Yojson.Safe.Util.to_assoc
      |> List.remove_assoc "delivered_completion_rejections" in
    let document = `Assoc (if malformed then ("delivered_completion_rejections",`Null)::fields else fields) in
    Yojson.Safe.to_file path document;
    let before = In_channel.with_open_text path In_channel.input_all in
    let readable = seed_board "independent source after uncertain old rejection" in
    let selected = intake () in
    check (list string) "uncertain rejection grants no admission but allows independent work"
      [readable] (admitted_ids selected);
    check int "uncertain rejection has no trigger" 0 (List.length selected.event_queue_triggers);
    check int "old A and independent source both remain queued" 2 (List.length (pending ()));
    check string "missing or corrupt evidence never rewrites authority" before
      (In_channel.with_open_text path In_channel.input_all);
    match selected.event_queue_intake_error with
    | Some (Keeper_heartbeat_stimulus_intake.Completion_rejection_read_failed _ as error) ->
      check bool "uncertain evidence is typed retry, not cycle failure" false
        (Keeper_heartbeat_stimulus_intake.event_queue_intake_error_counts_as_cycle_failure error)
    | None | Some _ -> fail "uncertain old rejection lost its retry outcome") [false;true]
;;

let test_invalid_time_at_intake () =
  with_intake_sources ~max_events:1 @@ fun ~seed ~seed_board:_ ~intake ~pending ->
  let occurrence_id = "bad-schedule" in
  let wake : Keeper_event_queue.stimulus =
    { post_id=occurrence_id; urgency=Immediate; arrived_at=1.
    ; payload=Schedule_due { occurrence_id; schedule_instance_id="instance"
        ; schedule_id="clock"; due_at=Float.infinity; title=None; message="bad"
        ; payload_digest="digest"; result_delivery=None } }
  in
  seed wake;
  seed { wake with post_id="bad-arrival"; arrived_at=Float.nan; payload=Bootstrap };
  seed { wake with post_id="ready"; arrived_at=3.; payload=Bootstrap };
  let before = pending () in
  let selected = intake () in
  check (list string) "bad clocks cannot fill the only slot" ["ready"] (admitted_ids selected);
  check int "all three sources retained" 3 (List.length before);
  check int "observation does not spend these entries" 0 (Stdlib.compare before (pending ()))
;;

let test_legacy_outcome_intake () =
  with_intake_sources ~max_events:1 @@ fun ~seed ~seed_board:_ ~intake ~pending ->
  let outcome task producer arrived_at =
    let row : Keeper_event_queue.task_outcome =
      { to_task_id=task; to_verification_id="approval-" ^ task; to_producer=producer
      ; to_authority=Masc_domain.Human_operator {operator_id="judge"} } in
    { Keeper_event_queue.post_id=Keeper_event_queue.task_outcome_post_id row
    ; payload=Keeper_event_queue.Task_outcome row; urgency=Immediate; arrived_at }
  in
  let legacy = outcome "task-legacy" " intake-sources " 1. in
  let transferred = outcome "task-elsewhere" "original-producer" 2. in
  seed legacy;
  seed transferred;
  let selected = intake () in
  check (list string) "only the canonical source enters the turn"
    [transferred.post_id] (admitted_ids selected);
  check int "one observation" 1 (List.length selected.pending_board_events);
  check bool "the original padded source stays pending" true
    (List.exists (fun (s : Keeper_event_queue_state.pending_selection) -> s.source = legacy) (pending ()));
  match selected.event_queue_intake_error with
  | Some (Keeper_heartbeat_stimulus_intake.Invalid_verdict _ as error) ->
    check bool "producer ambiguity does not crash the cycle" false
      (Keeper_heartbeat_stimulus_intake.event_queue_intake_error_counts_as_cycle_failure error)
  | None | Some _ -> fail "missing old producer conflict"
;;

let test_unread_rejection_authority_retains_source_and_allows_siblings () =
  with_intake_sources ~max_events:1 @@ fun ~seed ~seed_board ~intake ~pending ->
  let config,_task_id,_verification_id,stimulus = prepare_intake_rejection () in
  seed stimulus;
  let readable = seed_board "independent work after unread rejection authority" in
  let path = Workspace_backlog.backlog_path config in
  let corrupt = "not an authoritative backlog\n" in
  Out_channel.with_open_text path (fun out -> output_string out corrupt);
  let selected = intake () in
  check (list string) "unread authority does not block independent sources" [readable] (admitted_ids selected);
  check int "unread rejection is not projected" 1 (List.length selected.pending_board_events);
  check int "unread rejection adds no trigger" 0 (List.length selected.event_queue_triggers);
  check int "both exact queue sources remain pending" 2 (List.length (pending ()));
  check string "unread primary bytes are preserved" corrupt (In_channel.with_open_text path In_channel.input_all);
  match selected.event_queue_intake_error with
  | Some (Keeper_heartbeat_stimulus_intake.Completion_rejection_read_failed _ as error) ->
    check bool "authority read failure is retry, not a crashed cycle" false
      (Keeper_heartbeat_stimulus_intake.event_queue_intake_error_counts_as_cycle_failure error)
  | None | Some (Keeper_heartbeat_stimulus_intake.Pending_selection_failed _
      | Keeper_heartbeat_stimulus_intake.Board_unavailable _
      | Keeper_heartbeat_stimulus_intake.Connector_read_failed _
      | Keeper_heartbeat_stimulus_intake.Connector_item_missing _
      | Keeper_heartbeat_stimulus_intake.Owner_mention_cable_unread _
      | Keeper_heartbeat_stimulus_intake.Ask_read_failed _
      | Keeper_heartbeat_stimulus_intake.Invalid_verdict _
      | Keeper_heartbeat_stimulus_intake.Fork_result_unavailable _) ->
    fail "unread canonical authority lost its typed retry outcome"
;;

(* Comments are ordered by [created_at], and by random id when two share it,
   so each post and comment lands strictly after the one before to keep the
   thread in the order this test writes it. *)
let write_spacing_seconds = 0.01

let create_thread ~title content =
  Unix.sleepf write_spacing_seconds;
  match
    Board_dispatch.create_post
      ~author:"external-author"
      ~content
      ~title
      ~post_kind:Board.Human_post
      ()
  with
  | Ok post -> Board.Post_id.to_string post.id
  | Error error -> failf "post: %s" (Board.Post_publication_failure.to_string error)
;;

let add_comment ~post_id ~author content =
  Unix.sleepf write_spacing_seconds;
  match Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author ~content () with
  | Ok comment -> Board.Comment_id.to_string comment.id
  | Error error -> failf "comment: %s" (Board.show_board_error error)
;;

let comment_event ~meta ~post_id ~comment_id ~author content =
  let stimulus : Keeper_event_queue.stimulus =
    { Keeper_event_queue.post_id
    ; urgency = Keeper_event_queue.Normal
    ; arrived_at = Time_compat.now ()
    ; payload =
        Keeper_event_queue.Board_signal
          { kind = Keeper_event_queue.Comment_added { comment_id; parent_id = None }
          ; author
          ; title = "thread"
          ; content
          ; hearth = None
          ; updated_at = Some (Time_compat.now ())
          ; audience = Keeper_event_queue.Audience_thread_participants
          }
    }
  in
  match Keeper_world_observation.pending_board_event_of_stimulus ~base_path:(Env_config_core.base_path ()) ~meta stimulus with
  | Error unavailable ->
    failf
      "comment event read failed: %s"
      (Keeper_world_observation_board_signal.unavailable_to_string unavailable)
  | Ok None -> fail "a comment stimulus produced no event"
  | Ok (Some event) -> event
;;

let test_queued_comment_keeps_its_author_and_body () =
  let meta = test_meta "queued-reader" in
  let post_id = create_thread ~title:"thread" "thread topic" in
  ignore (add_comment ~post_id ~author:meta.name "earlier participation" : string);
  let first = add_comment ~post_id ~author:"first-author" "first reply" in
  ignore (add_comment ~post_id ~author:"later-author" "later reply" : string);
  let event = comment_event ~meta ~post_id ~comment_id:first ~author:"first-author" "first reply" in
  check (option string) "queued author" (Some "first-author") event.latest_external_author;
  check (option string) "queued body" (Some "first reply") event.latest_external_preview
;;

let test_board_replay_routes_exact_replies () =
  let base_path = Env_config_core.base_path () in
  let poster = test_meta "reply-poster" in
  let parent_author = test_meta "reply-parent" in
  let bystander = test_meta "reply-bystander" in
  Keeper_registry.For_testing.clear ();
  Fun.protect ~finally:(fun () -> Keeper_registry.For_testing.clear ())
  @@ fun () ->
  let post_id =
    match Board_dispatch.create_post ~author:poster.name ~content:"thread topic"
            ~title:"thread" ~post_kind:Board.Human_post () with
    | Ok post -> Board.Post_id.to_string post.id
    | Error error -> fail (Board.Post_publication_failure.to_string error)
  in
  let parent_id = add_comment ~post_id ~author:parent_author.name "parent comment" in
  ignore (add_comment ~post_id ~author:bystander.name "past participation" : string);
  let metas = [poster; parent_author; bystander] in
  List.iter (fun (meta : Keeper_meta_contract.keeper_meta) ->
    ignore (Keeper_registry.For_testing.register ~base_path meta.name meta);
    ignore (Keeper_world_observation.collect_board_events ~base_path ~meta)) metas;
  let collect (meta : Keeper_meta_contract.keeper_meta) =
    let snapshot () =
      match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name:meta.name with
      | Ok queue -> Keeper_event_queue.to_list queue | Error detail -> fail detail in
    let before = snapshot () in
    let events, _, _ = Keeper_world_observation.collect_board_events ~base_path ~meta in
    check int "live replay uses durable queue, not ephemeral events" 0 (List.length events);
    snapshot ()
    |> List.filter (fun source ->
         not (List.exists (Keeper_event_queue.stimulus_identity_equal source) before))
    |> List.filter_map (fun source ->
         match Keeper_world_observation.pending_board_event_of_stimulus ~base_path ~meta source with
         | Ok event -> event
         | Error unavailable -> fail (Keeper_world_observation_board_signal.unavailable_to_string unavailable))
  in
  ignore (add_comment ~post_id ~author:"external" "top-level comment" : string);
  check int "post author receives top-level reply on own post" 1 (List.length (collect poster));
  check int "past parent author does not receive unrelated reply" 0 (List.length (collect parent_author));
  check int "past participant does not receive unrelated reply" 0 (List.length (collect bystander));
  Unix.sleepf write_spacing_seconds;
  (match Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~parent_id ~author:"external"
           ~content:"direct answer" () with
   | Ok _ -> () | Error error -> fail (Board.show_board_error error));
  List.iter (fun meta ->
    match collect meta with
    | [event] ->
      check (option string) "actual nested reply body" (Some "direct answer")
        event.Keeper_world_observation.latest_external_preview;
      check bool "comment event" true (match event.event_kind with Board_comment_added _ -> true | _ -> false)
    | events -> failf "expected one direct reply, got %d" (List.length events))
    [poster; parent_author];
  check int "unrelated participant still excluded" 0 (List.length (collect bystander));
  List.iter (fun meta -> check int "next tick has no repeated reply" 0
    (List.length (collect meta))) metas;
  ignore (add_comment ~post_id ~author:"external" "@reply-bystander explicit answer" : string);
  check int "explicit comment mention replays without prior-parent match" 1
    (List.length (collect bystander));
  check int "explicit audience does not turn into post-author delivery" 0
    (List.length (collect poster));
  Unix.sleepf write_spacing_seconds;
  (match Board_dispatch.update_post ~post_id ~editor:poster.name
           ~content:"@reply-bystander mention added by editing" () with
   | Ok _ -> () | Error error -> fail (Board.show_board_error error));
  check int "mention added by editing an old post replays" 1
    (List.length (collect bystander));
  ignore (add_comment ~post_id ~author:"external" "unrelated later comment" : string);
  check int "later comment does not repeat inherited post mention" 0
    (List.length (collect bystander))
;;

let test_missing_parent_comment_does_not_abort_later_comment_replay () =
  let base_path = Env_config_core.base_path () in
  let parent_author = test_meta "replay-parent-survivor" in
  Keeper_registry.For_testing.clear ();
  Fun.protect ~finally:(fun () -> Keeper_registry.For_testing.clear ())
  @@ fun () ->
  let post_id =
    match Board_dispatch.create_post ~author:"external-poster" ~content:"thread topic"
            ~title:"thread" ~post_kind:Board.Human_post () with
    | Ok post -> Board.Post_id.to_string post.id
    | Error error -> fail (Board.Post_publication_failure.to_string error)
  in
  let parent_id = add_comment ~post_id ~author:parent_author.name "keeper parent comment" in
  ignore (Keeper_registry.For_testing.register ~base_path parent_author.name parent_author);
  ignore (Keeper_world_observation.collect_board_events ~base_path ~meta:parent_author);
  (* A reply is written under a live comment of its post; it loses that parent
     when the parent's TTL runs out and the sweep removes the row. *)
  let expired_parent_id = add_comment ~post_id ~author:"external" "comment that expires" in
  Unix.sleepf write_spacing_seconds;
  (match Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~parent_id:expired_parent_id
           ~author:"external" ~content:"reply to expired comment" () with
   | Ok _ -> () | Error error -> fail (Board.show_board_error error));
  let store : Board.store = Board_dispatch.backend () in
  let expired_parent = Hashtbl.find store.comments expired_parent_id in
  Hashtbl.replace store.comments expired_parent_id { expired_parent with expires_at = 1.0 };
  let _, swept_comments = Board.sweep store in
  check int "the sweep removed the expired parent" 1 swept_comments;
  Unix.sleepf write_spacing_seconds;
  (match Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~parent_id
           ~author:"external" ~content:"reply after expired-parent sibling" () with
   | Ok _ -> () | Error error -> fail (Board.show_board_error error));
  let events, _, _ =
    Keeper_world_observation.collect_board_events ~base_path ~meta:parent_author
  in
  check int "live replay uses durable queue" 0 (List.length events);
  let queued =
    match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name:parent_author.name with
    | Ok queue -> Keeper_event_queue.to_list queue
    | Error detail -> fail detail
  in
  check int "later reply on the same post still replays after expired-parent sibling"
    1 (List.length queued)
;;

let test_unavailable_posts_source_retains_both_cursor_states () =
  let base_path = Env_config_core.base_path () in
  let existing = test_meta "catchup-source" and fresh = test_meta "fresh-source" in
  ignore (Keeper_registry.For_testing.register ~base_path existing.name existing);
  ignore (Keeper_registry.For_testing.register ~base_path fresh.name fresh);
  Fun.protect ~finally:(fun () ->
    Keeper_registry.For_testing.unregister ~base_path existing.name;
    Keeper_registry.For_testing.unregister ~base_path fresh.name)
  @@ fun () ->
  ignore (create_thread ~title:"baseline" "before cursor" : string);
  ignore (Keeper_world_observation.collect_board_events ~base_path ~meta:existing);
  let before = Keeper_registry.get_board_cursor ~base_path existing.name in
  let fresh_before = Keeper_registry.get_board_cursor ~base_path fresh.name in
  check bool "the new keeper has no initialized cursor" true (fresh_before = (0.0, None));
  ignore (create_thread ~title:"addressed" "@catchup-source preserve this" : string);
  let store = Board.global () in
  let posts = Board.persist_path store in
  let held = posts ^ ".test-held" in
  Unix.rename posts held;
  Fun.protect ~finally:(fun () -> if Sys.file_exists held then Unix.rename held posts)
  @@ fun () ->
  (match Masc_board_handlers.Board_votes_json.load_persisted_posts store with
   | Error _ -> () | Ok _ -> fail "missing posts source was admitted");
  ignore (Keeper_world_observation.collect_board_events ~base_path ~meta:existing);
  ignore (Keeper_world_observation.collect_board_events ~base_path ~meta:fresh);
  check bool "existing cursor remains at the last readable position" true
    (before = Keeper_registry.get_board_cursor ~base_path existing.name);
  check bool "a first cursor is not initialized from unavailable data" true
    (fresh_before = Keeper_registry.get_board_cursor ~base_path fresh.name);
  Unix.rename held posts;
  (match Masc_board_handlers.Board_votes_json.load_persisted_posts store with
   | Ok _ -> () | Error (_, error) -> fail (Printexc.to_string error));
  ignore (Keeper_world_observation.collect_board_events ~base_path ~meta:existing);
  let queue = match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name:existing.name with
    | Ok queue -> queue | Error detail -> fail detail in
  check int "recovery admits the addressed event once" 1 (Keeper_event_queue.length queue);
  check bool "recovery advances the existing cursor" true
    (before <> Keeper_registry.get_board_cursor ~base_path existing.name)
;;

let test_catchup_storage_failure_retains_cursor () =
  let base_path = Env_config_core.base_path () in
  let meta = test_meta "catchup-storage" in
  ignore (Keeper_registry.For_testing.register ~base_path meta.name meta);
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path meta.name)
  @@ fun () ->
  ignore (create_thread ~title:"baseline" "before cursor" : string);
  ignore (Keeper_world_observation.collect_board_events ~base_path ~meta);
  let before = Keeper_registry.get_board_cursor ~base_path meta.name in
  ignore (create_thread ~title:"addressed" "@catchup-storage preserve this" : string);
  let path = Filename.concat
      (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) meta.name)
      Keeper_event_queue_schema.snapshot_filename in
  Fs_compat.mkdir_p (Filename.dirname path);
  Unix.mkdir path 0o700;
  Fun.protect ~finally:(fun () -> if Sys.file_exists path && Sys.is_directory path then Unix.rmdir path)
    (fun () ->
      ignore (Keeper_world_observation.collect_board_events ~base_path ~meta);
      check bool "failed admission did not advance cursor" true
        (before = Keeper_registry.get_board_cursor ~base_path meta.name));
  ignore (Keeper_world_observation.collect_board_events ~base_path ~meta);
  let queue = match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name:meta.name with
    | Ok queue -> queue | Error detail -> fail detail in
  check int "retry durably admits the missed event" 1 (Keeper_event_queue.length queue);
  check bool "successful admission advances cursor" true
    (before <> Keeper_registry.get_board_cursor ~base_path meta.name)
;;

(* [`Reply] queues a comment with a parent, [`Top_level] one without: the
   parent survives the queue as [Some id] and its absence as [None], so both
   sides of the optional field make the same round trip. *)
let accepted_comment_identity_survives_queue_projection ~shape () =
  let module Signal = Keeper_world_observation_board_signal in
  let post_id = create_thread ~title:"queued identity" "thread topic" in
  let parent_id =
    match shape with
    | `Reply -> Some (add_comment ~post_id ~author:"parent-author" "parent")
    | `Top_level -> None
  in
  let captured = ref None in
  Board_dispatch.set_board_signal_hook (fun addressed -> captured := Some addressed);
  Fun.protect ~finally:(fun () -> Board_dispatch.set_board_signal_hook (fun _ -> ()))
  @@ fun () ->
  let accepted =
    match Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ?parent_id ~author:"reply-author"
            ~content:"the queued reply" () with
    | Ok comment -> comment
    | Error error -> fail (Board.show_board_error error)
  in
  let addressed =
    match !captured with
    | Some addressed -> addressed
    | None -> fail "accepted comment did not emit a signal"
  in
  let stimulus : Keeper_event_queue.stimulus =
    { post_id; urgency = Normal; arrived_at = Time_compat.now ()
    ; payload = Board_signal (Signal.board_stimulus_of_board_signal addressed)
    }
  in
  let restored =
    match Keeper_event_queue.stimulus_of_yojson
            (Keeper_event_queue.stimulus_to_yojson stimulus) with
    | Ok restored -> restored
    | Error detail -> fail detail
  in
  ignore (add_comment ~post_id ~author:"later-author" "a later reply" : string);
  let observation =
    match restored.payload with
    | Keeper_event_queue.Board_signal board ->
      (match Signal.board_observation_of_board_stimulus ~post_id board with
       | Ok observation -> observation
       | Error unavailable -> fail (Signal.unavailable_to_string unavailable))
    | _ -> fail "restored queue payload is not a Board signal"
  in
  (match observation.kind with
   | Signal.Observed_comment_added identity ->
     check string "accepted comment ID" (Board.Comment_id.to_string accepted.id)
       (Board.Comment_id.to_string identity.comment_id);
     check (option string) "accepted parent ID" parent_id
       (Option.map Board.Comment_id.to_string identity.parent_id)
   | _ -> fail "restored signal is not a comment");
  check string "queued author does not become the later author"
    "reply-author" observation.author;
  check string "queued body does not become the later body"
    "the queued reply" observation.content
;;

(* The queue only checks that a comment identity is non-empty. One that is
   not a Board comment id is refused where the queue meets the keeper, as a
   failed Board read, instead of reaching a consumer as a trusted id. *)
let test_malformed_queued_comment_identity_is_a_failed_read () =
  let module Signal = Keeper_world_observation_board_signal in
  let queued ~comment_id ~parent_id : Keeper_event_queue.board_stimulus =
    { kind = Keeper_event_queue.Comment_added { comment_id; parent_id }
    ; author = "reply-author"
    ; title = "thread"
    ; content = "a reply"
    ; hearth = None
    ; updated_at = None
    ; audience = Keeper_event_queue.Audience_discoverable
    }
  in
  let refused what stimulus =
    match Signal.board_observation_of_board_stimulus ~post_id:"p-queued" stimulus with
    | Ok _ -> failf "%s: a malformed identity became an observation" what
    | Error unavailable ->
      check bool (what ^ " is reported as the identity parse")
        true (unavailable.Signal.operation = Signal.Parse_queued_comment_identity);
      check string (what ^ " names the post") "p-queued" unavailable.Signal.post_id
  in
  refused "comment id" (queued ~comment_id:"not-a-comment-id" ~parent_id:None);
  (* The shape Board.Comment_id.generate mints, written out so the test needs
     no random source. *)
  let valid = "c-" ^ String.make 32 'a' in
  refused "parent id" (queued ~comment_id:valid ~parent_id:(Some "not-a-comment-id"))
;;

let test_malformed_queued_audience_is_a_failed_read () =
  let module Signal = Keeper_world_observation_board_signal in
  let queued targets : Keeper_event_queue.board_stimulus =
    { kind = Keeper_event_queue.Post_created
    ; author = "post-author"
    ; title = "thread"
    ; content = "queued post"
    ; hearth = None
    ; updated_at = None
    ; audience = Keeper_event_queue.Audience_targets targets
    }
  in
  List.iter
    (fun targets ->
       match
         Signal.board_observation_of_board_stimulus
           ~post_id:"p-queued"
           (queued targets)
       with
       | Ok _ -> fail "a malformed queued audience became an observation"
       | Error unavailable ->
         check bool "the failure names the queued audience"
           true (unavailable.Signal.operation = Signal.Parse_queued_audience);
         check string "the failure names the queued post" "p-queued"
           unavailable.Signal.post_id;
         (match unavailable.Signal.error with
          | Board.Read_invalid_id _ -> ()
          | (Board.Read_post_not_found _
            | Board.Read_comment_not_found _
            | Board.Read_source_unavailable _) as error ->
            failf "malformed targets must be a permanent read failure: %s"
              (Board.show_board_read_error error)))
    [ []; [ "../not-a-keeper" ]; [ "alpha"; "../not-a-keeper" ] ]
;;


let test_direct_durable_intake_and_model_side_observers () =
  let meta = test_meta "private-reader" in
  let outsider = test_meta "outsider" in
  let post = match Board_dispatch.create_post ~author:"external-author"
    ~title:"PRIVATE_TITLE" ~content:"@private-reader PRIVATE_BODY"
    ~post_kind:Board.Human_post ~visibility:Board.Direct () with
    | Ok post -> post | Error error -> fail (Board.Post_publication_failure.to_string error) in
  let post_id = Board.Post_id.to_string post.id in
  let comment = match Board_dispatch.add_comment ~reader:Masc_board_handlers.Board_access.Operator ~post_id ~author:"external-author"
    ~content:"PRIVATE_COMMENT" () with
    | Ok comment -> comment | Error error -> fail (Board.show_board_error error) in
  let kinds = Keeper_event_queue.[Post_created; Post_updated {content_updated_at=post.created_at +. 1.};
    Comment_added {comment_id=Board.Comment_id.to_string comment.id; parent_id=None};
    Reaction_changed {target_type=Reaction_post;target_id=post_id;user_id="external-author";emoji="secret";reacted=true};
    Vote_cast {target=Vote_on_post post_id;target_author="external-author";voter="external-voter";direction=Vote_up}] in
  List.iter (fun kind ->
    let bs : Keeper_event_queue.board_stimulus =
      {kind;author="external-author";title="PRIVATE_TITLE";content="PRIVATE_COMMENT";
       hearth=None;updated_at=Some post.created_at;audience=Audience_targets [meta.name]} in
    let signal : Keeper_event_queue.stimulus =
      {post_id; urgency=Normal;arrived_at=post.created_at;payload=Board_signal bs} in
    let attention = {signal with payload=Keeper_event_queue.Board_attention {candidate_id="private-candidate";signal=bs;
      admission=Keeper_event_queue.Judged_relevant}} in
    let pending = {signal with payload=Keeper_event_queue.Board_routing_pending bs} in
    let project meta source = Keeper_world_observation.pending_board_event_of_stimulus
      ~base_path:(Env_config_core.base_path ()) ~meta source in
    List.iter (fun source ->
      (match project outsider source with Ok None -> () | _ -> fail "outsider projected a Direct source");
      check bool "model-side observer withholds outsider payload" false
        (Keeper_board_audience.can_project_queued_stimulus ~meta:outsider source)) [signal;attention;pending];
    (match project meta signal with Ok (Some _) -> () | _ -> fail "actual reader lost Direct delivery");
    (match project meta attention with Ok None -> () | _ -> fail "Direct entered discoverable attention");
    check bool "authorized signal remains visible" true
      (Keeper_board_audience.can_project_queued_stimulus ~meta signal);
    check bool "pending routing never enters raw model input" false
      (Keeper_board_audience.can_project_queued_stimulus ~meta pending);
    check string "pending preview carries no title or body" "board_routing_pending"
      (Keeper_reaction_ledger.stimulus_payload_preview pending.payload)) kinds
;;

let () =
  run
    "keeper_board_unavailable"
    [ ( "poison stimulus (masc keeper-cycle-exception incident)"
      , [ test_case
            "pending_board_event_of_stimulus names the missing post, does not raise"
            `Quick
            (with_eio test_poison_stimulus_reports_permanent_error)
        ; test_case
            "stimulus intake consumes without crash, stable on repeat"
            `Quick
            (with_eio test_poison_stimulus_intake_does_not_crash_and_stays_dropped)
        ; test_case
            "durable poison is acknowledged during intake"
            `Quick
            test_poison_durable_source_is_retired_during_intake
        ] )
    ; ( "admission"
      , [ test_case "Direct durable intake and model-side observers recheck readership" `Quick
            (with_eio test_direct_durable_intake_and_model_side_observers)
        ; test_case "an empty-observation source still spends an admission slot" `Quick
            test_empty_observation_source_still_spends_an_admission_slot
        ; test_case "permanent absence does not spend an admission slot" `Quick
            test_permanent_absence_does_not_spend_an_admission_slot
        ; test_case "a board row does not hold a person's patch back" `Quick
            test_a_board_row_does_not_hold_a_persons_patch_back
        ; test_case "a board post is not sent to a person's Keeper" `Quick
            test_a_board_post_is_not_sent_to_a_persons_keeper
        ; test_case "unavailable posts retain the exact durable selection" `Quick
            test_unavailable_posts_source_retains_the_exact_durable_selection
        ; test_case "delivered rejection remains current at intake" `Quick
            test_delivered_rejection_remains_current_at_intake
        ; test_case "superseded rejection retires before projection" `Quick
            test_superseded_rejection_is_retired_before_projection
        ; test_case "a rejection of a Task given back and taken again is retired" `Quick
            test_rejection_of_a_released_and_retaken_task_is_retired
        ; test_case "missing or malformed delivered evidence preserves active old rejection" `Quick
            test_missing_or_malformed_delivered_evidence_preserves_active_rejection
        ; test_case "damaged clocks leave a ready sibling" `Quick test_invalid_time_at_intake
        ; test_case "retain a legacy approval and admit a transferred sibling" `Quick
            test_legacy_outcome_intake
        ; test_case "unread rejection authority retains source and allows siblings" `Quick
            test_unread_rejection_authority_retains_source_and_allows_siblings
        ] )
    ; ( "replies after own comment"
      , [ test_case
            "catchup storage failure retains cursor"
            `Quick
            (with_eio test_catchup_storage_failure_retains_cursor)
        ; test_case
            "unavailable posts retain existing and initial cursor states"
            `Quick
            (with_eio test_unavailable_posts_source_retains_both_cursor_states)
        ; test_case
            "accepted comment identity survives queue projection"
            `Quick
            (with_eio (accepted_comment_identity_survives_queue_projection ~shape:`Reply))
        ; test_case
            "a top-level comment keeps no parent through queue projection"
            `Quick
            (with_eio (accepted_comment_identity_survives_queue_projection ~shape:`Top_level))
        ; test_case
            "a malformed queued comment identity is a failed read"
            `Quick
            test_malformed_queued_comment_identity_is_a_failed_read
        ; test_case
            "a malformed queued audience is a permanent failed read"
            `Quick
            test_malformed_queued_audience_is_a_failed_read
        ; test_case
            "queued comment keeps its author and body"
            `Quick
            (with_eio test_queued_comment_keeps_its_author_and_body)
        ; test_case
            "Board replay routes exact replies"
            `Quick
            (with_eio test_board_replay_routes_exact_replies)
        ; test_case
            "missing parent comment does not abort later comment replay"
            `Quick
            (with_eio test_missing_parent_comment_does_not_abort_later_comment_replay)
        ] )
    ]
;;
