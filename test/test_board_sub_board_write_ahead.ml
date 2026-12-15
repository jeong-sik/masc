(** Write-ahead durability for sub-board policy changes (#29004, #26378).

    create_sub_board previously mutated the in-memory store, then ran
    a durable append whose failure was swallowed (persist-error
    counter + unit): the caller got [Ok sb] for a sub-board that
    existed only in memory and vanished on restart — the silent
    persist failure class. These tests pin the converted contract:

    - a failed durable append commits nothing and surfaces a typed
      [Io_error];
    - the same call succeeds once the disk is healthy again;
    - a successful create is durable across a restart with no
      snapshot flush in between. *)

open Masc

let () = Mirage_crypto_rng_unix.use_default ()
let () = Random.self_init ()

let fresh_test_base_path () =
  let dir =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-test-subboard-wa-%06x" (Random.bits ()))
  in
  Fs_compat.mkdir_p dir;
  Masc_test_deps.adopt_workspace dir;
  dir

(* Deny board writes through permissions instead of breaking the workspace
   boundary: the store files lose their write bits (append fails) and the
   workspace directory loses create/rename rights (the rewrite stage fails),
   while reads and workspace observation keep working. The earlier fixture
   replaced .masc with a regular file, which made the posts source re-observe
   a refused workspace and latch Posts_refused — every write then stayed
   refused even after the fixture restored the directory (#47727). *)
let with_blocked_board_masc_dir f =
  (* Root ignores file permission bits, so a permission-denied fixture would
     silently stop denying writes and the blocked-phase assertions would
     fail for the opposite reason. The previous regular-file fixture stayed
     effective under root; this one skips instead of lying. *)
  if Unix.geteuid () = 0 then Alcotest.skip ();
  let store = Board.global () in
  let masc_dir = (Board.workspace_masc_dir store) in
  let paths =
    [ Board.persist_path store; Board.comments_path store; Board.vote_log_path store
    ; Board.reactions_path store; Board.sub_boards_path store ]
  in
  List.iter Fs_compat.invalidate_cached_writer paths;
  let file_modes =
    List.filter_map
      (fun path ->
         if Sys.file_exists path then Some (path, (Unix.stat path).Unix.st_perm) else None)
      paths
  in
  let dir_mode = (Unix.stat masc_dir).Unix.st_perm in
  List.iter (fun (path, _) -> Unix.chmod path 0o444) file_modes;
  Unix.chmod masc_dir 0o555;
  Fun.protect
    ~finally:(fun () ->
      Unix.chmod masc_dir dir_mode;
      List.iter (fun (path, mode) -> Unix.chmod path mode) file_modes;
      List.iter Fs_compat.invalidate_cached_writer paths)
    f

let with_eio f () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  ignore (fresh_test_base_path ());
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:Recipient_lookup.none_declared ());
  f ()

let create ~slug =
  Board_dispatch.create_sub_board ~reader:Masc_board_handlers.Board_access.Operator ~slug ~name:"WA" ~description:"write-ahead"
    ~owner:"subboard-wa-owner" ()

let find_by_slug slug =
  (Result.get_ok (Board_dispatch.list_sub_boards ~reader:Masc_board_handlers.Board_access.Operator ()))
  |> List.find_opt (fun (sb : Board.sub_board) -> String.equal sb.slug slug)

let test_failed_append_commits_nothing () =
  with_blocked_board_masc_dir (fun () ->
  let before_errors = Board.persist_error_count () in
  (match create ~slug:"wa-blocked" with
   | Ok _ -> Alcotest.fail "create must not succeed when the append fails"
   | Error (Board.Io_error _) -> ()
   | Error e ->
     Alcotest.fail ("expected Io_error, got " ^ Board.show_board_error e));
  Alcotest.(check bool)
    "persist error counter incremented" true
    (Board.persist_error_count () > before_errors)
  );
  (* Nothing was committed: the same slug is free once the disk is
     healthy again. *)
  (match create ~slug:"wa-blocked" with
   | Ok _ -> ()
   | Error e ->
     Alcotest.fail ("retry must succeed, got " ^ Board.show_board_error e));
  match find_by_slug "wa-blocked" with
  | Some _ -> ()
  | None -> Alcotest.fail "retried sub-board missing from the store"

let test_create_is_durable_across_restart () =
  (match create ~slug:"wa-durable" with
   | Ok _ -> ()
   | Error e -> Alcotest.fail (Board.show_board_error e));
  (* No snapshot flush: the append alone must carry the sub-board
     across a restart. *)
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:Recipient_lookup.none_declared ());
  match find_by_slug "wa-durable" with
  | Some sb ->
    Alcotest.(check string) "slug survives restart" "wa-durable" sb.Board.slug
  | None -> Alcotest.fail "sub-board lost across restart"

let expect_io_error label = function
  | Error (Board.Io_error _) -> ()
  | Error error -> Alcotest.fail (label ^ ": " ^ Board.show_board_error error)
  | Ok _ -> Alcotest.fail (label ^ ": the failed snapshot was reported as success")

let test_failed_update_preserves_policy_and_retry_survives_restart () =
  let slug = "wa-update" in
  ignore (Result.get_ok (create ~slug));
  let update () = Board_dispatch.update_sub_board
    ~reader:Masc_board_handlers.Board_access.Operator ~sub_board_id:slug
    ~name:"updated policy" ~access:Board.Owner_only () in
  with_blocked_board_masc_dir (fun () ->
    expect_io_error "blocked update" (update ());
    match find_by_slug slug with
    | None -> Alcotest.fail "a failed update removed the policy"
    | Some sb ->
      Alcotest.(check string) "failed update keeps the old name" "WA" sb.name;
      match sb.access with
      | Board.Open -> ()
      | Board.Members_only | Board.Owner_only ->
        Alcotest.fail "failed update published a new access policy");
  ignore (Result.get_ok (update ()));
  (* Restart before any flush: the successful policy snapshot is the source. *)
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:Recipient_lookup.none_declared ());
  match find_by_slug slug with
  | None -> Alcotest.fail "updated policy lost across restart"
  | Some sb ->
    Alcotest.(check string) "successful update survives restart" "updated policy" sb.name;
    match sb.access with
    | Board.Owner_only -> ()
    | Board.Open | Board.Members_only ->
      Alcotest.fail "restart lost the successful access policy"

let test_failed_delete_keeps_policy_and_post_link () =
  let slug = "wa-delete" in
  ignore (Result.get_ok (create ~slug));
  let post = match Board_dispatch.create_post
      ~author:"subboard-wa-owner" ~content:"keep my topic on failure"
      ~hearth:slug ~post_kind:Board.Human_post () with
    | Ok post -> post
    | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error)
  in
  let post_id = Board.Post_id.to_string post.id in
  with_blocked_board_masc_dir (fun () ->
    expect_io_error "blocked delete" (Board_dispatch.delete_sub_board ~authorization:Board.Operator_sub_board_deletion ~sub_board_id:slug);
    Alcotest.(check bool) "failed delete keeps the policy" true
      (Option.is_some (find_by_slug slug));
    match Board_dispatch.get_post
      ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
    | Error error -> Alcotest.fail (Board.show_board_error error)
    | Ok retained ->
      Alcotest.(check (option string)) "failed delete keeps the post's topic"
        (Some slug) retained.hearth);
  (* A refused marker remains owned by the original store. Recover through a
     fresh initializer before making a new request after the disk is restored. *)
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:Recipient_lookup.none_declared ());
  (match Result.get_ok (Board_dispatch.delete_sub_board ~authorization:Board.Operator_sub_board_deletion ~sub_board_id:slug) with
   | Board.Durable_deletion -> ()
   | Board.Deletion_decision_pending detail | Board.Deletion_persistence_pending detail -> Alcotest.fail detail);
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:Recipient_lookup.none_declared ());
  Alcotest.(check bool) "successful policy removal survives restart" false
    (Option.is_some (find_by_slug slug));
  (match Board_dispatch.get_post ~reader:Masc_board_handlers.Board_access.Operator ~post_id with
   | Ok retained -> Alcotest.(check (option string)) "durable deletion unlinks the post" None retained.hearth
   | Error error -> Alcotest.fail (Board.show_board_error error))

let () =
  Alcotest.run "board_sub_board_write_ahead"
    [
      ( "durability",
        [
          Alcotest.test_case "failed append leaves nothing committed" `Quick
            (with_eio test_failed_append_commits_nothing);
          Alcotest.test_case "create is durable across restart" `Quick
            (with_eio test_create_is_durable_across_restart);
          Alcotest.test_case "failed update keeps policy; retry survives restart" `Quick
            (with_eio test_failed_update_preserves_policy_and_retry_survives_restart);
          Alcotest.test_case "failed delete keeps policy and post link" `Quick
            (with_eio test_failed_delete_keeps_policy_and_post_link);
        ] );
    ]
