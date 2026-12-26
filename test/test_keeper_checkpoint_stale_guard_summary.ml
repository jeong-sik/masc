open Alcotest
open Masc
open Test_keeper_checkpoint_stale_guard_fixture

(* RFC main-domain-scheduler-latency §8 P4b. After a save, the store answers
   the save watermark and the message count from its canonical summary while
   the file on disk is the one it wrote. The file is made unreadable to show
   that neither answer reads it. *)
let test_byte_count_from_summary_without_reading () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "byte-count-no-read" in
  save_ok
    ~session_dir
    (make_checkpoint ~session_id:sid ~turn_count:3 ~marker:"three")
    "save turn 3";
  let path =
    Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:sid
  in
  let on_disk = (Unix.stat path).Unix.st_size in
  Unix.chmod path 0o000;
  Fun.protect ~finally:(fun () -> Unix.chmod path 0o644) @@ fun () ->
  (match Keeper_checkpoint_store.canonical_byte_count ~session_dir ~session_id:sid with
   | Ok (Some bytes) -> check int "byte count is the file's size" on_disk bytes
   | Ok None -> fail "byte count reported no checkpoint"
   | Error _ -> fail "byte count read the unreadable file");
  match Keeper_checkpoint_store.canonical_byte_count ~session_dir ~session_id:"absent" with
  | Ok None -> ()
  | Ok (Some _) -> fail "an absent session reported bytes"
  | Error _ -> fail "an absent session is not a store error"
;;

let test_summary_answers_watermark_and_count_without_reading () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "summary-no-read" in
  save_ok
    ~session_dir
    (make_checkpoint ~session_id:sid ~turn_count:3 ~marker:"three")
    "save turn 3";
  let path =
    Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:sid
  in
  Unix.chmod path 0o000;
  Fun.protect ~finally:(fun () -> Unix.chmod path 0o644) @@ fun () ->
  (match
     Keeper_checkpoint_store.canonical_message_count ~session_dir ~session_id:sid
   with
   | Ok (Some count) -> check int "message count from the summary" 2 count
   | Ok None -> fail "summary reported no checkpoint"
   | Error _ -> fail "message count read the unreadable file");
  match
    Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
      ~history_retained:(history_retained ())
      ~session_dir
      (make_checkpoint ~session_id:sid ~turn_count:2 ~marker:"stale")
  with
  | Ok
      (Keeper_checkpoint_store.Stale_noop
         { incoming_turn_count = 2; known_turn_count = 3 }) -> ()
  | Ok (Keeper_checkpoint_store.Stale_noop _) ->
    fail "stale verdict carried other turn counts"
  | Ok (Keeper_checkpoint_store.Saved _) -> fail "a stale turn was saved"
  | Error e -> fail ("watermark read the unreadable file: " ^ e)
;;

(* Without a summary the message count is the head's: no object is read. *)
let test_a_message_count_without_a_summary_reads_no_object () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "count-from-head" in
  ignore
    (Masc_test_deps.write_checkpoint_head ~session_dir
       ~path:(Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:sid)
       (make_checkpoint ~session_id:sid ~turn_count:1 ~marker:"one")
     : string);
  Fs_compat.remove_tree (Filename.concat session_dir Keeper_checkpoint_object_store.dirname);
  match Keeper_checkpoint_store.canonical_message_count ~session_dir ~session_id:sid with
  | Ok (Some count) -> check int "the head's message count" 2 count
  | Ok None -> fail "the head was not found"
  | Error error ->
    fail ("the count read the objects: " ^ Keeper_checkpoint_store.checkpoint_load_error_to_string error)
;;

let test_a_message_count_refuses_an_overflowing_head () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "overflowing-head-count" in
  let path = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:sid in
  ignore
    (Masc_test_deps.write_checkpoint_head ~session_dir ~path
       (make_checkpoint ~session_id:sid ~turn_count:1 ~marker:"one") : string);
  let digest = `String (String.make 64 'a') in
  let history =
    `Assoc
      [ "segment", `Null
      ; "turns", `List [ `Assoc [ "bundle", digest; "messages", `Int max_int; "chain", digest ] ]
      ; "open", `List [ digest ]
      ]
  in
  let bytes =
    match Yojson.Safe.from_string (Fs_compat.load_file path) with
    | `Assoc fields ->
      `Assoc (List.map (fun (name, value) -> if String.equal name "history" then name, history else name, value) fields)
      |> Yojson.Safe.to_string
    | _ -> fail "saved head must be an object"
  in
  let channel = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out channel) (fun () -> output_string channel bytes);
  match Keeper_checkpoint_store.canonical_message_count ~session_dir ~session_id:sid with
  | Error (Keeper_checkpoint_store.Parse_error _) -> ()
  | Ok _ | Error _ -> fail "an overflowing head must be refused as a parse error"
;;

(* A list row comes from the head and the newest message with text; a
   canonical that names another session is refused. *)
let test_a_summary_shows_the_head_and_the_newest_text () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "summary-row" in
  save_ok ~session_dir (make_checkpoint ~session_id:sid ~turn_count:3 ~marker:"newest") "save";
  let latest (message : Agent_core.Types.message) =
    match Agent_core.Types.text_of_message message with
    | "" -> None
    | text -> Some text
  in
  (match Keeper_checkpoint_store.summarize_canonical ~session_dir ~session_id:sid ~latest with
   | Ok summary ->
     check int "message count" 2 summary.message_count;
     check (option string) "newest text" (Some "newest") summary.latest;
     check (float 0.) "creation time" 1000.0 summary.created_at;
     check (option string) "no system prompt" None summary.system_prompt
   | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error));
  let other = "summary-other" in
  ignore
    (Masc_test_deps.write_checkpoint_head ~session_dir
       ~path:(Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:other)
       (make_checkpoint ~session_id:sid ~turn_count:3 ~marker:"newest")
     : string);
  match Keeper_checkpoint_store.summarize_canonical ~session_dir ~session_id:other ~latest with
  | Error (Keeper_checkpoint_store.Store_error _) -> ()
  | Error error ->
    fail ("refused as another error: " ^ Keeper_checkpoint_store.checkpoint_load_error_to_string error)
  | Ok _ -> fail "a canonical of another session was shown"
;;

(* An exception in one preview must remain an error for that row, while a
   cancellation still stops its caller. *)
let test_a_summary_isolates_exceptions_and_propagates_cancellation () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let session_id = "summary-exception" in
  let snapshot_id = "summary-exception-archive" in
  let checkpoint = make_checkpoint ~session_id ~turn_count:3 ~marker:"newest" in
  let canonical = Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id in
  let archive = Keeper_checkpoint_store.agent_core_history_path ~session_dir ~snapshot_id in
  ignore (Masc_test_deps.write_checkpoint_head ~session_dir ~path:canonical checkpoint : string);
  ignore (Masc_test_deps.write_checkpoint_head ~session_dir ~path:archive checkpoint : string);
  let raises _ = raise (Failure "preview failed") in
  (match Keeper_checkpoint_store.summarize_canonical ~session_dir ~session_id ~latest:raises with
   | Error (Keeper_checkpoint_store.Read_failed { cause = Keeper_checkpoint_store.Read_raised; _ }) -> ()
   | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
   | Ok _ -> fail "a canonical preview exception became a success");
  (match Keeper_checkpoint_store.summarize_agent_core_history_file ~session_dir ~snapshot_id ~latest:raises with
   | Error (Keeper_checkpoint_store.Io_error _) -> ()
   | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
   | Ok _ -> fail "an archive preview exception became a success");
  let cancel _ = raise (Eio.Cancel.Cancelled (Failure "preview cancelled")) in
  (match Keeper_checkpoint_store.summarize_agent_core_history_file ~session_dir ~snapshot_id ~latest:cancel with
   | exception Eio.Cancel.Cancelled cause ->
     check bool "cancellation cause is retained" true (cause = Failure "preview cancelled")
   | Error _ | Ok _ -> fail "archive cancellation was swallowed")
;;

(* A save reaches the canonical through the session root's resolved path. A
   reader handed the root's symlinked spelling finds the summary that save
   published, without reading the file. *)
let test_summary_found_through_a_symlinked_session_root () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let real_session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir real_session_dir) @@ fun () ->
  let real_root = Filename.dirname real_session_dir in
  let linked_root = real_root ^ "-link" in
  Unix.symlink real_root linked_root;
  Fun.protect ~finally:(fun () -> Unix.unlink linked_root) @@ fun () ->
  let session_dir = Filename.concat linked_root (Filename.basename real_session_dir) in
  let sid = "summary-through-link" in
  save_ok
    ~session_dir
    (make_checkpoint ~session_id:sid ~turn_count:3 ~marker:"three")
    "save turn 3";
  let path =
    Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:sid
  in
  Unix.chmod path 0o000;
  Fun.protect ~finally:(fun () -> Unix.chmod path 0o644) @@ fun () ->
  match Keeper_checkpoint_store.canonical_message_count ~session_dir ~session_id:sid with
  | Ok (Some count) -> check int "message count from the summary" 2 count
  | Ok None -> fail "summary reported no checkpoint"
  | Error _ -> fail "message count read the unreadable file through the link"
;;

(* A canonical file replaced behind the store (another process, an operator)
   is a new inode, so the summary no longer matches and the next answer
   parses the file; a removed file answers as no checkpoint. *)
(* The canonical read goes through the owned-file reader: a canonical path
   that is a symbolic link out of the session's ownership chain is refused
   as an I/O error instead of being followed. *)
let test_checkpoint_read_refuses_a_symlinked_canonical_file () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "symlinked-canonical" in
  save_ok
    ~session_dir
    (make_checkpoint ~session_id:sid ~turn_count:1 ~marker:"one")
    "save turn 1";
  (match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:sid with
   | Ok checkpoint -> check int "regular canonical file loads" 1 checkpoint.turn_count
   | Error error ->
     failf "regular canonical file failed: %s"
       (Keeper_checkpoint_store.checkpoint_load_error_to_string error));
  let path =
    Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:sid
  in
  let outside = Filename.temp_file "ckpt_outside_" ".json" in
  Fun.protect ~finally:(fun () -> try Sys.remove outside with Sys_error _ -> ()) @@ fun () ->
  Out_channel.with_open_bin outside (fun channel ->
    output_string channel (In_channel.with_open_bin path In_channel.input_all));
  Sys.remove path;
  Unix.symlink outside path;
  match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:sid with
  | Error (Keeper_checkpoint_store.Io_error _) -> ()
  | Error error ->
    failf "symlinked canonical file refused with the wrong class: %s"
      (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
  | Ok _ -> fail "symlinked canonical file was followed"

let test_summary_follows_a_checkpoint_replaced_behind_it () =
  Eio_main.run @@ fun env ->
  ensure_fs env;
  Eio.Switch.run @@ fun _sw ->
  let session_dir = temp_dir () in
  Fun.protect ~finally:(fun () -> cleanup_dir session_dir) @@ fun () ->
  let sid = "summary-replaced" in
  save_ok
    ~session_dir
    (make_checkpoint ~session_id:sid ~turn_count:1 ~marker:"one")
    "save turn 1";
  let path =
    Keeper_checkpoint_store.agent_core_checkpoint_path ~session_dir ~session_id:sid
  in
  let replacement =
    let base = make_checkpoint ~session_id:sid ~turn_count:5 ~marker:"five" in
    { base with
      messages =
        base.messages
        @ [ Agent_core.Types.
              { origin = Llm_provider.Types.Conversation;  role = User
              ; content = [ Text "again" ]
              ; name = None
              ; tool_call_id = None
              ; metadata = []
              }
          ]
    }
  in
  let staged = path ^ ".replacement" in
  ignore (Masc_test_deps.write_checkpoint_head ~session_dir ~path:staged replacement : string);
  Sys.rename staged path;
  (match
     Keeper_checkpoint_store.canonical_message_count ~session_dir ~session_id:sid
   with
   | Ok (Some count) -> check int "message count of the replacement" 3 count
   | Ok None -> fail "replacement reported no checkpoint"
   | Error _ -> fail "replacement could not be read");
  (match
     Keeper_checkpoint_store.save_agent_core_classified ~boundary:Agent_core.Checkpoint_objects.Turn_closes
       ~history_retained:(history_retained ())
       ~session_dir
       (make_checkpoint ~session_id:sid ~turn_count:4 ~marker:"four")
   with
   | Ok
       (Keeper_checkpoint_store.Stale_noop
          { incoming_turn_count = 4; known_turn_count = 5 }) -> ()
   | Ok (Keeper_checkpoint_store.Stale_noop _) ->
     fail "stale verdict carried other turn counts"
   | Ok (Keeper_checkpoint_store.Saved _) ->
     fail "the watermark still answered from the old summary"
   | Error e -> fail ("save failed: " ^ e));
  Sys.remove path;
  match
    Keeper_checkpoint_store.canonical_message_count ~session_dir ~session_id:sid
  with
  | Ok None -> ()
  | Ok (Some _) -> fail "a removed checkpoint still answered from the summary"
  | Error _ -> fail "a removed checkpoint was reported as an error"
;;

let suites =
  [ ( "summary"
    , [ test_case "summary answers watermark and count without reading" `Quick
            test_summary_answers_watermark_and_count_without_reading
      ; test_case "summary found through a symlinked session root" `Quick
            test_summary_found_through_a_symlinked_session_root
      ; test_case "byte count comes from the summary without reading" `Quick
            test_byte_count_from_summary_without_reading
      ; test_case "summary follows a checkpoint replaced behind it" `Quick
            test_summary_follows_a_checkpoint_replaced_behind_it
      ; test_case "canonical read refuses a symlinked file" `Quick
            test_checkpoint_read_refuses_a_symlinked_canonical_file
      ; test_case "a message count without a summary reads no object" `Quick
            test_a_message_count_without_a_summary_reads_no_object
      ; test_case "a message count refuses an overflowing head" `Quick
            test_a_message_count_refuses_an_overflowing_head
      ; test_case "a summary shows the head and the newest text" `Quick
            test_a_summary_shows_the_head_and_the_newest_text
      ; test_case "a summary isolates exceptions and propagates cancellation" `Quick
            test_a_summary_isolates_exceptions_and_propagates_cancellation
      ] )
  ]
