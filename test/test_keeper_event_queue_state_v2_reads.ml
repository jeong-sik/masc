open Test_keeper_event_queue_state_v2_fixture

module Queue = Keeper_event_queue
module State = Keeper_event_queue_state
module Persistence = Keeper_event_queue_persistence

(* Retention updates the exact durable selection. Its count is observation
   and source-binding metadata, never authority to acknowledge a request. *)
let test_checkpoint_retention_spends_the_caller_snapshot () =
  let state = State.with_pending (queue [ stimulus "discord-a" 1.0 ]) State.empty in
  let selected = select state in
  let bumped, (updated, retentions) =
    State.note_checkpoint_retention ~selection:selected state
    |> require_ok "note retention"
  in
  Alcotest.(check int) "count is one" 1 retentions;
  Alcotest.(check int) "entry carries the count" 1
    (List.hd (State.pending_selections bumped)).checkpoint_retentions;
  (match State.validate_pending_selection ~selection:selected bumped with
   | Error _ -> () (* the pre-bump snapshot is structurally spent *)
   | Ok () -> Alcotest.fail "pre-bump snapshot still validates");
  let acked =
    State.ack_pending ~selection:updated bumped |> require_ok "ack updated"
  in
  Alcotest.(check (list string)) "ack with updated selection" []
    (post_ids (State.pending acked))
;;

let test_primary_replacement_cannot_poison_cache () =
  with_temp_dir "keeper-primary-cache-replacement" (fun base_path ->
    let keeper_name = "cache-replacement" in
    Persistence.update_result ~base_path ~keeper_name (fun q ->
      Queue.enqueue q (stimulus "original" 1.0)) |> require_ok "seed snapshot";
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    let primary = Filename.concat dir Persistence.snapshot_filename in
    let replacement = Filename.concat dir "replacement" in
    let bytes = {|{"schema":"unsupported-replacement","pending":["retain"]}|} in
    Out_channel.with_open_bin replacement (fun oc -> output_string oc bytes);
    let interleaved = ref false in
    let result = Persistence.For_testing.load_state_with_read_interleave
      ~base_path ~keeper_name
      ~after_read:(fun () -> interleaved := true; Unix.rename replacement primary) in
    Alcotest.(check bool) "replacement occurred after decode" true !interleaved;
    (match result with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "replacement was cached as original state");
    (match Persistence.enqueue_stimulus_if_absent_result ~base_path ~keeper_name
       (stimulus "new" 2.0) with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "cache bypass overwrote replacement evidence");
    Alcotest.(check string) "replacement bytes retained" bytes
      (In_channel.with_open_bin primary In_channel.input_all))
;;

let test_dangling_primary_is_not_absence () =
  with_temp_dir "keeper-primary-dangling" (fun base_path ->
    let keeper_name = "dangling-primary" in
    Persistence.update_result ~base_path ~keeper_name (fun q ->
      Queue.enqueue q (stimulus "retained" 1.0)) |> require_ok "seed primary";
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    let primary = Filename.concat dir Persistence.snapshot_filename in
    Unix.unlink primary;
    let missing_target = Filename.concat dir "missing-target" in
    Unix.symlink missing_target primary;
    (match Persistence.enqueue_stimulus_if_absent_result ~base_path ~keeper_name
       (stimulus "replacement" 2.0) with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "dangling primary link treated as first boot");
    Alcotest.(check string) "primary link retained" missing_target (Unix.readlink primary);
    Alcotest.(check bool) "missing target not created" false (Sys.file_exists missing_target);
    (match Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name with
     | Error (Persistence.State_failed (Persistence.File_rejected failure)) ->
       Alcotest.(check bool) "indirect entry is a deliberate content policy" true
         (failure.cause = Persistence.Invalid_entry
          && Persistence.recovery_decision (State_failed (File_rejected failure)) = Start_quarantine)
     | _ -> Alcotest.fail "indirect entry lost its classified rejection");
    let moved = Persistence.move_aside_undecodable_result ~base_path ~keeper_name
      ~rejected_path_of:(fun path -> path ^ ".rejected-indirect")
      |> require_ok "explicit indirect-entry quarantine" in
    Alcotest.(check string) "entry moved without following its target" missing_target
      (Unix.readlink moved.rejected_path))
;;

let test_classified_failures_preserve_quarantine_policy () =
  let snapshot_bytes = State.to_yojson State.empty |> Yojson.Safe.to_string in
  let cases =
    [ "snapshot-json", Persistence.Snapshot, "{", Persistence.Invalid_json
    ; "snapshot-schema", Persistence.Snapshot, "{}", Persistence.Invalid_content
    ; "snapshot-domain", Persistence.Snapshot,
        Yojson.Safe.to_string (`Assoc ["schema", `String Keeper_event_queue_schema.state]),
        Persistence.Invalid_content
    ; "wal-json", Persistence.Transition_wal, "{\n", Persistence.Invalid_json
    ; "wal-domain", Persistence.Transition_wal, "{}\n", Persistence.Invalid_content
    ; "wal-tail", Persistence.Transition_wal, "{", Persistence.Incomplete_wal_tail
    ] in
  List.iter (fun (keeper_name, file, bytes, cause) ->
    with_temp_dir "keeper-queue-classified" (fun base_path ->
      let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
      Fs_compat.mkdir_p dir;
      let snapshot = Filename.concat dir Persistence.snapshot_filename in
      let wal = Filename.concat dir Persistence.transition_wal_filename in
      let write path bytes = Out_channel.with_open_bin path (fun oc -> output_string oc bytes) in
      write snapshot snapshot_bytes;
      let path = match file with
        | Persistence.Snapshot -> snapshot
        | Transition_wal -> wal
        | Quarantine_intent -> Alcotest.fail "not a content fixture" in
      write path bytes;
      let failure = match Persistence.validate_existing_state_read_only_classified_result
        ~base_path ~keeper_name with
        | Error (Persistence.State_failed (Persistence.File_rejected failure)) -> failure
        | Error failure -> Alcotest.fail (Persistence.read_only_failure_to_string failure)
        | Ok _ -> Alcotest.fail "invalid durable bytes were accepted" in
      Alcotest.(check bool) "original cause retained" true (failure.cause = cause);
      Alcotest.(check string) "actual failed path retained" path failure.path;
      Alcotest.(check bool) "content permits explicit quarantine" true
        (Persistence.recovery_decision (State_failed (File_rejected failure)) = Start_quarantine);
      Alcotest.(check string) "validation does not truncate or replace bytes" bytes
        (In_channel.with_open_bin path In_channel.input_all);
      let cleanup : Fs_compat.private_jsonl_operation_failure =
        { operation = Close_transaction_data
        ; exception_ = Unix.Unix_error (Unix.EIO, "close", path)
        ; backtrace = Printexc.get_callstack 0 } in
      Alcotest.(check bool) "independent cleanup failure refuses recovery" true
        (Persistence.recovery_decision (State_failed (File_rejected
           { failure with cleanup_failure = Some cleanup })) = Refuse_recovery);
      List.iter (fun operational_cause ->
        Alcotest.(check bool) "operational cause refuses recovery" true
          (Persistence.recovery_decision (State_failed (File_rejected
             { failure with cause = operational_cause })) = Refuse_recovery))
        [Persistence.Io_failure; Inspection_failure; Coherence_failure; Quarantine_incomplete];
      let moved = Persistence.move_aside_undecodable_result ~base_path ~keeper_name
        ~rejected_path_of:(fun path -> path ^ ".rejected-classified")
        |> require_ok "explicit content quarantine" in
      Alcotest.(check string) "locked re-read names original failed path" path moved.path;
      Alcotest.(check string) "rejected bytes retained exactly" bytes
        (In_channel.with_open_bin moved.rejected_path In_channel.input_all))) cases
;;

let test_classified_absence_intent_and_inspection_are_distinct () =
  with_temp_dir "keeper-queue-operational" (fun base_path ->
    let keeper_name = "operational" in
    Persistence.load_state_result ~base_path ~keeper_name
    |> require_ok "ordinary absent queue remains empty" |> fun state ->
    Alcotest.(check bool) "missing queue is empty" true (Queue.is_empty (State.pending state));
    (match Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name with
     | Error ((Persistence.State_failed (Persistence.State_missing _)) as failure) ->
       Alcotest.(check bool) "missing durable state refuses recovery" true
         (Persistence.recovery_decision failure = Refuse_recovery)
     | _ -> Alcotest.fail "required absence lost its constructor");
    (match Persistence.validate_existing_state_read_only_classified_result
       ~base_path ~keeper_name:"invalid/keeper" with
     | Error ((Persistence.Owner_unresolved _) as failure) ->
       Alcotest.(check bool) "unresolved owner refuses recovery" true
         (Persistence.recovery_decision failure = Refuse_recovery)
     | _ -> Alcotest.fail "invalid owner lost its constructor");
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let intent = Filename.concat dir "event-queue-quarantine-v1.json" in
    let write path bytes = Out_channel.with_open_bin path (fun oc -> output_string oc bytes) in
    write intent "{";
    (match Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name with
     | Error (Persistence.State_failed (Persistence.File_rejected failure)) ->
       Alcotest.(check bool) "observed intent has its own cause" true
         (failure.file = Persistence.Quarantine_intent && failure.cause = Persistence.Quarantine_incomplete);
       Alcotest.(check bool) "observed intent permits only explicit validated resume" true
         (Persistence.recovery_decision (State_failed (File_rejected failure)) = Resume_quarantine);
       let cleanup : Fs_compat.private_jsonl_operation_failure =
         { operation = Close_transaction_data
         ; exception_ = Unix.Unix_error (Unix.EIO, "close", intent)
         ; backtrace = Printexc.get_callstack 0 } in
       Alcotest.(check bool) "cleanup failure forbids even journal resume" true
         (Persistence.recovery_decision (State_failed (File_rejected
            { failure with cleanup_failure = Some cleanup })) = Refuse_recovery)
     | _ -> Alcotest.fail "present malformed intent was not retained");
    (match Persistence.move_aside_undecodable_result ~base_path ~keeper_name
       ~rejected_path_of:(fun path -> path ^ ".rejected-inspection") with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "malformed journal was replaced");
    Alcotest.(check string) "journal bytes retained" "{" (In_channel.with_open_bin intent In_channel.input_all);
    Unix.unlink intent;
    Unix.rmdir dir;
    Unix.symlink (Filename.basename dir) dir;
    (* This produces real ELOOP even for privileged users. The failing object
       is journal inspection through an ancestor, not invalid JSON. *)
    (match Unix.lstat intent with
     | exception Unix.Unix_error (Unix.ELOOP, _, _) -> ()
     | _ -> Alcotest.fail "fixture did not produce actual ELOOP");
    (match Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name with
     | Error (Persistence.State_failed (Persistence.File_rejected failure)) ->
       Alcotest.(check bool) "inspection failure is not a present intent" true
         (failure.file = Persistence.Quarantine_intent && failure.cause = Persistence.Inspection_failure);
       Alcotest.(check bool) "inspection refuses recovery" true
         (Persistence.recovery_decision (State_failed (File_rejected failure)) = Refuse_recovery)
     | _ -> Alcotest.fail "inspection failure lost its constructor");
    (match Persistence.move_aside_undecodable_result ~base_path ~keeper_name
       ~rejected_path_of:(fun path -> path ^ ".rejected-inspection") with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "inspection failure started quarantine");
    Alcotest.(check string) "blocking entry remains" (Filename.basename dir) (Unix.readlink dir))
;;

let test_locked_quarantine_preserves_changed_snapshot () =
  List.iter (fun fail_inspection ->
    with_temp_dir "keeper-queue-changed-read" (fun base_path ->
      let keeper_name = "changed" in
      let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
      Fs_compat.mkdir_p dir;
      let snapshot = Filename.concat dir Persistence.snapshot_filename in
      let replacement = Filename.concat dir "replacement" in
      let retained = Filename.concat dir "retained" in
      let write path bytes = Out_channel.with_open_bin path (fun oc -> output_string oc bytes) in
      write snapshot "{";
      (match Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name with
       | Error (Persistence.State_failed (Persistence.File_rejected {cause=Persistence.Invalid_json; _})) -> ()
       | _ -> Alcotest.fail "initial rejection was not invalid JSON");
      let healthy = State.to_yojson State.empty |> Yojson.Safe.to_string in
      write snapshot healthy;
      write replacement healthy;
      Persistence.For_testing.reset_snapshot_cache_for_testing ();
      let interleaved = ref false in
      let result = Persistence.For_testing.move_aside_with_read_interleave
        ~base_path ~keeper_name ~rejected_path_of:(fun path -> path ^ ".rejected-changed")
        ~after_read:(fun () ->
          interleaved := true;
          if fail_inspection then Unix.rename snapshot retained
          else Unix.rename replacement snapshot) in
      Alcotest.(check bool) "authoritative locked read reached interleave" true !interleaved;
      (match result with
       | Error _ -> ()
       | Ok () -> Alcotest.fail "changed or uninspectable snapshot started quarantine");
      let actual = if fail_inspection then retained else snapshot in
      Alcotest.(check string) "current readable bytes retained" healthy
        (In_channel.with_open_bin actual In_channel.input_all);
      Alcotest.(check bool) "no quarantine journal published" false
        (Sys.file_exists (Filename.concat dir "event-queue-quarantine-v1.json"));
      Alcotest.(check bool) "no rejected destination created" false
        (Sys.file_exists (snapshot ^ ".rejected-changed")))) [false; true]
;;

let test_a_check_beside_a_live_writer_reads_again () =
  let with_queue name f =
    with_temp_dir name (fun base_path ->
      let keeper_name = "live-writer" in
      let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
      Fs_compat.mkdir_p dir;
      let write file bytes =
        let path = Filename.concat dir file in
        Out_channel.with_open_bin path (fun oc -> output_string oc bytes);
        path
      in
      let healthy = State.to_yojson State.empty |> Yojson.Safe.to_string in
      let snapshot = write Persistence.snapshot_filename healthy in
      Persistence.For_testing.reset_snapshot_cache_for_testing ();
      let rereads = ref 0 in
      let validate ~after_read ~before_reread =
        Persistence.For_testing.validate_existing_state_with_interleave ~base_path ~keeper_name
          ~after_read ~before_reread:(fun () ->
            incr rereads;
            if !rereads > 1 then failwith "the queue was read again without another write";
            before_reread ())
      in
      let classified () =
        Persistence.validate_existing_state_read_only_classified_result ~base_path ~keeper_name
      in
      f ~write ~healthy ~snapshot ~rereads ~validate ~classified)
  in
  let damaged = "{invalid-wal\n" in
  with_queue "keeper-queue-check-snapshot"
    (fun ~write ~healthy ~snapshot ~rereads ~validate ~classified:_ ->
    let replacement = write "replacement" healthy in
    let replaced = ref false in
    let result =
      validate
        ~after_read:(fun () ->
          if not !replaced then (
            replaced := true;
            Unix.rename replacement snapshot))
        ~before_reread:ignore
    in
    (match result with
     | Ok _ -> ()
     | Error detail ->
       Alcotest.fail ("a snapshot replaced during the read was refused: " ^ detail));
    Alcotest.(check int) "the replaced snapshot was read once more" 1 !rereads);
  with_queue "keeper-queue-check-wal"
    (fun ~write ~healthy:_ ~snapshot:_ ~rereads ~validate ~classified:_ ->
    let wal = ref None in
    let result =
      validate
        ~after_read:(fun () ->
          if Option.is_none !wal
          then wal := Some (write Persistence.transition_wal_filename damaged))
        ~before_reread:(fun () -> Option.iter Unix.unlink !wal)
    in
    (match result with
     | Ok _ -> ()
     | Error detail ->
       Alcotest.fail ("a WAL that moved during the read was judged: " ^ detail));
    Alcotest.(check int) "the moved WAL was read once more" 1 !rereads);
  with_queue "keeper-queue-check-still"
    (fun ~write ~healthy:_ ~snapshot:_ ~rereads ~validate ~classified ->
    let (_ : string) = write Persistence.transition_wal_filename damaged in
    (match validate ~after_read:ignore ~before_reread:ignore with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "a damaged WAL was accepted");
    Alcotest.(check int) "files that stay still are read once" 0 !rereads;
    match classified () with
    | Error failure ->
      Alcotest.(check bool) "their damage keeps its verdict" true
        (Persistence.recovery_decision failure = Persistence.Start_quarantine)
    | Ok _ -> Alcotest.fail "a damaged WAL was accepted")
;;

let test_settled_validation_bounds_retries_and_skips_unrelated_or_quarantine_failures () =
  let healthy = State.to_yojson State.empty |> Yojson.Safe.to_string in
  let damaged = "{invalid-wal\n" in
  let write path bytes = Out_channel.with_open_bin path (fun oc -> output_string oc bytes) in
  (* 1. Continuous concurrent snapshot replacement terminates in a bounded
        number of retries instead of spinning forever. *)
  with_temp_dir "keeper-queue-bounded-retries" (fun base_path ->
    let keeper_name = "bounded-retries" in
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let snapshot = Filename.concat dir Persistence.snapshot_filename in
    write snapshot healthy;
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let rereads = ref 0 in
    let step = ref 0 in
    let result =
      Persistence.For_testing.validate_existing_state_with_interleave
        ~base_path
        ~keeper_name
        ~after_read:(fun () ->
          incr step;
          let replacement = Filename.concat dir (Printf.sprintf "replacement-%d" !step) in
          write replacement healthy;
          Unix.rename replacement snapshot)
        ~before_reread:(fun () -> incr rereads)
    in
    (match result with
     | Ok _ -> Alcotest.fail "continuously changing snapshot must fail closed"
     | Error _ -> ());
    Alcotest.(check int) "retries are bounded at 8" 8 !rereads;
    Alcotest.(check int) "total read attempts are bounded at 9" 9 !step);
  (* 2. An unchanged failing snapshot is never retried when only the WAL moves. *)
  with_temp_dir "keeper-queue-unchanged-snapshot" (fun base_path ->
    let keeper_name = "unchanged-snapshot" in
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let snapshot = Filename.concat dir Persistence.snapshot_filename in
    let wal = Filename.concat dir Persistence.transition_wal_filename in
    (* Valid JSON so [read_json_if_present] reaches [after_read], then fails
       schema decode with [Invalid_content] while [snapshot] itself never moves. *)
    write snapshot "{}";
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let rereads = ref 0 in
    let result =
      Persistence.For_testing.validate_existing_state_with_interleave
        ~base_path
        ~keeper_name
        ~after_read:(fun () -> write wal "")
        ~before_reread:(fun () -> incr rereads)
    in
    (match result with
     | Ok _ -> Alcotest.fail "unchanged failing snapshot was accepted"
     | Error _ -> ());
    Alcotest.(check int)
      "unchanged failing snapshot is never retried when only WAL moves"
      0
      !rereads);
  (* 3. Quarantine_incomplete is never retried even when WAL changes during read. *)
  with_temp_dir "keeper-queue-no-quarantine-retry" (fun base_path ->
    let keeper_name = "no-quarantine-retry" in
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let snapshot = Filename.concat dir Persistence.snapshot_filename in
    let wal = Filename.concat dir Persistence.transition_wal_filename in
    let intent = Filename.concat dir "event-queue-quarantine-v1.json" in
    write snapshot healthy;
    write wal damaged;
    (match
       Persistence.For_testing.move_aside_with_sync
         ~base_path
         ~keeper_name
         ~rejected_path_of:(fun p -> p ^ ".rejected-q")
         ~sync_intent:(fun _ -> Error "stop before moving")
     with
     | Error _ -> ()
     | Ok () -> Alcotest.fail "expected paused quarantine staging");
    let journal = Fs_compat.load_file intent in
    Unix.unlink intent;
    Unix.unlink wal;
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let rereads = ref 0 in
    let result =
      Persistence.For_testing.validate_existing_state_with_interleave
        ~base_path
        ~keeper_name
        ~after_read:(fun () ->
          write wal "";
          write intent journal)
        ~before_reread:(fun () -> incr rereads)
    in
    (match result with
     | Ok _ -> Alcotest.fail "Quarantine_incomplete must be rejected"
     | Error _ -> ());
    Alcotest.(check int) "Quarantine_incomplete is never retried" 0 !rereads);
  (* 4. Eio retry releases the owner lock and yields cooperatively between attempts. *)
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  with_temp_dir "keeper-queue-retry-yield" (fun base_path ->
    let keeper_name = "retry-yield" in
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let snapshot = Filename.concat dir Persistence.snapshot_filename in
    let replacement = Filename.concat dir "replacement" in
    write snapshot healthy;
    write replacement healthy;
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let start_sibling, resolve_start_sibling = Eio.Promise.create () in
    let sibling_done, resolve_sibling_done = Eio.Promise.create () in
    let sibling_scheduled = ref false in
    let replaced = ref false in
    Eio.Switch.run @@ fun sw ->
    Eio.Fiber.fork ~sw (fun () ->
      Eio.Promise.await start_sibling;
      sibling_scheduled := true;
      let (_ : State.t) =
        Persistence.load_state_result ~base_path ~keeper_name
        |> require_ok "sibling load acquired owner lock during retry"
      in
      Eio.Promise.resolve resolve_sibling_done ());
    let result =
      Persistence.For_testing.validate_existing_state_with_interleave
        ~base_path
        ~keeper_name
        ~after_read:(fun () ->
          if not !replaced then (
            replaced := true;
            Unix.rename replacement snapshot;
            Eio.Promise.resolve resolve_start_sibling ()))
        ~before_reread:(fun () ->
          Alcotest.(check bool)
            "cooperative yield scheduled sibling fiber before retry"
            true
            !sibling_scheduled;
          Eio.Time.with_timeout_exn clock 5.0 (fun () -> Eio.Promise.await sibling_done))
    in
    match result with
    | Ok _ -> ()
    | Error detail -> Alcotest.fail ("expected settled validation to succeed: " ^ detail))
;;

let test_a_later_journal_cannot_erase_a_read_failure () =
  with_temp_dir "keeper-queue-guard-precedence" (fun base_path ->
    let keeper_name = "guard-precedence" in
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    Fs_compat.mkdir_p dir;
    let snapshot = Filename.concat dir Persistence.snapshot_filename in
    let wal = Filename.concat dir Persistence.transition_wal_filename in
    let intent = Filename.concat dir "event-queue-quarantine-v1.json" in
    let replacement = Filename.concat dir "replacement" in
    let rejected path = path ^ ".rejected-precedence" in
    let write path bytes = Out_channel.with_open_bin path (fun oc -> output_string oc bytes) in
    let healthy = State.to_yojson State.empty |> Yojson.Safe.to_string in
    let damaged = "{invalid-wal\n" in
    write snapshot healthy;
    write wal damaged;
    (* Obtain an actual production journal while stopping before its first
       move. Reuse these bytes; the fixture does not implement its codec. *)
    (match Persistence.For_testing.move_aside_with_sync ~base_path ~keeper_name
       ~rejected_path_of:rejected ~sync_intent:(fun _ -> Error "pause before first move") with
     | Error _ -> ()
     | Ok () -> Alcotest.fail "the staging interruption did not stop before moves");
    let journal = Fs_compat.load_file intent in
    Alcotest.(check string) "staging left the original WAL" damaged (Fs_compat.load_file wal);
    Unix.unlink intent;
    write replacement healthy;
    Persistence.For_testing.reset_snapshot_cache_for_testing ();
    let interleaved = ref false in
    let result = Persistence.For_testing.move_aside_with_read_interleave ~base_path ~keeper_name
      ~rejected_path_of:(fun _ -> Alcotest.fail "no new intent may be started")
      ~after_read:(fun () ->
        interleaved := true;
        Unix.rename replacement snapshot;
        let channel = Unix.openfile intent [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL] 0o600
          |> Unix.out_channel_of_descr in
        Fun.protect ~finally:(fun () -> close_out channel)
          (fun () -> output_string channel journal)) in
    Alcotest.(check bool) "snapshot replacement and journal appeared during locked read" true !interleaved;
    (match result with
     | Error _ -> ()
     | Ok () -> Alcotest.fail "the later journal erased the coherence failure");
    Alcotest.(check string) "the WAL was not moved before snapshot identity refusal" damaged
      (Fs_compat.load_file wal);
    Alcotest.(check bool) "no rejected WAL was created" false (Sys.file_exists (rejected wal));
    Alcotest.(check string) "the healthy replacement stays in place" healthy (Fs_compat.load_file snapshot);
    Alcotest.(check string) "the appearing journal is retained unchanged" journal (Fs_compat.load_file intent))
;;

let test_undecodable_primary_retains_wal_and_absence_recovers () =
  with_temp_dir "keeper-primary-wal-authority" (fun base_path ->
    let keeper_name = "primary-wal-authority" in
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      pending |> fun q -> Queue.enqueue q (stimulus "completed" 1.0)
              |> fun q -> Queue.enqueue q (stimulus "sibling" 2.0))
    |> require_ok "seed sibling sources";
    let selection = select_queue_entry ~base_path ~keeper_name
      ~now:3.0 ~ready:(fun _ -> true)
      |> require_ok "select" |> require_some "selection" in
    Persistence.terminalize_pending_turn_completed_result
      ~base_path ~keeper_name ~applied_at:4.0 ~selection ()
    |> require_ok "durably record completion" |> fun _ ->
    let dir = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
    let primary = Filename.concat dir Persistence.snapshot_filename in
    let wal = Filename.concat dir Persistence.transition_wal_filename in
    let read path = In_channel.with_open_bin path In_channel.input_all in
    let wal_bytes = read wal in
    Alcotest.(check bool) "real transition WAL exists" true (String.length wal_bytes > 0);
    let invalid = match Yojson.Safe.from_file primary with
      | `Assoc fields -> Yojson.Safe.to_string
          (`Assoc (("schema", `String "unsupported-schema") :: List.remove_assoc "schema" fields))
      | _ -> Alcotest.fail "primary was not an object" in
    Out_channel.with_open_bin primary (fun channel -> output_string channel invalid);
    (match Persistence.load_state_result ~base_path ~keeper_name with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "valid WAL replaced undecodable primary authority");
    (match Persistence.validate_existing_state_read_only_result ~base_path ~keeper_name with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "read-only validation ignored undecodable primary");
    (match Persistence.enqueue_stimulus_if_absent_result ~base_path ~keeper_name
       (stimulus "new-source" 5.0) with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "new source overwrote undecodable primary");
    Alcotest.(check string) "primary bytes retained" invalid (read primary);
    Alcotest.(check string) "WAL bytes retained" wal_bytes (read wal);
    (* Physical absence is the separate recovery contract. The complete WAL
       pre-state must recover the sibling and the exact completion receipt. *)
    Unix.unlink primary;
    let recovered = Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "WAL-only recovery after physical absence" in
    Alcotest.(check (list string)) "sibling recovered" ["sibling"]
      (post_ids (State.pending recovered));
    Alcotest.(check int) "completion outbox recovered" 1
      (List.length (State.transition_outbox recovered));
    let replay = Persistence.terminalize_pending_turn_completed_result
      ~base_path ~keeper_name ~applied_at:6.0 ~selection ()
      |> require_ok "completion replay after WAL-only recovery" in
    (match replay with
     | Persistence.Turn_terminal_committed (Persistence.Transition_already_applied _) -> ()
     | Persistence.Turn_terminal_committed
         (Persistence.Transition_applied _ | Persistence.Transition_committed_followup_failed _) ->
         Alcotest.fail "completion replay lost its disposition evidence"
     | Persistence.Turn_selection_withdrawn ->
         Alcotest.fail "turn terminal unexpectedly found its selection withdrawn");
    Alcotest.(check string) "unprojected recovery keeps WAL" wal_bytes (read wal))
;;

let test_durable_peek_ack_restart () =
  with_temp_dir "keeper-pending-v12" (fun base_path ->
    let keeper_name = "fresh-keeper" in
    Persistence.update_result ~base_path ~keeper_name (fun pending ->
      let pending = Queue.enqueue pending (stimulus "one" 1.0) in
      Queue.enqueue pending (stimulus "two" 2.0))
    |> require_ok "seed durable pending";
    let selected =
      select_queue_entry
        ~base_path
        ~keeper_name
        ~now:(Unix.gettimeofday ())
        ~ready:(fun _ -> true)
      |> require_ok "durable peek"
      |> require_some "durable selection"
    in
    let before =
      Persistence.load_pending_result ~base_path ~keeper_name
      |> require_ok "load before ack"
    in
    Alcotest.(check (list string)) "peek persisted no mutation" [ "one"; "two" ] (post_ids before);
    Persistence.ack_pending_result ~base_path ~keeper_name ~selection:selected ()
    |> require_ok "durable exact ack";
    let restarted =
      Persistence.load_pending_result ~base_path ~keeper_name
      |> require_ok "restart load"
    in
    Alcotest.(check (list string)) "restart sees only unacked source" [ "two" ] (post_ids restarted))
;;

let suites =
  [ ( "reading the stored queue"
    , [ Alcotest.test_case "durable peek ack restart" `Quick test_durable_peek_ack_restart
      ; Alcotest.test_case "undecodable primary retains WAL; absence recovers"
            `Quick test_undecodable_primary_retains_wal_and_absence_recovers
      ; Alcotest.test_case "dangling primary is not absence"
            `Quick test_dangling_primary_is_not_absence
      ; Alcotest.test_case "primary replacement cannot poison cache"
            `Quick test_primary_replacement_cannot_poison_cache
      ; Alcotest.test_case "classified failures preserve explicit quarantine policy"
            `Quick test_classified_failures_preserve_quarantine_policy
      ; Alcotest.test_case "absence, journal and actual inspection failure stay distinct"
            `Quick test_classified_absence_intent_and_inspection_are_distinct
      ; Alcotest.test_case "locked quarantine preserves a changed snapshot"
            `Quick test_locked_quarantine_preserves_changed_snapshot
      ; Alcotest.test_case "a check beside a live writer reads a moved queue again"
            `Quick test_a_check_beside_a_live_writer_reads_again
      ; Alcotest.test_case "settled validation bounds retries and skips quarantine or unrelated moves"
            `Quick test_settled_validation_bounds_retries_and_skips_unrelated_or_quarantine_failures
      ; Alcotest.test_case "a later journal cannot erase an original read failure"
            `Quick test_a_later_journal_cannot_erase_a_read_failure
      ; Alcotest.test_case
            "checkpoint retention spends the caller snapshot"
            `Quick
            test_checkpoint_retention_spends_the_caller_snapshot
      ] )
  ]
