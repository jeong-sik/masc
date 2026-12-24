(** Whether a verdict about a Task has a Keeper queue to go to.

    The rejection delivery asks {!Masc.Keeper_producer_route.resolve} twice,
    the second time while holding the backlog lock, so the answer must come
    from a read that writes nothing: a meta it cannot decode stays as it is
    and answers [Error], never {!Masc.Keeper_producer_route.No_keeper}. *)
module Route = Masc.Keeper_producer_route
module W = Workspace_core
module Fresh = Masc_test_deps.Fresh_process

let () = Mirage_crypto_rng_unix.use_default ()

let ok = function Ok value -> value | Error detail -> Alcotest.fail detail
let producer = "vanished-mcp-client"

let with_workspace f =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let base_path = Filename.temp_dir "masc-producer-route-" "" in
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio.Switch.on_release sw (fun () ->
        Fs_compat.clear_fs ();
        Masc_test_deps.cleanup_test_workspace base_path);
      let config = W.default_config base_path in
      ignore (W.init config ~agent_name:(Some "route-fixture"));
      f config))

let meta_path config name = Masc.Keeper_types_profile.keeper_meta_path config name

let write_meta_bytes config name bytes =
  let path = meta_path config name in
  Fs_compat.mkdir_p (Filename.dirname path);
  Out_channel.with_open_text path (fun out -> output_string out bytes);
  path

let read_bytes path = In_channel.with_open_text path In_channel.input_all

(* A meta the exact decoder refuses: the enumerated field carries a value that
   is not one of its own (#28844). *)
let off_canon_meta_bytes name =
  let meta =
    ok (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]))
  in
  match Masc.Keeper_meta_json.meta_to_json meta with
  | `Assoc fields ->
    Yojson.Safe.to_string
      (`Assoc
        (("last_proactive_outcome", `String "not-one-of-the-outcomes")
         :: List.remove_assoc "last_proactive_outcome" fields))
  | _ -> Alcotest.fail "a keeper meta serialises as an object"

let persist_meta config name =
  let meta =
    ok (Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]))
  in
  ok
    (Masc.Keeper_fs.save_json_atomic
       (meta_path config name)
       (Masc.Keeper_meta_json.meta_to_json meta))

(* A past mtime no write can keep: a rewrite stamps the current time. *)
let pinned_mtime = 1_000_000_000.0

let file_mtime path = (Unix.stat path).Unix.st_mtime

let is_no_keeper = function
  | Ok Route.No_keeper -> true
  | Ok (Route.Keeper _) | Error _ -> false

let is_unresolved = function
  | Error (Route.Unresolved _) -> true
  | Error (Route.Undecodable_record _) | Ok (Route.Keeper _ | Route.No_keeper) -> false

let names_an_undecodable_record = function
  | Error (Route.Undecodable_record { keeper_name; detail = _ }) ->
    String.equal keeper_name producer
  | Error (Route.Unresolved _) | Ok (Route.Keeper _ | Route.No_keeper) -> false

let test_no_entry_and_no_file_is_no_keeper () =
  with_workspace (fun config ->
    Alcotest.(check bool) "nothing carries this name" true
      (is_no_keeper (Route.resolve ~config producer));
    Alcotest.(check bool) "a blank name names nothing" true
      (is_no_keeper (Route.resolve ~config "   ")))

let test_route_read_does_not_create_metadata_directory () =
  with_workspace (fun config ->
    let fresh = W.default_config (Filename.concat config.W.base_path "new") in
    Fs_compat.mkdir_p fresh.W.base_path;
    let path = Masc.Workspace.keepers_runtime_dir fresh in
    Alcotest.(check bool) "absent meta has no route" true
      (is_no_keeper (Route.resolve ~config:fresh producer));
    Alcotest.(check bool) "no directory created" false (Sys.file_exists path))

let test_route_requires_matching_regular_file () =
  with_workspace (fun config ->
    let path = meta_path config producer in
    let unavailable label =
      Alcotest.(check bool) label true (is_unresolved (Route.resolve ~config producer)) in
    Unix.symlink "unavailable.json" path;
    unavailable "a dangling link is not absence";
    Unix.unlink path;
    persist_meta config "different-keeper";
    Unix.rename (meta_path config "different-keeper") path;
    unavailable "the file names a different Keeper";
    persist_meta config producer;
    Alcotest.(check bool) "a different producer does not take this queue" true
      (is_no_keeper (Route.resolve ~config (String.uppercase_ascii producer))))

let test_legacy_spelling () =
  with_workspace (fun config ->
    let resolve name = Route.resolve ~config name in
    Alcotest.(check bool) "an external client still has no queue" true
      (is_no_keeper (resolve (" " ^ producer)));
    let no_alias_names_a_queue () =
      List.iter (fun name ->
        match resolve name with
        | Error (Route.Unresolved _) -> ()
        | Error (Route.Undecodable_record _) -> Alcotest.fail "alias named a queue"
        | Ok Route.No_keeper -> Alcotest.fail "legacy destination silently discarded"
        | Ok (Route.Keeper _) -> Alcotest.fail "alias authorised a queue write")
        [" " ^ producer; producer ^ "\t"; "\n" ^ producer ^ " "] in
    persist_meta config producer;
    no_alias_names_a_queue ();
    let (_ : string) = write_meta_bytes config producer "{}" in
    no_alias_names_a_queue ())

let fifo () =
  with_workspace (fun config ->
    Unix.mkfifo (meta_path config producer) 0o600;
    Alcotest.(check bool) "a pipe is not Keeper metadata" true
      (Result.is_error (Route.resolve ~config producer)))

let cases = { Fresh.all = [()]; name = (fun () -> "fifo"); run = fifo }

let test_a_meta_file_is_a_keeper () =
  with_workspace (fun config ->
    persist_meta config producer;
    match Route.resolve ~config producer with
    | Ok (Route.Keeper name) ->
      Alcotest.(check string) "a stopped Keeper still has a queue" producer name
    | Ok Route.No_keeper -> Alcotest.fail "a meta file read as no Keeper"
    | Error failure -> Alcotest.fail (Route.failure_to_string failure))

(* The in-lock caller relies on this: the read leaves the file exactly as it
   was, bytes and mtime, and the answer is "not now" rather than "no Keeper",
   which costs a skipped release instead of a lost task. *)
let test_an_off_canon_meta_is_not_rewritten () =
  with_workspace (fun config ->
    let bytes = off_canon_meta_bytes producer in
    let path = write_meta_bytes config producer bytes in
    Unix.utimes path pinned_mtime pinned_mtime;
    Alcotest.(check bool) "an off-canon meta still names its Keeper" true
      (names_an_undecodable_record (Route.resolve ~config producer));
    Alcotest.(check string) "the bytes are exactly as they were" bytes (read_bytes path);
    Alcotest.(check (float 0.)) "the mtime is exactly as it was" pinned_mtime
      (file_mtime path))

(* A file that is not JSON at all is still a Keeper's. *)
let test_a_damaged_meta_is_not_no_keeper () =
  with_workspace (fun config ->
    let path = write_meta_bytes config producer "{not json" in
    Alcotest.(check bool) "a damaged meta still names its Keeper" true
      (names_an_undecodable_record (Route.resolve ~config producer));
    Alcotest.(check string) "and it is left alone" "{not json" (read_bytes path))

let () =
  Fresh.run_requested_case cases;
  Alcotest.run "keeper_producer_route"
    [ ( "resolve writes nothing"
      , [ Alcotest.test_case "no entry and no file is no Keeper" `Quick
            test_no_entry_and_no_file_is_no_keeper
        ; Alcotest.test_case "route reads create no directories" `Quick
            test_route_read_does_not_create_metadata_directory
        ; Alcotest.test_case "only the matching regular metadata file can route" `Quick
            test_route_requires_matching_regular_file
        ; Alcotest.test_case "a pipe cannot stall route recovery" `Quick
            (fun () -> Fresh.check cases () ~within_s:20.
              ~contract:"route recovery must reject a pipe without opening it for reading")
        ; Alcotest.test_case "a legacy alias is ambiguous" `Quick test_legacy_spelling
        ; Alcotest.test_case "a meta file is a Keeper" `Quick test_a_meta_file_is_a_keeper
        ; Alcotest.test_case "an off-canon meta is not rewritten" `Quick
            test_an_off_canon_meta_is_not_rewritten
        ; Alcotest.test_case "a damaged meta is not no Keeper" `Quick
            test_a_damaged_meta_is_not_no_keeper
        ] )
    ]
