open Test_keeper_event_queue_state_v2_fixture

module Queue = Keeper_event_queue
module State = Keeper_event_queue_state
module Persistence = Keeper_event_queue_persistence

module Registry_event_queue = Masc.Keeper_registry_event_queue

(* A snapshot write is a rename, so a rewrite of even the same bytes is a new
   inode with a new ctime. *)
let same_file_identity (before : Unix.stats) (after : Unix.stats) =
  before.st_dev = after.st_dev
  && before.st_ino = after.st_ino
  && Float.equal before.st_ctime after.st_ctime
;;

(* A one-shot enqueue replay crosses the strict snapshot durability barrier
   unless the snapshot and transition WAL are the files this process
   confirmed. *)
let once_source = stimulus "once-source" 4.

let enqueue_once ?(after_commit = fun _ -> ()) ~base_path ~keeper_name () =
  Persistence.enqueue_stimulus_once_result ~already_delivered:(fun () -> Ok false)
    ~after_commit ~base_path ~keeper_name once_source

let once_source_pending state =
  List.exists (fun (selection : State.pending_selection) ->
    String.equal selection.source.post_id once_source.post_id)
    (State.pending_selections state)

let expect_error label = function
  | Error _ -> ()
  | Ok _ -> Alcotest.fail label

let test_once_uncertain_rename_requires_durability_confirmation () =
  with_temp_dir "keeper-once-uncertain-rename" (fun base_path ->
    let keeper_name = "uncertain-once" in
    Persistence.update_result ~base_path ~keeper_name (fun _ -> queue [stimulus "a" 1.])
      |> require_ok "seed";
    let read () = Persistence.load_state_result ~base_path ~keeper_name |> require_ok "read" in
    let initial = read () in
    let enqueued =
      State.with_pending (Queue.enqueue (State.pending initial) once_source) initial
      |> State.with_revision (Int64.succ (State.revision initial)) in
    let primary = Filename.concat
      (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name)
      Persistence.snapshot_filename in
    let fail_after_rename path state =
      match Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
        ~sync_file:(fun _ -> ())
        ~sync_parent:(fun _ -> raise (Unix.Unix_error (Unix.EIO, "fsync", "parent")))
        path (Keeper_event_queue_snapshot_codec.encode_state state) with
      | Error ({ stage = Fs_compat.After_rename; _ } as error) ->
          Error (Fs_compat.atomic_replace_failure_to_string error)
      | Error _ -> Alcotest.fail "fixture failed before rename"
      | Ok () -> Alcotest.fail "fixture unexpectedly synced parent" in
    expect_error "uncertain write succeeded" (fail_after_rename primary enqueued);
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    Alcotest.(check bool) "source visible despite sync failure" true
      (once_source_pending (read ()));
    let confirmations = ref 0 in
    let failed_notifications = ref 0 in
    with_state_change_observer (fun () -> incr failed_notifications) (fun () ->
      expect_error "strict replay skipped failing durability confirmation"
        (Persistence.For_testing.enqueue_stimulus_once_with_confirmation
          ~confirm_snapshot:(fun path state ->
            incr confirmations; fail_after_rename path state)
          ~already_delivered:(fun () -> Ok false)
          ~base_path ~keeper_name once_source));
    Alcotest.(check int) "same source retried the barrier" 1 !confirmations;
    Alcotest.(check int) "failed durability confirmation does not notify" 0 !failed_notifications;
    let before = In_channel.with_open_bin primary In_channel.input_all in
    let notifications = ref 0 in
    let publications = ref 0 in
    with_state_change_observer (fun () -> incr notifications) (fun () ->
      enqueue_once ~after_commit:(fun _ -> incr publications) ~base_path ~keeper_name ()
        |> require_ok "real strict durability confirmation" |> ignore);
    Alcotest.(check int) "confirmed snapshot notifies once" 1 !notifications;
    Alcotest.(check int) "confirmed snapshot republishes once" 1 !publications;
    Alcotest.(check string) "confirmation preserves snapshot bytes" before
      (In_channel.with_open_bin primary In_channel.input_all);
    Alcotest.(check int64) "confirmation preserves committed revision"
      (State.revision enqueued) (State.revision (read ()));
    let confirmed = Unix.lstat primary in
    with_state_change_observer (fun () -> incr notifications) (fun () ->
      enqueue_once ~after_commit:(fun _ -> incr publications) ~base_path ~keeper_name ()
        |> require_ok "replay after confirmation" |> ignore);
    Alcotest.(check int) "replay after confirmation does not notify" 1 !notifications;
    Alcotest.(check int) "replay after confirmation does not republish" 1 !publications;
    Alcotest.(check bool) "replay after confirmation leaves the file in place" true
      (same_file_identity confirmed (Unix.lstat primary)))

(* What lets a replay skip the barrier is that the snapshot and the
   transition WAL are the files this process confirmed. A writer that puts
   the same bytes back, or a WAL that appears or goes, is not that. *)
let test_once_replay_crosses_the_barrier_again_after_the_files_change () =
  with_temp_dir "keeper-once-files-change" (fun base_path ->
    let keeper_name = "files-change" in
    Persistence.update_result ~base_path ~keeper_name (fun _ -> queue [stimulus "a" 1.])
      |> require_ok "seed";
    let read () = Persistence.load_state_result ~base_path ~keeper_name |> require_ok "read" in
    let notifications = ref 0 in
    let publications = ref 0 in
    let enqueue label =
      with_state_change_observer (fun () -> incr notifications) (fun () ->
        enqueue_once ~after_commit:(fun _ -> incr publications) ~base_path ~keeper_name ()
        |> require_ok label |> ignore)
    in
    let check_counts label expected =
      Alcotest.(check (pair int int)) label (expected, expected) (!notifications, !publications)
    in
    let directory =
      Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    let primary = Filename.concat directory Persistence.snapshot_filename in
    let wal = Filename.concat directory Persistence.transition_wal_filename in
    enqueue "first enqueue";
    check_counts "first enqueue writes and publishes" 1;
    let revision = State.revision (read ()) in
    enqueue "replay";
    check_counts "replay of the confirmed files is quiet" 1;
    let same_bytes = In_channel.with_open_bin primary In_channel.input_all in
    Fs_compat.save_file_atomic primary same_bytes |> require_ok "same bytes, another file";
    enqueue "replay after the snapshot was replaced";
    check_counts "replaced snapshot is confirmed and published again" 2;
    enqueue "replay after the new confirmation";
    check_counts "new confirmation makes the replay quiet again" 2;
    (* Compaction leaves an absent WAL absent; a transition would create it. *)
    Alcotest.(check bool) "no WAL before the change" false (Sys.file_exists wal);
    Out_channel.with_open_bin wal (fun (_ : out_channel) -> ());
    enqueue "replay after the WAL changed";
    check_counts "changed WAL is confirmed and published again" 3;
    enqueue "replay after the WAL confirmation";
    check_counts "WAL confirmation makes the replay quiet again" 3;
    Alcotest.(check int64) "replays never advance the revision" revision
      (State.revision (read ())))

(* A Keeper that has finished a turn keeps its transition WAL, and the next
   transition appends to that file in place: same inode, larger size. A
   replay after that must cross the barrier again, and so must one after the
   WAL is gone. *)
let test_once_replay_crosses_the_barrier_again_after_a_transition () =
  with_temp_dir "keeper-once-after-transition" (fun base_path ->
    let keeper_name = "after-transition" in
    Persistence.update_result ~base_path ~keeper_name (fun _ ->
      queue [stimulus "first" 1.; stimulus "second" 2.; stimulus "third" 3.])
      |> require_ok "seed";
    let publications = ref 0 in
    let enqueue label =
      enqueue_once ~after_commit:(fun _ -> incr publications) ~base_path ~keeper_name ()
      |> require_ok label |> ignore
    in
    let complete_next applied_at =
      let selection = select_queue_entry ~base_path ~keeper_name
        ~now:applied_at ~ready:(fun _ -> true)
        |> require_ok "select" |> require_some "selection" in
      Persistence.terminalize_pending_turn_completed_result
        ~base_path ~keeper_name ~applied_at ~selection ()
      |> require_ok "complete a turn" |> ignore
    in
    (* The ledger side of the projection is not under test here. *)
    let project () =
      Persistence.project_transition_outbox_result
        ~append_before_retire:(fun _ _ -> Ok ())
        ~retain_previous:(fun _ -> true)
        ~base_path ~keeper_name
      |> require_ok "project the turn receipt"
    in
    let wal = Filename.concat
      (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name)
      Persistence.transition_wal_filename in
    enqueue "first enqueue";
    complete_next 10.;
    Alcotest.(check bool) "the transition wrote the WAL" true
      ((Unix.lstat wal).st_size > 0);
    enqueue "replay after the first transition";
    Alcotest.(check int) "a new WAL is confirmed and published" 2 !publications;
    enqueue "quiet replay";
    Alcotest.(check int) "then the replay is quiet" 2 !publications;
    project ();
    enqueue "replay after the projection";
    Alcotest.(check int) "a projected receipt is confirmed and published" 3 !publications;
    let before_append = Unix.lstat wal in
    complete_next 11.;
    let after_append = Unix.lstat wal in
    Alcotest.(check bool) "the second transition appended in place" true
      (before_append.st_ino = after_append.st_ino
       && after_append.st_size > before_append.st_size);
    enqueue "replay after the append";
    Alcotest.(check int) "an appended WAL is confirmed and published" 4 !publications;
    enqueue "quiet replay after the append";
    Alcotest.(check int) "then the replay is quiet again" 4 !publications;
    Sys.remove wal;
    enqueue "replay after the WAL is gone";
    Alcotest.(check int) "a removed WAL is confirmed and published" 5 !publications;
    enqueue "quiet replay without a WAL";
    Alcotest.(check int) "then the replay is quiet once more" 5 !publications)

(* The record is kept only after the publication returns. A publication that
   raised left the state durable but unannounced, and the next replay is the
   one that announces it. *)
let test_once_replay_publishes_what_a_raising_publication_did_not () =
  with_temp_dir "keeper-once-raising-publication" (fun base_path ->
    let keeper_name = "raising-publication" in
    Persistence.update_result ~base_path ~keeper_name (fun _ -> queue [stimulus "a" 1.])
      |> require_ok "seed";
    let read () = Persistence.load_state_result ~base_path ~keeper_name |> require_ok "read" in
    let enqueue after_commit = enqueue_once ~after_commit ~base_path ~keeper_name () in
    (match enqueue (fun _ -> failwith "injected publication failure") with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "a raising publication was reported as committed");
    Alcotest.(check bool) "the source is durable" true (once_source_pending (read ()));
    (* The replay that writes the state again can raise the same way. *)
    (match enqueue (fun _ -> failwith "injected replay publication failure") with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "a raising replay publication was reported as committed");
    let publications = ref 0 in
    enqueue (fun _ -> incr publications) |> require_ok "replay" |> ignore;
    Alcotest.(check int) "the replay publishes the source once" 1 !publications;
    enqueue (fun _ -> incr publications) |> require_ok "second replay" |> ignore;
    Alcotest.(check int) "the next replay is quiet" 1 !publications)

(* The maintenance tick's Ask pass replays this for every answered Ask of a
   Keeper that is not running. Each replay used to rewrite the snapshot and
   send the Librarian work (#43350). *)
let test_durable_enqueue_waiting_event_is_sent_once () =
  with_temp_dir "keeper-queue-waiting-event" (fun base_path ->
    let events = ref 0 in
    Masc.Sse.subscribe_external ~may_read:(fun _ -> true) ~id:"queue-waiting-event"
      ~callback:(fun (event : Masc.Sse.external_event) ->
        if Json_util.assoc_string_opt "type" event.ext_payload
           = Some "keeper_waiting_inventory_changed"
        then incr events) ();
    Fun.protect
      ~finally:(fun () -> Masc.Sse.unsubscribe_external "queue-waiting-event")
      (fun () ->
        Eio_main.run (fun _env ->
          let enqueue () =
            Registry_event_queue.enqueue_stimulus_once_durable_result ~base_path
              "scoped-queue" (stimulus "scoped-source" 1.0) in
          (match enqueue () with
           | Registry_event_queue.Stimulus_enqueued -> ()
           | _ -> Alcotest.fail "durable stimulus was not committed");
          Alcotest.(check int) "the committed stimulus sends the change" 1 !events;
          (match enqueue () with
           | Registry_event_queue.Stimulus_already_present -> ()
           | _ -> Alcotest.fail "durable stimulus replay was not idempotent");
          Alcotest.(check int) "idempotent replay sends no new event" 1 !events)))
;;

(* #43494. Registration reads the durable queue into the Keeper's queue
   cell, then takes the lifecycle key lock to install the entry. The test
   holds that lock, waits until registration has read its queue (the snapshot
   read counter moves), and commits a source the way producers do, with a
   publish. The commit waits for the read to release the owner lock, so the
   read cannot see it, and the entry is not installed yet. The commit
   publishes to the cell, which the entry installed afterwards holds. *)
let registration_meta keeper_name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc [ "name", `String keeper_name; "activation_mode", `String "manual" ])
  with
  | Ok meta -> meta
  | Error detail -> Alcotest.fail ("keeper meta fixture failed: " ^ detail)
;;

(* Registration reads the queue, then waits for the lifecycle key lock to
   install its entry. The test holds that lock, waits on the clock until the
   read has happened, runs [between], and lets the install go. *)
let queue_read_deadline_s = 30.0

let queue_read_poll_interval_s = 0.001

let wait_for_a_queue_read ~clock ~reads_before =
  let deadline = Eio.Time.now clock +. queue_read_deadline_s in
  let rec wait () =
    if Persistence.For_testing.snapshot_cache_reads () > reads_before then ()
    else if Eio.Time.now clock > deadline
    then
      Alcotest.failf
        "registration never read its queue: %d snapshot reads before it, %d now"
        reads_before
        (Persistence.For_testing.snapshot_cache_reads ())
    else (
      Eio.Time.sleep clock queue_read_poll_interval_s;
      wait ())
  in
  wait ()
;;

let register_around_its_first_read ~clock ~base_path ~keeper_name ~register ~between =
  Eio.Switch.run @@ fun sw ->
  let registered, set_registered = Eio.Promise.create () in
  Masc.Keeper_lifecycle_reservation.with_key_lock ~base_path ~keeper_name (fun () ->
    let reads_before = Persistence.For_testing.snapshot_cache_reads () in
    Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve set_registered (register ()));
    wait_for_a_queue_read ~clock ~reads_before;
    between ());
  Eio.Promise.await registered
;;

type registration_outcome =
  | Registered
  | Refused_queue_unavailable
  | Refused_otherwise

let register_offline ~base_path name meta =
  match Masc.Keeper_registry.register_offline_if_admitted ~base_path name meta with
  | Ok (_ : Masc.Keeper_registry.registry_entry) -> Registered
  | Error (Masc.Keeper_registry.Registration_event_queue_unavailable _) -> Refused_queue_unavailable
  | Error (_ : Masc.Keeper_registry.registration_error) -> Refused_otherwise
;;

let register_restart ~base_path name meta =
  match Masc.Keeper_registry.register_restarting ~base_path name meta with
  | Ok (_ : Masc.Keeper_registry.registry_entry) -> Registered
  | Error (Masc.Keeper_registry.Restart_event_queue_unavailable _) -> Refused_queue_unavailable
  | Error (_ : Masc.Keeper_registry.register_restarting_error) -> Refused_otherwise
;;

let test_registered_queue_publishes_committed_priority () =
  Eio_main.run @@ fun _ ->
  with_temp_dir "keeper-commit-priority" (fun base_path ->
    let base_path = Unix.realpath base_path in
    let keeper_name = "commit-priority" in
    let require = function Ok value -> value | Error detail -> Alcotest.fail detail in
    (match register_offline ~base_path keeper_name (registration_meta keeper_name) with
     | Registered -> ()
     | Refused_queue_unavailable | Refused_otherwise -> Alcotest.fail "registration refused");
    let enqueue source =
      require (Registry_event_queue.enqueue_durable_result ~base_path keeper_name source)
    in
    let resolution : Queue.hitl_resolution =
      { approval_id = "approved"; decision = Hitl_approved
      ; channel = Keeper_continuation_channel.unrouted "priority test" }
    in
    let urgent : Queue.stimulus =
      { post_id = Queue.hitl_resolution_post_id resolution
      ; urgency = Immediate; arrived_at = 2.; payload = Hitl_resolved resolution }
    in
    enqueue (stimulus "older" 1.);
    enqueue urgent;
    let check_published () =
      let durable = require (Persistence.load_result ~base_path ~keeper_name) in
      let registered = require (Registry_event_queue.snapshot_result ~base_path keeper_name) in
      Alcotest.(check (list string)) "resolution precedes older normal work"
        [ urgent.post_id; "older" ] (post_ids durable);
      Alcotest.(check (list string)) "the live queue follows the committed order"
        (post_ids durable) (post_ids registered);
      List.iter
        (fun queue ->
           match Queue.peek queue with
           | Some source when Queue.stimulus_identity_equal source urgent -> ()
           | Some _ | None -> Alcotest.fail "the original decision was replaced")
        [ durable; registered ]
    in
    check_published ();
    enqueue urgent;
    check_published ();
    let conflict =
      { urgent with payload = Hitl_resolved { resolution with decision = Hitl_rejected "later" } }
    in
    Alcotest.(check bool) "reject a different decision with the same id" true
      (Result.is_error
         (Registry_event_queue.enqueue_durable_result ~base_path keeper_name conflict));
    check_published ())
;;

let check_registration_sees_a_commit_before_its_install ~label ~with_prior register =
  Eio_main.run @@ fun env ->
  with_temp_dir ("keeper-registration-race-" ^ label) (fun base_path ->
    let base_path = Unix.realpath base_path in
    let keeper_name = "registration-race" in
    let meta = registration_meta keeper_name in
    (if with_prior
     then
       match Masc.Keeper_registry.register_offline_if_admitted ~base_path keeper_name meta with
       | Ok (_ : Masc.Keeper_registry.registry_entry) -> ()
       | Error (_ : Masc.Keeper_registry.registration_error) ->
         Alcotest.fail (label ^ ": the prior registration was refused"));
    let outcome =
      register_around_its_first_read ~clock:(Eio.Stdenv.clock env) ~base_path ~keeper_name
        ~register:(fun () -> register ~base_path keeper_name meta)
        ~between:(fun () ->
          match
            Registry_event_queue.enqueue_durable_result ~base_path keeper_name
              (stimulus "committed-before-install" 1.0)
          with
          | Ok () -> ()
          | Error detail -> Alcotest.fail detail)
    in
    (match outcome with
     | Registered -> ()
     | Refused_queue_unavailable | Refused_otherwise ->
       Alcotest.fail (label ^ ": registration refused"));
    match Registry_event_queue.snapshot_result ~base_path keeper_name with
    | Error detail -> Alcotest.fail detail
    | Ok queue ->
      Alcotest.(check (list string))
        (label ^ ": the installed entry holds the committed source")
        [ "committed-before-install" ]
        (post_ids queue))
;;

(* Nothing is registered when the commit lands. *)
let test_registration_sees_a_commit_before_its_install () =
  check_registration_sees_a_commit_before_its_install ~label:"register" ~with_prior:false
    register_offline
;;

(* The entry the restart replaces is still registered when the commit lands. *)
let test_restart_registration_sees_a_commit_before_its_install () =
  check_registration_sees_a_commit_before_its_install ~label:"restart" ~with_prior:true
    register_restart
;;

let suites =
  [ ( "registration"
    , [ Alcotest.test_case "a commit before the install reaches the entry" `Quick
            test_registration_sees_a_commit_before_its_install
      ; Alcotest.test_case "publish committed urgency on delivery and replay" `Quick
            test_registered_queue_publishes_committed_priority
      ; Alcotest.test_case "a commit before a restart install reaches the entry" `Quick
            test_restart_registration_sees_a_commit_before_its_install
      ] )
  ; ( "one-shot durability"
    , [ Alcotest.test_case "uncertain rename retries durability" `Quick test_once_uncertain_rename_requires_durability_confirmation
      ; Alcotest.test_case "changed files cross the barrier again" `Quick
            test_once_replay_crosses_the_barrier_again_after_the_files_change
      ; Alcotest.test_case "a transition crosses the barrier again" `Quick
            test_once_replay_crosses_the_barrier_again_after_a_transition
      ; Alcotest.test_case "a raising publication is published by the replay" `Quick
            test_once_replay_publishes_what_a_raising_publication_did_not
      ; Alcotest.test_case "durable enqueue sends its waiting event once" `Quick
            test_durable_enqueue_waiting_event_is_sent_once
      ] )
  ]
