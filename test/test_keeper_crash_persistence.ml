(** Tests for Keeper_crash_persistence — crash records reach the store. *)

open Masc

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path then begin
      Sys.readdir path
      |> Array.iter (fun name -> rm_rf (Filename.concat path name));
      (try Unix.rmdir path with Unix.Unix_error _ -> ())
    end else
      (try Sys.remove path with Sys_error _ -> ())

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);

  let with_eio_guard f =
    Eio_guard.enable ();
    Fun.protect ~finally:Eio_guard.disable f
  in

  let test_crash_persistence_enqueue_read () =
    with_eio_guard @@ fun () ->
    let tmp_dir = Filename.temp_dir "masc_crash_" "" in
    let clock = Eio.Stdenv.clock env in
    Eio.Switch.run @@ fun sw ->
    Keeper_crash_persistence.start_drain_fiber ~sw ~clock;
    let store_root = Dated_jsonl.Store.root_of_masc_dir tmp_dir in
    Keeper_crash_persistence.enqueue_record
      ~store_root ~name:"test-keeper"
      ~ts:1000.0 ~reason:"heartbeat_failures" ~restart_count:1;
    Keeper_crash_persistence.enqueue_record
      ~store_root ~name:"test-keeper"
      ~ts:1010.0 ~reason:"exception" ~restart_count:2;
    (* Wait for drain fiber to flush (drain interval = 2s) *)
    Eio.Time.sleep clock 3.0;
    let crashes =
      Keeper_crash_persistence.recent_crashes
        ~store_root ~name:"test-keeper" ~max_entries:10
    in
    Alcotest.(check bool) "has crash events" true (List.length crashes >= 2);
    Alcotest.(check bool) "rows are under the keeper's crash-events folder" true
      (Sys.is_directory (Filename.concat tmp_dir "keepers/test-keeper/crash-events"));
    (match crashes with
     | first :: _ ->
         let open Yojson.Safe.Util in
         let reason = member "reason" first |> to_string in
         Alcotest.(check bool) "reason is string" true (String.length reason > 0);
         let rc = member "restart_count" first |> to_int in
         Alcotest.(check bool) "restart_count >= 1" true (rc >= 1)
     | [] -> Alcotest.fail "no crashes read back");
    rm_rf tmp_dir
  in

  let test_crash_tail_is_written_when_the_switch_closes () =
    with_eio_guard @@ fun () ->
    let tmp_dir = Filename.temp_dir "masc_crash_tail_" "" in
    let clock = Eio.Stdenv.clock env in
    let store_root = Dated_jsonl.Store.root_of_masc_dir tmp_dir in
    (* No sleep. The record is enqueued inside the drain interval and the
       switch closes before the fiber's next wake -- which is what a server
       shutdown looks like from here, and when a crash record is most likely
       to be waiting. *)
    Eio.Switch.run (fun sw ->
      Keeper_crash_persistence.start_drain_fiber ~sw ~clock;
      Keeper_crash_persistence.enqueue_record
        ~store_root ~name:"tail-keeper"
        ~ts:2000.0 ~reason:"shutdown" ~restart_count:7);
    let crashes =
      Keeper_crash_persistence.recent_crashes
        ~store_root ~name:"tail-keeper" ~max_entries:10
    in
    Alcotest.(check int) "the queued tail reached the store" 1 (List.length crashes);
    rm_rf tmp_dir
  in

  Alcotest.run "keeper_crash_persistence"
    [
      ( "store",
        [
          Alcotest.test_case "enqueue and read" `Slow
            test_crash_persistence_enqueue_read;
          Alcotest.test_case "crash tail is written when the switch closes" `Quick
            test_crash_tail_is_written_when_the_switch_closes;
        ] );
    ]
