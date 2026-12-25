(** test_fs_compat.ml - Fs_compat safety + behavior tests

    Focus: ensure mkdir_p fallback does not invoke a shell and correctly creates
    nested directories with tricky path characters.
*)

open Alcotest

let with_tmp_dir (f : string -> unit) : unit =
  let tmp = Filename.temp_file "masc_fs_compat_" ".tmp" in
  Sys.remove tmp;
  Unix.mkdir tmp 0o755;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () -> f tmp)
;;

let with_optional_read_fs fs test () =
  let previous = Fs_compat.get_fs_opt () in
  let restore = function
    | None -> Fs_compat.clear_fs ()
    | Some fs -> Fs_compat.set_fs fs
  in
  restore fs;
  Fun.protect ~finally:(fun () -> restore previous) test
;;

let check_optional_read_error path =
  match Fs_compat.load_file_opt path with
  | exception Sys_error _ -> ()
  | None -> fail "an unreadable path must not become an absent file"
  | Some _ -> fail "an unreadable path must not return content"
;;

(* [Fs_compat.load_file] reads a whole file and raises Sys_error on an I/O
   failure. These three cases were pinned through Server_routes_http_pages.read_file,
   which only the GraphQL Playground used; they sit here with the function. *)
let test_load_file_binary_roundtrip () =
  with_tmp_dir @@ fun base ->
  let path = Filename.concat base "asset.bin" in
  let payload = String.init 256 Char.chr in
  Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc payload);
  check string "byte-exact round-trip" payload (Fs_compat.load_file path)
;;

let test_load_file_empty () =
  with_tmp_dir @@ fun base ->
  let path = Filename.concat base "empty.css" in
  Out_channel.with_open_bin path (fun _ -> ());
  check string "empty file" "" (Fs_compat.load_file path)
;;

let test_load_file_missing_raises () =
  with_tmp_dir @@ fun base ->
  match Fs_compat.load_file (Filename.concat base "does-not-exist.js") with
  | exception Sys_error _ -> ()
  | _ -> fail "a missing file must not return content"
;;

let load_file_cases =
  [ "binary round-trip", test_load_file_binary_roundtrip
  ; "empty file", test_load_file_empty
  ; "missing file raises Sys_error", test_load_file_missing_raises
  ]
;;

(* A file that is not there is an answer and not an error, through Eio as
   outside it. *)
let test_rename_and_unlink_tell_a_missing_file () =
  with_tmp_dir @@ fun base ->
  let src = Filename.concat base "src" in
  let dst = Filename.concat base "dst" in
  check bool "nothing to rename" false (Fs_compat.rename_if_exists ~src ~dst);
  check bool "nothing to unlink" false (Fs_compat.unlink_if_exists src);
  Fs_compat.save_file src "content";
  check bool "renamed" true (Fs_compat.rename_if_exists ~src ~dst);
  check bool "the old name is free" false (Sys.file_exists src);
  check string "the file has its new name" "content" (Fs_compat.load_file dst);
  check bool "unlinked" true (Fs_compat.unlink_if_exists dst);
  check bool "the file is gone" false (Sys.file_exists dst)
;;

let test_optional_read_absence_and_content () =
  with_tmp_dir @@ fun base ->
  let path = Filename.concat base "snapshot" in
  check (option string) "missing leaf" None (Fs_compat.load_file_opt path);
  check (option string) "missing ancestors" None
    (Fs_compat.load_file_opt (Filename.concat base "fresh/nested/snapshot"));
  Fs_compat.save_file path "";
  check (option string) "empty is present" (Some "") (Fs_compat.load_file_opt path);
  Fs_compat.save_file path "snapshot bytes";
  let alias = Filename.concat base "alias" in
  Unix.symlink path alias;
  check (option string) "file aliases remain readable" (Some "snapshot bytes")
    (Fs_compat.load_file_opt alias);
  Sys.remove path;
  check (option string) "dangling alias is absent" None (Fs_compat.load_file_opt alias)
;;

let test_optional_read_non_directory_parent () =
  with_tmp_dir @@ fun base ->
  let path = Filename.concat base "file" in
  Fs_compat.save_file path "parent is a file";
  check_optional_read_error (Filename.concat path "child")
;;

let test_optional_read_directory_leaf () =
  with_tmp_dir @@ fun base ->
  let path = Filename.concat base "snapshot" in
  let alias = Filename.concat base "alias" in
  Unix.mkdir path 0o700;
  Unix.symlink path alias;
  check_optional_read_error path;
  check_optional_read_error alias;
  Unix.rmdir path;
  Fs_compat.save_file path "restored snapshot";
  check (option string) "the same name is readable after the directory is removed"
    (Some "restored snapshot") (Fs_compat.load_file_opt path);
  check (option string) "the alias observes the restored file"
    (Some "restored snapshot") (Fs_compat.load_file_opt alias)
;;

let with_optional_read_permission path mode test =
  let previous = (Unix.stat path).Unix.st_perm in
  Unix.chmod path mode;
  Fun.protect ~finally:(fun () -> Unix.chmod path previous) test
;;

let test_optional_read_parent_permission () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_tmp_dir @@ fun base ->
  let path = Filename.concat base "snapshot" in
  Fs_compat.save_file path "retained bytes";
  with_optional_read_permission base 0o600 (fun () ->
    (match Unix.stat path with
     | exception Unix.Unix_error (Unix.EACCES, _, _) -> ()
     | _ -> fail "fixture must deny parent-directory search");
    check_optional_read_error path);
  check (option string) "bytes survive the denied read" (Some "retained bytes")
    (Fs_compat.load_file_opt path)
;;

let test_optional_read_leaf_permission () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_tmp_dir @@ fun base ->
  let path = Filename.concat base "snapshot" in
  Fs_compat.save_file path "retained bytes";
  with_optional_read_permission path 0o000 (fun () -> check_optional_read_error path);
  check (option string) "bytes survive the denied read" (Some "retained bytes")
    (Fs_compat.load_file_opt path)
;;

let test_optional_read_opened_replacement () =
  with_tmp_dir @@ fun base ->
  let path = Filename.concat base "snapshot" in
  let replacement = Filename.concat base "replacement" in
  Fs_compat.save_file path "opened snapshot";
  Fs_compat.save_file replacement "replacement snapshot";
  let observed = Fs_compat.Optional_read_for_testing.load_file_opt path
      ~before_read:(fun () -> Unix.rename replacement path) in
  check (option string) "the open descriptor keeps its original bytes"
    (Some "opened snapshot") observed;
  check (option string) "next read observes the replacement"
    (Some "replacement snapshot") (Fs_compat.load_file_opt path)
;;

let test_optional_read_unlinked_short_read () =
  with_tmp_dir @@ fun base ->
  let path = Filename.concat base "snapshot" in
  Fs_compat.save_file path "bytes promised by the opened size";
  match Fs_compat.Optional_read_for_testing.load_file_opt path
      ~before_read:(fun () -> Unix.truncate path 0; Unix.unlink path) with
  | exception Sys_error _ -> ()
  | None -> fail "an opened file's failed read was reclassified as absence"
  | Some _ -> fail "an opened file's short read was accepted"
;;

let test_optional_read_cancellation_joins_reader ~fs () =
  with_optional_read_fs (Some fs) (fun () ->
    with_tmp_dir @@ fun base ->
    let path = Filename.concat base "snapshot" in
    Fs_compat.save_file path "retained bytes";
    let entered, signal_entered = Eio.Promise.create () in
    let context, signal_context = Eio.Promise.create () in
    let release = Semaphore.Binary.make false in
    let completed = Atomic.make false in
    let cancelled = ref false in
    Eio.Fiber.both
      (fun () -> Eio.Cancel.sub (fun cancel ->
        Eio.Promise.resolve signal_context cancel;
        (match Fs_compat.Optional_read_for_testing.load_file_opt path
           ~before_read:(fun () ->
             Eio.Promise.resolve signal_entered ();
             Semaphore.Binary.acquire release) with
         | exception Eio.Cancel.Cancelled _ -> cancelled := true
         | Some _ | None -> fail "cancelled read returned normally");
        Atomic.set completed true))
      (fun () ->
        let cancel = Eio.Promise.await context in
        Eio.Promise.await entered;
        Fun.protect ~finally:(fun () -> Semaphore.Binary.release release) (fun () ->
          Eio.Cancel.cancel cancel Exit;
          (* Let the cancelled caller resume before releasing its reader. *)
          Eio.Fiber.yield ();
          check bool "cancellation waits for the owned reader" false (Atomic.get completed)));
    check bool "caller received cancellation" true !cancelled;
    check (option string) "cancellation did not change the stored bytes"
      (Some "retained bytes") (Fs_compat.load_file_opt path)) ()
;;

let optional_read_cases =
  [ "absence, empty content and aliases", test_optional_read_absence_and_content
  ; "non-directory parent is an error", test_optional_read_non_directory_parent
  ; "directory leaf and its alias are errors", test_optional_read_directory_leaf
  ; "parent permission failure is an error", test_optional_read_parent_permission
  ; "leaf permission failure is an error", test_optional_read_leaf_permission
  ; "opened replacement retains original bytes", test_optional_read_opened_replacement
  ; "unlinked short read remains an error", test_optional_read_unlinked_short_read
  ]
;;

(* [raise_with_backtrace] uses the supplied trace as the exception's origin;
   propagation through the callback, cleanup and atomic writer may append
   frames. Every original raw slot must remain in order at the front. Raw
   slots have process-local identity and can be compared (Printexc's public
   contract), so no rendered location text or re-raise wording is involved. *)
let check_backtrace_origin label expected observed =
  let origin_length = Printexc.raw_backtrace_length expected in
  check bool (label ^ ": captured origin is nonempty") true (origin_length > 0);
  check bool (label ^ ": origin is not truncated") true
    (Printexc.raw_backtrace_length observed >= origin_length);
  for index = 0 to origin_length - 1 do
    check bool (Printf.sprintf "%s: origin slot %d" label index) true
      (Printexc.get_raw_backtrace_slot expected index
       = Printexc.get_raw_backtrace_slot observed index)
  done
;;

let rec mkdir_p_unix path =
  if path = "" || path = Filename.dirname path then ()
  else (
    mkdir_p_unix (Filename.dirname path);
    if not (Sys.file_exists path) then Unix.mkdir path 0o755)
;;

(* A store under one workspace is checked against another spelling of it. *)
let test_same_path_sees_through_spelling_only () =
  with_tmp_dir @@ fun base ->
  let real = Filename.concat base "real" and link = Filename.concat base "link" in
  let other = Filename.concat base "other" in
  List.iter Fs_compat.mkdir_p [ real; other ];
  Unix.symlink real link;
  check bool "a link names the folder it leads to" true (Fs_compat.same_path real link);
  check bool "a folder inside is reached by either name" true
    (Fs_compat.same_path (Filename.concat real "missing") (Filename.concat link "missing"));
  check bool "another folder is another path" false (Fs_compat.same_path real other);
  check bool "a prefix is another path" false (Fs_compat.same_path real base)
;;

let test_mkdir_p_creates_nested_dirs () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let path = Filename.concat base "a/b/c" in
  Fs_compat.mkdir_p path;
  check bool "created leaf dir" true (Sys.file_exists path && Sys.is_directory path)
;;

let test_mkdir_p_does_not_shell_inject () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let pwned = Filename.concat base "pwned" in
  let dangerous = Filename.concat base ("dir;touch " ^ pwned ^ "/x") in
  Fs_compat.mkdir_p dangerous;
  (* If mkdir_p used a shell (`mkdir -p <path>`), this would create pwned. *)
  check bool "no shell side-effect file created" false (Sys.file_exists pwned);
  check
    bool
    "dangerous path exists"
    true
    (Sys.file_exists dangerous && Sys.is_directory dangerous)
;;

let test_mkdir_p_fallback_rejects_non_directories () =
  with_tmp_dir
  @@ fun base ->
  let blocking_file = Filename.concat base "file" in
  let file_payload = "blocked" in
  Fs_compat.save_file blocking_file file_payload;
  let assert_enotdir label path =
    match Fs_compat.mkdir_p path with
    | () -> failf "%s unexpectedly succeeded on %s" label path
    | exception Unix.Unix_error (Unix.ENOTDIR, "mkdir", _) -> ()
    | exception exn ->
      failf "%s raised %s instead of ENOTDIR" label (Printexc.to_string exn)
  in
  assert_enotdir "regular file" blocking_file;
  assert_enotdir "regular file with trailing slash" (blocking_file ^ "/");
  let file_link = Filename.concat base "file_link" in
  Unix.symlink blocking_file file_link;
  assert_enotdir "symlink to regular file" file_link;
  let dangling = Filename.concat base "dangling" in
  Unix.symlink (Filename.concat base "missing_target") dangling;
  assert_enotdir "dangling symlink" dangling;
  assert_enotdir "nested child under regular file" (Filename.concat blocking_file "child");
  check string "blocking file contents intact" file_payload (Fs_compat.load_file blocking_file);
  let target_dir = Filename.concat base "target_dir" in
  Unix.mkdir target_dir 0o755;
  let dir_link = Filename.concat base "dir_link" in
  Unix.symlink target_dir dir_link;
  Fs_compat.mkdir_p dir_link;
  let under_link = Filename.concat dir_link "sub" in
  Fs_compat.mkdir_p under_link;
  check bool "created subdir via symlink" true (Sys.is_directory under_link)
;;

let test_mkdir_p_eio_rejects_regular_file_and_accepts_dir_symlink () =
  with_tmp_dir
  @@ fun base ->
  let blocking_file = Filename.concat base "file" in
  let file_payload = "blocked" in
  Fs_compat.save_file blocking_file file_payload;
  (match Fs_compat.mkdir_p blocking_file with
   | () -> fail "mkdir_p inside Eio unexpectedly succeeded on regular file"
   | exception Sys_error _ -> ()
   | exception exn ->
     failf "mkdir_p inside Eio raised %s instead of Sys_error" (Printexc.to_string exn));
  check string "blocking file contents intact under Eio" file_payload
    (Fs_compat.load_file blocking_file);
  let target_dir = Filename.concat base "target_dir" in
  Unix.mkdir target_dir 0o755;
  let dir_link = Filename.concat base "dir_link" in
  Unix.symlink target_dir dir_link;
  Fs_compat.mkdir_p dir_link;
  let under_link = Filename.concat dir_link "sub" in
  Fs_compat.mkdir_p under_link;
  check bool "created subdir via symlink under Eio" true (Sys.is_directory under_link)
;;

(* A caller registers the removal of a directory it made on the line after
   [mkdir_p]. Cancelled while the directory is being made, it still has to get
   there. *)
let test_mkdir_p_eio_returns_to_a_caller_cancelled_meanwhile () =
  with_tmp_dir
  @@ fun base ->
  let dir = Filename.concat base "made" in
  let returned = ref false in
  (match
     Eio.Cancel.sub (fun context ->
       Eio.Fiber.both
         (fun () ->
            Fs_compat.mkdir_p dir;
            returned := true)
         (fun () -> Eio.Cancel.cancel context Exit))
   with
   | () | (exception Eio.Cancel.Cancelled _) -> ());
  check bool "the directory is there" true (Sys.is_directory dir);
  check bool "and its maker knows" true !returned
;;

let test_remove_tree_does_not_shell_inject () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let marker = Filename.concat base "pwned" in
  let dangerous = Filename.concat base ("dir;touch " ^ marker) in
  mkdir_p_unix (Filename.dirname dangerous);
  Unix.mkdir dangerous 0o755;
  Fs_compat.remove_tree dangerous;
  check bool "target removed" false (Sys.file_exists dangerous);
  (* If remove_tree used a shell (`rm -rf <path>`), this would create marker. *)
  check bool "no shell side-effect file created" false (Sys.file_exists marker)
;;

let test_remove_tree_unlinks_symlink_without_following () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let target = Filename.concat base "target" in
  let link = Filename.concat base "link" in
  Unix.mkdir target 0o755;
  Fs_compat.save_file (Filename.concat target "kept.txt") "kept";
  Unix.symlink target link;
  Fs_compat.remove_tree link;
  check bool "symlink removed" false (Sys.file_exists link);
  check bool "target directory preserved" true (Sys.file_exists target);
  check string "target content preserved" "kept" (Fs_compat.load_file (Filename.concat target "kept.txt"))
;;

let test_remove_tree_unlinks_every_link_in_a_tree () =
  with_tmp_dir
  @@ fun base ->
  let tree = Filename.concat base "tree" in
  let outside = Filename.concat base "outside" in
  let kept = Filename.concat outside "kept.txt" in
  Unix.mkdir tree 0o755;
  Unix.mkdir outside 0o755;
  Fs_compat.save_file kept "kept";
  let loop = Filename.concat tree "loop" in
  Unix.symlink loop loop;
  Unix.symlink outside (Filename.concat tree "live");
  Unix.symlink (Filename.concat base "gone") (Filename.concat tree "dangling");
  Fs_compat.remove_tree tree;
  check bool "the tree is gone" false (Sys.file_exists tree);
  check string "the link target kept its contents" "kept" (Fs_compat.load_file kept)
;;

(* A directory, a link to one, a file, a broken link: only the first two are
   directories. A missing folder and a file have no entries. *)
let test_subdirectory_names_keeps_only_directories () =
  with_tmp_dir
  @@ fun base ->
  let path name = Filename.concat base name in
  Unix.mkdir (path "keeper-b") 0o755;
  Unix.mkdir (path "target") 0o755;
  Unix.symlink (path "target") (path "keeper-a");
  Fs_compat.save_file (path "stray.txt") "x";
  Unix.symlink (path "gone") (path "ghost");
  check
    (list string)
    "directories and links to them, sorted"
    [ "keeper-a"; "keeper-b"; "target" ]
    (Fs_compat.subdirectory_names base);
  check (list string) "missing folder" [] (Fs_compat.subdirectory_names (path "absent"));
  check (list string) "a file is not a folder" [] (Fs_compat.subdirectory_names (path "stray.txt"))
;;

let test_save_file_atomic_leaves_no_tmp_on_success () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let target = Filename.concat base "out.json" in
  (match Fs_compat.save_file_atomic target {|{"ok":true}|} with
   | Ok () -> ()
   | Error msg -> fail msg);
  check bool "target exists" true (Sys.file_exists target);
  check string "content matches" {|{"ok":true}|} (Fs_compat.load_file target);
  let leftover_tmps =
    Sys.readdir base
    |> Array.to_list
    |> List.filter (fun n -> String.length n >= 8 && String.sub n 0 8 = ".atomic_")
  in
  check (list string) "no leftover .atomic_ tmp files" [] leftover_tmps
;;

let test_open_atomic_temp_file_uses_canonical_shape () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let path, channel = Fs_compat.open_atomic_temp_file ~temp_dir:base () in
  Fun.protect
    ~finally:(fun () ->
      close_out_noerr channel;
      if Sys.file_exists path then Sys.remove path)
    (fun () ->
       let name = Filename.basename path in
       check string "temp file is created in requested directory" base
         (Filename.dirname path);
       check bool "canonical prefix" true
         (String.starts_with name ~prefix:".atomic_");
       check bool "shared orphan matcher recognizes writer output" true
         (Fs_compat.is_atomic_orphan_name name);
       output_string channel "payload";
       close_out channel;
       check string "returned channel writes the temp file" "payload"
         (Fs_compat.load_file path))
;;

let test_open_atomic_temp_file_writes_bytes_verbatim () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  (* CR, LF, NUL, and 0x1a are the bytes a text-mode channel is allowed to
     rewrite. The durable path promises the caller's exact bytes, so the
     temp channel is opened binary. *)
  let payload = "a\r\nb\n\000c\026d" in
  let path, channel = Fs_compat.open_atomic_temp_file ~temp_dir:base () in
  Fun.protect
    ~finally:(fun () ->
      close_out_noerr channel;
      if Sys.file_exists path then Sys.remove path)
    (fun () ->
       output_string channel payload;
       close_out channel;
       let read_back = Fs_compat.load_file path in
       check int "byte length survives the round trip" (String.length payload)
         (String.length read_back);
       check string "bytes survive the round trip" payload read_back)
;;

let test_save_file_atomic_overwrites_existing () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let target = Filename.concat base "out.json" in
  Fs_compat.save_file target "old";
  (match Fs_compat.save_file_atomic target "new" with
   | Ok () -> ()
   | Error msg -> fail msg);
  check string "overwrite succeeded" "new" (Fs_compat.load_file target)
;;

let test_save_file_atomic_returns_temp_creation_failure () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  (* Force temp-file creation to fail without relying on DAC write-blocking.
     The target's parent directory does not exist, so Filename.temp_file fails
     with ENOENT (a path-resolution error, not a permission check) for every
     UID, root included. The previous approach used Unix.chmod blocked 0o500,
     but chmod is a no-op for root (UID 0): under a root sandbox temp_file
     succeeded and the regression assertion could not run. See masc#25210. *)
  let missing = Filename.concat base "does_not_exist" in
  let target = Filename.concat missing "out.json" in
  let result = Fs_compat.save_file_atomic target "new" in
  match result with
  | Error message ->
    check bool "temp creation error names the atomic operation" true
      (String.starts_with message ~prefix:"save_file_atomic ")
  | Ok () -> fail "atomic save unexpectedly wrote into a missing directory"
;;

let test_save_file_atomic_strict_rejects_unsupported_payload_sync () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let target = Filename.concat base "out.json" in
  let parent_sync_called = ref false in
  Fs_compat.save_file target "old";
  (match
     Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
       ~sync_file:(fun path ->
         raise (Unix.Unix_error (Unix.EOPNOTSUPP, "fsync", path)))
       ~sync_parent:(fun _ -> parent_sync_called := true)
       target
       "new"
   with
   | Error ({ stage = Fs_compat.Before_rename; _ } as failure) ->
     (match failure.exception_ with
      | Unix.Unix_error (Unix.EOPNOTSUPP, _, _) -> ()
      | exception_ ->
        failf "unexpected payload sync failure: %s" (Printexc.to_string exception_))
   | Error failure ->
     failf
       "unsupported payload sync reported after rename: %s"
       (Fs_compat.atomic_replace_failure_to_string failure)
   | Ok () -> fail "unsupported payload sync was accepted");
  check bool "parent sync not reached" false !parent_sync_called;
  check string "target remains old" "old" (Fs_compat.load_file target)
;;

let test_save_file_atomic_strict_payload_sync_cancellation () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let target = Filename.concat base "out.json" in
  let parent_sync_called = ref false in
  let cancellation = Eio.Cancel.Cancelled Exit in
  let cancellation_backtrace = Printexc.get_callstack 32 in
  Fs_compat.save_file target "old";
  (* #37372: a cancelled payload sync leaves as a cancellation rather than
     arriving as a typed failure. Everything the ordinary-failure sibling
     asserts about the target and the stage still holds, and this checks that
     rather than assuming it: the rename has not run, so the target keeps its
     old bytes and the stage file is removed on the way out. *)
  (match
     Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
       ~sync_file:(fun _ ->
         Printexc.raise_with_backtrace cancellation cancellation_backtrace)
       ~sync_parent:(fun _ -> parent_sync_called := true)
       target
       "new"
   with
   | exception (Eio.Cancel.Cancelled _ as raised) ->
     check bool "original cancellation propagates unchanged" true
       (raised == cancellation);
     check_backtrace_origin "original cancellation backtrace preserved"
       cancellation_backtrace (Printexc.get_raw_backtrace ())
   | Error failure ->
     failf
       "payload sync cancellation was absorbed into a typed failure: %s"
       (Fs_compat.atomic_replace_failure_to_string failure)
   | Ok () -> fail "payload sync cancellation was accepted");
  check bool "parent sync not reached" false !parent_sync_called;
  check string "target remains old" "old" (Fs_compat.load_file target);
  let leftover_tmps =
    Sys.readdir base
    |> Array.to_list
    |> List.filter Fs_compat.is_atomic_orphan_name
  in
  check (list string) "payload cancellation leaves no atomic temp" [] leftover_tmps
;;

let test_save_file_atomic_commit_runs_off_the_fiber () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let target = Filename.concat base "out.json" in
  let contexts = ref [] in
  let record _ = contexts := Fs_compat.execution_context () :: !contexts in
  check bool "the test itself runs in an Eio fiber" true
    (Fs_compat.execution_context () = Fs_compat.Eio_fiber);
  (match
     Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
       ~sync_file:record
       ~sync_parent:record
       target
       "new"
   with
   | Ok () -> ()
   | Error failure ->
     failf "atomic save failed: %s" (Fs_compat.atomic_replace_failure_to_string failure));
  check int "payload and parent sync both ran" 2 (List.length !contexts);
  check bool "neither sync ran on the calling fiber" true
    (List.for_all (fun context -> context = Fs_compat.Non_eio) !contexts);
  check string "target holds the new content" "new" (Fs_compat.load_file target)
;;

let check_save_file_atomic_strict_parent_sync_failure
      ~label
      ~exception_
  =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let target = Filename.concat base "out.json" in
  let injected_backtrace = Printexc.get_callstack 32 in
  Fs_compat.save_file target "old";
  (match
     Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
       ~sync_file:(fun _ -> ())
       ~sync_parent:(fun _ ->
         Printexc.raise_with_backtrace exception_ injected_backtrace)
       target
       "new"
   with
   | Error ({ stage = Fs_compat.After_rename; _ } as failure) ->
     check bool (label ^ " preserves original exception") true
       (failure.exception_ == exception_);
     check_backtrace_origin (label ^ " preserves original backtrace")
       injected_backtrace failure.backtrace
   | Error failure ->
     failf
       "%s reported before rename: %s"
       label
       (Fs_compat.atomic_replace_failure_to_string failure)
   | Ok () -> failf "%s was accepted" label);
  check string (label ^ " leaves new target visible") "new"
    (Fs_compat.load_file target)
;;

let test_save_file_atomic_strict_parent_sync_error () =
  check_save_file_atomic_strict_parent_sync_failure
    ~label:"parent sync error"
    ~exception_:(Unix.Unix_error (Unix.EIO, "fsync", "parent"))
;;

(* #37372: the cancellation sibling of the helper above. The rename has already
   run when sync_parent is reached -- which is why the ordinary-failure case
   asserts stage = After_rename and a visible "new" -- so propagating costs no
   half-written state, and this asserts the visible "new" on the cancelled path
   too rather than taking it on trust. *)
let test_save_file_atomic_strict_parent_sync_cancellation () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let target = Filename.concat base "out.json" in
  let cancellation = Eio.Cancel.Cancelled Exit in
  let injected_backtrace = Printexc.get_callstack 32 in
  Fs_compat.save_file target "old";
  (match
     Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
       ~sync_file:(fun _ -> ())
       ~sync_parent:(fun _ ->
         Printexc.raise_with_backtrace cancellation injected_backtrace)
       target
       "new"
   with
   | exception (Eio.Cancel.Cancelled _ as raised) ->
     check bool "parent sync cancellation propagates unchanged" true
       (raised == cancellation);
     check_backtrace_origin "parent sync cancellation backtrace preserved"
       injected_backtrace (Printexc.get_raw_backtrace ())
   | Error failure ->
     failf
       "parent sync cancellation was absorbed into a typed failure: %s"
       (Fs_compat.atomic_replace_failure_to_string failure)
   | Ok () -> fail "parent sync cancellation was accepted");
  check string "parent sync cancellation leaves the new target visible" "new"
    (Fs_compat.load_file target)
;;

let test_streaming_atomic_replace_preserves_bytes () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let target = Filename.concat base "runs.jsonl" in
  let chunks = [ "first\r\n"; "\000second\026"; "\nthird\n" ] in
  let callback_context = ref None in
  Fs_compat.save_file target "old";
  (match
     Fs_compat.write_file_atomic_strict_staged target ~write:(fun channel ->
       callback_context := Some (Fs_compat.execution_context ());
       List.iter (output_string channel) chunks;
       flush channel;
       check string "staged bytes have not replaced the target" "old"
         (Fs_compat.load_file target))
   with
   | Ok () -> ()
   | Error failure -> fail (Fs_compat.atomic_replace_failure_to_string failure));
  check bool "stream callback runs off the Eio fiber" true
    (!callback_context = Some Fs_compat.Non_eio);
  check string "every streamed byte is published" (String.concat "" chunks)
    (Fs_compat.load_file target);
  check int "streamed replacement file is owner-only" 0o600
    ((Unix.stat target).Unix.st_perm land 0o777);
  check (list string) "successful replacement removes its stage" [ "runs.jsonl" ]
    (Sys.readdir base |> Array.to_list)
;;

let check_streaming_atomic_callback_failure ~exception_ () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let target = Filename.concat base "runs.jsonl" in
  let injected_backtrace = Printexc.get_callstack 32 in
  Fs_compat.save_file target "old";
  (match
     Fs_compat.write_file_atomic_strict_staged target ~write:(fun channel ->
       output_string channel "partial row";
       flush channel;
       Printexc.raise_with_backtrace exception_ injected_backtrace)
   with
   | Error ({ stage = Fs_compat.Before_rename; _ } as failure) ->
     check bool "callback exception is preserved" true
       (failure.exception_ == exception_);
     check_backtrace_origin "callback backtrace is preserved"
       injected_backtrace failure.backtrace
   | Error failure -> fail (Fs_compat.atomic_replace_failure_to_string failure)
   | Ok () -> fail "failed streaming callback was published");
  check string "failed stream preserves original bytes" "old"
    (Fs_compat.load_file target);
  check (list string) "partial stage is removed" [ "runs.jsonl" ]
    (Sys.readdir base |> Array.to_list)
;;

(* #37372: the cancellation sibling of the helper above. The callback raises
   before the rename, so the two facts that helper asserts after the match --
   the target keeps its old bytes, and the partial stage is gone -- have to
   hold here too, and are checked rather than assumed. *)
let check_streaming_atomic_callback_cancellation () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let target = Filename.concat base "runs.jsonl" in
  let cancellation = Eio.Cancel.Cancelled Exit in
  let injected_backtrace = Printexc.get_callstack 32 in
  Fs_compat.save_file target "old";
  (match
     Fs_compat.write_file_atomic_strict_staged target ~write:(fun channel ->
       output_string channel "partial row";
       flush channel;
       Printexc.raise_with_backtrace cancellation injected_backtrace)
   with
   | exception (Eio.Cancel.Cancelled _ as raised) ->
     check bool "callback cancellation propagates unchanged" true
       (raised == cancellation);
     check_backtrace_origin "callback cancellation backtrace preserved"
       injected_backtrace (Printexc.get_raw_backtrace ())
   | Error failure ->
     failf
       "callback cancellation was absorbed into a typed failure: %s"
       (Fs_compat.atomic_replace_failure_to_string failure)
   | Ok () -> fail "cancelled streaming callback was published");
  check string "cancelled stream preserves original bytes" "old"
    (Fs_compat.load_file target);
  check (list string) "cancelled stage is removed" [ "runs.jsonl" ]
    (Sys.readdir base |> Array.to_list)
;;

let test_streaming_atomic_parent_sync_failure () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let target = Filename.concat base "runs.jsonl" in
  let exception_ = Unix.Unix_error (Unix.EIO, "fsync", base) in
  let injected_backtrace = Printexc.get_callstack 32 in
  Fs_compat.save_file target "old";
  (match
     Fs_compat.Atomic_replace_for_testing.write_file_atomic_strict_staged
       ~sync_parent:(fun _ ->
         Printexc.raise_with_backtrace exception_ injected_backtrace)
       target
       ~write:(fun channel ->
         output_string channel "first\n";
         output_string channel "second\n")
   with
   | Error ({ stage = Fs_compat.After_rename; _ } as failure) ->
     check bool "parent sync exception is preserved" true
       (failure.exception_ == exception_);
     check_backtrace_origin "parent sync backtrace is preserved"
       injected_backtrace failure.backtrace
   | Error failure -> fail (Fs_compat.atomic_replace_failure_to_string failure)
   | Ok () -> fail "failed parent sync was accepted");
  check string "complete replacement remains visible after rename" "first\nsecond\n"
    (Fs_compat.load_file target);
  check (list string) "published stream leaves no temporary file" [ "runs.jsonl" ]
    (Sys.readdir base |> Array.to_list)
;;

(* Inside Eio the three primitives run their Unix implementation on a
   system thread; the bytes, the append order and the file mode must be the
   ones the inline implementation produces. *)
let test_primitives_agree_inside_and_outside_eio ~fs () =
  with_tmp_dir
  @@ fun base ->
  let run implementation =
    let target = Filename.concat base (implementation ^ ".txt") in
    Fs_compat.save_file target "first\n";
    Fs_compat.append_lines target "second\n";
    Fs_compat.append_lines target "third\n";
    let contents = Fs_compat.load_file target in
    let mode = (Unix.stat target).Unix.st_perm in
    contents, mode
  in
  Fs_compat.clear_fs ();
  let inline = run "inline" in
  Fs_compat.set_fs fs;
  let eio = Fun.protect ~finally:Fs_compat.clear_fs (fun () -> run "eio") in
  check string "same bytes" "first\nsecond\nthird\n" (fst inline);
  check string "eio path writes the same bytes" (fst inline) (fst eio);
  check int "eio path creates the same mode" (snd inline) (snd eio)
;;

(* Listing a directory of more than 256 entries through [Eio.Path.read_dir]
   empties every domain's minor heap once per listing: eio_posix builds the
   names with [Array.of_list], whose first element is young. Twenty listings
   then make twenty minor collections; the names themselves fill far less than
   one minor heap. *)
let test_read_dir_of_a_large_directory_forces_no_minor_collection ~fs () =
  with_tmp_dir
  @@ fun base ->
  let directory = Filename.concat base "large" in
  Fs_compat.mkdir_p directory;
  let entries = 300 in
  for index = 1 to entries do
    Fs_compat.save_file (Filename.concat directory (Printf.sprintf "entry-%03d" index)) ""
  done;
  Fs_compat.set_fs fs;
  Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
    let listings = 20 in
    let before = (Gc.quick_stat ()).minor_collections in
    let listed = List.init listings (fun _ -> List.length (Fs_compat.read_dir directory)) in
    let collections = (Gc.quick_stat ()).minor_collections - before in
    check (list int) "every listing names every entry" (List.init listings (fun _ -> entries)) listed;
    check bool "listings do not force a minor collection each" true (collections < listings / 2))
;;

let test_read_dir_and_path_kind_use_typed_inventory ~fs () =
  with_tmp_dir
  @@ fun base ->
  let directory = Filename.concat base "inventory" in
  let regular = Filename.concat directory "b.json" in
  let nested = Filename.concat directory "a-dir" in
  let nested_link = Filename.concat directory "c-link" in
  let fifo = Filename.concat directory "d-fifo" in
  Fs_compat.mkdir_p directory;
  Fs_compat.mkdir_p nested;
  Fs_compat.save_file regular "{}";
  Unix.symlink nested nested_link;
  Unix.mkfifo fifo 0o600;
  let check_inventory implementation =
    check bool (implementation ^ " directory classified") true
      (Fs_compat.path_kind directory = Fs_compat.Directory);
    check bool (implementation ^ " regular file classified") true
      (Fs_compat.path_kind regular = Fs_compat.Other);
    check bool (implementation ^ " missing path classified") true
      (Fs_compat.path_kind (Filename.concat directory "missing") = Fs_compat.Missing);
    check bool (implementation ^ " symlink target followed") true
      (Fs_compat.path_kind nested_link = Fs_compat.Directory);
    check bool (implementation ^ " symlink itself remains non-directory") true
      (Fs_compat.path_kind ~follow:false nested_link = Fs_compat.Other);
    check bool (implementation ^ " exact regular file kind") true
      (Fs_compat.exact_path_kind ~follow:false regular
       = Fs_compat.Exact_kind Unix.S_REG);
    check bool (implementation ^ " exact symlink kind") true
      (Fs_compat.exact_path_kind ~follow:false nested_link
       = Fs_compat.Exact_kind Unix.S_LNK);
    check bool (implementation ^ " exact FIFO kind") true
      (Fs_compat.exact_path_kind ~follow:false fifo
       = Fs_compat.Exact_kind Unix.S_FIFO);
    check bool (implementation ^ " exact missing kind") true
      (Fs_compat.exact_path_kind (Filename.concat directory "missing")
       = Fs_compat.Exact_missing);
    check
      (list string)
      (implementation ^ " directory inventory is deterministic")
      [ "a-dir"; "b.json"; "c-link"; "d-fifo" ]
      (Fs_compat.read_dir directory)
  in
  Fs_compat.clear_fs ();
  check bool "fallback blocked descendant kind stays typed" true
    (Fs_compat.exact_path_kind (Filename.concat regular "blocked-child")
     = Fs_compat.Exact_unknown);
  check bool "fallback blocked descendant is not missing" true
    (Fs_compat.path_kind (Filename.concat regular "blocked-child")
     = Fs_compat.Other);
  check_inventory "fallback";
  Fs_compat.set_fs fs;
  check_inventory "Eio"
;;

let test_missing_path_kind_avoids_discarded_context ~fs () =
  with_tmp_dir @@ fun base ->
  let path = Filename.concat base "fresh-kind" in
  let (Eio.Resource.T (dir, ops), prefix) = fs in
  let module Dir = (val Eio.Resource.get ops Eio.Fs.Pi.Dir) in
  let stats = ref 0 and formats = ref 0 in
  let module Observed = struct
    include Dir
    let stat dir ~follow path =
      incr stats;
      Dir.stat dir ~follow path
    let pp fmt dir =
      incr formats;
      Dir.pp fmt dir
  end in
  let observed_fs : Eio.Fs.dir_ty Eio.Path.t =
    Eio.Resource.T (dir, Eio.Resource.handler
      [Eio.Resource.H (Eio.Fs.Pi.Dir, (module Observed))]), prefix
  in
  with_optional_read_fs (Some observed_fs) (fun () ->
    check bool "missing leaf" true
      (Fs_compat.exact_path_kind path = Fs_compat.Exact_missing);
    Out_channel.with_open_bin path (fun out -> output_string out "fresh");
    check bool "a new file is observed immediately" true
      (Fs_compat.exact_path_kind path = Fs_compat.Exact_kind Unix.S_REG);
    Unix.unlink path;
    check bool "the removed file is observed immediately" true
      (Fs_compat.exact_path_kind path = Fs_compat.Exact_missing);
    check int "each observation calls the supplied provider" 3 !stats;
    check int "absence does not format discarded error context" 0 !formats) ()
;;

let test_owned_read_checks_uid_in_each_parent_snapshot () =
  with_tmp_dir @@ fun raw_base ->
  let base = Unix.realpath raw_base in
  let directory = Filename.concat base "credentials" in
  Unix.mkdir directory 0o700;
  let path = Filename.concat directory "auth" in
  Fs_compat.save_file path "synthetic-private-content";
  let uid = Unix.geteuid () in
  let foreign_uid = if uid = 0 then 1 else 0 in
  List.iter (fun fail_at ->
    let inspections = ref 0 in
    let parent_lstat parent =
      let stat = Unix.lstat parent in
      if String.equal parent directory then (
        incr inspections;
        if !inspections >= fail_at then {stat with Unix.st_uid=foreign_uid} else stat)
      else stat in
    match Fs_compat.Owned_read_for_testing.load_with_snapshot
      ~parent_lstat ~owner_uid:uid ~ownership_root:base path with
    | Error {failure=Fs_compat.Owned_path_owner_mismatch {path=failed_path; expected_uid; actual_uid}; _} ->
      check string "same read rejects the replaced parent" directory failed_path;
      check int "requested owner" uid expected_uid;
      check int "observed foreign owner" foreign_uid actual_uid;
      check int "rejection at requested read boundary" fail_at !inspections
    | Error error -> fail (Fs_compat.owned_regular_file_read_error_to_string error)
    | Ok _ -> fail "foreign parent passed an owned read") [1;2;3];
  (match Fs_compat.Owned_read_for_testing.load_with_snapshot
      ~parent_lstat:(fun parent ->
        let stat = Unix.lstat parent in
        if String.equal parent directory then {stat with Unix.st_perm=0o777} else stat)
      ~owner_uid:uid ~ownership_root:base path with
   | Error {failure=Fs_compat.Owned_path_writable_by_others
       {path=failed_path; permissions}; _} ->
     check string "writable source parent refused" directory failed_path;
     check int "reported unsafe permissions" 0o777 permissions
   | Error error -> fail (Fs_compat.owned_regular_file_read_error_to_string error)
   | Ok _ -> fail "group/other-writable parent passed an owned read");
  (* Make parents appear to have the requested foreign UID: the actual file
     descriptor must still reject it, independent of the parent validator. *)
  (match Fs_compat.Owned_read_for_testing.load_with_snapshot
      ~parent_lstat:(fun parent -> {(Unix.lstat parent) with Unix.st_uid=foreign_uid})
      ~owner_uid:foreign_uid ~ownership_root:base path with
   | Error {failure=Fs_compat.Owned_path_owner_mismatch {path=failed_path; _}; _} ->
     check string "descriptor UID is checked" path failed_path
   | _ -> fail "descriptor owner was not enforced");
  match Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:uid ~ownership_root:base path with
  | Ok (Some contents) -> check string "stable owned source admitted" "synthetic-private-content" contents.content
  | Ok None -> fail "owned fixture missing"
  | Error error -> fail (Fs_compat.owned_regular_file_read_error_to_string error)
;;

let check_owned_read_single_link_and_initial_absence () =
  with_tmp_dir @@ fun raw_base ->
  let base = Unix.realpath raw_base in
  let path = Filename.concat base "original" in
  let alias = Filename.concat base "alias" in
  let strict () = Fs_compat.load_owned_regular_file_with_snapshot
      ~owner_uid:(Unix.geteuid ()) ~single_link:true ~ownership_root:base path in
  (match strict () with Ok None -> () | _ -> fail "initial missing record lost its absence meaning");
  Fs_compat.save_file path "original bytes";
  (match strict () with
   | Ok (Some value) -> check string "single-link source is readable" "original bytes" value.content
   | Ok None -> fail "existing single-link source was absent"
   | Error error -> fail (Fs_compat.owned_regular_file_read_error_to_string error));
  Unix.link path alias;
  (match strict () with
   | Error _ -> ()
   | Ok None | Ok (Some _) -> fail "strict owned read accepted multiple links");
  (match Fs_compat.load_owned_regular_file_with_snapshot ~single_link:true ~ownership_root:base path with
   | Error _ -> ()
   | Ok None | Ok (Some _) -> fail "single-link policy depended on an owner UID argument");
  match Fs_compat.load_owned_regular_file_with_snapshot ~ownership_root:base path with
  | Ok (Some value) -> check string "ordinary reads retain their declared hardlink contract" "original bytes" value.content
  | Ok None -> fail "ordinary source was absent"
  | Error error -> fail (Fs_compat.owned_regular_file_read_error_to_string error)
;;

let test_owned_read_single_link_and_initial_absence ~fs () =
  Fs_compat.clear_fs ();
  check_owned_read_single_link_and_initial_absence ();
  Fs_compat.set_fs fs;
  Fun.protect ~finally:Fs_compat.clear_fs check_owned_read_single_link_and_initial_absence
;;

let test_owned_read_keeps_bound_unlink_and_link_failures () =
  List.iter (fun (boundary,action) -> with_tmp_dir @@ fun raw_base ->
    let base = Unix.realpath raw_base in
    let path = Filename.concat base "original" in
    let alias = Filename.concat base "alias" in
    Fs_compat.save_file path "original bytes";
    let inspections = ref 0 in
    let injected = ref false in
    let parent_lstat directory =
      if String.equal directory base then (
        incr inspections;
        if !inspections=boundary then (
          injected:=true;
          match action with `Unlink -> Unix.unlink path | `Link -> Unix.link path alias));
      Unix.lstat directory in
    let result = Fs_compat.Owned_read_for_testing.load_with_snapshot ~single_link:true
        ~parent_lstat ~owner_uid:(Unix.geteuid ()) ~ownership_root:base path in
    check bool "actual observed-file race was injected" true !injected;
    match result with
    | Error _ -> ()
    | Ok None -> fail "observed-file failure became initial absence"
    | Ok (Some _) -> fail "changed link authority returned private bytes")
    [2,`Unlink;3,`Unlink;2,`Link;3,`Link]
;;

let test_owned_read_retains_ancestor_identity () =
  with_tmp_dir @@ fun raw_base ->
  let base = Unix.realpath raw_base in
  let ancestor = Filename.concat base "ancestor" in
  let leaf = Filename.concat ancestor "leaf" in
  Unix.mkdir ancestor 0o700; Unix.mkdir leaf 0o700;
  let path = Filename.concat leaf "auth" in
  Fs_compat.save_file path "synthetic-content";
  let inspections = ref 0 in
  let parent_lstat directory =
    if String.equal directory base then (
      incr inspections;
      if !inspections = 2 then (
        Unix.rename ancestor (ancestor ^ ".old");
        Unix.mkdir ancestor 0o700;
        Unix.rename (Filename.concat (ancestor ^ ".old") "leaf") leaf));
    Unix.lstat directory in
  match Fs_compat.Owned_read_for_testing.load_with_snapshot ~parent_lstat
    ~owner_uid:(Unix.geteuid ()) ~ownership_root:base path with
  | Error {failure=Fs_compat.Filesystem_identity_changed _; _} -> ()
  | Error error -> fail (Fs_compat.owned_regular_file_read_error_to_string error)
  | Ok _ -> fail "changed ancestor admitted because immediate parent stayed the same"
;;

let test_owned_directory_presence_and_permission_contract () =
  with_tmp_dir @@ fun raw_base ->
  let base = Unix.realpath raw_base in
  let directory = Filename.concat base "inventory" in
  let missing = Filename.concat base "missing/descendant" in
  let uid = Unix.geteuid () in
  let read ?before_read ?after_read path =
    Fs_compat.read_owned_directory_if_present ~owner_uid:uid
      ?before_read ?after_read ~ownership_root:base path in
  (match read missing with
   | Ok None -> ()
   | _ -> fail "a missing descendant below a bound owned root was not distinct absence");
  Unix.mkdir directory 0o700;
  (match read directory with
   | Ok (Some []) -> ()
   | _ -> fail "existing empty directory was not a present inventory");
  let foreign_uid = if uid=0 then 1 else 0 in
  (match Fs_compat.read_owned_directory_if_present ~owner_uid:foreign_uid
      ~ownership_root:base directory with
   | Error {failure=Fs_compat.Owned_path_owner_mismatch {path;expected_uid;_};_} ->
       check string "root owner is enforced before descent" base path;
       check int "requested owner is preserved" foreign_uid expected_uid
   | _ -> fail "empty directory bypassed requested owner");
  Unix.chmod directory 0o777;
  Fun.protect ~finally:(fun () -> Unix.chmod directory 0o700) (fun () ->
    (match Fs_compat.read_owned_directory ~ownership_root:base directory with
     | Ok [] -> ()
     | _ -> fail "non-opt-in directory caller behavior changed");
    match read directory with
    | Error {failure=Fs_compat.Owned_path_writable_by_others {path;_};_} ->
        check string "empty directory permissions are checked" directory path
    | _ -> fail "unsafe empty directory became successful inventory");
  Fun.protect ~finally:(fun () -> Unix.chmod directory 0o700) (fun () ->
    match read ~after_read:(fun _ -> Unix.chmod directory 0o777) directory with
    | Error {failure=Fs_compat.Owned_path_writable_by_others {path;_};_} ->
        check string "final validation sees permission drift" directory path
    | _ -> fail "permission drift after enumeration remained authoritative");
  let root_permissions = (Unix.stat base).Unix.st_perm in
  Fun.protect ~finally:(fun () -> Unix.chmod base root_permissions) (fun () ->
    match read ~after_read:(fun _ -> Unix.chmod base 0o777) directory with
    | Error {failure=Fs_compat.Owned_path_writable_by_others {path;_};_} ->
        check string "final validation includes the captured root" base path
    | _ -> fail "root permission drift after enumeration was ignored")
;;

let test_owned_directory_missing_authority_and_bound_failure () =
  with_tmp_dir @@ fun raw_base ->
  let base = Unix.realpath raw_base in
  let directory = Filename.concat base "inventory" in
  Unix.mkdir directory 0o700;
  let read ?before_read ?after_read ~ownership_root path =
    Fs_compat.read_owned_directory_if_present ~owner_uid:(Unix.geteuid ())
      ?before_read ?after_read ~ownership_root path in
  let absent_root = Filename.concat base "absent-root" in
  (match read ~ownership_root:absent_root (Filename.concat absent_root "descendant") with
   | Error {failure=Fs_compat.Owned_file_operation_failed
       {cause=Unix.Unix_error (Unix.ENOENT,_,_);_};_} -> ()
   | _ -> fail "unbound missing root was accepted as descendant absence");
  let bound = ref false in
  (match read ~ownership_root:base
      ~before_read:(fun _ -> bound := true;
        raise (Unix.Unix_error (Unix.ENOENT,"injected-after-bind",directory))) directory with
   | Error {failure=Fs_compat.Owned_file_operation_failed
       {cause=Unix.Unix_error (Unix.ENOENT,_,_);_};_} ->
       check bool "fault occurred after descriptor binding" true !bound
   | _ -> fail "bound directory failure became optional absence");
  let removed = ref false in
  Fun.protect ~finally:(fun () -> if !removed then Unix.mkdir directory 0o700) (fun () ->
    match read ~ownership_root:base
        ~after_read:(fun _ -> Unix.rmdir directory; removed := true) directory with
    | Error {failure=Fs_compat.Owned_file_operation_failed
        {cause=Unix.Unix_error (Unix.ENOENT,_,_);_};_} -> ()
    | _ -> fail "directory removed after enumeration became absence");
  let held_root = base ^ ".held" in
  let renamed = ref false in
  Fun.protect ~finally:(fun () -> if !renamed then Unix.rename held_root base) (fun () ->
    match read ~ownership_root:base
        ~after_read:(fun _ -> Unix.rename base held_root; renamed := true) directory with
    | Error {failure=Fs_compat.Owned_file_operation_failed
        {cause=Unix.Unix_error (Unix.ENOENT,_,_);_};_} -> ()
    | _ -> fail "captured root disappearance after binding became absence")
;;

let test_owned_regular_file_read_uses_eio_systhread ~fs () =
  Fs_compat.set_fs fs;
  with_tmp_dir
  @@ fun base ->
  let parent = Filename.concat base "owned" in
  let path = Filename.concat parent "record.json" in
  Fs_compat.mkdir_p parent;
  Fs_compat.save_file path "owned";
  (match Fs_compat.load_owned_regular_file ~ownership_root:base path with
   | Ok (Some content) -> check string "descriptor content" "owned" content
   | Ok None -> fail "owned file was reported absent"
   | Error error ->
     fail (Fs_compat.owned_regular_file_read_error_to_string error));
  let cancellation_propagated =
    try
      Eio.Cancel.sub (fun context ->
        Eio.Cancel.cancel context Exit;
        ignore
          (Fs_compat.load_owned_regular_file ~ownership_root:base path
           : (string option, Fs_compat.owned_regular_file_read_error) result));
      false
    with
    | Eio.Cancel.Cancelled _ -> true
  in
  check bool "cancellation is not converted to a read error" true
    cancellation_propagated
;;

let with_redirected_stderr (f : unit -> 'a) : 'a * string =
  let tmp = Filename.temp_file "masc_stderr_" ".log" in
  let saved = Unix.dup Unix.stderr in
  let fd = Unix.openfile tmp [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
  Unix.dup2 fd Unix.stderr;
  Unix.close fd;
  let result =
    Fun.protect
      ~finally:(fun () ->
        flush stderr;
        Unix.dup2 saved Unix.stderr;
        Unix.close saved)
      f
  in
  let captured =
    let ic = open_in tmp in
    let len = in_channel_length ic in
    let s = really_input_string ic len in
    close_in ic;
    Sys.remove tmp;
    s
  in
  result, captured
;;

let test_load_jsonl_diagnostics_counts_malformed_lines () =
  Fs_compat.clear_fs ();
  with_tmp_dir
  @@ fun base ->
  let path = Filename.concat base "broken.jsonl" in
  Fs_compat.save_file path "{\"ok\":1}\nnot-json\n{\"ok\":2}\n";
  let (parsed, malformed), _ =
    with_redirected_stderr (fun () -> Fs_compat.load_jsonl_diagnostics path)
  in
  check int "parsed count" 2 (List.length parsed);
  check int "malformed count" 1 malformed
;;

let write_lines path lines =
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () ->
       List.iter
         (fun l ->
            output_string oc l;
            output_char oc '\n')
         lines)
;;

let test_fold_jsonl_lines_small () =
  with_tmp_dir
  @@ fun base ->
  let path = Filename.concat base "small.jsonl" in
  write_lines path [ {|{"n":1}|}; {|{"n":2}|}; {|{"n":3}|} ];
  let total =
    Fs_compat.fold_jsonl_lines
      ~init:0
      ~f:(fun acc ~line_no:_ json ->
        match json with
        | `Assoc [ (_, `Int n) ] -> acc + n
        | _ -> acc)
      path
  in
  check int "fold sum" 6 total
;;

let test_fold_jsonl_lines_skips_blank_and_malformed () =
  with_tmp_dir
  @@ fun base ->
  let path = Filename.concat base "mixed.jsonl" in
  write_lines path [ {|{"n":1}|}; ""; {|not-json|}; {|{"n":2}|} ];
  let collected = ref [] in
  let (), _stderr =
    with_redirected_stderr (fun () ->
      Fs_compat.fold_jsonl_lines
        ~init:()
        ~f:(fun () ~line_no:_ json -> collected := json :: !collected)
        path)
  in
  let values = List.rev !collected in
  let ns =
    List.map
      (fun json ->
         match json with
         | `Assoc [ (_, `Int n) ] -> n
         | _ -> -1)
      values
  in
  check int "valid line count (blank + malformed skipped)" 2 (List.length ns);
  check (list int) "extracted values in order" [ 1; 2 ] ns
;;

let test_fold_jsonl_lines_missing_trailing_newline () =
  with_tmp_dir
  @@ fun base ->
  let path = Filename.concat base "no_trailing.jsonl" in
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () ->
       output_string oc {|{"n":1}|};
       output_char oc '\n';
       output_string oc {|{"n":2}|});
  let total =
    Fs_compat.fold_jsonl_lines
      ~init:0
      ~f:(fun acc ~line_no:_ json ->
        match json with
        | `Assoc [ (_, `Int n) ] -> acc + n
        | _ -> acc)
      path
  in
  check int "no-trailing-newline reads last line" 3 total
;;

let test_fold_jsonl_lines_streaming_memory () =
  with_tmp_dir
  @@ fun base ->
  let path = Filename.concat base "big.jsonl" in
  let oc = open_out path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () ->
       for i = 1 to 10_000 do
         output_string oc (Printf.sprintf "{\"n\":%d}\n" i)
       done);
  Gc.compact ();
  let total =
    Fs_compat.fold_jsonl_lines
      ~init:0
      ~f:(fun acc ~line_no:_ json ->
        match json with
        | `Assoc [ (_, `Int n) ] -> acc + n
        | _ -> acc)
      path
  in
  Gc.compact ();
  let live_after_bytes = (Gc.stat ()).Gc.live_words * (Sys.word_size / 8) in
  check int "fold all 10k entries" 50_005_000 total;
  (* Streaming guarantee: post-fold heap stays bounded.  The 10k-line
     file is ~100 KB on disk; allow 4x slack for test harness overhead
     so this catches a regression (e.g. accidentally retaining a list
     of all 10k JSON nodes) without being flaky. *)
  let bound = 4 * 1024 * 1024 in
  check
    bool
    (Printf.sprintf "post-fold heap < 4 MB (was %d bytes)" live_after_bytes)
    true
    (live_after_bytes < bound)
;;

let test_fold_jsonl_lines_missing_file () =
  with_tmp_dir
  @@ fun base ->
  let path = Filename.concat base "does_not_exist.jsonl" in
  let result =
    Fs_compat.fold_jsonl_lines ~init:0 ~f:(fun acc ~line_no:_ _json -> acc + 1) path
  in
  (* Consistent with [load_jsonl]: missing file returns [init] silently
     rather than raising. *)
  check int "missing file returns init" 0 result
;;

let test_fold_jsonl_lines_whitespace_and_multi_chunk () =
  with_tmp_dir
  @@ fun base ->
  let path = Filename.concat base "multichunk.jsonl" in
  (* Exceed the 1 MiB chunk size so at least one JSONL row straddles a chunk
     boundary while leading/trailing ASCII whitespace and blank lines are also
     exercised on both direct-slice and buffered paths. *)
  let payload = String.make 1000 'x' in
  let oc = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () ->
       output_string oc " \t\012\r\n";
       for i = 1 to 1200 do
         output_string
           oc
           (Printf.sprintf "  {\"n\":%d,\"p\":\"%s\"}\r\n" i payload)
       done;
       output_string oc "   \t  \n";
       output_string oc "  {\"n\":1201,\"p\":\"tail\"}  ");
  let count, last_line_no, sum =
    Fs_compat.fold_jsonl_lines
      ~init:(0, 0, 0)
      ~f:(fun (count, _last, sum) ~line_no json ->
        let n =
          match json with
          | `Assoc fields ->
            (match List.assoc_opt "n" fields with
             | Some (`Int n) -> n
             | _ -> fail "missing int field n")
          | _ -> fail "expected json object"
        in
        count + 1, line_no, sum + n)
      path
  in
  check int "all 1201 rows parsed across chunk boundary" 1201 count;
  check int "line_no ignores blank lines" 1201 last_line_no;
  check int "sum of all rows" ((1201 * 1202) / 2) sum
;;

let test_fold_appended_lines_raw_blank_and_multi_chunk () =
  with_tmp_dir
  @@ fun base ->
  let path = Filename.concat base "appended.jsonl" in
  let pad = String.make 1024 'a' in
  let first_line = "  {\"i\":0}\r" in
  let blank_line = "   \t\r" in
  let last_complete = Printf.sprintf "{\"i\":1100,\"p\":\"%s\"}" pad in
  let partial_tail = "{\"partial\":true" in
  let oc = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc)
    (fun () ->
       output_string oc first_line;
       output_char oc '\n';
       output_string oc blank_line;
       output_char oc '\n';
       for i = 1 to 1099 do
         output_string oc (Printf.sprintf "{\"i\":%d,\"p\":\"%s\"}\n" i pad)
       done;
       output_string oc last_complete;
       output_char oc '\n';
       output_string oc partial_tail);
  let total_size = (Unix.stat path).Unix.st_size in
  let expected_boundary = total_size - String.length partial_tail in
  let lines_rev, boundary =
    Fs_compat.fold_appended_lines
      ~path
      ~from:0
      ~init:[]
      ~f:(fun acc line -> line :: acc)
  in
  let lines = List.rev lines_rev in
  check int "boundary excludes trailing partial line" expected_boundary boundary;
  check int "blank line skipped, 1101 complete lines folded" 1101 (List.length lines);
  List.iteri
    (fun idx line ->
       let expected =
         if idx = 0 then first_line
         else if idx = 1100 then last_complete
         else Printf.sprintf "{\"i\":%d,\"p\":\"%s\"}" idx pad
       in
       check string (Printf.sprintf "line %d matches intact" idx) expected line)
    lines;
  (* Appending the newline completes the partial line from the saved boundary. *)
  let oc2 = open_out_gen [ Open_wronly; Open_append; Open_binary ] 0o644 path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr oc2)
    (fun () -> output_string oc2 "}\n");
  let delta_rev, boundary2 =
    Fs_compat.fold_appended_lines
      ~path
      ~from:boundary
      ~init:[]
      ~f:(fun acc line -> line :: acc)
  in
  check (list string) "incremental delta reads completed tail"
    [ "{\"partial\":true}" ] (List.rev delta_rev);
  check int "new boundary reaches EOF" (total_size + 2) boundary2
;;

let test_is_directory_kinds () =
  with_tmp_dir @@ fun base ->
  let dir = Filename.concat base "dir" in
  let file = Filename.concat base "file" in
  let missing = Filename.concat base "missing" in
  let dangling = Filename.concat base "dangling" in
  let dir_link = Filename.concat base "dir_link" in
  let file_link = Filename.concat base "file_link" in
  let fifo = Filename.concat base "pipe" in
  Unix.mkdir dir 0o755;
  Fs_compat.save_file file "x";
  Unix.symlink missing dangling;
  Unix.symlink dir dir_link;
  Unix.symlink file file_link;
  Unix.mkfifo fifo 0o600;
  List.iter
    (fun (label, path, expected_dir, expected_file) ->
       check bool ("is_directory: " ^ label) expected_dir (Fs_compat.is_directory path);
       check bool ("is_file: " ^ label) expected_file (Fs_compat.is_file path))
    [ "directory", dir, true, false
    ; "regular file", file, false, true
    ; "missing", missing, false, false
    ; "empty path", "", false, false
    ; "dangling symlink", dangling, false, false
    ; "symlink to directory", dir_link, true, false
    ; "symlink to regular file", file_link, false, true
    ; "fifo (non-directory special file)", fifo, false, true
    ];
  check bool "file_exists: empty path" false (Fs_compat.file_exists "");
  (* Unsearchable parent yields EACCES on stat; skip when running as root
     since CAP_DAC_OVERRIDE bypasses mode 0o000. *)
  if Unix.geteuid () <> 0 then begin
    let locked_parent = Filename.concat base "locked_parent" in
    let hidden_dir = Filename.concat locked_parent "dir" in
    let hidden_file = Filename.concat locked_parent "file" in
    Unix.mkdir locked_parent 0o755;
    Unix.mkdir hidden_dir 0o755;
    Fs_compat.save_file hidden_file "x";
    Unix.chmod locked_parent 0o000;
    Fun.protect
      ~finally:(fun () -> Unix.chmod locked_parent 0o755)
      (fun () ->
         check bool "is_directory: permission denied returns false" false
           (Fs_compat.is_directory hidden_dir);
         check bool "is_file: permission denied returns false" false
           (Fs_compat.is_file hidden_file))
  end
;;

let expect_private_rows label path =
  match Fs_compat.read_private_jsonl_rows_locked_result path with
  | Fs_compat.Private_file_succeeded
      (Fs_compat.Private_jsonl_rows.Rows_present { rows; rows_end; end_offset }) ->
    (rows, rows_end, end_offset)
  | Fs_compat.Private_file_succeeded Fs_compat.Private_jsonl_rows.Rows_missing ->
    fail (label ^ ": unexpected Rows_missing")
  | Fs_compat.Private_file_succeeded_with_cleanup_failure _ ->
    fail (label ^ ": unexpected cleanup failure")
  | Fs_compat.Private_file_failed err ->
    fail (label ^ ": " ^ Fs_compat.Private_jsonl_rows.error_to_string err)
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; _ } ->
    fail (label ^ ": " ^ Fs_compat.Private_jsonl_rows.error_to_string error)
;;

let test_read_fd_chunks_empty_exact_and_multi_chunk () =
  with_tmp_dir @@ fun base ->
  (* 1. Empty file (remaining = 0) *)
  let empty_path = Filename.concat base "empty.jsonl" in
  Fs_compat.save_file empty_path "";
  let rows, rows_end, end_offset = expect_private_rows "empty" empty_path in
  check string "empty rows" "" rows;
  check int "empty rows_end" 0 rows_end;
  check int "empty end_offset" 0 end_offset;
  (* 2. Exact small file with and without trailing newline *)
  let small_path = Filename.concat base "small.jsonl" in
  let small_body = "{\"a\":1}\n{\"b\":2}\n" in
  Fs_compat.save_file small_path small_body;
  let rows, rows_end, end_offset = expect_private_rows "small" small_path in
  check string "small rows exact" small_body rows;
  check int "small rows_end" (String.length small_body) rows_end;
  check int "small end_offset" (String.length small_body) end_offset;
  let torn_path = Filename.concat base "torn.jsonl" in
  let torn_prefix = "{\"a\":1}\n" in
  let torn_tail = "{\"partial\":true" in
  Fs_compat.save_file torn_path (torn_prefix ^ torn_tail);
  let rows, rows_end, end_offset = expect_private_rows "torn" torn_path in
  check string "torn rows keeps complete prefix" torn_prefix rows;
  check int "torn rows_end" (String.length torn_prefix) rows_end;
  check int "torn end_offset" (String.length torn_prefix + String.length torn_tail)
    end_offset;
  (* 3. Exact 64 KiB boundary *)
  let boundary_path = Filename.concat base "exact_64k.jsonl" in
  let boundary_body = String.make 65535 'k' ^ "\n" in
  Fs_compat.save_file boundary_path boundary_body;
  let rows, _, _ = expect_private_rows "exact 64k" boundary_path in
  check int "64k len" 65536 (String.length rows);
  check string "64k exact" boundary_body rows;
  (* 4. Multi-chunk (>64 KiB, ~200 KiB across >3 read chunks) *)
  let multi_path = Filename.concat base "multi_200k.jsonl" in
  let buf = Buffer.create 210_000 in
  for i = 0 to 3199 do
    Buffer.add_string buf (Printf.sprintf "{\"idx\":%04d,\"pad\":\"%s\"}\n" i (String.make 40 'x'))
  done;
  let multi_body = Buffer.contents buf in
  check bool "multi-chunk > 192 KiB" true (String.length multi_body > 196_608);
  Fs_compat.save_file multi_path multi_body;
  let rows, rows_end, end_offset = expect_private_rows "multi-chunk" multi_path in
  check int "multi rows_end" (String.length multi_body) rows_end;
  check int "multi end_offset" (String.length multi_body) end_offset;
  check bool "multi bytes exact" true (String.equal multi_body rows)
;;

let test_read_fd_chunks_growing_and_shrinking_file () =
  with_tmp_dir @@ fun base ->
  (* Growing file: concurrent un-locked appends while [read_fd_chunks] runs
     across a multi-chunk file, forcing spillover past initial [st_size]. *)
  let grow_path = Filename.concat base "growing.jsonl" in
  let line = String.make 63 'g' ^ "\n" in
  let initial =
    let b = Buffer.create (64 * 4096) in
    for _ = 1 to 4096 do
      Buffer.add_string b line
    done;
    Buffer.contents b
  in
  Fs_compat.save_file grow_path initial;
  let grow_stop = Atomic.make false in
  let writer =
    Domain.spawn (fun () ->
      let wfd = Unix.openfile grow_path [ Unix.O_WRONLY; Unix.O_APPEND ] 0o600 in
      Fun.protect ~finally:(fun () -> Unix.close wfd) (fun () ->
        let chunk = Bytes.of_string (String.concat "" (List.init 64 (fun _ -> line))) in
        let rec loop n =
          if n > 0 && not (Atomic.get grow_stop) then begin
            ignore (Unix.write wfd chunk 0 (Bytes.length chunk) : int);
            loop (n - 1)
          end
        in
        loop 300))
  in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set grow_stop true;
      Domain.join writer)
    (fun () ->
      for _ = 1 to 30 do
        let rows, rows_end, end_offset = expect_private_rows "growing" grow_path in
        check bool "growing read >= initial" true (end_offset >= String.length initial);
        check bool "growing rows_end <= end_offset" true (rows_end <= end_offset);
        check int "growing rows length matches rows_end" rows_end (String.length rows)
      done);
  let final_body = Fs_compat.load_file grow_path in
  let rows, _, end_offset = expect_private_rows "growing final" grow_path in
  check int "final growing size exact" (String.length final_body) end_offset;
  check bool "final growing content exact" true (String.equal final_body rows);

  (* Shrinking file: concurrent un-locked truncate from 1 MiB down to 4 KiB
     while [read_fd_chunks] runs; every read must return an exact prefix of
     the 1 MiB source with zero uninitialized trailing bytes. *)
  let shrink_path = Filename.concat base "shrinking.jsonl" in
  let sline = String.make 63 's' ^ "\n" in
  let full_1mb =
    let b = Buffer.create (64 * 16384) in
    for _ = 1 to 16384 do
      Buffer.add_string b sline
    done;
    Buffer.contents b
  in
  let full_1mb_bytes = Bytes.of_string full_1mb in
  Fs_compat.save_file shrink_path full_1mb;
  let shrink_stop = Atomic.make false in
  let shrinker =
    Domain.spawn (fun () ->
      let len = Bytes.length full_1mb_bytes in
      while not (Atomic.get shrink_stop) do
        Unix.truncate shrink_path 4096;
        Domain.cpu_relax ();
        let wfd = Unix.openfile shrink_path [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
        Fun.protect ~finally:(fun () -> Unix.close wfd) (fun () ->
          let rec write_all ofs =
            if ofs < len then
              let n = Unix.write wfd full_1mb_bytes ofs (Int.min (len - ofs) 65536) in
              write_all (ofs + n)
          in
          write_all 0)
      done)
  in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set shrink_stop true;
      Domain.join shrinker)
    (fun () ->
      for _ = 1 to 30 do
        let rows, rows_end, end_offset = expect_private_rows "shrinking" shrink_path in
        check bool "shrinking end_offset <= 1 MiB" true (end_offset <= String.length full_1mb);
        check bool "shrinking rows exact prefix of 1 MiB" true
          (String.equal rows (String.sub full_1mb 0 rows_end))
      done)
;;

let () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_guard.enable ();
  run
    "fs_compat"
    [ ( "read_fd_chunks"
      , [ test_case "empty, exact-size, and multi-chunk >64 KiB" `Quick
            test_read_fd_chunks_empty_exact_and_multi_chunk
        ; test_case "growing and shrinking file under private locked reads" `Quick
            test_read_fd_chunks_growing_and_shrinking_file
        ] )
    ; ( "optional read fallback"
      , List.map (fun (name, test) ->
          test_case name `Quick (with_optional_read_fs None test)) optional_read_cases )
    ; ( "optional read Eio"
      , List.map (fun (name, test) ->
          test_case name `Quick (with_optional_read_fs (Some (Eio.Stdenv.fs env)) test))
          optional_read_cases )
    ; ( "load_file fallback"
      , List.map (fun (name, test) ->
          test_case name `Quick (with_optional_read_fs None test)) load_file_cases )
    ; ( "load_file Eio"
      , List.map (fun (name, test) ->
          test_case name `Quick (with_optional_read_fs (Some (Eio.Stdenv.fs env)) test))
          load_file_cases )
    ; ( "rename and unlink"
      , [ test_case
            "a missing file is told, fallback"
            `Quick
            (with_optional_read_fs None test_rename_and_unlink_tell_a_missing_file)
        ; test_case
            "a missing file is told, Eio"
            `Quick
            (with_optional_read_fs
               (Some (Eio.Stdenv.fs env))
               test_rename_and_unlink_tell_a_missing_file)
        ] )
    ; ( "optional read cancellation"
      , [ test_case "caller cancellation joins the owned reader" `Quick
            (test_optional_read_cancellation_joins_reader ~fs:(Eio.Stdenv.fs env)) ] )
    ; ( "same_path"
      , [ test_case "sees through spelling only" `Quick test_same_path_sees_through_spelling_only ] )
    ; ( "mkdir_p"
      , [ test_case "creates nested dirs" `Quick test_mkdir_p_creates_nested_dirs
        ; test_case "no shell injection" `Quick test_mkdir_p_does_not_shell_inject
        ; test_case
            "fallback rejects non-directories with ENOTDIR"
            `Quick
            (with_optional_read_fs None test_mkdir_p_fallback_rejects_non_directories)
        ; test_case
            "Eio rejects regular file and accepts dir symlink"
            `Quick
            (with_optional_read_fs
               (Some (Eio.Stdenv.fs env))
               test_mkdir_p_eio_rejects_regular_file_and_accepts_dir_symlink)
        ; test_case
            "Eio returns to a caller cancelled meanwhile"
            `Quick
            (with_optional_read_fs
               (Some (Eio.Stdenv.fs env))
               test_mkdir_p_eio_returns_to_a_caller_cancelled_meanwhile)
        ] )
    ; ( "subdirectory_names"
      , [ test_case
            "keeps only directories, fallback"
            `Quick
            (with_optional_read_fs None test_subdirectory_names_keeps_only_directories)
        ; test_case
            "keeps only directories, Eio"
            `Quick
            (with_optional_read_fs
               (Some (Eio.Stdenv.fs env))
               test_subdirectory_names_keeps_only_directories)
        ] )
    ; ( "remove_tree"
      , [ test_case "no shell injection" `Quick test_remove_tree_does_not_shell_inject
        ; test_case
            "unlinks symlink without following"
            `Quick
            test_remove_tree_unlinks_symlink_without_following
        ; test_case
            "unlinks loop, live and dangling links in a tree"
            `Quick
            test_remove_tree_unlinks_every_link_in_a_tree
        ] )
    ; ( "save_file_atomic"
      , [ test_case
            "leaves no .atomic_ tmp on success"
            `Quick
            test_save_file_atomic_leaves_no_tmp_on_success
        ; test_case
            "overwrites existing target"
            `Quick
            test_save_file_atomic_overwrites_existing
        ; test_case
            "returns temp creation failure"
            `Quick
            test_save_file_atomic_returns_temp_creation_failure
        ; test_case
            "strict payload unsupported is before rename"
            `Quick
            test_save_file_atomic_strict_rejects_unsupported_payload_sync
        ; test_case
            "strict payload cancellation is before rename"
            `Quick
            test_save_file_atomic_strict_payload_sync_cancellation
        ; test_case
            "strict parent sync error is after rename"
            `Quick
            test_save_file_atomic_strict_parent_sync_error
        ; test_case
            "strict parent sync cancellation is after rename"
            `Quick
            test_save_file_atomic_strict_parent_sync_cancellation
        ; test_case
            "commit syscalls run off the fiber"
            `Quick
            test_save_file_atomic_commit_runs_off_the_fiber
        ; test_case
            "streamed replacement preserves bytes off the fiber"
            `Quick
            test_streaming_atomic_replace_preserves_bytes
        ; test_case
            "stream callback failure preserves the target and cleans its stage"
            `Quick
            (check_streaming_atomic_callback_failure
               ~exception_:(Unix.Unix_error (Unix.EIO, "write", "stage")))
        ; test_case
            "stream callback cancellation propagates and cleans its stage"
            `Quick
            check_streaming_atomic_callback_cancellation
        ; test_case
            "stream parent sync failure retains the published target"
            `Quick
            test_streaming_atomic_parent_sync_failure
        ; test_case
            "temp writer uses canonical shared shape"
            `Quick
            test_open_atomic_temp_file_uses_canonical_shape
        ; test_case
            "temp writer keeps bytes verbatim"
            `Quick
            test_open_atomic_temp_file_writes_bytes_verbatim
        ] )
    ; ( "inventory"
      , [ test_case
            "typed path kind and sorted read_dir"
            `Quick
            (test_read_dir_and_path_kind_use_typed_inventory
               ~fs:(Eio.Stdenv.fs env))
        ; test_case
            "fresh missing paths do not format discarded context"
            `Quick
            (test_missing_path_kind_avoids_discarded_context ~fs:(Eio.Stdenv.fs env))
        ; test_case
            "load, save and append agree inside and outside Eio"
            `Quick
            (test_primitives_agree_inside_and_outside_eio ~fs:(Eio.Stdenv.fs env))
        ; test_case
            "read_dir of a large directory forces no minor collection"
            `Quick
            (test_read_dir_of_a_large_directory_forces_no_minor_collection
               ~fs:(Eio.Stdenv.fs env))
        ; test_case
            "is_directory and is_file classify kinds, fallback"
            `Quick
            (with_optional_read_fs None test_is_directory_kinds)
        ; test_case
            "is_directory and is_file classify kinds, Eio"
            `Quick
            (with_optional_read_fs (Some (Eio.Stdenv.fs env)) test_is_directory_kinds)
        ] )
    ; ( "owned regular file"
      , [ test_case "requested UID checked before and after open/read" `Quick
            test_owned_read_checks_uid_in_each_parent_snapshot
        ; test_case "strict link policy preserves initial absence and ordinary reads" `Quick
            (test_owned_read_single_link_and_initial_absence ~fs:(Eio.Stdenv.fs env))
        ; test_case "observed unlink and hardlink races never become absence" `Quick
            test_owned_read_keeps_bound_unlink_and_link_failures
        ; test_case "all ancestor identities retained" `Quick test_owned_read_retains_ancestor_identity
        ; test_case "owned optional directory presence and permission contract" `Quick
            test_owned_directory_presence_and_permission_contract
        ; test_case "owned optional directory keeps root and bound failures" `Quick
            test_owned_directory_missing_authority_and_bound_failure
        ; test_case
            "Eio systhread and cancellation"
            `Quick
            (test_owned_regular_file_read_uses_eio_systhread
               ~fs:(Eio.Stdenv.fs env))
        ] )
    ; ( "load_jsonl_diagnostics"
      , [ test_case
            "counts malformed lines"
            `Quick
            test_load_jsonl_diagnostics_counts_malformed_lines
        ] )
    ; ( "fold_jsonl_lines"
      , [ test_case "small fold sum" `Quick test_fold_jsonl_lines_small
        ; test_case
            "skips blank, surfaces line_no"
            `Quick
            test_fold_jsonl_lines_skips_blank_and_malformed
        ; test_case
            "missing trailing newline"
            `Quick
            test_fold_jsonl_lines_missing_trailing_newline
        ; test_case
            "10k lines stays streaming"
            `Quick
            test_fold_jsonl_lines_streaming_memory
        ; test_case
            "missing file returns init"
            `Quick
            test_fold_jsonl_lines_missing_file
        ; test_case
            "whitespace trimming and multi-chunk boundary"
            `Quick
            test_fold_jsonl_lines_whitespace_and_multi_chunk
        ; test_case
            "fold_appended_lines raw lines and multi-chunk boundary"
            `Quick
            test_fold_appended_lines_raw_blank_and_multi_chunk
        ] )
    ]
;;
