open Alcotest
open Masc
open Test_keeper_checkpoint_stale_guard_fixture

let test_measured_save_counts_noop_and_fallback () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let session_id = "measured-write" and keeper_name = "measured-keeper" in
    let checkpoint turn = make_checkpoint ~session_id ~turn_count:turn ~marker:(string_of_int turn) in
    let save ckpt =
      match Keeper_checkpoint_store.For_testing.save_agent_core_for_keeper_measured ~boundary:Agent_core.Checkpoint_objects.Turn_closes
          ~keeper_name ~session_dir ~history_retained:1 ckpt with
      | Ok value -> value
      | Error error -> fail error in
    let canonical = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id in
    let archive ckpt = Keeper_checkpoint_store.agent_core_history_path ~session_dir
      ~snapshot_id:(Keeper_checkpoint_store.agent_core_history_snapshot_id_of_checkpoint ckpt) in
    (* The messages are written as objects before the head. *)
    let object_bytes () =
      let directory = Filename.concat session_dir Masc.Keeper_checkpoint_object_store.dirname in
      if Sys.file_exists directory
      then Keeper_checkpoint_store.For_testing.retained_payload_bytes ~directory
      else 0
    in
    (match save (checkpoint 2) with
     | Keeper_checkpoint_store.Saved _, Some bytes ->
       check int "hardlinked history adds no payload write"
         ((Unix.stat canonical).Unix.st_size + object_bytes ()) bytes
     | Keeper_checkpoint_store.Saved _, None | Keeper_checkpoint_store.Stale_noop _, _ ->
       fail "first write lacked an exact receipt");
    (match save (checkpoint 1) with
     | Keeper_checkpoint_store.Stale_noop _, Some bytes -> check int "stale no-op writes no payload" 0 bytes
     | Keeper_checkpoint_store.Stale_noop _, None | Keeper_checkpoint_store.Saved _, _ ->
       fail "stale save did not report an exact no-op");
    let next = { (checkpoint 3) with Agent_core.Checkpoint.created_at = 1001.0 } in
    let objects_before = object_bytes () in
    let fallback = Keeper_checkpoint_store.For_testing.with_before_history_link
      (fun () -> failwith "force history copy") (fun () -> save next) in
    let history = archive next in
    (match fallback with
    | Keeper_checkpoint_store.Saved _, Some bytes ->
      check int "fallback counts new objects, the head and the actual history copy"
        (object_bytes () - objects_before + (Unix.stat canonical).Unix.st_size
         + (Unix.stat history).Unix.st_size) bytes
    | Keeper_checkpoint_store.Saved _, None | Keeper_checkpoint_store.Stale_noop _, _ ->
      fail "fallback write lacked an exact receipt");
    let blocked = { (checkpoint 4) with Agent_core.Checkpoint.created_at = 1002.0 } in
    let blocked_history = archive blocked in
    Unix.mkdir blocked_history 0o700;
    (match save blocked with
     | Keeper_checkpoint_store.Saved _, None -> ()
     | Keeper_checkpoint_store.Saved _, Some _ -> fail "failed fallback reported an exact byte count"
     | Keeper_checkpoint_store.Stale_noop _, _ -> fail "newer blocked save became a stale no-op");
    let interrupted = { (checkpoint 5) with Agent_core.Checkpoint.created_at = 1003.0 } in
    let frames = Printexc.get_callstack 8 in
    let cause, _ = Eio.Exn.combine
      (Fun.Finally_raised (Eio.Cancel.Cancelled Exit), frames) (Failure "archive cleanup", frames) in
    let propagated = match Keeper_checkpoint_store.For_testing.with_before_history_link
      (fun () -> raise cause) (fun () -> save interrupted) with
      | _ -> false | exception exn -> exn == cause in
    check int "canonical turn reached disk before the history link" interrupted.turn_count
      (decode_head_files ~session_dir canonical).turn_count;
    check bool "the archive propagates the complete interruption" true propagated;
    check bool "an interrupted link creates no fallback copy" false (Sys.file_exists (archive interrupted));
    let archived = decode_head_files ~session_dir history in
    check (testable Yojson.Safe.pp Yojson.Safe.equal)
      "the preceding archive still restores its original checkpoint"
      (Agent_core.Checkpoint.to_json next) (Agent_core.Checkpoint.to_json archived))

let test_retained_payload_counts_nested_files_once () =
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let nested = Filename.concat session_dir "nested" in
    Unix.mkdir nested 0o700;
    let first = Filename.concat session_dir "first" in
    let second = Filename.concat nested "second" in
    Out_channel.with_open_bin first (fun channel -> output_string channel "abc");
    Out_channel.with_open_bin second (fun channel -> output_string channel "defg");
    Unix.link first (Filename.concat nested "linked");
    let link = Filename.concat nested "symlink" in
    Unix.symlink first link;
    Fun.protect ~finally:(fun () -> Unix.unlink link) (fun () ->
      check int "nested files count once per inode; symlinks are ignored" 7
        (Keeper_checkpoint_store.For_testing.retained_payload_bytes ~directory:session_dir)))

let test_structurally_invalid_still_beats_stale_watermark () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "structural-beats-stale" in
  save_ok ~session_dir (make_checkpoint ~session_id:sid ~turn_count:5 ~marker:"valid-5")
    "seed turn 5";
  let invalid_stale =
    { (checkpoint_with_orphan_tool_result ~session_id:sid) with turn_count = 1 }
  in
  match
    Keeper_checkpoint_store.save_agent_core_classified
      ~boundary:Agent_core.Checkpoint_objects.Turn_closes
      ~history_retained:0
      ~session_dir
      invalid_stale
  with
  | Error message ->
    check bool "refusal still names structural contract" true
      (String_util.contains_substring message "structurally invalid")
  | Ok (Keeper_checkpoint_store.Stale_noop _) ->
    fail "structurally invalid checkpoint was silently treated as Stale_noop"
  | Ok (Keeper_checkpoint_store.Saved _) ->
    fail "structurally invalid checkpoint was saved"
;;

let test_valid_checkpoint_still_saves () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "structural-guard-ok" in
  save_ok ~session_dir (make_checkpoint ~session_id:sid ~turn_count:1 ~marker:"ok") "valid save";
  let path =
    Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:sid
  in
  check bool "a valid checkpoint is written" true (Sys.file_exists path)
;;

let test_forward_equal_and_stale () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let sid = "sess-guard" in
    save_ok ~session_dir (make_checkpoint ~session_id:sid ~turn_count:5 ~marker:"v5") "fresh save";
    save_ok ~session_dir (make_checkpoint ~session_id:sid ~turn_count:6 ~marker:"v6") "forward save";
    (* Equal turn_count: idempotent re-save (e.g. sanitized retry). *)
    save_ok ~session_dir (make_checkpoint ~session_id:sid ~turn_count:6 ~marker:"v6b") "equal save";
    (* Stale write must be a nonfatal no-op and must not touch disk. *)
    (match
       Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
         ~history_retained:(history_retained ()) ~session_dir
         (make_checkpoint ~session_id:sid ~turn_count:4 ~marker:"v4-stale")
     with
     | Ok (Keeper_checkpoint_store.Stale_noop
              { incoming_turn_count; known_turn_count }) ->
       check int "stale incoming turn_count" 4 incoming_turn_count;
       check int "known turn_count is preserved" 6 known_turn_count
     | Ok (Keeper_checkpoint_store.Saved _) ->
       fail "stale save advanced the checkpoint"
     | Error e -> fail ("stale save returned lifecycle failure: " ^ e));
    match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:sid with
    | Ok on_disk ->
      check int "disk keeps the newest turn_count" 6
        on_disk.Agent_core.Checkpoint.turn_count
    | Error _ -> fail "load after rejection failed")

(* The canonical checkpoint file is the only durable admission watermark. *)
let test_disk_is_the_watermark_ssot () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let sid = "sess-cold" in
    save_ok ~session_dir (make_checkpoint ~session_id:sid ~turn_count:8 ~marker:"v8") "seed save";
    (match
       Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
         ~history_retained:(history_retained ()) ~session_dir
         (make_checkpoint ~session_id:sid ~turn_count:3 ~marker:"v3-stale")
     with
     | Ok (Keeper_checkpoint_store.Stale_noop
              { incoming_turn_count; known_turn_count }) ->
       check int "cold stale incoming turn_count" 3 incoming_turn_count;
       check int "cold known turn_count backfilled from disk" 8 known_turn_count
     | Ok (Keeper_checkpoint_store.Saved _) ->
       fail "stale save advanced after cold start"
    | Error e -> fail ("cold stale save returned lifecycle failure: " ^ e));
    save_ok ~session_dir (make_checkpoint ~session_id:sid ~turn_count:9 ~marker:"v9")
      "forward save from disk SSOT")

let test_externally_replaced_canonical_is_the_watermark () =
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let session_id = "sess-external-write" in
    let canonical_path =
      Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id
    in
    save_ok ~session_dir
      (make_checkpoint ~session_id ~turn_count:5 ~marker:"v5")
      "seed save";
    ignore
      (Masc_test_deps.write_checkpoint_head ~session_dir ~path:canonical_path
         (make_checkpoint ~session_id ~turn_count:9 ~marker:"external-v9")
       : string);
    match
      Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
        ~history_retained:(history_retained ()) ~session_dir
        (make_checkpoint ~session_id ~turn_count:7 ~marker:"stale-v7")
    with
    | Ok
        (Keeper_checkpoint_store.Stale_noop
           { incoming_turn_count; known_turn_count }) ->
      check int "external replacement makes turn 7 stale" 7 incoming_turn_count;
      check int "canonical replacement is the known watermark" 9 known_turn_count
    | Ok (Keeper_checkpoint_store.Saved _) ->
      fail "stale save ignored an externally replaced canonical checkpoint"
    | Error error -> fail ("external replacement classification failed: " ^ error))

let test_superseded_canonical_is_replaced () =
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let session_id = "sess-superseded" in
    let canonical_path =
      with_canonical_at_version ~session_dir ~session_id
        ~version:(Agent_core.Checkpoint.checkpoint_version - 1)
    in
    (match
       Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
         ~history_retained:(history_retained ()) ~session_dir
         (make_checkpoint ~session_id ~turn_count:1 ~marker:"after-the-bump")
     with
     | Ok (Keeper_checkpoint_store.Saved _) -> ()
     | Ok (Keeper_checkpoint_store.Stale_noop _) ->
       fail "a superseded canonical was treated as a newer watermark"
     | Error error ->
       fail ("a superseded canonical blocked the save: " ^ error));
    match
      Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id
    with
    | Ok reloaded ->
      check int "the replacement carries the current version"
        Agent_core.Checkpoint.checkpoint_version reloaded.version;
      check int "the replacement is this turn's checkpoint" 1 reloaded.turn_count
    | Error error ->
      ignore canonical_path;
      fail
        ("the replacement did not load back: "
         ^ Keeper_checkpoint_store.checkpoint_load_error_to_string error))

let test_newer_canonical_is_not_replaced () =
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let session_id = "sess-newer" in
    let canonical_path =
      with_canonical_at_version ~session_dir ~session_id
        ~version:(Agent_core.Checkpoint.checkpoint_version + 1)
    in
    let before = Fs_compat.load_file canonical_path in
    (match
       Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
         ~history_retained:(history_retained ()) ~session_dir
         (make_checkpoint ~session_id ~turn_count:1 ~marker:"older-binary")
     with
     | Ok _ -> fail "an older binary overwrote a newer canonical"
     | Error _ -> ());
    check bool "the newer canonical is untouched" true
      (String.equal before (Fs_compat.load_file canonical_path)))

(* The AGENT_CORE per-turn pipeline builds checkpoints with an empty session_id (the
   AGENT_CORE agent carries no session field). The keeper sink stamps a validated,
   non-empty trace_id before persisting; the store fails loud on an empty
   session_id rather than letting the non-Eio fallback silently write
   "<session_dir>/.json" and drop the checkpoint. *)
let test_empty_session_id_rejected () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    (match
       Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
         ~history_retained:(history_retained ()) ~session_dir
         (make_checkpoint ~session_id:"" ~turn_count:1 ~marker:"empty")
     with
     | Ok _ -> fail "checkpoint store accepted an empty session_id"
     | Error msg ->
       let expected =
         match Keeper_id.Trace_id.of_string "" with
         | Ok _ -> fail "Trace_id parser accepted an empty identifier"
         | Error reason -> reason
       in
       check string "error is the typed trace-id rejection" expected msg);
    (* The silent non-Eio fallback would have written "<session_dir>/.json". *)
    check bool "no orphan .json written for empty session_id" false
      (Sys.file_exists (Filename.concat session_dir ".json"));
    (* A stamped, non-empty session_id persists and round-trips. *)
    save_ok ~session_dir
      (make_checkpoint ~session_id:"trace-1-0000a" ~turn_count:1 ~marker:"stamped")
      "stamped save";
    match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:"trace-1-0000a" with
    | Ok on_disk ->
      check string "round-trips the stamped session_id" "trace-1-0000a"
        on_disk.Agent_core.Checkpoint.session_id
    | Error _ -> fail "load after stamped save failed")

(* Issue #25077 item 1: [canonical_session_location] is the containment
   boundary shared by the lock file, the history archive, and every
   checkpoint path. A leaf that is not one real path segment (".." / ".")
   must be refused before any filesystem side effect, and a symlink leaf
   must be refused before the lock is derived: either would relocate
   lock/checkpoint writes outside the session root that the
   [Keeper_fs] ownership containment protects on the write chain. *)
let test_session_leaf_containment () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  let base = Filename.dirname session_dir in
  let target = Filename.concat base "elsewhere" in
  let link = Filename.concat base "session-link" in
  Fun.protect
    ~finally:(fun () ->
      (try Unix.unlink link with Unix.Unix_error _ -> ());
      cleanup_dir target;
      cleanup_dir session_dir)
    (fun () ->
      let reject label dir =
        match
          Keeper_checkpoint_store.with_session_lock ~session_dir:dir
            (fun _ -> ())
        with
        | Ok () -> fail (label ^ ": escaping session_dir was accepted")
        | Error _ -> ()
      in
      (* Exact typed rejection for the ".." leaf pins the boundary error. *)
      (match
         Keeper_checkpoint_store.with_session_lock
           ~session_dir:(Filename.concat base Filename.parent_dir_name)
           (fun _ -> ())
       with
       | Ok () -> fail "'..' leaf: escaping session_dir was accepted"
       | Error msg ->
         check string "'..' leaf is the typed leaf rejection"
           (Printf.sprintf
              "checkpoint session directory rejected: leaf %S of %S is not \
               a real path segment"
              Filename.parent_dir_name
              (Filename.concat base Filename.parent_dir_name))
           msg);
      reject "'.' leaf" (Filename.concat base Filename.current_dir_name);
      reject "NUL leaf" (Filename.concat base "abc\000def");
      (* A symlink leaf would redirect every checkpoint and lock write
         through its target. *)
      Unix.mkdir target 0o755;
      Unix.symlink target link;
      reject "symlink leaf" link;
      (* The genuine session directory still passes the same boundary. *)
      match
        Keeper_checkpoint_store.with_session_lock ~session_dir (fun _ -> ())
      with
      | Ok () -> ()
      | Error e -> fail ("real session leaf rejected: " ^ e))

let test_invalid_existing_checkpoint_fails_closed () =
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let session_id = "sess-corrupt" in
    let path =
      Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id
    in
    let corrupt = "{not-a-checkpoint" in
    Fs_compat.save_file path corrupt;
    (match
       Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
         ~history_retained:(history_retained ())
         ~session_dir
         (make_checkpoint ~session_id ~turn_count:9 ~marker:"must-not-write")
     with
     | Error _ -> ()
     | Ok _ -> fail "corrupt existing checkpoint was treated as a cold store");
    check string "corrupt canonical bytes remain untouched" corrupt
      (Fs_compat.load_file path);
    let mismatched =
      Masc_test_deps.write_checkpoint_head ~session_dir ~path
        (make_checkpoint ~session_id:"another-session" ~turn_count:10
           ~marker:"wrong-identity")
    in
    (match
       Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
         ~history_retained:(history_retained ())
         ~session_dir
         (make_checkpoint ~session_id ~turn_count:11 ~marker:"must-not-replace")
     with
     | Error _ -> ()
     | Ok _ -> fail "mismatched checkpoint identity was overwritten");
    check string "mismatched canonical bytes remain untouched" mismatched
      (Fs_compat.load_file path))

let test_multi_domain_writers_leave_max_turn_on_disk () =
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let session_id = "sess-domains" in
    save_ok
      ~session_dir
      (make_checkpoint ~session_id ~turn_count:0 ~marker:"seed")
      "seed save";
    let turns = [ 4; 1; 8; 3; 7; 2; 9; 6; 5 ] in
    let writer_count = List.length turns in
    let ready = Atomic.make 0 in
    let start = Atomic.make false in
    (* Read here, not inside the writer: the writers are raw Domains. *)
    let history_retained = history_retained () in
    let writer turn_count =
      Atomic.incr ready;
      while not (Atomic.get start) do
        Domain.cpu_relax ()
      done;
      Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes ~history_retained
        ~session_dir
        (make_checkpoint
           ~session_id
           ~turn_count
           ~marker:(Printf.sprintf "v%d" turn_count))
    in
    let domains = List.map (fun turn -> Domain.spawn (fun () -> writer turn)) turns in
    while Atomic.get ready <> writer_count do
      Domain.cpu_relax ()
    done;
    Atomic.set start true;
    List.iter
      (fun domain ->
        match Domain.join domain with
        | Ok _ -> ()
        | Error error -> fail ("concurrent checkpoint save failed: " ^ error))
      domains;
    let expected = List.fold_left max min_int turns in
    match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id with
    | Error _ -> fail "load after concurrent saves failed"
    | Ok checkpoint ->
      check int "canonical disk retains the maximum turn" expected
        checkpoint.Agent_core.Checkpoint.turn_count)

(* The canonical checkpoint file is written compact (Yojson.Safe.to_string),
   not pretty-printed, to cut idle-CPU serialization cost. The read path is a
   JSON parser and is format-agnostic; this test asserts the on-disk bytes are
   actually single-line and that the round-trip through the compact encoding
   is lossless for session identity, turn_count, and message content. *)
let test_canonical_checkpoint_is_written_compact () =
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) (fun () ->
    let sid = "sess-compact" in
    let path = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:sid in
    save_ok ~session_dir (make_checkpoint ~session_id:sid ~turn_count:7 ~marker:"compact-marker")
      "compact save";
    let raw = Fs_compat.load_file path in
    check bool "canonical checkpoint bytes are single-line (compact, not pretty)"
      true
      (not (String.contains raw '\n'));
    match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:sid with
    | Error _ -> fail "load after compact save failed"
    | Ok on_disk ->
      check string "session_id round-trips through compact encoding" sid
        on_disk.Agent_core.Checkpoint.session_id;
      check int "turn_count round-trips through compact encoding" 7
        on_disk.Agent_core.Checkpoint.turn_count;
      let marker_present =
        List.exists
          (fun (msg : Agent_core.Types.message) ->
             String.equal (Agent_core.Types.text_of_message msg) "compact-marker")
          on_disk.Agent_core.Checkpoint.messages
      in
      check bool "message content round-trips through compact encoding" true
        marker_present)

let test_ready_runtime_raw_domain_save () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun sw ->
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  Executor_pool_ref.For_testing.with_pool
    (Domain_pool.executor_pool pool)
  @@ fun () ->
  Eio_guard.enable ();
  Fun.protect ~finally:Eio_guard.disable @@ fun () ->
  let base_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir base_dir) @@ fun () ->
  let session_id = "raw-domain-ready" in
  let session_dir = Filename.concat base_dir "new-session" in
  (* Read here and passed in: the store takes the window as an argument
     instead of reading it. *)
  let history_retained = history_retained () in
  let result =
    Domain.spawn (fun () ->
      Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes ~history_retained ~session_dir
        (make_checkpoint ~session_id ~turn_count:11 ~marker:"raw-domain"))
    |> Domain.join
  in
  (match result with
   | Ok (Keeper_checkpoint_store.Saved _) -> ()
   | Ok (Keeper_checkpoint_store.Stale_noop _) -> fail "new raw-domain save was stale"
   | Error detail -> fail ("ready-state raw-domain save failed: " ^ detail));
  check bool "save retains create-first session contract" true
    (Sys.file_exists session_dir);
  check bool "stable lock is outside removable session subtree" true
    (Sys.file_exists (session_dir ^ ".checkpoint.lock"));
  match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id with
  | Error _ -> fail "raw-domain checkpoint did not round-trip"
  | Ok checkpoint -> check int "raw-domain turn persisted" 11 checkpoint.turn_count

let suites =
  [ ( "watermark"
    , [ test_case "forward and equal saves pass, stale save is no-op" `Quick
            test_forward_equal_and_stale
      ; test_case "write receipt counts no-op and history fallback" `Quick
            test_measured_save_counts_noop_and_fallback
      ; test_case "retained bytes include nested files and deduplicate hardlinks" `Quick
            test_retained_payload_counts_nested_files_once
      ; test_case "canonical disk is the watermark SSOT" `Quick
            test_disk_is_the_watermark_ssot
      ; test_case "external canonical replacement is the watermark" `Quick
            test_externally_replaced_canonical_is_the_watermark
      ; test_case "a superseded canonical is replaced, not refused forever" `Quick
            test_superseded_canonical_is_replaced
      ; test_case "a newer canonical is not overwritten" `Quick
            test_newer_canonical_is_not_replaced
      ; test_case "empty session_id is refused, not silently dropped" `Quick
            test_empty_session_id_rejected
      ; test_case "session leaf escapes and symlink leaves are refused" `Quick
            test_session_leaf_containment
      ; test_case "invalid canonical checkpoint fails closed" `Quick
            test_invalid_existing_checkpoint_fails_closed
      ; test_case "multi-domain writers leave max turn on disk" `Quick
            test_multi_domain_writers_leave_max_turn_on_disk
      ; test_case "ready runtime raw Domain saves through Unix context" `Quick
            test_ready_runtime_raw_domain_save
      ; test_case "canonical checkpoint is written compact and round-trips" `Quick
            test_canonical_checkpoint_is_written_compact
      ; test_case "structurally invalid still beats stale watermark" `Quick
            test_structurally_invalid_still_beats_stale_watermark
      ; test_case "a valid checkpoint still saves" `Quick
            test_valid_checkpoint_still_saves
      ] )
  ]
