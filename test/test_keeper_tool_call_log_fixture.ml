open Masc

(* [Keeper_tool_call_log.read_recent] and
   [Dashboard_http_tool_quality.aggregate_summary] answer [Error Index_unavailable]
   when the read index cannot be read (audit F397). Every case in this file
   exercises rows, so the failure is the case's failure. *)
let read_recent ?keeper_name ?n () =
  match Keeper_tool_call_log.read_recent ?keeper_name ?n () with
  | Ok rows -> rows
  | Error (Keeper_tool_call_log.Index_unavailable detail) -> Alcotest.fail detail

let eio_test name fn =
  Alcotest.test_case name `Quick (fun () ->
    Eio_main.run @@ fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    fn ())

let digest_of_digit digit =
  Result.get_ok (Agent_core_sha256.of_hex (String.make 64 digit))

let counter = ref 0

let with_tmp_log f =
  incr counter;
  let dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "test-keeper-tool-call-log-%d-%d-%d"
       (Unix.getpid ()) !counter
       (int_of_float (Unix.gettimeofday () *. 1000.0))) in
  Fs_compat.mkdir_p dir;
  Keeper_tool_call_log.reset_for_testing ();
  Keeper_tool_call_log.init ~base_path:dir ();
  Fun.protect
    ~finally:(fun () ->
      Keeper_tool_call_log.reset_for_testing ();
      Fs_compat.remove_tree dir)
    (fun () -> f ())

let with_tmp_log_dir f =
  incr counter;
  let dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "test-keeper-tool-call-log-%d-%d-%d"
       (Unix.getpid ()) !counter
       (int_of_float (Unix.gettimeofday () *. 1000.0))) in
  Fs_compat.mkdir_p dir;
  Keeper_tool_call_log.reset_for_testing ();
  Keeper_tool_call_log.init ~base_path:dir ();
  Fun.protect
    ~finally:(fun () ->
      Keeper_tool_call_log.reset_for_testing ();
      Fs_compat.remove_tree dir)
    (fun () -> f dir)

let with_tmp_corrupt_tool_call_store f =
  incr counter;
  let dir = Filename.concat (Filename.get_temp_dir_name ())
    (Printf.sprintf "test-keeper-tool-call-log-corrupt-%d-%d-%d"
       (Unix.getpid ()) !counter
       (int_of_float (Unix.gettimeofday () *. 1000.0))) in
  let masc_root = Filename.concat dir ".masc" in
  Fs_compat.mkdir_p masc_root;
  Fs_compat.save_file (Filename.concat masc_root "tool_calls") "not a directory";
  Keeper_tool_call_log.reset_for_testing ();
  Keeper_tool_call_log.init ~base_path:dir ();
  Fun.protect
    ~finally:(fun () ->
      Keeper_tool_call_log.reset_for_testing ();
      Fs_compat.remove_tree dir)
    (fun () -> f ~dir ~masc_root)

(* A caller that observed no projection says so with [Unknown]; the row
   keeps that case, and with no typed disposition either it claims no
   execution verdict anywhere: no [success] shadow and no [action_radius]
   that would have to pick a side. *)
let board_comment_fact suffix =
  let json = `Assoc
      [ "schema", `String Board_tool_evidence.schema
      ; "kind", `String "comment_added"
      ; "post_id", `String "p-board-evidence"
      ; "comment_id", `String ("c-" ^ String.make 32 suffix)
      ; "parent_id", `Null; "author", `String "epsilon" ] in
  match Board_tool_evidence.of_yojson json with
  | Ok fact -> fact
  | Error detail -> Alcotest.fail detail

let log_store () =
  match Keeper_tool_call_log.store () with
  | Some store -> store
  | None -> Alcotest.fail "the log has no store"
;;
