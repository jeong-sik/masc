open Backend_store_fixture

let test_failed_transform_keeps_absence () =
  let module Store = Backend.FileSystem in
  with_eio_env @@ fun db ->
  (match Store.atomic_update db "absent" ~f:(fun _ -> raise Exit) with
   | Error (Backend.IOError _) -> ()
   | _ -> Alcotest.fail "missing transform failure");
  Alcotest.(check bool) "failed transform cannot create a row" false (Store.exists db "absent")

let test_empty_transform_input () =
  let module Store = Backend.FileSystem in
  with_eio_env @@ fun db ->
  let transform = function None -> "absent" | Some "" -> "empty" | Some text -> text in
  Store.set db "zero" "" |> require;
  Alcotest.(check string) "an empty value exists" "empty"
    (require (Store.atomic_update db "zero" ~f:transform));
  Alcotest.(check string) "only absence maps to None" "absent"
    (require (Store.atomic_update db "new" ~f:transform))

let test_update_preserves_open_reader () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let path = Filename.concat config.backend_config.base_path "record" in
  Store.set db "record" "original" |> require;
  In_channel.with_open_bin path @@ fun old ->
  let transform = function
    | Some "original" -> "replacement"
    | _ -> Alcotest.fail "incomplete transform input"
  in
  ignore (Store.atomic_update db "record" ~f:transform |> require);
  Alcotest.(check string) "open reader retains original" "original" (In_channel.input_all old);
  Alcotest.(check string) "later reader sees replacement" "replacement" (require (Store.get db "record"))

let test_staging_is_owned () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let stage = Filename.concat config.backend_config.base_path
      (Backend_file_key.staging_leaf "entry" ~slot:0) in
  Out_channel.with_open_bin stage (fun channel ->
    Alcotest.(check bool) "another writer holds the stage" true
      (Fs_compat.try_lock_stage_fd_for_testing (Unix.descr_of_out_channel channel));
    output_string channel "other writer";
    flush channel;
    Store.set db "entry" "value" |> require;
    Alcotest.(check string) "live stage untouched" "other writer"
      (In_channel.with_open_bin stage In_channel.input_all));
  (* The open file description died without a rename or unlink. *)
  Store.set db "entry" "replacement" |> require;
  Alcotest.(check bool) "abandoned sibling recovered" false (Sys.file_exists stage);
  Alcotest.(check string) "complete replacement" "replacement" (Store.get db "entry" |> require)

let test_legacy_stage_ambiguity () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let root = config.backend_config.base_path in
  let old = Filename.concat root "entry.tmp-atomic" in
  Out_channel.with_open_bin old (fun c -> output_string c "legacy");
  let folds_names = Sys.file_exists (Filename.concat root "entry.TMP-ATOMIC") in
  Store.set db "entry" "current" |> require;
  Alcotest.(check bool) "retire only an unambiguous legacy name" folds_names
    (Sys.file_exists old);
  Alcotest.(check string) "legacy name cannot block publication" "current"
    (Store.get db "entry" |> require)

let test_versioned_stage_recovery () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config _ ->
  let root = config.backend_config.base_path in
  let stage = ref None in
  let writing name = stage := Some (Filename.concat root (Filename.basename name)) in
  let db = Store.create ~fs:(observe_fs ~writing fs) config.backend_config in
  ignore (Store.set_with_file_version db "entry" "first" |> require);
  let abandoned = Option.get !stage in
  Out_channel.with_open_bin abandoned (fun c -> output_string c "partial");
  ignore (Store.set_with_file_version db "entry" "second" |> require);
  Alcotest.(check bool) "reclaim compact stage" false (Sys.file_exists abandoned);
  Alcotest.(check string) "no abandoned tail" "second" (Store.get db "entry" |> require)

let test_payload_spelling_is_not_a_stage () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config:_ db ->
  Store.set db "entry.TMP-ATOMIC" "retained" |> require;
  Store.set db "entry" "new value" |> require;
  Alcotest.(check string) "a filesystem alias cannot turn a payload into a stage"
    "retained" (Store.get db "entry.TMP-ATOMIC" |> require);
  Alcotest.(check string) "write published" "new value" (Store.get db "entry" |> require)

let test_payload_cannot_replace_another_publication () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config other ->
  let publishing _ = Store.set other "entry.TMP-ATOMIC" "second" |> require in
  let first = Store.create ~fs:(observe_fs ~publishing fs) config.backend_config in
  Store.set first "entry" "first" |> require;
  Alcotest.(check string) "the first writer publishes its own bytes" "first"
    (Store.get first "entry" |> require);
  Alcotest.(check string) "the second writer keeps its entry" "second"
    (Store.get other "entry.TMP-ATOMIC" |> require)

let test_shared_inode_is_not_an_orphan () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let root = config.backend_config.base_path in
  let shared = Filename.concat root "shared" in
  let stage = Filename.concat root "entry.tmp-atomic" in
  Out_channel.with_open_bin shared (fun c -> output_string c "untouched");
  Unix.link shared stage;
  Store.set db "entry" "replacement" |> require;
  Alcotest.(check int) "shared stage still linked" 2 (Unix.stat shared).st_nlink;
  Alcotest.(check string) "retains other contents" "untouched"
    (In_channel.with_open_bin stage In_channel.input_all)

let test_publication_holds_lock () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config _ ->
  let root = config.backend_config.base_path in
  let stage = ref None and locked = ref false in
  let writing name = stage := Some (Filename.concat root (Filename.basename name)) in
  let publishing _ =
    In_channel.with_open_bin (Option.get !stage) (fun channel ->
      locked := not (Fs_compat.try_lock_stage_fd_for_testing (Unix.descr_of_in_channel channel)))
  in
  let db = Store.create ~fs:(observe_fs ~writing ~publishing fs) config.backend_config in
  Store.set db "entry" "complete" |> require;
  Alcotest.(check bool) "stage remains locked through publication" true !locked

let test_create_cannot_overwrite () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config winner ->
  let published = ref false in
  let writing _ =
    if not !published then (
      Store.set winner "entry" "winner" |> require;
      published := true)
  in
  let rival = Store.create ~fs:(observe_fs ~writing fs) config.backend_config in
  let result = Store.set_if_not_exists rival "entry" "rival" in
  Alcotest.(check bool) "raced a publication" true !published;
  (match result with
   | Error (Backend.AlreadyExists _) -> ()
   | Error error -> Alcotest.fail (Backend.show_error error)
   | Ok _ -> Alcotest.fail "created over an existing value");
  Alcotest.(check string) "winner unchanged" "winner" (require (Store.get winner "entry"));
  Alcotest.(check (list string)) "no abandoned stages" [ "entry" ]
    (Array.to_list (Sys.readdir config.backend_config.base_path))

let test_update_cleanup_on_failure () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  Store.set db "entry" "original" |> require;
  (match Store.atomic_update db "entry" ~f:(fun _ -> raise (Eio.Cancel.Cancelled Exit)) with
   | exception Eio.Cancel.Cancelled Exit -> ()
   | _ -> Alcotest.fail "cancelled transform returned");
  Alcotest.(check string) "original survived" "original" (require (Store.get db "entry"));
  let stages = Sys.readdir config.backend_config.base_path |> Array.to_list
      |> List.filter (String.ends_with ~suffix:Backend_file_key.staging_suffix) in
  Alcotest.(check (list string)) "no pending writes" [] stages

let test_publish_failure_preserves_original () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config reader ->
  Store.set reader "entry" "original" |> require;
  let publishing path = raise (Unix.Unix_error (Unix.ENOSPC, "rename", path)) in
  let db = Store.create ~fs:(observe_fs ~publishing fs) config.backend_config in
  let failed = function
    | Error (Backend.IOError _) -> ()
    | Error e -> Alcotest.fail (Backend.show_error e)
    | Ok _ -> Alcotest.fail "publication reported success"
  in
  failed (Store.set db "entry" "plain");
  failed (Store.set_with_file_version db "entry" "versioned");
  failed (Store.atomic_update db "entry" ~f:(fun _ -> "updated"));
  Alcotest.(check string) "previous contents survive every failure" "original"
    (require (Store.get reader "entry"));
  let stages = Sys.readdir config.backend_config.base_path |> Array.to_list
      |> List.filter (String.ends_with ~suffix:Backend_file_key.staging_suffix) in
  Alcotest.(check (list string)) "all staged data reclaimed" [] stages

let test_concurrent_transforms () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config first ->
  let second = Store.create ~fs config.backend_config in
  Eio.Switch.run @@ fun sw ->
  let entered, signal = Eio.Promise.create () in
  let resume, release = Eio.Promise.create () in
  let one = Eio.Fiber.fork_promise ~sw (fun () ->
    Store.atomic_update first "count" ~f:(fun initial ->
      Eio.Promise.resolve signal ();
      Eio.Promise.await resume;
      match initial with None -> "first" | Some _ -> "unexpected") |> require)
  in
  Eio.Promise.await entered;
  let two = Eio.Fiber.fork_promise ~sw (fun () ->
    Store.atomic_update second "count" ~f:(function
      | Some text -> text ^ " then second"
      | None -> "lost first update") |> require)
  in
  Eio.Promise.resolve release ();
  Alcotest.(check string) "created once" "first" (Eio.Promise.await_exn one);
  Alcotest.(check string) "second transform read the committed value" "first then second"
    (Eio.Promise.await_exn two);
  Alcotest.(check string) "both effects visible" "first then second"
    (require (Store.get first "count"))

let test_first_update_respects_creator () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config first ->
  let other = Store.create ~fs config.backend_config in
  let calls = ref 0 in
  let transform previous =
    incr calls;
    Alcotest.(check (option string)) "first update observed absence" None previous;
    ignore (Store.set_if_not_exists other "entry" "winner" |> require);
    "late"
  in
  (match Store.atomic_update first "entry" ~f:transform with
   | Error (Backend.AlreadyExists _) -> ()
   | _ -> Alcotest.fail "first update replaced a concurrent creation");
  Alcotest.(check int) "no hidden replay" 1 !calls;
  Alcotest.(check string) "winner retained" "winner" (require (Store.get first "entry"))

let test_existing_update_detects_replacement () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config first ->
  let other = Store.create ~fs config.backend_config in
  Store.set first "entry" "start" |> require;
  let transform _ =
    Store.set other "entry" "newer" |> require;
    "stale"
  in
  (match Store.atomic_update first "entry" ~f:transform with
   | Error (Backend.IOError _) -> ()
   | _ -> Alcotest.fail "update replaced a different input");
  Alcotest.(check string) "changed input retained" "newer" (require (Store.get first "entry"))

let test_stage_replaced ~fail_rename () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs ~config first ->
  Store.set first "entry" "original" |> require;
  let root = config.backend_config.base_path in
  let stage = ref None and replaced = ref false in
  let replace () =
    let staged = Option.get !stage in
    Unix.rename staged (Filename.concat root "moved");
    Out_channel.with_open_bin staged (fun c -> output_string c "different writer");
    replaced := true
  in
  let writing name =
    stage := Some (Filename.concat root (Filename.basename name));
    if not fail_rename then replace ()
  in
  let publishing path =
    if fail_rename then begin
      replace ();
      raise (Unix.Unix_error (Unix.ENOSPC, "rename", path))
    end
  in
  let db = Store.create ~fs:(observe_fs ~writing ~publishing fs) config.backend_config in
  (match Store.set_with_file_version db "entry" "mine" with
   | Error (Backend.IOError _) -> ()
   | _ -> Alcotest.fail "reported a version for a different file");
  Alcotest.(check string) "original retained" "original" (require (Store.get first "entry"));
  Alcotest.(check bool) "replacement ran" true !replaced;
  Alcotest.(check string) "foreign stage untouched" "different writer"
    (In_channel.with_open_bin (Option.get !stage) In_channel.input_all)

let test_descriptor_boundaries () =
  let input, output = Unix.pipe ~cloexec:true () in
  Fun.protect ~finally:(fun () -> Unix.close input) @@ fun () ->
  Fun.protect ~finally:(fun () -> Unix.close output) (fun () ->
    let data = "a\000bc" in
    Alcotest.(check int) "pipe input" (String.length data)
      (Unix.write_substring output data 0 (String.length data)));
  let read length = Fd_read_exact.read input ~length in
  Alcotest.(check (option string)) "zero preserves position" (Some "") (read 0);
  Alcotest.(check (option string)) "read exactly" (Some "a\000") (read 2);
  Alcotest.(check (option string)) "truncated input" None (read 3);
  Alcotest.(check (option string)) "EOF" None (read 1)

let test_large_payload_snapshot () =
  let module Store = Backend.FileSystem in
  with_eio_env @@ fun db ->
  let bytes = Bytes.init 262151 (fun i -> Char.chr (i land 255)) |> Bytes.unsafe_to_string in
  let reverse data = String.init (String.length data) (fun i -> data.[String.length data - 1 - i]) in
  Store.set db "large" bytes |> require;
  Alcotest.(check bool) "full contents" true (String.equal bytes (require (Store.get db "large")));
  let transformed = require (Store.atomic_update db "large" ~f:(fun old -> reverse (Option.get old))) in
  Alcotest.(check bool) "complete transform" true (String.equal (reverse bytes) transformed);
  Alcotest.(check bool) "complete replacement" true (String.equal transformed (require (Store.get db "large")))

let test_long_storage_leaf () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  let root = config.backend_config.base_path in
  (* Ask this directory which component lengths it accepts. *)
  let fits n =
    let path = Filename.concat root (String.make n 'w') in
    match Unix.openfile path [Unix.O_CREAT; Unix.O_EXCL; Unix.O_WRONLY; Unix.O_CLOEXEC] 0o600 with
    | fd -> Unix.close fd; Unix.unlink path; true
    | exception Unix.Unix_error (Unix.ENAMETOOLONG, _, _) -> false
  in
  let rec upper n = if fits n then upper (n * 2) else n in
  let rec maximum lo hi =
    if hi = lo + 1 then lo
    else let mid = lo + (hi - lo) / 2 in
      if fits mid then maximum mid hi else maximum lo mid
  in
  let length = maximum 0 (upper 1) in
  let key = String.make (length - String.length Storage_lock_path.suffix) 'k' in
  let path = Filename.concat root key in
  Out_channel.with_open_bin path (fun ch -> output_string ch "previous");
  let calls = ref 0 in
  let transform value = incr calls; Option.get value ^ "+1" in
  Alcotest.(check string) "lock and original both fit" "previous+1"
    (require (Store.atomic_update db key ~f:transform));
  Alcotest.(check int) "one transform" 1 !calls;
  Store.set db key "next" |> require;
  Alcotest.(check string) "long replace" "next" (require (Store.get db key));
  Store.delete db key |> require;
  Alcotest.(check bool) "long create" true (require (Store.set_if_not_exists db key "last"))

let test_update_requires_write_access () =
  let module Store = Backend.FileSystem in
  with_store @@ fun ~fs:_ ~config db ->
  Store.set db "entry" "original" |> require;
  let path = Filename.concat config.backend_config.base_path "entry" in
  Unix.chmod path 0o400;
  (* A privileged test process may genuinely have write access. *)
  match Unix.openfile path [ Unix.O_RDWR; Unix.O_CLOEXEC ] 0 with
  | fd -> Unix.close fd
  | exception Unix.Unix_error ((Unix.EACCES | Unix.EPERM), _, _) ->
      let ran = ref false in
      ignore (Store.atomic_update db "entry" ~f:(fun _ -> ran := true; "replacement"));
      Alcotest.(check bool) "checked access before the transform" false !ran;
      Alcotest.(check string) "unchanged" "original" (require (Store.get db "entry"));
      Alcotest.(check int) "not made writable" 0o400 (Unix.stat path).st_perm

(** Test set_if_not_exists *)
let test_set_if_not_exists () =
  with_eio_env @@ fun backend ->
  let key = "exclusive:key" in

  (* First set should succeed *)
  (match Backend.FileSystem.set_if_not_exists backend key "first" with
   | Ok true -> ()
   | _ -> Alcotest.fail "first set_if_not_exists should succeed");

  (* Second set should fail with AlreadyExists *)
  match Backend.FileSystem.set_if_not_exists backend key "second" with
  | Error (Backend.AlreadyExists _) -> ()
  | _ -> Alcotest.fail "second set_if_not_exists should fail"

(* The backend closes the descriptor of a large payload itself, after Eio has
   let go of it. None may stay open. *)
let test_large_publications_leave_no_descriptor_open () =
  let module Store = Backend.FileSystem in
  with_eio_env @@ fun db ->
  let open_descriptors () = Array.length (Sys.readdir "/dev/fd") in
  let large = String.make (1024 * 1024) 'x' in
  (* The first write also opens what later ones share. *)
  Store.set db "large" large |> require;
  let before = open_descriptors () in
  for i = 1 to 8 do
    Store.set db "large" (large ^ string_of_int i) |> require
  done;
  Alcotest.(check int) "every descriptor is closed" before (open_descriptors ());
  Alcotest.(check bool) "the last payload is published" true
    (String.equal (large ^ "8") (Store.get db "large" |> require))

let cases =
  [
    Alcotest.test_case "large payloads close their descriptors" `Quick
      test_large_publications_leave_no_descriptor_open;
    Alcotest.test_case "failure preserves absence" `Quick test_failed_transform_keeps_absence;
    Alcotest.test_case "empty is not absent" `Quick test_empty_transform_input;
    Alcotest.test_case "open readers keep the previous value" `Quick test_update_preserves_open_reader;
    Alcotest.test_case "recover only released stages" `Quick test_staging_is_owned;
    Alcotest.test_case "another payload cannot replace the stage" `Quick test_payload_cannot_replace_another_publication;
    Alcotest.test_case "an aliased payload is not an orphan" `Quick test_payload_spelling_is_not_a_stage;
    Alcotest.test_case "hard links are not abandoned stages" `Quick test_shared_inode_is_not_an_orphan;
    Alcotest.test_case "legacy spelling ambiguity" `Quick test_legacy_stage_ambiguity;
    Alcotest.test_case "recover versioned stage" `Quick test_versioned_stage_recovery;
    Alcotest.test_case "writer owns stage until rename" `Quick test_publication_holds_lock;
    Alcotest.test_case "first update loses to a concurrent creator" `Quick test_first_update_respects_creator;
    Alcotest.test_case "detect replacement during transform" `Quick test_existing_update_detects_replacement;
    Alcotest.test_case "check ownership before publication" `Quick (test_stage_replaced ~fail_rename:false);
    Alcotest.test_case "check ownership before cleanup" `Quick (test_stage_replaced ~fail_rename:true);
    Alcotest.test_case "short reads and EOF" `Quick test_descriptor_boundaries;
    Alcotest.test_case "complete binary inputs" `Quick test_large_payload_snapshot;
    Alcotest.test_case "long leaf and sidecar" `Quick test_long_storage_leaf;
    Alcotest.test_case "existing value must allow write access" `Quick test_update_requires_write_access;
    Alcotest.test_case "create cannot replace" `Quick test_create_cannot_overwrite;
    Alcotest.test_case "failed rename preserves original and cleans stage" `Quick test_publish_failure_preserves_original;
    Alcotest.test_case "independent transforms preserve both updates" `Quick test_concurrent_transforms;
    Alcotest.test_case "cancelled transform preserves the original" `Quick test_update_cleanup_on_failure;
    Alcotest.test_case "set_if_not_exists" `Quick test_set_if_not_exists;
  ]
