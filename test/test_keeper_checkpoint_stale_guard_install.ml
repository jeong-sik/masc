open Alcotest
open Masc
open Test_keeper_checkpoint_stale_guard_fixture

let with_recorded_backtraces f =
  let was_recording = Printexc.backtrace_status () in
  Printexc.record_backtrace true;
  Fun.protect
    ~finally:(fun () -> Printexc.record_backtrace was_recording)
    f
;;

let with_exact_source_fixture ~session_id f =
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    save_ok ~session_dir
      (make_checkpoint ~session_id ~turn_count:8 ~marker:"source")
      "exact source seed save";
    let source_ref =
      match
        Keeper_checkpoint_store.load_agent_core_with_ref ~session_dir ~session_id
      with
      | Ok (_, reference) -> reference
      | Error _ -> fail "exact source load failed"
    in
    f ~session_dir ~source_ref)
;;

(* The source check reads the canonical file and hashes it. A file the
   canonical summary already describes is not parsed again: the decode this
   replaces allocated 26 GB in fifty minutes on a live server, over files of
   13-109 MB, and a save repeats it every turn.

   The budget is measured here rather than guessed: the save is compared
   against what decoding the same file costs in this process. If the save
   parsed too, the two would be the same order. *)
let parse_share_of_a_save = 4.0

let chatty_checkpoint ~session_id ~turn_count ~marker ~messages =
  let base = make_checkpoint ~session_id ~turn_count ~marker in
  { base with Agent_core.Checkpoint.messages }
;;

let many_short_messages count =
  List.init count (fun index ->
    Agent_core.Types.
      { origin = Llm_provider.Types.Conversation;  role = Assistant
      ; content = [ Text (Printf.sprintf "%d %s" index (String.make 60 'x')) ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      })
;;

let allocated_minor_words f =
  let before = Gc.minor_words () in
  f ();
  Gc.minor_words () -. before
;;

(* The source check parses the head under the lock every time (#43575), but
   never the messages: a CAS against an 8,000-message source allocates less
   than a parse of that history would. *)
let test_a_source_check_reads_the_head_not_the_messages () =
  let session_id = "sess-cas-hash-only" in
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    save_ok ~session_dir
      (chatty_checkpoint ~session_id ~turn_count:8 ~marker:"source"
         ~messages:(many_short_messages 8_000))
      "hash-only seed save";
    let source_value, source_ref =
      match
        Keeper_checkpoint_store.load_agent_core_with_ref ~session_dir ~session_id
      with
      | Ok (checkpoint, reference) -> checkpoint, reference
      | Error _ -> fail "hash-only source load failed"
    in
    (* What a parse of the source's history costs, in the value codec. *)
    let source = Agent_core.Checkpoint.to_string source_value in
    let source_bytes = String.length source in
    let parse_words =
      allocated_minor_words (fun () ->
        match Agent_core.Checkpoint.of_string source with
        | Ok _ -> ()
        | Error _ -> fail "the source could not be decoded")
    in
    (* A parse of this file has to cost enough for the comparison below to mean
       something: the fixture is 8,000 short messages, whose parse allocates
       about 0.75 minor words per byte. *)
    check bool
      (Printf.sprintf "a parse of %d bytes allocated %.0f words" source_bytes parse_words)
      true
      (parse_words > 100_000.0);
    let candidate = make_checkpoint ~session_id ~turn_count:9 ~marker:"candidate" in
    let installation = ref None in
    let save_words =
      allocated_minor_words (fun () ->
        installation
        := Some
             (Keeper_checkpoint_store.save_agent_core_if_source ~boundary:Agent_core.Checkpoint_objects.Turn_continues
                ~session_dir
                ~expected_source_ref:source_ref
                candidate))
    in
    (match !installation with
     | Some (Keeper_checkpoint_store.Installed _) -> ()
     | Some (Keeper_checkpoint_store.Not_installed _) | None ->
       fail "the candidate was refused against its own source");
    check bool
      (Printf.sprintf "the save allocated %.0f words against a parse's %.0f"
         save_words parse_words)
      true
      (save_words *. parse_share_of_a_save < parse_words))
;;

let test_exact_source_cas_allows_one_equal_turn_writer () =
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let session_id = "sess-exact-cas" in
    save_ok ~session_dir
      (make_checkpoint ~session_id ~turn_count:8 ~marker:"source")
      "CAS seed save";
    let source_ref =
      match
        Keeper_checkpoint_store.load_agent_core_with_ref ~session_dir ~session_id
      with
      | Ok (_, reference) -> reference
      | Error _ -> fail "CAS source load failed"
    in
    let left_observed = Atomic.make 0 in
    let right_observed = Atomic.make 0 in
    let left_ref = Atomic.make None in
    let right_ref = Atomic.make None in
    let writer marker observed observed_ref =
      Keeper_checkpoint_store.For_testing.save_agent_core_if_source_with_observer ~boundary:Agent_core.Checkpoint_objects.Turn_continues
        ~on_checkpoint_commit_observer:(fun installed_ref ->
          Atomic.incr observed;
          Atomic.set observed_ref (Some installed_ref))
        ~session_dir
        ~expected_source_ref:source_ref
        (make_checkpoint ~session_id ~turn_count:8 ~marker)
    in
    let left =
      Domain.spawn (fun () -> "left", writer "left" left_observed left_ref)
    in
    let right =
      Domain.spawn (fun () -> "right", writer "right" right_observed right_ref)
    in
    let committed, changed =
      [ Domain.join left; Domain.join right ]
      |> List.fold_left
           (fun (committed, changed) (marker, outcome) ->
             match outcome with
             | Keeper_checkpoint_store.Installed installed ->
               (marker, installed) :: committed, changed
             | Keeper_checkpoint_store.Not_installed
                 { cause = Keeper_checkpoint_store.Source_changed _; _ } ->
               committed, changed + 1
             | Keeper_checkpoint_store.Not_installed _ ->
               fail "CAS writer returned an unexpected error")
           ([], 0)
    in
    check int "exactly one writer commits" 1 (List.length committed);
    check int "the competing source is rejected" 1 changed;
    check int
      "competing observer is emitted once for the winner"
      1
      (Atomic.get left_observed + Atomic.get right_observed);
    match committed,
      Keeper_checkpoint_store.load_agent_core_with_ref ~session_dir ~session_id
    with
    | [ (winner, committed_ref) ], Ok (checkpoint, disk_ref) ->
      let winner_observed, loser_observed, winner_ref =
        if String.equal winner "left"
        then Atomic.get left_observed, Atomic.get right_observed, Atomic.get left_ref
        else Atomic.get right_observed, Atomic.get left_observed, Atomic.get right_ref
      in
      check int "winning writer observer count" 1 winner_observed;
      check int "stale writer observer count" 0 loser_observed;
      check bool "committed ref identifies installed canonical bytes" true
        (Keeper_checkpoint_ref.equal committed_ref.installed_ref disk_ref);
      check bool
        "observer receives the exact installed ref"
        true
        (match winner_ref with
         | Some observed_ref ->
           Keeper_checkpoint_ref.equal observed_ref committed_ref.installed_ref
         | None -> false);
      check bool "installed payload belongs to the winning writer" true
        (List.exists
           (fun (message : Agent_core.Types.message) ->
             String.equal (Agent_core.Types.text_of_message message) winner)
           checkpoint.messages)
    | _ -> fail "CAS winner did not round-trip")

let test_exact_source_cas_updates_canonical_watermark () =
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let session_id = "sess-cas-watermark" in
    save_ok ~session_dir
      (make_checkpoint ~session_id ~turn_count:8 ~marker:"source")
      "CAS watermark seed save";
    let source_ref =
      match
        Keeper_checkpoint_store.load_agent_core_with_ref ~session_dir ~session_id
      with
      | Ok (_, reference) -> reference
      | Error _ -> fail "CAS watermark source load failed"
    in
    let release_failure =
      { File_lock_eio.lock_path = session_dir ^ ".checkpoint.lock"
      ; phase = File_lock_eio.Release_process_lock
      ; cause =
          { File_lock_eio.error = Unix.EIO
          ; operation = "injected_release"
          ; argument = session_dir
          }
      ; cleanup_failure = None
      }
    in
    let observer_count = ref 0 in
    (match
       Keeper_checkpoint_store.For_testing.save_agent_core_if_source_with_release_failure ~boundary:Agent_core.Checkpoint_objects.Turn_continues
         ~release_failure
         ~on_checkpoint_commit_observer:(fun _ -> incr observer_count)
         ~session_dir
         ~expected_source_ref:source_ref
         (make_checkpoint ~session_id ~turn_count:9 ~marker:"target")
     with
     | Keeper_checkpoint_store.Installed installed ->
       check int "release-failure observer remains at-most-once" 1 !observer_count;
       check bool
         "release failure remains auxiliary to installed"
         true
         (List.exists
            (function
              | Keeper_checkpoint_store.Release_process_lock_failed error ->
                error = release_failure
              | _ -> false)
            installed.auxiliary)
       ;
       let disk_ref =
         match
           Keeper_checkpoint_store.load_agent_core_with_ref ~session_dir ~session_id
         with
         | Ok (_, reference) -> reference
         | Error _ -> fail "release-failure installed checkpoint was not readable"
       in
       check bool
         "release failure preserves the exact installed ref"
         true
         (Keeper_checkpoint_ref.equal installed.installed_ref disk_ref);
       (* The lock is released after the commit, so its failure does not make
          the head less durable. The save below takes the same lock again. *)
       (match
          Keeper_checkpoint_store.require_confirmed_installation
            (Keeper_checkpoint_store.Installed installed)
        with
        | Ok reference ->
          check bool "release failure is a confirmed installation" true
            (Keeper_checkpoint_ref.equal reference disk_ref)
        | Error _ -> fail "a release failure after the commit was refused")
     | Keeper_checkpoint_store.Not_installed _ ->
       fail "release failure downgraded the installed checkpoint");
    match
      Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
        ~history_retained:(history_retained ()) ~session_dir
        (make_checkpoint ~session_id ~turn_count:8 ~marker:"stale!")
    with
    | Ok
        (Keeper_checkpoint_store.Stale_noop
           { incoming_turn_count; known_turn_count }) ->
      check int "colliding stale input turn" 8 incoming_turn_count;
      check int "CAS candidate remains the admission watermark" 9
        known_turn_count
    | Ok (Keeper_checkpoint_store.Saved _) ->
      fail "stale save ignored the canonical checkpoint installed by CAS"
    | Error error -> fail ("post-CAS stale classification failed: " ^ error))

let test_post_rename_durability_unknown_is_installed () =
  let session_id = "sess-cas-post-rename" in
  with_exact_source_fixture ~session_id (fun ~session_dir ~source_ref ->
    let candidate =
      make_checkpoint ~session_id ~turn_count:9 ~marker:"post-rename"
    in
    let durability_error =
      { Keeper_fs.renamed = true
      ; stage = Keeper_fs.Parent_directory_fsync_after_rename
      ; failure =
          Keeper_fs.Operation_failed "injected post-rename durability failure"
      }
    in
    match
      Keeper_checkpoint_store.For_testing.save_agent_core_if_source_with_writer ~boundary:Agent_core.Checkpoint_objects.Turn_continues
        ~write_checkpoint_bytes:
          (fun ~on_durable_commit:_ ~ownership_root:_ ~path ~bytes ->
             Fs_compat.save_file path bytes;
             Error durability_error)
        ~on_checkpoint_commit_observer:(fun _ -> ())
        ~session_dir
        ~expected_source_ref:source_ref
        candidate
    with
    | Keeper_checkpoint_store.Not_installed _ ->
      fail "post-rename durability uncertainty became Not_installed"
    | Keeper_checkpoint_store.Installed installed ->
      (match installed.auxiliary with
       | [ Keeper_checkpoint_store.Commit_durability_unknown error ] ->
         check bool
           "post-rename durability cause is preserved"
           true
           (error = durability_error)
       | _ -> fail "post-rename durability auxiliary was not preserved");
      let disk_ref =
        match
          Keeper_checkpoint_store.load_agent_core_with_ref ~session_dir ~session_id
        with
        | Ok (_, reference) -> reference
        | Error _ -> fail "post-rename candidate was not externally installed"
      in
      check bool
        "post-rename outcome carries the exact installed ref"
        true
        (Keeper_checkpoint_ref.equal installed.installed_ref disk_ref);
      match
        Keeper_checkpoint_store.save_agent_core_if_source ~boundary:Agent_core.Checkpoint_objects.Turn_continues
          ~session_dir
          ~expected_source_ref:source_ref
          candidate
      with
      | Keeper_checkpoint_store.Not_installed
          { cause = Keeper_checkpoint_store.Source_changed actual; _ } ->
        check bool
          "same-process retry is fenced by the installed ref"
          true
          (Keeper_checkpoint_ref.equal actual installed.installed_ref)
      | Keeper_checkpoint_store.Installed _ ->
        fail "post-rename candidate was installed twice"
      | Keeper_checkpoint_store.Not_installed _ ->
        fail "post-rename retry failed without exact source evidence")
;;

let test_pre_rename_write_failure_is_not_installed_and_retryable () =
  let session_id = "sess-cas-pre-rename" in
  with_exact_source_fixture ~session_id (fun ~session_dir ~source_ref ->
    let candidate =
      make_checkpoint ~session_id ~turn_count:9 ~marker:"pre-rename"
    in
    let write_error =
      { Keeper_fs.renamed = false
      ; stage = Keeper_fs.Payload_write
      ; failure = Keeper_fs.Operation_failed "injected pre-rename write failure"
      }
    in
    let observer_count = ref 0 in
    match
      Keeper_checkpoint_store.For_testing.save_agent_core_if_source_with_writer ~boundary:Agent_core.Checkpoint_objects.Turn_continues
        ~write_checkpoint_bytes:
          (fun ~on_durable_commit:_ ~ownership_root:_ ~path:_ ~bytes:_ ->
             Error write_error)
        ~on_checkpoint_commit_observer:(fun _ -> incr observer_count)
        ~session_dir
        ~expected_source_ref:source_ref
        candidate
    with
    | Keeper_checkpoint_store.Installed _ ->
      fail "pre-rename write failure became Installed"
    | Keeper_checkpoint_store.Not_installed
        { cause = Keeper_checkpoint_store.Commit_not_installed error; _ } ->
      check bool
        "pre-rename write failure preserves its exact cause"
        true
        (error = write_error);
      check int "pre-rename failure emits no commit observer" 0 !observer_count;
      (match
         Keeper_checkpoint_store.load_agent_core_with_ref ~session_dir ~session_id
       with
       | Ok (_, disk_ref) ->
         check bool
           "pre-rename failure leaves the canonical ref unchanged"
           true
           (Keeper_checkpoint_ref.equal source_ref disk_ref)
       | Error _ -> fail "pre-rename failure removed the canonical checkpoint");
      (match
         Keeper_checkpoint_store.save_agent_core_if_source ~boundary:Agent_core.Checkpoint_objects.Turn_continues
           ~session_dir
           ~expected_source_ref:source_ref
           candidate
       with
       | Keeper_checkpoint_store.Installed installed ->
         check bool
           "pre-rename failure remains retryable from the same source"
           false
           (Keeper_checkpoint_ref.equal source_ref installed.installed_ref)
       | Keeper_checkpoint_store.Not_installed _ ->
         fail "pre-rename failure consumed the exact-source retry")
    | Keeper_checkpoint_store.Not_installed _ ->
      fail "pre-rename write failure lost its Commit_not_installed cause")
;;

let test_release_failure_preserves_not_installed_cause () =
  let session_id = "sess-cas-not-installed-release" in
  with_exact_source_fixture ~session_id (fun ~session_dir ~source_ref ->
    let advanced =
      match
        Keeper_checkpoint_store.save_agent_core_if_source ~boundary:Agent_core.Checkpoint_objects.Turn_continues
          ~session_dir
          ~expected_source_ref:source_ref
          (make_checkpoint ~session_id ~turn_count:9 ~marker:"advanced")
      with
      | Keeper_checkpoint_store.Installed installed -> installed.installed_ref
      | Keeper_checkpoint_store.Not_installed _ ->
        fail "failed to advance the source before release-failure proof"
    in
    let release_failure =
      { File_lock_eio.lock_path = session_dir ^ ".checkpoint.lock"
      ; phase = File_lock_eio.Release_process_lock
      ; cause =
          { File_lock_eio.error = Unix.EIO
          ; operation = "injected_release_after_not_installed"
          ; argument = session_dir
          }
      ; cleanup_failure = None
      }
    in
    let observer_count = ref 0 in
    match
      Keeper_checkpoint_store.For_testing.save_agent_core_if_source_with_release_failure ~boundary:Agent_core.Checkpoint_objects.Turn_continues
        ~release_failure
        ~on_checkpoint_commit_observer:(fun _ -> incr observer_count)
        ~session_dir
        ~expected_source_ref:source_ref
        (make_checkpoint ~session_id ~turn_count:10 ~marker:"stale-source")
    with
    | Keeper_checkpoint_store.Installed _ ->
      fail "release failure changed a source mismatch into Installed"
    | Keeper_checkpoint_store.Not_installed outcome ->
      (match outcome.cause with
       | Keeper_checkpoint_store.Source_changed actual ->
         check bool
           "Not_installed retains the exact changed source"
           true
           (Keeper_checkpoint_ref.equal actual advanced)
       | _ -> fail "release failure replaced the original non-install cause");
      check int "non-install path emits no commit observer" 0 !observer_count;
      match outcome.auxiliary with
      | [ Keeper_checkpoint_store.Release_process_lock_failed error ] ->
        check bool
          "Not_installed retains the release failure"
          true
          (error = release_failure)
      | _ -> fail "Not_installed release failure was not preserved")
;;

let test_acquire_failure_prevents_lock_body () =
  let session_id = "sess-cas-acquire-failure" in
  with_exact_source_fixture ~session_id (fun ~session_dir ~source_ref ->
    let acquire_failure =
      { File_lock_eio.lock_path = session_dir ^ ".checkpoint.lock"
      ; phase = File_lock_eio.Open_lock_file
      ; cause =
          { File_lock_eio.error = Unix.EACCES
          ; operation = "injected_open_before_body"
          ; argument = session_dir
          }
      ; cleanup_failure = None
      }
    in
    let observer_count = ref 0 in
    match
      Keeper_checkpoint_store.For_testing.save_agent_core_if_source_with_acquire_failure ~boundary:Agent_core.Checkpoint_objects.Turn_continues
        ~acquire_failure
        ~on_checkpoint_commit_observer:(fun _ -> incr observer_count)
        ~session_dir
        ~expected_source_ref:source_ref
        (make_checkpoint ~session_id ~turn_count:9 ~marker:"not-admitted")
    with
    | Keeper_checkpoint_store.Installed _ ->
      fail "lock acquisition failure admitted the checkpoint body"
    | Keeper_checkpoint_store.Not_installed outcome ->
      check int "acquire failure runs no commit observer" 0 !observer_count;
      check bool "acquire failure has no release auxiliary" true
        (outcome.auxiliary = []);
      match outcome.cause with
      | Keeper_checkpoint_store.Source_unavailable
          (Keeper_checkpoint_store.Ref_lock_failed detail) ->
        check bool
          "acquire failure preserves its exact lock cause"
          true
          (Astring.String.is_infix ~affix:"injected_open_before_body" detail)
      | _ -> fail "acquire failure changed its non-install cause")
;;

let test_commit_observer_failure_is_installed () =
  let session_id = "sess-cas-observer-failure" in
  with_exact_source_fixture ~session_id (fun ~session_dir ~source_ref ->
    let outcome =
      with_recorded_backtraces (fun () ->
        Keeper_checkpoint_store.For_testing.save_agent_core_if_source_with_observer ~boundary:Agent_core.Checkpoint_objects.Turn_continues
          ~on_checkpoint_commit_observer:(fun _ ->
            failwith "injected commit observer failure")
          ~session_dir
          ~expected_source_ref:source_ref
          (make_checkpoint ~session_id ~turn_count:9 ~marker:"observer-failure"))
    in
    match outcome with
    | Keeper_checkpoint_store.Not_installed _ ->
      fail "commit observer failure downgraded the installed checkpoint"
    | Keeper_checkpoint_store.Installed installed ->
      match installed.auxiliary with
      | [ Keeper_checkpoint_store.Commit_observer_failed
            (Failure detail, backtrace) ] ->
        check string
          "commit observer failure cause"
          "injected commit observer failure"
          detail;
        check bool
          "commit observer failure preserves its raw backtrace"
          true
          (Printexc.raw_backtrace_length backtrace > 0)
      | _ -> fail "commit observer failure was not preserved as auxiliary")
;;

let test_post_commit_unwind_is_installed () =
  let session_id = "sess-cas-post-commit-unwind" in
  with_exact_source_fixture ~session_id (fun ~session_dir ~source_ref ->
    let outcome =
      with_recorded_backtraces (fun () ->
        Keeper_checkpoint_store.For_testing.save_agent_core_if_source_with_post_commit_unwind ~boundary:Agent_core.Checkpoint_objects.Turn_continues
          ~post_commit_unwind:(fun () ->
            failwith "injected post-commit unwind")
          ~on_checkpoint_commit_observer:(fun _ -> ())
          ~session_dir
          ~expected_source_ref:source_ref
          (make_checkpoint ~session_id ~turn_count:9 ~marker:"post-commit-unwind"))
    in
    match outcome with
    | Keeper_checkpoint_store.Not_installed _ ->
      fail "post-commit unwind downgraded the installed checkpoint"
    | Keeper_checkpoint_store.Installed installed ->
      match installed.auxiliary with
      | [ Keeper_checkpoint_store.Post_commit_unwind_interrupted
            (Failure detail, backtrace) ] ->
        check string
          "post-commit unwind cause"
          "injected post-commit unwind"
          detail;
        check bool
          "post-commit unwind preserves its raw backtrace"
          true
          (Printexc.raw_backtrace_length backtrace > 0)
      | _ -> fail "post-commit unwind was not preserved as auxiliary")
;;

let test_exact_snapshot_names_content_not_bytes () =
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let session_id = "sess-exact-snapshot" in
    save_ok ~session_dir
      (make_checkpoint ~session_id ~turn_count:4 ~marker:"exact")
      "exact snapshot seed";
    let canonical_path = Filename.concat session_dir (session_id ^ ".json") in
    let compact =
      match Keeper_checkpoint_store.load_agent_core_exact_snapshot ~session_dir ~session_id with
      | Ok snapshot -> Keeper_checkpoint_store.exact_snapshot_reference snapshot
      | Error _ -> fail "exact snapshot load failed"
    in
    let pretty_bytes =
      Fs_compat.load_file canonical_path
      |> Yojson.Safe.from_string
      |> Yojson.Safe.pretty_to_string
    in
    Fs_compat.save_file canonical_path pretty_bytes;
    match
      Keeper_checkpoint_store.load_agent_core_exact_snapshot
        ~session_dir
        ~session_id
    with
    | Error _ -> fail "exact snapshot load failed"
    | Ok snapshot ->
      let reference =
        Keeper_checkpoint_store.exact_snapshot_reference snapshot
      in
      check bool "a head written with other whitespace names the same content" true
        (Keeper_checkpoint_ref.equal compact reference);
      let expected_session_id =
        Result.get_ok (Keeper_id.Trace_id.of_string session_id)
      in
      match
        Keeper_checkpoint_store.exact_snapshot_of_head_bytes
          ~session_dir
          ~expected_session_id
          pretty_bytes
      with
      | Ok decoded ->
        check bool "the head bytes give the same exact ref" true
          (Keeper_checkpoint_ref.equal reference
             (Keeper_checkpoint_store.exact_snapshot_reference decoded))
      | Error _ -> fail "exact snapshot head did not load")

let test_exact_snapshot_callback_serializes_checkpoint_writer () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let session_id = "sess-exact-callback" in
  save_ok ~session_dir
    (make_checkpoint ~session_id ~turn_count:4 ~marker:"captured")
    "exact callback seed";
  let canonical_path = Filename.concat session_dir (session_id ^ ".json") in
  let captured_bytes = Fs_compat.load_file canonical_path in
  let result = Keeper_checkpoint_store.with_agent_core_exact_snapshot
    ~session_dir ~session_id (fun snapshot ->
      check content_digest "callback receives the captured head's content" (content_digest_of_head captured_bytes)
        (Keeper_checkpoint_store.exact_snapshot_reference snapshot).sha256;
      let writer_done = Eio.Fiber.fork_promise ~sw (fun () ->
        save_ok ~session_dir
          (make_checkpoint ~session_id ~turn_count:5 ~marker:"following")
          "writer following exact callback") in
      let lock_path = Unix.realpath session_dir ^ ".checkpoint.lock" in
      Eio.Fiber.first
        (fun () ->
          while File_lock_eio.For_testing.holders_and_waiters ~lock_path < 2 do
            Eio.Fiber.yield ()
          done)
        (fun () ->
          Eio.Promise.await_exn writer_done;
          fail "checkpoint writer completed while the exact callback held its source");
      check string "waiting writer has not changed the source" captured_bytes
        (Fs_compat.load_file canonical_path);
      Error "callback declined publication", writer_done) in
  let writer_done = match result with
   | Ok (Error detail, writer_done) ->
     check string "callback refusal remains separate from source errors"
       "callback declined publication" detail;
     writer_done
   | Ok (Ok _, _) -> fail "callback refusal was replaced by success"
   | Error error ->
     fail (Keeper_checkpoint_store.checkpoint_ref_load_error_to_string error) in
  Eio.Promise.await_exn writer_done;
  match Keeper_checkpoint_store.load_agent_core_exact_snapshot ~session_dir ~session_id with
  | Error error ->
    fail (Keeper_checkpoint_store.checkpoint_ref_load_error_to_string error)
  | Ok snapshot ->
    check int "writer proceeds after the callback releases the source" 5
      (Keeper_checkpoint_store.exact_snapshot_checkpoint snapshot).turn_count
;;

let test_exact_snapshot_callback_refuses_missing_and_propagates_cancellation () =
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let session_id = "sess-exact-callback-cancel" in
  let called = ref false in
  (match Keeper_checkpoint_store.with_agent_core_exact_snapshot
     ~session_dir ~session_id (fun _ -> called := true) with
   | Error Keeper_checkpoint_store.Ref_not_found -> ()
   | Error (Keeper_checkpoint_store.Ref_read_failed _
           | Ref_identity_invalid _ | Ref_session_mismatch _ | Ref_lock_failed _) ->
     fail "missing source returned a different error"
   | Ok () -> fail "missing source ran the exact snapshot callback");
  check bool "missing source never invokes the callback" false !called;
  save_ok ~session_dir
    (make_checkpoint ~session_id ~turn_count:1 ~marker:"before-cancel")
    "cancel callback seed";
  let cancellation = Eio.Cancel.Cancelled (Failure "cancel exact source callback") in
  (match Keeper_checkpoint_store.with_agent_core_exact_snapshot
     ~session_dir ~session_id (fun _ -> raise cancellation) with
   | Ok _ -> fail "callback cancellation returned success"
   | Error _ -> fail "callback cancellation became a source error"
   | exception Eio.Cancel.Cancelled cause ->
     check bool "callback cancellation keeps its cause" true
       (cause = Failure "cancel exact source callback"));
  save_ok ~session_dir
    (make_checkpoint ~session_id ~turn_count:2 ~marker:"after-cancel")
    "writer after callback cancellation"
;;

let suites =
  [ ( "installing a save"
    , [ test_case "exact source CAS permits one equal-turn writer" `Quick
            test_exact_source_cas_allows_one_equal_turn_writer
      ; test_case "a source check reads the head, not the messages" `Quick
            test_a_source_check_reads_the_head_not_the_messages
      ; test_case "exact source CAS updates the canonical watermark" `Quick
            test_exact_source_cas_updates_canonical_watermark
      ; test_case "release failure preserves Not_installed cause" `Quick
            test_release_failure_preserves_not_installed_cause
      ; test_case "acquire failure prevents the lock body" `Quick
            test_acquire_failure_prevents_lock_body
      ; test_case "post-rename durability uncertainty stays installed" `Quick
            test_post_rename_durability_unknown_is_installed
      ; test_case "pre-rename write failure stays retryable" `Quick
            test_pre_rename_write_failure_is_not_installed_and_retryable
      ; test_case "commit observer failure stays installed" `Quick
            test_commit_observer_failure_is_installed
      ; test_case "post-commit unwind stays installed" `Quick
            test_post_commit_unwind_is_installed
      ; test_case "exact snapshot names content, not bytes" `Quick
            test_exact_snapshot_names_content_not_bytes
      ; test_case "exact callback holds the source until checkpoint publication returns" `Quick
            test_exact_snapshot_callback_serializes_checkpoint_writer
      ; test_case "exact callback refuses missing source and propagates cancellation" `Quick
            test_exact_snapshot_callback_refuses_missing_and_propagates_cancellation
      ] )
  ]
