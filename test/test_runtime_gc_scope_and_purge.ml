open Alcotest

module Workspace = Masc.Workspace
module Shutdown = Masc.Keeper_shutdown_types
module B = Tool_blob_store
module O = Tool_output
module M = Tool_blob_maintenance
module S = Tool_blob_sweep
module Att = Attachment_store
module Board = Masc_board_handlers.Board_paths
module Digest_set = Set.Make (Agent_core_sha256)

let scope = Server_tool_blob_scope.scope

let write path text =
  Fs_compat.mkdir_p (Filename.dirname path);
  Fs_compat.save_file path text
;;

let gif_with_rgb r g b =
  Printf.sprintf
    "GIF89a\x01\x00\x01\x00\x80\x00\x00%c%c%c\xff\xff\xff\x00\x00\x00\x21\xf9\x04\x01\x00\x00\x00\x00\x2c\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02\x44\x01\x00\x3b"
    (Char.chr r)
    (Char.chr g)
    (Char.chr b)
;;

let with_temp_root prefix f =
  Adopted_workspace.with_adopted None @@ fun () ->
  Eio_main.run @@ fun _env ->
  let base_path = Filename.temp_dir prefix "" |> Unix.realpath in
  Config_dir_resolver.reset ();
  Fun.protect
    ~finally:(fun () ->
      Config_dir_resolver.reset ();
      Fs_compat.remove_tree base_path)
    (fun () ->
      Fs_compat.mkdir_p (Common.masc_dir_from_base_path ~base_path);
      f base_path)
;;

let with_base_path prefix f =
  with_temp_root prefix @@ fun base_path ->
  let config = Workspace.default_config base_path in
  let (_ : string) = Workspace.init config ~agent_name:None in
  let resolved_base = config.Workspace.base_path in
  Fs_compat.mkdir_p
    (Filename.dirname
       (Config_dir_resolver.runtime_toml_path_for_base_path
          ~base_path:resolved_base));
  f config resolved_base
;;

let test_scope_classifies_all_added_root_entries () =
  with_temp_root "gc-scope-roots-" @@ fun base_path ->
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let files =
    [ Masc.Lane_webhook_ingress_store.database_filename
    ; Masc.Lane_webhook_ingress_store.database_filename ^ Common.sqlite_wal_suffix
    ; Keeper_fork_store.database_filename
    ; Keeper_fork_store.database_filename ^ Common.sqlite_shm_suffix
    ; Masc.Goal_criterion_review.filename
    ; Masc.Goal_criterion_review.filename ^ Common.recovery_mirror_suffix
    ; Board.persisted_filename Board.Deletion
    ; Board.persisted_filename Board.Deletion ^ File_lock_eio.lock_suffix
    ; Masc.Keeper_input_marker.file_name
    ]
  in
  let dirs =
    [ Masc.Keeper_isolated_walk.forks_dirname
    ; Masc.Keeper_storage.registry_dirname
    ; Common.logs_dirname
    ; Masc.Exact_lane_run_registry.payload_dirname
    ; Masc.Keeper_chat_event_log.events_dirname
    ; Masc.Keeper_chat_event_log.turn_events_dirname
    ; Masc.Keeper_memory_postcard_store.scenes_dirname
    ; Masc.Keeper_host_exchange.dirname
    ; Common.patchbay_dirname
    ; Playground_paths.dirname
    ; Server_tls_material.tls_dirname
    ; Masc.Verifier_review_execution.dirname
    ; Web_push_file.dir_name
    ; Common.connectors_dirname
    ; Common.cache_dirname
    ; Masc.Install_secret_store.dirname
    ]
  in
  List.iter (fun name -> write (Filename.concat masc_dir name) "") files;
  List.iter (fun name -> Fs_compat.mkdir_p (Filename.concat masc_dir name)) dirs;
  match M.unclassified_entries ~base_path scope with
  | Ok entries ->
    check
      (list string)
      "all added active roots and derived sidecars are classified"
      []
      (List.map M.unclassified_entry_to_string entries);
    check
      bool
      "verifier-executions is classified as an in-scope reference owner"
      true
      (List.mem
         (Filename.concat masc_dir Masc.Verifier_review_execution.dirname)
         (M.consumer_paths scope ~base_path))
  | Error err -> fail (M.error_to_string err)
;;

let test_verifier_execution_checkpoint_keeps_history_media_live () =
  with_temp_root "gc-scope-verifier-exec-" @@ fun base_path ->
  let store = B.create ~base_path in
  let (O.Stored live) =
    B.put store ~bytes:"verifier checkpoint image" ~mime:"image/png"
  in
  let (O.Stored orphan) =
    B.put store ~bytes:"verifier checkpoint orphan" ~mime:"text/plain"
  in
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let digest = String.make 64 'a' in
  let checkpoint_path =
    List.fold_left
      Filename.concat
      masc_dir
      [ Masc.Verifier_review_execution.dirname
      ; digest
      ; Common.masc_dirname
      ; Common.keepers_runtime_dirname
      ; "completion-review-" ^ digest
      ; "request-executions"
      ; "01900000-0000-7000-8000-000000000001"
      ; "journal"
      ; "checkpoint.json"
      ]
  in
  write
    checkpoint_path
    (Yojson.Safe.to_string
       (`Assoc
         [ "node", `String "checkpoint_snapshot"
         ; ( "messages"
           , `List
               [ `Assoc
                   [ "role", `String "tool"
                   ; "origin", `String "tool_result"
                   ; ( "content"
                     , `List
                         [ `Assoc
                             [ "type", `String "image"
                             ; ( "source"
                               , `Assoc
                                   [ "type", `String "stored"
                                   ; "media_type", `String "image/png"
                                   ; "sha256", `String (Agent_core_sha256.to_hex live.O.sha256)
                                   ; "bytes", `Int live.O.bytes
                                   ] )
                             ]
                         ] )
                   ]
               ] )
         ]));
  (match M.live_references ~base_path ~scope with
   | Error err -> fail (M.error_to_string err)
   | Ok refs ->
     check bool "verifier checkpoint history media sha256 stays live" true
       (M.holds_history_media refs ~sha256:live.O.sha256);
     check bool "unreferenced orphan blob is not live history media" false
       (M.holds_history_media refs ~sha256:orphan.O.sha256));
  match S.scan ~unused_seconds:Masc_time_constants.day ~base_path ~scope with
  | Error err -> fail (S.error_to_string err)
  | Ok (report, _) ->
    check (list string) "no unclassified entries" [] report.S.unclassified;
    check int "no malformed reference warnings" 0
      (List.length report.S.malformed_warnings);
    check int "live blob in verifier checkpoint is protected" 1
      report.S.live_digests;
    check int "both blobs observed" 2 report.S.blobs;
    check int "only the orphan is unreferenced" 1 report.S.unreferenced
;;

let test_exact_lane_payloads_keep_tool_blobs_live () =
  with_temp_root "gc-scope-exact-payloads-" @@ fun base_path ->
  let store = B.create ~base_path in
  let (O.Stored live) = B.put store ~bytes:"exact lane live blob" ~mime:"text/plain" in
  let (O.Stored _orphan) = B.put store ~bytes:"exact lane orphan blob" ~mime:"text/plain" in
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let payload_path =
    List.fold_left
      Filename.concat
      masc_dir
      [ Masc.Exact_lane_run_registry.payload_dirname; "run-1"; "input-abc.json" ]
  in
  write
    payload_path
    (Yojson.Safe.to_string
       (`Assoc [ "output_ref", `String (O.encode_for_agent_core (O.Stored live)) ]));
  match S.scan ~unused_seconds:Masc_time_constants.day ~base_path ~scope with
  | Error err -> fail (S.error_to_string err)
  | Ok (report, _) ->
    check (list string) "no unclassified entries" [] report.S.unclassified;
    check int "live blob in exact-lane payload is protected" 1 report.S.live_digests;
    check int "both blobs observed" 2 report.S.blobs;
    check int "only the orphan is unreferenced" 1 report.S.unreferenced
;;

let test_chat_and_turn_events_protect_attachments_without_blob_parse () =
  with_temp_root "gc-scope-event-attachments-" @@ fun base_path ->
  let store = Att.create ~base_path in
  let m_chat =
    Att.put
      ~origin:Att.User_upload
      ~created_by:"op"
      ~retention:Att.Durable
      store
      ~bytes:(gif_with_rgb 255 0 0)
    |> Result.get_ok
  in
  let m_turn =
    Att.put
      ~origin:Att.User_upload
      ~created_by:"op"
      ~retention:Att.Durable
      store
      ~bytes:(gif_with_rgb 0 255 0)
    |> Result.get_ok
  in
  let m_orphan =
    Att.put
      ~origin:Att.User_upload
      ~created_by:"op"
      ~retention:Att.Durable
      store
      ~bytes:(gif_with_rgb 0 0 255)
    |> Result.get_ok
  in
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let chat_log =
    List.fold_left
      Filename.concat
      masc_dir
      [ Masc.Keeper_chat_event_log.events_dirname; "k1"; "op1.jsonl" ]
  in
  let turn_log =
    List.fold_left
      Filename.concat
      masc_dir
      [ Masc.Keeper_chat_event_log.turn_events_dirname; "k1"; "t1.jsonl" ]
  in
  write
    chat_log
    (Printf.sprintf
       "{\"type\":\"text_delta\",\"text\":\"[masc:blob \"}\n\
        {\"type\":\"attachment_emitted\",\"attachment_id\":\"%s\"}\n"
       m_chat.Att.id);
  write
    turn_log
    (Printf.sprintf
       "{\"type\":\"attachment_emitted\",\"attachment_id\":\"%s\"}\n"
       m_turn.Att.id);
  (match S.scan ~unused_seconds:Masc_time_constants.day ~base_path ~scope with
   | Error err -> fail (S.error_to_string err)
   | Ok (report, _) ->
     check (list string) "event logs stay classified cleanly" [] report.S.unclassified);
  match S.scan_attachment_reachability ~base_path ~scope with
  | Error err -> fail err
  | Ok reach ->
    check int "total attachment blobs" 3 reach.S.total_blobs;
    check bool "chat event attachment stays live" true
      (Digest_set.mem m_chat.Att.sha256 reach.S.live_sha256s);
    check bool "turn event attachment stays live" true
      (Digest_set.mem m_turn.Att.sha256 reach.S.live_sha256s);
    check bool "orphan attachment is unreferenced" true
      (Digest_set.mem m_orphan.Att.sha256 reach.S.unreferenced_sha256s)
;;

let test_purge_cleans_config_keeper_sidecars_and_preserves_dotted_sibling () =
  with_base_path "purge-config-sidecars-" @@ fun config base_path ->
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let purged = "foo" in
  let sibling = "foo.bar" in
  let purged_files =
    [ purged ^ ".toml"
    ; purged ^ ".toml.lock"
    ; purged ^ ".memory-epoch.json"
    ; purged ^ ".memory-epoch.json.lock"
    ; purged ^ ".librarian-range-commit.json"
    ; purged ^ ".librarian-range-commit.json.lock"
    ; purged ^ ".librarian-range-commit.json.rejected-1700000000"
    ; purged ^ ".memory-current.json.rejected-1700000000-1"
    ; purged ^ ".canonical-turns.db"
    ; purged ^ ".canonical-turns.db-wal"
    ; purged ^ ".canonical-turns.db-shm"
    ; purged ^ ".canonical-turns.db-journal"
    ; purged ^ ".canonical-turns.db.lock"
    ; purged ^ ".turn-boundaries.jsonl"
    ; purged ^ ".memory-admission.json.lock"
    ; purged ^ ".memory-os-aggregate.lock"
    ; purged ^ ".working-context.json.lock"
    ; purged ^ ".compaction.db.lock"
    ]
    |> List.map (Filename.concat keepers_dir)
  in
  let purged_vision = Filename.concat keepers_dir (purged ^ ".vision") in
  let sibling_files =
    [ sibling ^ ".toml"
    ; sibling ^ ".toml.lock"
    ; sibling ^ ".memory-epoch.json"
    ; sibling ^ ".librarian-range-commit.json"
    ; sibling ^ ".turn-boundaries.jsonl"
    ]
    |> List.map (Filename.concat keepers_dir)
  in
  let sibling_vision = Filename.concat keepers_dir (sibling ^ ".vision") in
  List.iter (fun path -> write path "data") purged_files;
  write (Filename.concat purged_vision "frame.png") "img";
  List.iter (fun path -> write path "keep") sibling_files;
  write (Filename.concat sibling_vision "keep.png") "img";
  (match
     Server_dashboard_http_delete_actions.For_testing.purge_keeper_artifacts
       config
       ~keeper_name:purged
       ~remove_configuration:true
       { Shutdown.requested_name = purged }
   with
   | Ok () -> ()
   | Error detail -> failf "purge failed: %s" detail);
  List.iter
    (fun path -> check bool (path ^ " removed") false (Sys.file_exists path))
    (purged_vision :: purged_files);
  List.iter
    (fun path -> check bool (path ^ " preserved") true (Sys.file_exists path))
    (sibling_vision :: sibling_files)
;;

let test_purge_cleans_residual_stores_and_unheld_jsonl_locks_preserving_sibling () =
  with_base_path "purge-residual-stores-" @@ fun config base_path ->
  let masc_dir = Common.masc_dir_from_base_path ~base_path in
  let purged = "foo" in
  let sibling = "foo.bar" in
  let residual_dirs keeper_name =
    let segment = Workspace_utils_backend_setup.sanitize_namespace_segment keeper_name in
    [ Filename.concat
        (Filename.concat masc_dir Masc.Keeper_chat_event_log.events_dirname)
        segment
    ; Filename.concat
        (Filename.concat masc_dir Masc.Keeper_chat_event_log.turn_events_dirname)
        segment
    ; Filename.concat (Filename.concat masc_dir Masc.Keeper_host_exchange.dirname) keeper_name
    ; Filename.dirname
        (Masc.Keeper_volume_repair.receipt_path ~masc_dir ~keeper:keeper_name ~repair_id:"r1")
    ]
  in
  let jsonl_targets keeper_name =
    let chat = Masc.Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name in
    let ask = Masc.Keeper_ask_store.log_path ~base_path ~keeper_name in
    let attention = Masc.Keeper_external_attention.attention_path ~base_path ~keeper_name in
    List.concat_map
      (fun data_path -> [ data_path; Fs_compat.private_jsonl_lock_path data_path ])
      [ chat; ask; attention ]
  in
  let purged_dirs = residual_dirs purged in
  let sibling_dirs = residual_dirs sibling in
  let purged_files = jsonl_targets purged in
  let sibling_files = jsonl_targets sibling in
  List.iter (fun dir -> write (Filename.concat dir "entry.json") "{}") purged_dirs;
  List.iter (fun dir -> write (Filename.concat dir "entry.json") "{}") sibling_dirs;
  List.iter (fun path -> write path "") purged_files;
  List.iter (fun path -> write path "") sibling_files;
  (match
     Server_dashboard_http_delete_actions.For_testing.purge_keeper_artifacts
       config
       ~keeper_name:purged
       ~remove_configuration:true
       { Shutdown.requested_name = purged }
   with
   | Ok () -> ()
   | Error detail -> failf "purge failed: %s" detail);
  List.iter
    (fun path -> check bool (path ^ " removed") false (Sys.file_exists path))
    (purged_dirs @ purged_files);
  List.iter
    (fun path -> check bool (path ^ " preserved") true (Sys.file_exists path))
    (sibling_dirs @ sibling_files)
;;

let test_configuration_removal_cleans_manifest_lock () =
  with_base_path "config-removal-lock-" @@ fun config base_path ->
  Eio.Switch.run @@ fun sw ->
  (match Masc.Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
   | Ok _ -> ()
   | Error error -> fail (Masc.Keeper_owner_registry.install_error_to_string error));
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let keeper_name = "declared-only" in
  let manifest_path = Filename.concat keepers_dir (keeper_name ^ ".toml") in
  let lock_path = manifest_path ^ File_lock_eio.lock_suffix in
  write manifest_path "[keeper]\nautoboot = false\n";
  match
    Masc.Keeper_configuration_removal.submit
      ~config
      ~keeper_name
      ~actor:"operator"
      ~cleanup:(fun _ -> Ok ())
  with
  | Error error -> fail (Masc.Keeper_configuration_removal.error_to_string error)
  | Ok receipt ->
    check bool "receipt reached Removed" true
      (receipt.Masc.Keeper_configuration_removal.state = Masc.Keeper_configuration_removal.Removed);
    check bool "manifest removed" false (Sys.file_exists manifest_path);
    check bool "manifest lock removed" false (Sys.file_exists lock_path)
;;

let path_is_absent path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> true
  | _ -> false
;;

let close_quietly fd =
  try Unix.close fd with Unix.Unix_error _ -> ()
;;

let rec write_all_fd fd str off len =
  if len > 0
  then (
    match Unix.write_substring fd str off len with
    | written -> write_all_fd fd str (off + written) (len - written)
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> write_all_fd fd str off len)
;;

let rec read_byte_fd fd =
  let buf = Bytes.create 1 in
  match Unix.read fd buf 0 1 with
  | 0 -> None
  | 1 -> Some (Bytes.get buf 0)
  | _ -> read_byte_fd fd
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> read_byte_fd fd
;;

let read_line_fd fd =
  let buf = Buffer.create 32 in
  let rec loop () =
    match read_byte_fd fd with
    | None -> None
    | Some '\n' -> Some (Buffer.contents buf)
    | Some ch ->
      Buffer.add_char buf ch;
      loop ()
  in
  loop ()
;;

let parse_dev_ino line =
  match String.split_on_char ':' line with
  | [ dev_s; ino_s ] ->
    (match int_of_string_opt dev_s, int_of_string_opt ino_s with
     | Some dev, Some ino -> Some (dev, ino)
     | _ -> None)
  | _ -> None
;;

let rec waitpid_no_eintr pid =
  match Unix.waitpid [] pid with
  | result -> result
  | exception Unix.Unix_error (Unix.EINTR, _, _) -> waitpid_no_eintr pid
;;

let rec acquire_live_posix_lock lock_path =
  let fd = Unix.openfile lock_path [ Unix.O_CREAT; Unix.O_RDWR; Unix.O_CLOEXEC ] 0o600 in
  let rec lock_loop () =
    match Unix.lockf fd Unix.F_LOCK 0 with
    | () -> ()
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> lock_loop ()
  in
  lock_loop ();
  let matches =
    match Unix.fstat fd, Unix.lstat lock_path with
    | fd_stat, path_stat ->
      fd_stat.Unix.st_kind = Unix.S_REG
      && path_stat.Unix.st_kind = Unix.S_REG
      && fd_stat.Unix.st_dev = path_stat.Unix.st_dev
      && fd_stat.Unix.st_ino = path_stat.Unix.st_ino
      && fd_stat.Unix.st_nlink > 0
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false
  in
  if matches
  then (fd, Unix.fstat fd)
  else (
    (try Unix.lockf fd Unix.F_ULOCK 0 with Unix.Unix_error _ -> ());
    close_quietly fd;
    acquire_live_posix_lock lock_path)
;;

let test_unlink_if_unheld_respects_other_os_process_lock_and_target () =
  (* Fork before starting Eio so the child runs strictly single-threaded POSIX calls. *)
  let dir = Filename.temp_dir "unlink-if-unheld-proc-" "" |> Unix.realpath in
  let manifest_path = Filename.concat dir "keeper.toml" in
  let lock_path = manifest_path ^ File_lock_eio.lock_suffix in
  let ready_r, ready_w = Unix.pipe ~cloexec:true () in
  let release_r, release_w = Unix.pipe ~cloexec:true () in
  let pid = Unix.fork () in
  if pid = 0
  then (
    close_quietly ready_r;
    close_quietly release_w;
    (try
       let fd =
         Unix.openfile lock_path [ Unix.O_CREAT; Unix.O_RDWR; Unix.O_CLOEXEC ] 0o600
       in
       Unix.lockf fd Unix.F_TLOCK 0;
       let st = Unix.fstat fd in
       let msg = Printf.sprintf "%d:%d\n" st.Unix.st_dev st.Unix.st_ino in
       write_all_fd ready_w msg 0 (String.length msg);
       ignore (read_byte_fd release_r);
       (try Unix.lockf fd Unix.F_ULOCK 0 with Unix.Unix_error _ -> ());
       close_quietly fd;
       close_quietly ready_w;
       close_quietly release_r;
       Unix._exit 0
     with exn ->
       Printf.eprintf "child failed: %s\n%!" (Printexc.to_string exn);
       Unix._exit 1))
  else (
    close_quietly ready_w;
    close_quietly release_r;
    let reaped = ref false in
    let reap_quietly () =
      if not !reaped
      then (
        close_quietly release_w;
        ignore (waitpid_no_eintr pid : int * Unix.process_status);
        reaped := true)
    in
    let reap () =
      if not !reaped
      then (
        close_quietly release_w;
        let _pid, status = waitpid_no_eintr pid in
        reaped := true;
        match status with
        | Unix.WEXITED 0 -> ()
        | _ -> fail "lock-holder child exited abnormally")
    in
    Fun.protect
      ~finally:(fun () ->
        close_quietly ready_r;
        reap_quietly ();
        Fs_compat.remove_tree dir)
      (fun () ->
        let child_dev, child_ino =
          match read_line_fd ready_r with
          | Some line ->
            (match parse_dev_ino line with
             | Some pair -> pair
             | None -> failf "invalid child inode line: %S" line)
          | None -> fail "lock-holder child failed before signaling ready"
        in
        (match
           File_lock_eio.unlink_if_unheld
             ~lock_path
             ~target_absent:(fun () -> path_is_absent manifest_path)
         with
         | File_lock_eio.Stale_lock_kept_held -> ()
         | _ -> fail "expected Stale_lock_kept_held while child process holds lock");
        let st_held = Unix.lstat lock_path in
        check int "held lock dev unchanged" child_dev st_held.Unix.st_dev;
        check int "held lock ino unchanged" child_ino st_held.Unix.st_ino;
        write manifest_path "[keeper]\n";
        (match
           File_lock_eio.unlink_if_unheld
             ~lock_path
             ~target_absent:(fun () -> path_is_absent manifest_path)
         with
         | File_lock_eio.Stale_lock_kept_target_present -> ()
         | _ -> fail "expected Stale_lock_kept_target_present while manifest exists");
        let st_present = Unix.lstat lock_path in
        check int "present target lock dev unchanged" child_dev st_present.Unix.st_dev;
        check int "present target lock ino unchanged" child_ino st_present.Unix.st_ino;
        Unix.unlink manifest_path;
        write_all_fd release_w "S" 0 1;
        reap ();
        (match
           File_lock_eio.unlink_if_unheld
             ~lock_path
             ~target_absent:(fun () -> path_is_absent manifest_path)
         with
         | File_lock_eio.Stale_lock_removed -> ()
         | _ -> fail "expected Stale_lock_removed once target is absent and lock is unheld");
        check bool "unheld lock removed" false (Sys.file_exists lock_path)))
;;

let test_configuration_removal_concurrent_os_process_preserves_active_lock_inode () =
  (* Fork before starting Eio so the child runs strictly single-threaded POSIX calls. *)
  let base_path = Filename.temp_dir "config-removal-race-" "" |> Unix.realpath in
  let keeper_name = "race-keeper" in
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  let manifest_path = Filename.concat keepers_dir (keeper_name ^ ".toml") in
  let lock_path = manifest_path ^ File_lock_eio.lock_suffix in
  let go_r, go_w = Unix.pipe ~cloexec:true () in
  let ack_r, ack_w = Unix.pipe ~cloexec:true () in
  let release_r, release_w = Unix.pipe ~cloexec:true () in
  let pid = Unix.fork () in
  if pid = 0
  then (
    close_quietly go_w;
    close_quietly ack_r;
    close_quietly release_w;
    (try
       (match read_byte_fd go_r with
        | None -> Unix._exit 0
        | Some _ ->
          let fd, st = acquire_live_posix_lock lock_path in
          let msg = Printf.sprintf "%d:%d\n" st.Unix.st_dev st.Unix.st_ino in
          write_all_fd ack_w msg 0 (String.length msg);
          ignore (read_byte_fd release_r);
          (try Unix.lockf fd Unix.F_ULOCK 0 with Unix.Unix_error _ -> ());
          close_quietly fd);
       close_quietly go_r;
       close_quietly ack_w;
       close_quietly release_r;
       Unix._exit 0
     with exn ->
       Printf.eprintf "concurrent lock child failed: %s\n%!" (Printexc.to_string exn);
       Unix._exit 1))
  else (
    close_quietly go_r;
    close_quietly ack_w;
    close_quietly release_r;
    let reaped = ref false in
    let reap_quietly () =
      if not !reaped
      then (
        close_quietly go_w;
        close_quietly release_w;
        ignore (waitpid_no_eintr pid : int * Unix.process_status);
        reaped := true)
    in
    let reap () =
      if not !reaped
      then (
        close_quietly go_w;
        close_quietly release_w;
        let _pid, status = waitpid_no_eintr pid in
        reaped := true;
        match status with
        | Unix.WEXITED 0 -> ()
        | _ -> fail "concurrent lock child exited abnormally")
    in
    Fun.protect
      ~finally:(fun () ->
        close_quietly ack_r;
        reap_quietly ();
        Config_dir_resolver.reset ();
        Fs_compat.remove_tree base_path)
      (fun () ->
        Adopted_workspace.with_adopted None @@ fun () ->
        Eio_main.run @@ fun _env ->
        Config_dir_resolver.reset ();
        Fs_compat.mkdir_p (Common.masc_dir_from_base_path ~base_path);
        let config = Workspace.default_config base_path in
        let (_ : string) = Workspace.init config ~agent_name:None in
        let resolved_base = config.Workspace.base_path in
        let resolved_keepers_dir =
          Config_dir_resolver.keepers_dir_for_base_path ~base_path:resolved_base
        in
        check string "lock path matches resolved workspace"
          lock_path
          (Filename.concat resolved_keepers_dir (keeper_name ^ ".toml.lock"));
        Fs_compat.mkdir_p
          (Filename.dirname
             (Config_dir_resolver.runtime_toml_path_for_base_path
                ~base_path:resolved_base));
        Eio.Switch.run @@ fun sw ->
        (match
           Masc.Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config
         with
         | Ok _ -> ()
         | Error error -> fail (Masc.Keeper_owner_registry.install_error_to_string error));
        write manifest_path "[keeper]\nautoboot = false\n";
        (match
           Masc.Keeper_configuration_removal.submit
             ~config
             ~keeper_name
             ~actor:"operator"
             ~cleanup:(fun _ ->
               write_all_fd go_w "G" 0 1;
               Ok ())
         with
         | Error error -> fail (Masc.Keeper_configuration_removal.error_to_string error)
         | Ok receipt ->
           check bool "receipt reached Removed" true
             (receipt.Masc.Keeper_configuration_removal.state
              = Masc.Keeper_configuration_removal.Removed));
        check bool "manifest removed" false (Sys.file_exists manifest_path);
        let child_dev, child_ino =
          match read_line_fd ack_r with
          | Some line ->
            (match parse_dev_ino line with
             | Some pair -> pair
             | None -> failf "invalid child inode line: %S" line)
          | None -> fail "concurrent lock child did not acquire lock"
        in
        let st_active = Unix.lstat lock_path in
        check int "active lock dev preserved" child_dev st_active.Unix.st_dev;
        check int "active lock ino preserved" child_ino st_active.Unix.st_ino;
        (match
           File_lock_eio.unlink_if_unheld
             ~lock_path
             ~target_absent:(fun () -> path_is_absent manifest_path)
         with
         | File_lock_eio.Stale_lock_kept_held -> ()
         | _ -> fail "expected Stale_lock_kept_held while child holds active lock");
        write_all_fd release_w "S" 0 1;
        reap ();
        (match
           File_lock_eio.unlink_if_unheld
             ~lock_path
             ~target_absent:(fun () -> path_is_absent manifest_path)
         with
         | File_lock_eio.Stale_lock_removed -> ()
         | _ -> fail "expected Stale_lock_removed after child released lock");
        check bool "lock removed after release" false (Sys.file_exists lock_path)))
;;

let () =
  run
    "runtime_gc_scope_and_purge"
    [ ( "tool_blob_scope"
      , [ test_case
            "classifies all added active roots and derived sidecars"
            `Quick
            test_scope_classifies_all_added_root_entries
        ; test_case
            "exact-lane payloads keep referenced tool blobs live"
            `Quick
            test_exact_lane_payloads_keep_tool_blobs_live
        ; test_case
            "verifier execution checkpoints keep referenced History.Stored media live"
            `Quick
            test_verifier_execution_checkpoint_keeps_history_media_live
        ; test_case
            "chat and turn event logs protect attachments without blob parsing"
            `Quick
            test_chat_and_turn_events_protect_attachments_without_blob_parse
        ] )
    ; ( "keeper_purge"
      , [ test_case
            "cleans config/keepers sidecars and preserves dotted sibling"
            `Quick
            test_purge_cleans_config_keeper_sidecars_and_preserves_dotted_sibling
        ; test_case
            "cleans residual stores and unheld jsonl locks while preserving dotted sibling"
            `Quick
            test_purge_cleans_residual_stores_and_unheld_jsonl_locks_preserving_sibling
        ; test_case
            "configuration removal removes manifest lock on Removed"
            `Quick
            test_configuration_removal_cleans_manifest_lock
        ; test_case
            "unlink_if_unheld keeps lock held by another OS process or with target present"
            `Quick
            test_unlink_if_unheld_respects_other_os_process_lock_and_target
        ; test_case
            "configuration removal preserves active lock inode across concurrent OS process"
            `Quick
            test_configuration_removal_concurrent_os_process_preserves_active_lock_inode
        ] )
    ]
;;
